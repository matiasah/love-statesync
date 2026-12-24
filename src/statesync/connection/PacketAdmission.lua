--- Coordinates reliable and sequenced receive state before admitting a packet acknowledgement.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local RingBuffer = require("statesync.core.RingBuffer")
local AckWindow = require("statesync.connection.AckWindow")
local ReliableReceiver = require("statesync.connection.ReliableReceiver")
local OrderedWindow = require("statesync.connection.OrderedWindow")
local SequencedWindow = require("statesync.connection.SequencedWindow")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")

--- @class SyncPacketAdmissionOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field acknowledgements SyncAckWindow Exclusively borrowed receive acknowledgement window.
--- @field maximumOwners integer Maximum receive owners touched by one packet, 1 through 256.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncPacketAdmission
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _acknowledgements SyncAckWindow? Borrowed acknowledgement window.
--- @field private _owners table<integer, SyncReliableReceiver|SyncOrderedWindow|SyncSequencedWindow|SyncFragmentReceiver|false>? Owners.
--- @field private _queues table<integer, SyncRingBuffer|false>? Pending completed-fragment queues.
--- @field private _queueOwners table<integer, SyncFragmentReceiver|false>? Queued fragment owners.
--- @field private _queueTails integer[]? Queue checkpoints before each pending append.
--- @field private _queueCounts integer[]? Queue counts before each pending append.
--- @field private _queueBytes integer[]? Queue byte counts before each pending append.
--- @field private _queueCount integer Number of pending completion queue appends.
--- @field private _capacity integer Maximum participants in one packet.
--- @field private _count integer Number of open participant transactions.
--- @field private _sequence integer? Packet sequence being staged.
--- @field private _rejected boolean Whether the current packet requires rollback.
--- @field private _aborting boolean Whether rollback requires completion.
--- @field private _failed boolean Whether an invariant failure fenced this coordinator.
--- @field private _closed boolean Whether final cleanup has begun.
--- @field private _busy boolean Whether an operation or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local PacketAdmission = Class.define("SyncPacketAdmission")

--- Creates fixed participant storage before accepting any packets.
--- Failed constructor rollback throws the fenced owner for an explicit cleanup retry.
--- @param options SyncPacketAdmissionOptions Borrowed acknowledgement window and admission limits.
--- @return SyncPacketAdmission admission Open coordinator without a pending packet.
function PacketAdmission:new(options)
    assert(self == PacketAdmission, "invalid_packet_admission_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_packet_admission_options")
    for key in next, options do
        assert(key == "budget" or key == "acknowledgements" or key == "maximumOwners" or key == "logger",
            "invalid_packet_admission_option")
    end
    local budget, acknowledgements, capacity = options.budget, options.acknowledgements, options.maximumOwners
    assert(Class.isInstance(budget, Budget) and not budget._disposed and budget:getLimits():has("items"),
        "invalid_packet_admission_budget")
    assert(Class.isInstance(acknowledgements, AckWindow) and not acknowledgements._disposed,
        "invalid_packet_admission_window")
    assert(type(capacity) == "number" and capacity >= 1 and capacity <= 256 and capacity % 1 == 0,
        "invalid_packet_admission_capacity")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _acknowledgements = acknowledgements, _owners = {}, _queues = {}, _queueOwners = {},
        _queueTails = {}, _queueCounts = {}, _queueBytes = {}, _queueCount = 0, _capacity = capacity, _count = 0,
        _rejected = false, _aborting = false, _failed = false, _closed = false, _busy = false,
    }, PacketAdmission)
    local admitted = Budget.reserve(budget, { items = 1 + 6 * capacity })
    assert(admitted.ok, "packet_admission_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(PacketAdmission._initialize, owner, parent)
    if not initialized then
        if not pcall(PacketAdmission.dispose, owner) then error(owner, 0) end
        error("packet_admission_initialization_failed", 2)
    end
    return owner
end

--- Preallocates participant slots and derives the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function PacketAdmission:_initialize(parent)
    for index = 1, self._capacity do
        self._owners[index], self._queues[index], self._queueOwners[index] = false, false, false
        self._queueTails[index], self._queueCounts[index], self._queueBytes[index] = 0, 0, 0
    end
    self.logger = LoggerFactory.derive(parent, "PacketAdmission")
end

--- Resolves one supported receive participant without accepting unrelated owners.
--- @param owner any Candidate receive owner.
--- @return table? class Matching concrete owner class, absent when unsupported.
function PacketAdmission._class(owner)
    if Class.isInstance(owner, ReliableReceiver) then return ReliableReceiver end
    if Class.isInstance(owner, OrderedWindow) then return OrderedWindow end
    if Class.isInstance(owner, SequencedWindow) then return SequencedWindow end
    if Class.isInstance(owner, FragmentReceiver) then return FragmentReceiver end
end

--- Classifies an authenticated packet before staging its frames.
--- The caller must validate the entire packet before commit and exclusively borrow the acknowledgement window.
--- @param sequence any Packet sequence in the negotiated non-wrapping range.
--- @return boolean accepted Whether classification succeeded.
--- @return string status new, duplicate, or a stable refusal.
function PacketAdmission:begin(sequence)
    if self._closed or self._failed then return false, "packet_admission_closed" end
    if self._busy or self._sequence ~= nil then return false, "packet_admission_in_use" end
    local accepted, status = self._acknowledgements:classify(sequence)
    if not accepted or status == "duplicate" then return accepted, status end
    self._sequence, self._rejected, self._aborting = sequence, false, false
    return true, "new"
end

--- Enlists one distinct exclusively borrowed receiver for the current packet.
--- @param owner table Supported participant.
--- @param class table Matching concrete receiver class.
--- @return boolean opened Whether this participant is staged.
--- @return string? reason Capacity or receiver refusal.
function PacketAdmission:_enlist(owner, class)
    for index = 1, self._count do
        if self._owners[index] == owner then return true end
    end
    if self._count == self._capacity then self._rejected = true; return false, "packet_admission_owners_full" end
    local opened, reason = class.beginPacket(owner)
    if not opened then self._rejected = true; return false, reason end
    self._count = self._count + 1
    self._owners[self._count] = owner
    return true
end

--- Stages one reliable, ordered, sequenced or fragmented identity in its matching receive owner.
--- Each owner is exclusively borrowed until commit or successful abort.
--- Sequenced payloads must be separately admitted before commit.
--- @param owner SyncReliableReceiver|SyncOrderedWindow|SyncSequencedWindow|SyncFragmentReceiver Target receive owner.
--- @param id any Delivery sequence or zero-based fragment index for that owner.
--- @param payload any Complete immutable message or fragment bytes, or nil for sequenced identities.
--- @return boolean accepted Whether the identity was valid, including duplicates or stale values.
--- @return string status new, duplicate, stale, or a stable refusal.
function PacketAdmission:stage(owner, id, payload)
    if self._closed or self._failed then return false, "packet_admission_closed" end
    if self._busy or self._aborting then return false, "packet_admission_in_use" end
    if self._sequence == nil then return false, "packet_admission_not_started" end
    if self._rejected then return false, "packet_admission_rejected" end
    if not self:_queuesValid() then self._failed = true; return false, "packet_admission_queue_changed" end
    local class = PacketAdmission._class(owner)
    if not class or (class == SequencedWindow and payload ~= nil) then
        self._rejected = true
        return false, "invalid_packet_admission_owner"
    end
    local opened, reason = self:_enlist(owner, class)
    if not opened then return false, reason end
    self._busy = true
    local called, accepted, status = pcall(class.stage, owner, id, payload)
    self._busy = false
    if not called then self._rejected = true; error(accepted, 0) end
    if not accepted then self._rejected = true end
    return accepted, status
end

--- Stages a reliable or ordered fragmented-parent claim in the packet transaction.
--- @param owner any Reliable receiver or ordered receive window for the parent.
--- @param id any Parent message ID.
--- @param block any Non-reused fragment block ID.
--- @param totalBytes any Complete parent byte length.
--- @return boolean accepted Whether the claim was staged or already retained.
--- @return string status new, duplicate or a stable refusal.
function PacketAdmission:stageFragmentParent(owner, id, block, totalBytes)
    if self._closed or self._failed then return false, "packet_admission_closed" end
    if self._busy or self._aborting then return false, "packet_admission_in_use" end
    if self._sequence == nil then return false, "packet_admission_not_started" end
    if self._rejected then return false, "packet_admission_rejected" end
    if not self:_queuesValid() then self._failed = true; return false, "packet_admission_queue_changed" end
    local class
    if Class.isInstance(owner, OrderedWindow) then class = OrderedWindow
    elseif Class.isInstance(owner, ReliableReceiver) then class = ReliableReceiver end
    if not class then
        self._rejected = true
        return false, "invalid_packet_admission_owner"
    end
    local opened, reason = self:_enlist(owner, class)
    if not opened then return false, reason end
    self._busy = true
    local called, accepted, status = pcall(class.stageFragment, owner, id, block, totalBytes)
    self._busy = false
    if not called then self._rejected = true; error(accepted, 0) end
    if not accepted then self._rejected = true end
    return accepted, status
end

--- Reserves an output queue slot and assembles one staged completing fragment block.
--- The queue is exclusively borrowed until commit or successful abort.
--- @param owner any Fragment participant with every fragment staged or retained.
--- @param queue any Open bounded queue for completed fragment receivers.
--- @return boolean prepared Whether the output and its queue slot are admitted.
--- @return string? reason Stable refusal; retry or abort the packet.
function PacketAdmission:prepareFragment(owner, queue)
    if self._closed or self._failed then return false, "packet_admission_closed" end
    if self._busy or self._aborting then return false, "packet_admission_in_use" end
    if self._sequence == nil then return false, "packet_admission_not_started" end
    if self._rejected then return false, "packet_admission_rejected" end
    if not self:_queuesValid() then self._failed = true; return false, "packet_admission_queue_changed" end
    if not Class.isInstance(owner, FragmentReceiver) or not Class.isInstance(queue, RingBuffer)
        or queue._closing or queue._disposed then return false, "invalid_fragment_completion_queue" end
    local found = false
    for index = 1, self._count do
        if self._owners[index] == owner then found = true; break end
    end
    if not found or owner._complete or owner._admitted + owner._pendingCount ~= owner._count then
        return false, "fragment_block_incomplete"
    end
    for index = 1, self._queueCount do
        if self._queueOwners[index] == owner then return false, "fragment_output_already_queued" end
    end
    if queue._count == queue._capacity then return false, "fragment_output_queue_full" end
    self._busy = true
    local called, prepared, reason = pcall(FragmentReceiver.prepareCompletion, owner)
    if not called then self._busy, self._rejected = false, true; error(prepared, 0) end
    if not prepared then
        self._busy = false
        if owner._rejected then self._rejected = true end
        return false, reason
    end
    if not self:_queuesValid() then
        self._busy, self._failed = false, true
        return false, "packet_admission_queue_changed"
    end
    local tail, count, bytes = RingBuffer._appendCheckpoint(queue)
    local added, result = pcall(RingBuffer.push, queue, owner, 0)
    if not added or type(result) ~= "table" or result.ok ~= true then
        RingBuffer._rollbackAppends(queue, tail, count, bytes, 1)
        self._busy = false
        if not added then self._rejected = true; error(result, 0) end
        if type(result) ~= "table" or type(result.error) ~= "string" then
            self._rejected = true
            return false, "fragment_output_queue_failed"
        end
        return false, result.error
    end
    local index = self._queueCount + 1
    self._queues[index], self._queueOwners[index] = queue, owner
    self._queueTails[index], self._queueCounts[index], self._queueBytes[index] = tail, count, bytes
    self._queueCount, self._busy = index, false
    return true
end

--- Checks all still-borrowed queue appends in reverse append order.
--- @return boolean valid Whether every pending append remains exclusively owned.
function PacketAdmission:_queuesValid()
    for index = self._queueCount, 1, -1 do
        local queue, tail = self._queues[index], self._queueTails[index]
        if queue._closing or queue._disposed or not queue._storage
            or queue._storage.values[tail] ~= self._queueOwners[index] then return false end
        local later = 0
        for other = index + 1, self._queueCount do
            if self._queues[other] == queue then later = later + 1 end
        end
        if queue._count ~= self._queueCounts[index] + 1 + later
            or queue._tail ~= (tail + later) % queue._capacity + 1
            or queue._bytes ~= self._queueBytes[index] then return false end
    end
    return true
end

--- Publishes staged owners and records the packet only when all obligations are admitted.
--- The caller must validate all other frames and separately admit sequenced output first.
--- @return boolean committed Whether all staged obligations and the acknowledgement were published.
--- @return string? reason Stable refusal; invariant failure requires terminal connection failure.
function PacketAdmission:commit()
    if self._closed or self._failed then return false, "packet_admission_closed" end
    if self._busy or self._aborting then return false, "packet_admission_in_use" end
    if self._sequence == nil then return false, "packet_admission_not_started" end
    if self._rejected then return false, "packet_admission_rejected" end
    local accepted, status = self._acknowledgements:classify(self._sequence)
    if not accepted or status ~= "new" then self._failed = true; return false, "packet_admission_window_changed" end
    if not self:_queuesValid() then self._failed = true; return false, "packet_admission_queue_changed" end
    for index = 1, self._count do
        local owner = self._owners[index]
        if owner._closed or owner._failed or owner._busy or owner._aborting or owner._rejected or not owner._staging then
            self._failed = true
            return false, "packet_admission_owner_changed"
        end
        if PacketAdmission._class(owner) == FragmentReceiver
            and owner._admitted + owner._pendingCount == owner._count and not owner._output then
            return false, "fragment_output_not_ready"
        end
        if PacketAdmission._class(owner) == FragmentReceiver and not owner._complete
            and owner._admitted + owner._pendingCount == owner._count then
            local queued = false
            for position = 1, self._queueCount do
                if self._queueOwners[position] == owner then queued = true; break end
            end
            if not queued then return false, "fragment_output_queue_not_ready" end
        end
    end
    self._busy = true
    while self._count > 0 do
        local owner = self._owners[self._count]
        local class = PacketAdmission._class(owner)
        local committed = class.commitPacket(owner)
        if not committed then
            self._busy, self._failed = false, true
            return false, "packet_admission_invariant"
        end
        self._owners[self._count], self._count = false, self._count - 1
    end
    accepted, status = self._acknowledgements:record(self._sequence)
    self._busy = false
    if not accepted or status ~= "new" then self._failed = true; return false, "packet_admission_invariant" end
    for index = 1, self._queueCount do
        self._queues[index], self._queueOwners[index] = false, false
    end
    self._queueCount = 0
    self._sequence = nil
    return true
end

--- Rolls back all still-staged obligations, retaining failed cleanup for retry.
--- After a terminal invariant failure, already committed owners require connection failure cleanup.
--- @return boolean aborted Whether all staged obligations were retired.
--- @return string? reason Closed, missing packet or retryable rollback refusal.
function PacketAdmission:abort()
    if self._closed then return false, "packet_admission_closed" end
    if self._busy then return false, "packet_admission_in_use" end
    if self._sequence == nil then return false, "packet_admission_not_started" end
    self._busy, self._aborting = true, true
    if not self:_queuesValid() then self._busy, self._failed = false, true; return false, "packet_admission_queue_changed" end
    while self._queueCount > 0 do
        local index = self._queueCount
        RingBuffer._rollbackAppends(self._queues[index], self._queueTails[index], self._queueCounts[index],
            self._queueBytes[index], 1)
        self._queues[index], self._queueOwners[index] = false, false
        self._queueCount = index - 1
    end
    while self._count > 0 do
        local owner = self._owners[self._count]
        local class = PacketAdmission._class(owner)
        if owner._staging then
            local released = class.abortPacket(owner)
            if not released then self._busy = false; return false, "packet_admission_rollback_failed" end
        end
        self._owners[self._count], self._count = false, self._count - 1
    end
    self._busy, self._aborting, self._rejected, self._sequence = false, false, false, nil
    return true
end

--- Fences the coordinator after its pending packet has been committed or aborted.
--- @return nil
function PacketAdmission:dispose()
    if self._busy or self._sequence ~= nil then error("packet_admission_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._busy = true, true
    local retired = pcall(PacketAdmission._retire, self)
    self._busy = false
    if not retired then error("packet_admission_disposal_failed", 2) end
end

--- Releases fixed storage, diagnostics and accounting without closing borrowed owners.
--- @return nil
function PacketAdmission:_retire()
    self._owners, self._queues, self._queueOwners = nil, nil, nil
    self._queueTails, self._queueCounts, self._queueBytes, self._acknowledgements = nil, nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "packet_admission_reservation_release_failed")
        self._reservation = nil
    end
end

return PacketAdmission
