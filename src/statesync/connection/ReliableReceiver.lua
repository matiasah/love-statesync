--- Retains reliable-unordered messages with bounded packet staging and duplicate suppression.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")

--- @class SyncReliableReceiverOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field capacity integer Maximum message horizon and queued deliveries, through 256.
--- @field maximumBytes integer Maximum retained payload bytes, through 262144.
--- @field maximumSequence integer Greatest non-reused reliable message ID.
--- @field enableFragmentation boolean? Whether fragment claims are supported; defaults to false.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncReliableReceiver
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _budget SyncBudget Borrowed payload accounting scope.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _capacity integer Fixed ID horizon and delivery slot count.
--- @field private _maximumBytes integer Aggregate retained payload byte ceiling.
--- @field private _maximumSequence integer Greatest permitted message ID.
--- @field private _seen integer[]? Accepted out-of-order identities awaiting a gap.
--- @field private _pendingIds integer[]? Packet-staged IDs indexed by horizon slot.
--- @field private _pendingPayloads table<integer, string|false>? Packet-staged payloads.
--- @field private _pendingLeases table<integer, SyncReservation|false>? Packet-staged reservations.
--- @field private _pendingBlocks table<integer, integer|false>? Packet-staged fragment block IDs.
--- @field private _pendingSizes integer[]? Packet-staged logical fragment capacities.
--- @field private _pendingSlots integer[]? Staged horizon slots in admission order.
--- @field private _fragmentIds integer[]? Incomplete parent IDs indexed by horizon slot.
--- @field private _fragmentBlocks table<integer, integer|false>? Incomplete fragment block IDs.
--- @field private _fragmentSizes integer[]? Reserved logical capacities for incomplete parents.
--- @field private _queueIds integer[]? Committed delivery IDs.
--- @field private _queuePayloads table<integer, string|SyncFragmentReceiver|false>? Committed delivery payloads.
--- @field private _queueLeases table<integer, SyncReservation|false>? Committed payload reservations.
--- @field private _queueBlocks table<integer, integer|false>? Completed fragment block IDs.
--- @field private _queueSizes integer[]? Logical fragment capacity held by queued parents.
--- @field private _base integer Lowest ID not yet known to be accepted.
--- @field private _head integer Next committed delivery queue slot.
--- @field private _count integer Number of committed queued deliveries.
--- @field private _pendingCount integer Number of new staged messages.
--- @field private _bytes integer Total staged and queued payload bytes.
--- @field private _fragmentCount integer Number of incomplete claimed parents.
--- @field private _fragmentBytes integer Logical capacity reserved for claimed parents.
--- @field private _staging boolean Whether a packet transaction is open.
--- @field private _rejected boolean Whether the transaction requires rollback.
--- @field private _aborting boolean Whether rollback requires retry.
--- @field private _failed boolean Whether terminal failure has fenced the receiver.
--- @field private _closed boolean Whether final retirement has begun.
--- @field private _busy boolean Whether admission or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local ReliableReceiver = Class.define("SyncReliableReceiver")

--- Initializes fixed slots and derives the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function ReliableReceiver:_initialize(parent)
    for slot = 1, self._capacity do
        self._seen[slot], self._pendingIds[slot], self._pendingSlots[slot] = -1, -1, 0
        self._pendingPayloads[slot], self._pendingLeases[slot] = false, false
        if self._fragmentIds then
            self._pendingBlocks[slot], self._pendingSizes[slot] = false, 0
            self._fragmentIds[slot], self._fragmentBlocks[slot], self._fragmentSizes[slot] = -1, false, 0
            self._queueBlocks[slot], self._queueSizes[slot] = false, 0
        end
        self._queueIds[slot], self._queuePayloads[slot], self._queueLeases[slot] = -1, false, false
    end
    self.logger = LoggerFactory.derive(parent, "ReliableReceiver")
end

--- Creates a bounded receiver whose first reliable message ID is zero.
--- Failed constructor rollback throws the fenced owner if cleanup also fails.
--- @param options SyncReliableReceiverOptions Borrowed budget and finite receive limits.
--- @return SyncReliableReceiver receiver Open empty reliable-unordered receiver.
function ReliableReceiver:new(options)
    assert(self == ReliableReceiver, "invalid_reliable_receiver_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_reliable_receiver_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "maximumBytes"
            or key == "maximumSequence" or key == "enableFragmentation" or key == "logger",
            "invalid_reliable_receiver_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_reliable_receiver_budget")
    local dimensions = options.budget:getLimits()
    assert(dimensions:has("items") and dimensions:has("bytes"), "reliable_receiver_budget_requires_items_and_bytes")
    local capacity, bytes, maximum = options.capacity, options.maximumBytes, options.maximumSequence
    assert(type(capacity) == "number" and capacity >= 1
        and capacity <= Limits.bootstrap():get("orderedStreamWindow") and capacity % 1 == 0,
        "invalid_reliable_receiver_capacity")
    assert(type(bytes) == "number" and bytes >= 0
        and bytes <= Limits.bootstrap():get("codecBufferBytes") and bytes % 1 == 0,
        "invalid_reliable_receiver_bytes")
    assert(type(maximum) == "number" and maximum >= 0
        and maximum <= Limits.bootstrap():get("sequenceValue") and maximum % 1 == 0,
        "invalid_reliable_receiver_sequence")
    assert(options.enableFragmentation == nil or type(options.enableFragmentation) == "boolean",
        "invalid_reliable_fragmentation_option")
    local fragmented = options.enableFragmentation == true
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = options.budget, _capacity = capacity, _maximumBytes = bytes, _maximumSequence = maximum,
        _seen = {}, _pendingIds = {}, _pendingPayloads = {}, _pendingLeases = {}, _pendingSlots = {},
        _pendingBlocks = fragmented and {} or nil, _pendingSizes = fragmented and {} or nil,
        _fragmentIds = fragmented and {} or nil, _fragmentBlocks = fragmented and {} or nil,
        _fragmentSizes = fragmented and {} or nil,
        _queueIds = {}, _queuePayloads = {}, _queueLeases = {}, _base = 0, _head = 1, _count = 0,
        _queueBlocks = fragmented and {} or nil, _queueSizes = fragmented and {} or nil,
        _fragmentCount = 0, _fragmentBytes = 0,
        _pendingCount = 0, _bytes = 0, _staging = false, _rejected = false, _aborting = false,
        _failed = false, _closed = false, _busy = false,
    }, ReliableReceiver)
    local admitted = Budget.reserve(options.budget, { items = capacity * (fragmented and 15 or 8) + 1 })
    assert(admitted.ok, "reliable_receiver_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(ReliableReceiver._initialize, owner, parent) then
        local retired, disposed = pcall(ReliableReceiver.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("reliable_receiver_initialization_failed", 2)
    end
    return owner
end

--- Opens a packet transaction without exposing staged messages.
--- @return boolean opened Whether staging began.
--- @return string? reason Closed, busy or already-staging refusal.
function ReliableReceiver:beginPacket()
    if self._closed or self._failed then return false, "reliable_receiver_closed" end
    if self._busy or self._staging then return false, "reliable_receiver_in_use" end
    self._staging, self._rejected = true, false
    return true
end

--- Fences the current packet after any frame admission failure.
--- @param reason string Stable admission refusal.
--- @return boolean accepted Always false.
--- @return string reason Original admission refusal.
function ReliableReceiver:_reject(reason)
    self._rejected = true
    return false, reason
end

--- Stages one validated reliable frame before packet acknowledgement.
--- @param id any Exact non-wrapping reliable message ID.
--- @param payload any Complete immutable unfragmented message bytes.
--- @return boolean accepted Whether the frame is staged or already accepted.
--- @return string status new, duplicate, or a stable validation/capacity refusal.
function ReliableReceiver:stage(id, payload)
    if self._closed or self._failed then return false, "reliable_receiver_closed" end
    if self._busy or self._aborting then return false, "reliable_receiver_in_use" end
    if not self._staging then return false, "reliable_packet_not_started" end
    if self._rejected then return false, "reliable_packet_rejected" end
    if type(id) ~= "number" or id < 0 or id > self._maximumSequence or id % 1 ~= 0 then
        return self:_reject("invalid_reliable_sequence")
    end
    if type(payload) ~= "string" or #payload > self._maximumBytes then
        return self:_reject("invalid_reliable_payload")
    end
    if id < self._base - self._capacity then return self:_reject("reliable_sequence_stale") end
    if id < self._base then return true, "duplicate" end
    if id - self._base >= self._capacity then return self:_reject("reliable_window_full") end
    local slot = id % self._capacity + 1
    if self._seen[slot] == id then return true, "duplicate" end
    if self._fragmentIds and self._fragmentIds[slot] == id then
        return self:_reject("conflicting_reliable_message")
    end
    if self._pendingIds[slot] == id then
        if self._pendingPayloads[slot] ~= payload then return self:_reject("conflicting_reliable_message") end
        return true, "duplicate"
    end
    if self._seen[slot] ~= -1 or (self._fragmentIds and self._fragmentIds[slot] ~= -1)
        or self._pendingIds[slot] ~= -1 then
        return self:_reject("reliable_receiver_invariant")
    end
    if self._count + self._fragmentCount + self._pendingCount >= self._capacity then
        return self:_reject("reliable_delivery_full")
    end
    if #payload > self._maximumBytes - self._bytes - self._fragmentBytes then
        return self:_reject("reliable_bytes_full")
    end
    self._busy = true
    local called, admitted = pcall(Budget.reserve, self._budget, { items = 1, bytes = #payload })
    self._busy = false
    if not called then self._rejected = true; error(admitted, 0) end
    if not admitted.ok then return self:_reject("reliable_payload_capacity") end
    self._pendingIds[slot], self._pendingPayloads[slot], self._pendingLeases[slot] = id, payload, admitted.value
    self._pendingCount = self._pendingCount + 1
    self._pendingSlots[self._pendingCount] = slot
    self._bytes = self._bytes + #payload
    return true, "new"
end

--- Reserves one reliable identity and future delivery slot for a fragmented parent.
--- The logical byte claim does not reserve payload memory from the budget.
--- @param id any Exact non-wrapping reliable message ID.
--- @param block any Non-reused fragment block ID.
--- @param totalBytes any Complete parent byte length.
--- @return boolean accepted Whether the identity was staged or already accepted.
--- @return string status new, duplicate or a stable validation/capacity refusal.
function ReliableReceiver:stageFragment(id, block, totalBytes)
    if self._closed or self._failed then return false, "reliable_receiver_closed" end
    if self._busy or self._aborting then return false, "reliable_receiver_in_use" end
    if not self._staging then return false, "reliable_packet_not_started" end
    if self._rejected then return false, "reliable_packet_rejected" end
    if not self._fragmentIds then return self:_reject("reliable_fragmentation_disabled") end
    if not FragmentReceiver._integer(id, 0, self._maximumSequence) then
        return self:_reject("invalid_reliable_sequence")
    end
    if not FragmentReceiver._integer(block, 0, Limits.bootstrap():get("sequenceValue"))
        or not FragmentReceiver._integer(totalBytes, 1, self._maximumBytes) then
        return self:_reject("invalid_reliable_fragment")
    end
    if id < self._base - self._capacity then return self:_reject("reliable_sequence_stale") end
    if id < self._base then return true, "duplicate" end
    if id - self._base >= self._capacity then return self:_reject("reliable_window_full") end
    local slot = id % self._capacity + 1
    if self._seen[slot] == id then return true, "duplicate" end
    if self._fragmentIds[slot] == id then
        if self._fragmentBlocks[slot] ~= block or self._fragmentSizes[slot] ~= totalBytes then
            return self:_reject("conflicting_reliable_message")
        end
        return true, "duplicate"
    end
    if self._pendingIds[slot] == id then
        if self._pendingBlocks[slot] ~= block or self._pendingSizes[slot] ~= totalBytes then
            return self:_reject("conflicting_reliable_message")
        end
        return true, "duplicate"
    end
    if self._seen[slot] ~= -1 or self._fragmentIds[slot] ~= -1 or self._pendingIds[slot] ~= -1 then
        return self:_reject("reliable_receiver_invariant")
    end
    if self._count + self._fragmentCount + self._pendingCount >= self._capacity then
        return self:_reject("reliable_delivery_full")
    end
    if totalBytes > self._maximumBytes - self._bytes - self._fragmentBytes then
        return self:_reject("reliable_bytes_full")
    end
    self._pendingIds[slot], self._pendingBlocks[slot], self._pendingSizes[slot] = id, block, totalBytes
    self._pendingCount = self._pendingCount + 1
    self._pendingSlots[self._pendingCount] = slot
    self._fragmentBytes = self._fragmentBytes + totalBytes
    return true, "new"
end

--- Advances the contiguous accepted-ID floor without crossing incomplete parents.
--- @return nil
function ReliableReceiver:_advance()
    while self._base <= self._maximumSequence do
        local slot = self._base % self._capacity + 1
        if self._seen[slot] ~= self._base then break end
        self._seen[slot], self._base = -1, self._base + 1
    end
end

--- Publishes the complete staged set and advances the contiguous deduplication floor.
--- @return boolean committed Whether all staged messages became queued.
--- @return string? reason Closed, busy, rejected or missing transaction.
function ReliableReceiver:commitPacket()
    if self._closed or self._failed then return false, "reliable_receiver_closed" end
    if self._busy or self._aborting then return false, "reliable_receiver_in_use" end
    if not self._staging then return false, "reliable_packet_not_started" end
    if self._rejected then return false, "reliable_packet_rejected" end
    for index = 1, self._pendingCount do
        local slot = self._pendingSlots[index]
        local id = self._pendingIds[slot]
        local block = self._pendingBlocks and self._pendingBlocks[slot] or false
        if block ~= false then
            self._fragmentIds[slot], self._fragmentBlocks[slot], self._fragmentSizes[slot] =
                id, block, self._pendingSizes[slot]
            self._fragmentCount = self._fragmentCount + 1
        else
            local tail = (self._head + self._count - 1) % self._capacity + 1
            self._seen[slot] = id
            self._queueIds[tail], self._queuePayloads[tail], self._queueLeases[tail] =
                id, self._pendingPayloads[slot], self._pendingLeases[slot]
            self._count = self._count + 1
        end
        self._pendingIds[slot], self._pendingPayloads[slot], self._pendingLeases[slot] = -1, false, false
        if self._pendingBlocks then self._pendingBlocks[slot], self._pendingSizes[slot] = false, 0 end
        self._pendingSlots[index] = 0
    end
    self:_advance()
    self._pendingCount, self._staging = 0, false
    return true
end

--- Releases staged reservations in reverse order, keeping failed ownership for retry.
--- @return boolean released Whether all staged payloads were retired.
function ReliableReceiver:_rollback()
    self._aborting = true
    while self._pendingCount > 0 do
        local index = self._pendingCount
        local slot = self._pendingSlots[index]
        local lease = self._pendingLeases[slot]
        if lease then
            local called, result = pcall(lease.release, lease)
            if not called or type(result) ~= "table" or not result.ok then return false end
            self._bytes = self._bytes - #self._pendingPayloads[slot]
        else
            self._fragmentBytes = self._fragmentBytes - self._pendingSizes[slot]
        end
        self._pendingIds[slot], self._pendingPayloads[slot], self._pendingLeases[slot] = -1, false, false
        if self._pendingBlocks then self._pendingBlocks[slot], self._pendingSizes[slot] = false, 0 end
        self._pendingSlots[index], self._pendingCount = 0, index - 1
    end
    self._aborting, self._staging, self._rejected = false, false, false
    return true
end

--- Aborts a packet without publishing staged payloads.
--- @return boolean aborted Whether all staged ownership was released.
--- @return string? reason Missing transaction, busy, closed or retryable rollback failure.
function ReliableReceiver:abortPacket()
    if self._closed or self._failed then return false, "reliable_receiver_closed" end
    if self._busy then return false, "reliable_receiver_in_use" end
    if not self._staging then return false, "reliable_packet_not_started" end
    self._busy = true
    local released = self:_rollback()
    self._busy = false
    if not released then return false, "reliable_rollback_failed" end
    return true
end

--- Queues a completed, validated parent in its already reserved delivery slot.
--- The registry retains ownership of the receiver until delivery and retirement.
--- @param id any Claimed reliable message ID.
--- @param block any Claimed fragment block ID.
--- @param receiver any Completed, unconsumed matching fragment receiver.
--- @return boolean accepted Whether the completed receiver was queued.
--- @return string? reason Invalid, mismatched, busy or closed refusal.
function ReliableReceiver:fulfillFragment(id, block, receiver)
    if self._closed or self._failed then return false, "reliable_receiver_closed" end
    if self._busy or self._staging then return false, "reliable_receiver_in_use" end
    if not self._fragmentIds then return false, "reliable_fragmentation_disabled" end
    if not FragmentReceiver._integer(id, 0, self._maximumSequence)
        or not FragmentReceiver._integer(block, 0, Limits.bootstrap():get("sequenceValue")) then
        return false, "invalid_reliable_fragment"
    end
    local slot = id % self._capacity + 1
    if self._fragmentIds[slot] ~= id or self._fragmentBlocks[slot] ~= block then
        return false, "reliable_fragment_not_claimed"
    end
    if not Class.isInstance(receiver, FragmentReceiver) or receiver._closed or receiver._failed
        or receiver._busy or receiver._staging or receiver._cleaning or receiver._taken or not receiver._complete
        or not receiver._registry or receiver._parentBlock ~= block or receiver._parentId ~= id
        or receiver._parentMode ~= "reliable"
        or receiver._totalBytes ~= self._fragmentSizes[slot] then return false, "invalid_reliable_fragment_receiver" end
    for index = 1, self._capacity do
        if self._queuePayloads[index] == receiver then return false, "reliable_fragment_receiver_in_use" end
    end
    local tail = (self._head + self._count - 1) % self._capacity + 1
    self._queueIds[tail], self._queuePayloads[tail] = id, receiver
    self._queueBlocks[tail], self._queueSizes[tail] = block, self._fragmentSizes[slot]
    self._fragmentIds[slot], self._fragmentBlocks[slot], self._fragmentSizes[slot] = -1, false, 0
    self._fragmentCount, self._count = self._fragmentCount - 1, self._count + 1
    self._seen[slot] = id
    self:_advance()
    return true
end

--- Transfers one committed payload and its reservation to an already-admitted consumer.
--- @return integer? id Reliable message ID, absent on refusal.
--- @return string? payload Immutable payload; caller retains its reservation.
--- @return SyncReservation? reservation Transferred payload lease, which the consumer must release.
--- @return string? reason Empty, staging, failed or closed refusal.
--- @return integer? block Fragment block ID for a reassembled parent; otherwise nil.
function ReliableReceiver:pop()
    if self._closed or self._failed then return nil, nil, nil, "reliable_receiver_closed" end
    if self._busy or self._staging then return nil, nil, nil, "reliable_receiver_in_use" end
    if self._count == 0 then return nil, nil, nil, "reliable_message_pending" end
    local slot = self._head
    local id, payload, lease = self._queueIds[slot], self._queuePayloads[slot], self._queueLeases[slot]
    local block = self._queueBlocks and self._queueBlocks[slot] or false
    if block ~= false then
        self._busy = true
        local called, bytes, transferred, reason = pcall(FragmentReceiver.take, payload)
        self._busy = false
        if not called then return nil, nil, nil, "reliable_fragment_take_failed" end
        if not bytes then return nil, nil, nil, reason end
        self._fragmentBytes = self._fragmentBytes - self._queueSizes[slot]
        self._queueIds[slot], self._queuePayloads[slot], self._queueLeases[slot] = -1, false, false
        self._queueBlocks[slot], self._queueSizes[slot] = false, 0
        self._head, self._count = slot % self._capacity + 1, self._count - 1
        return id, bytes, transferred, nil, block
    end
    self._queueIds[slot], self._queuePayloads[slot], self._queueLeases[slot] = -1, false, false
    self._head, self._count, self._bytes = slot % self._capacity + 1, self._count - 1, self._bytes - #payload
    return id, payload, lease
end

--- Fences the receiver after terminal connection failure and releases retained payloads.
--- @return boolean released Whether all staged and queued payloads were retired.
--- @return string? reason Busy or retryable cleanup failure.
function ReliableReceiver:fail()
    if self._closed then return false, "reliable_receiver_closed" end
    if self._busy then return false, "reliable_receiver_in_use" end
    self._failed, self._busy = true, true
    if not self:_rollback() then self._busy = false; return false, "reliable_cleanup_failed" end
    while self._count > 0 do
        local slot = self._head
        local lease = self._queueLeases[slot]
        if lease then
            local called, result = pcall(lease.release, lease)
            if not called or type(result) ~= "table" or not result.ok then
                self._busy = false
                return false, "reliable_cleanup_failed"
            end
            self._bytes = self._bytes - #self._queuePayloads[slot]
        else
            self._fragmentBytes = self._fragmentBytes - self._queueSizes[slot]
        end
        self._queueIds[slot], self._queuePayloads[slot], self._queueLeases[slot] = -1, false, false
        if self._queueBlocks then self._queueBlocks[slot], self._queueSizes[slot] = false, 0 end
        self._head, self._count = slot % self._capacity + 1, self._count - 1
    end
    if self._fragmentIds then
        for slot = 1, self._capacity do
            if self._fragmentIds[slot] ~= -1 then
                self._fragmentBytes = self._fragmentBytes - self._fragmentSizes[slot]
                self._fragmentIds[slot], self._fragmentBlocks[slot], self._fragmentSizes[slot] = -1, false, 0
                self._fragmentCount = self._fragmentCount - 1
            end
        end
    end
    self._busy = false
    return true
end

--- Inspects logical capacity reserved for staged, incomplete and completed fragment parents.
--- @return integer? bytes Reserved fragment capacity, absent after failure or retirement.
--- @return string? reason reliable_receiver_closed after failure or retirement.
function ReliableReceiver:getFragmentReservedBytes()
    if self._closed or self._failed then return nil, "reliable_receiver_closed" end
    return self._fragmentBytes
end

--- Inspects the deduplication floor, queued deliveries and retained payload bytes.
--- @return integer? base Lowest ID not known to be accepted, absent after failure.
--- @return integer|string count Queued delivery count or closed reason.
--- @return integer? bytes Staged plus committed retained payload bytes.
--- @return integer? staged Newly staged message count.
function ReliableReceiver:getStatus()
    if self._closed or self._failed then return nil, "reliable_receiver_closed" end
    return self._base, self._count, self._bytes, self._pendingCount
end

--- Refuses to discard live messages, then retires fixed storage and accounting.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function ReliableReceiver:dispose()
    if self._busy then return false, "reliable_receiver_in_use" end
    if not self._reservation then return true end
    if self._staging or self._count ~= 0 or self._pendingCount ~= 0 or self._fragmentCount ~= 0 then
        return false, "reliable_receiver_in_use"
    end
    self._closed, self._busy = true, true
    local retired = pcall(ReliableReceiver._retire, self)
    self._busy = false
    if not retired then return false, "reliable_receiver_disposal_failed" end
    return true
end

--- Releases owned fixed metadata and diagnostics after payload obligations retire.
--- @return nil
function ReliableReceiver:_retire()
    self._seen, self._pendingIds, self._pendingPayloads, self._pendingLeases, self._pendingSlots = nil, nil, nil, nil, nil
    self._queueIds, self._queuePayloads, self._queueLeases = nil, nil, nil
    self._pendingBlocks, self._pendingSizes = nil, nil
    self._fragmentIds, self._fragmentBlocks, self._fragmentSizes = nil, nil, nil
    self._queueBlocks, self._queueSizes = nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "reliable_receiver_reservation_release_failed")
        self._reservation = nil
    end
end

return ReliableReceiver
