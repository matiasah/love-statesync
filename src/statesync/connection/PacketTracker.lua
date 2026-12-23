--- Tracks bounded sent packet outcomes without interpreting or completing application messages.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local PacketHeader = require("statesync.connection.PacketHeader")

--- @class SyncPacketTrackerOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field capacity integer Maximum retained sent packets and unconsumed outcomes, 1 through 1024.
--- @field maximumSequence integer Maximum non-reused packet sequence for this connection direction.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncPacketTracker
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _capacity integer Fixed slot count.
--- @field private _maximum integer Greatest packet sequence permitted by this connection.
--- @field private _sequences integer[]? Sequence per retained slot.
--- @field private _times number[]? Send time per retained slot.
--- @field private _states integer[]? Zero free, one outstanding, two acknowledged, three lost, four pending send.
--- @field private _free integer[]? Fixed free-slot stack.
--- @field private _freeCount integer Current free slots.
--- @field private _cursor integer Next outcome scan start.
--- @field private _pendingSlot integer? Only currently reserved pre-send attempt.
--- @field private _highest integer? Greatest transport-accepted packet sequence.
--- @field private _lastIssued integer? Greatest reserved packet sequence, including canceled sends.
--- @field private _lastTime number? Send-time observation of the latest reserved packet.
--- @field private _closed boolean Whether operations are fenced.
--- @field private _retiring boolean Whether cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local PacketTracker = Class.define("SyncPacketTracker")

--- Initializes fixed slots and the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function PacketTracker:_initialize(parent)
    for index = 1, self._capacity do
        self._sequences[index], self._times[index], self._states[index], self._free[index] = 0, 0, 0, index
    end
    self.logger = LoggerFactory.derive(parent, "PacketTracker")
end

--- Creates a bounded sender tracker with no packet or outcome initially recorded.
--- A failed constructor rollback throws the fenced owner for cleanup retry.
--- @param options SyncPacketTrackerOptions Borrowed budget and fixed packet limits.
--- @return SyncPacketTracker tracker Open empty tracker.
function PacketTracker:new(options)
    assert(self == PacketTracker, "invalid_packet_tracker_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_packet_tracker_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "maximumSequence" or key == "logger",
            "invalid_packet_tracker_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_packet_tracker_budget")
    local capacity, maximum = options.capacity, options.maximumSequence
    assert(type(capacity) == "number" and capacity >= 1
        and capacity <= Limits.bootstrap():get("packetSendWindow") and capacity % 1 == 0,
        "invalid_packet_tracker_capacity")
    assert(type(maximum) == "number" and maximum >= 0
        and maximum <= Limits.bootstrap():get("sequenceValue") and maximum % 1 == 0,
        "invalid_packet_tracker_maximum")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _capacity = capacity, _maximum = maximum, _sequences = {}, _times = {}, _states = {}, _free = {},
        _freeCount = capacity, _cursor = 1, _closed = false, _retiring = false,
    }, PacketTracker)
    local admitted = Budget.reserve(options.budget, { items = capacity * 4 + 1 })
    assert(admitted.ok, "packet_tracker_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(PacketTracker._initialize, owner, parent)
    if not initialized then
        local retired, disposed = pcall(PacketTracker.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("packet_tracker_initialization_failed", 2)
    end
    return owner
end

--- Reserves outcome capacity and a non-reused sequence before attempting the transport send.
--- @param sequence any Increasing non-reused packet sequence in the configured range.
--- @param sentAt any Finite nondecreasing monotonic send observation in seconds.
--- @return integer? slot Fixed pending slot to use with the captured sequence, absent on failure.
--- @return string? reason Stable invalid-sequence, invalid-time, full or closed refusal.
function PacketTracker:begin(sequence, sentAt)
    if self._closed then return nil, "packet_tracker_closed" end
    if self._pendingSlot then return nil, "packet_send_pending" end
    if type(sequence) ~= "number" or sequence < 0 or sequence > self._maximum
        or sequence % 1 ~= 0 or (self._lastIssued and sequence <= self._lastIssued) then
        return nil, "invalid_packet_sequence"
    end
    if type(sentAt) ~= "number" or sentAt ~= sentAt or sentAt < 0
        or sentAt > Limits.bootstrap():get("clockSeconds") or (self._lastTime and sentAt < self._lastTime) then
        return nil, "invalid_packet_send_time"
    end
    if self._freeCount == 0 then return nil, "packet_tracker_full" end
    local slot = self._free[self._freeCount]
    self._freeCount = self._freeCount - 1
    self._sequences[slot], self._times[slot], self._states[slot] = sequence, sentAt, 4
    self._pendingSlot = slot
    self._lastIssued, self._lastTime = sequence, sentAt
    return slot
end

--- Commits a pending reservation after the complete datagram is accepted by the transport.
--- @param slot any Slot returned by begin for this exact pending attempt.
--- @param sequence any Original captured packet sequence.
--- @return boolean accepted Whether the attempt became an outstanding sent packet.
--- @return string? reason Stable stale-attempt or closed refusal.
function PacketTracker:commit(slot, sequence)
    if self._closed then return false, "packet_tracker_closed" end
    if type(slot) ~= "number" or slot < 1 or slot > self._capacity or slot % 1 ~= 0
        or self._states[slot] ~= 4 or self._sequences[slot] ~= sequence then
        return false, "stale_packet_attempt"
    end
    self._states[slot] = 1
    self._pendingSlot = nil
    if not self._highest or sequence > self._highest then self._highest = sequence end
    return true
end

--- Cancels a failed local send while permanently retiring its reserved sequence.
--- @param slot any Slot returned by begin for this exact pending attempt.
--- @param sequence any Original captured packet sequence.
--- @return boolean canceled Whether pending capacity was released.
--- @return string? reason Stable stale-attempt or closed refusal.
function PacketTracker:cancel(slot, sequence)
    if self._closed then return false, "packet_tracker_closed" end
    if type(slot) ~= "number" or slot < 1 or slot > self._capacity or slot % 1 ~= 0
        or self._states[slot] ~= 4 or self._sequences[slot] ~= sequence then
        return false, "stale_packet_attempt"
    end
    self._sequences[slot], self._times[slot], self._states[slot] = 0, 0, 0
    self._pendingSlot = nil
    self._freeCount = self._freeCount + 1
    self._free[self._freeCount] = slot
    return true
end

--- Validates an acknowledgement without publishing any packet outcome.
--- The caller must authenticate and authorize the packet before invoking this method.
--- @param header SyncPacketHeader Codec holding its last successfully parsed header.
--- @return boolean valid Whether the acknowledgement can be applied.
--- @return string? reason Closed, unavailable header or acknowledgement beyond sent history.
function PacketTracker:validateAcknowledgement(header)
    if self._closed then return false, "packet_tracker_closed" end
    if self._pendingSlot then return false, "packet_send_pending" end
    assert(Class.isInstance(header, PacketHeader), "invalid_packet_tracker_header")
    local valid, ack = PacketHeader.getAck(header)
    if valid == nil then return false, ack end
    if valid and (self._highest == nil or ack > self._highest) then return false, "ack_unsent_packet" end
    return true
end

--- Applies the acknowledgement in a previously verified connected header.
--- The caller must authenticate and authorize the packet before invoking this method.
--- @param header SyncPacketHeader Codec holding its last successfully parsed header.
--- @return integer? count Newly acknowledged outstanding packets, absent on refusal.
--- @return string? reason Closed, unavailable header or acknowledgement beyond sent history.
function PacketTracker:acknowledge(header)
    local accepted, reason = self:validateAcknowledgement(header)
    if not accepted then return nil, reason end
    local valid, ack = PacketHeader.getAck(header)
    if not valid then return 0 end
    local width = PacketHeader.getAckWidth(header)
    local count = 0
    for slot = 1, self._capacity do
        if self._states[slot] == 1 then
            local sequence = self._sequences[slot]
            local distance = ack - 1 - sequence
            local acknowledged = sequence == ack
            if not acknowledged and distance >= 0 and distance < width then
                local byte = PacketHeader.getAckByte(header, math.floor(distance / 8))
                acknowledged = math.floor(byte / 2 ^ (distance % 8)) % 2 == 1
            end
            if acknowledged then
                self._states[slot] = 2
                count = count + 1
            end
        end
    end
    return count
end

--- Marks a tracked packet lost after the caller's independent loss policy determines it.
--- @param sequence any Previously recorded packet sequence.
--- @return boolean accepted Whether an outstanding packet became lost.
--- @return string? reason Stable invalid, missing, already-resolved or closed reason.
function PacketTracker:markLost(sequence)
    if self._closed then return false, "packet_tracker_closed" end
    if type(sequence) ~= "number" or sequence < 0 or sequence > self._maximum or sequence % 1 ~= 0 then
        return false, "invalid_packet_sequence"
    end
    for slot = 1, self._capacity do
        if self._states[slot] ~= 0 and self._sequences[slot] == sequence then
            if self._states[slot] == 4 then return false, "packet_pending_send" end
            if self._states[slot] ~= 1 then return false, "packet_already_resolved" end
            self._states[slot] = 3
            return true
        end
    end
    return false, "packet_not_tracked"
end

--- Consumes one retained terminal outcome and releases its slot for a future packet.
--- @return "acked"|"lost"|nil outcome Terminal packet status, absent when empty or closed.
--- @return integer? sequence Original packet sequence.
--- @return number? sentAt Original monotonic send observation.
--- @return string? reason packet_outcome_empty or packet_tracker_closed on refusal.
function PacketTracker:poll()
    if self._closed then return nil, nil, nil, "packet_tracker_closed" end
    for offset = 0, self._capacity - 1 do
        local slot = (self._cursor + offset - 1) % self._capacity + 1
        local state = self._states[slot]
        if state == 2 or state == 3 then
            local sequence, sentAt = self._sequences[slot], self._times[slot]
            self._sequences[slot], self._times[slot], self._states[slot] = 0, 0, 0
            self._freeCount = self._freeCount + 1
            self._free[self._freeCount] = slot
            self._cursor = slot % self._capacity + 1
            return state == 2 and "acked" or "lost", sequence, sentAt
        end
    end
    return nil, nil, nil, "packet_outcome_empty"
end

--- Inspects retained slot counts without driving acknowledgements or loss detection.
--- @return integer? retained Outstanding packets plus unconsumed outcomes, absent after closure.
--- @return integer|string capacity Fixed capacity, or closed reason.
function PacketTracker:getCounts()
    if self._closed then return nil, "packet_tracker_closed" end
    return self._capacity - self._freeCount, self._capacity
end

--- Refuses to discard retained packets/outcomes, then retires fixed storage and accounting.
--- @return boolean disposed Whether cleanup succeeded or was already complete.
--- @return string? reason packet_tracker_in_use or packet_tracker_disposal_failed.
function PacketTracker:dispose()
    if self._retiring then return false, "packet_tracker_in_use" end
    if not self._reservation then return true end
    if not self._closed and self._freeCount ~= self._capacity then return false, "packet_tracker_in_use" end
    self._closed, self._retiring = true, true
    local retired = pcall(PacketTracker._retire, self)
    self._retiring = false
    if not retired then return false, "packet_tracker_disposal_failed" end
    return true
end

--- Releases owned storage, logger and accounting without closing borrowed parents.
--- @return nil
function PacketTracker:_retire()
    self._sequences, self._times, self._states, self._free = nil, nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "packet_tracker_reservation_release_failed")
        self._reservation = nil
    end
end

return PacketTracker
