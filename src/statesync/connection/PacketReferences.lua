--- Retains packet-to-message associations until their packet outcomes are consumed.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncPacketReferenceSlot
--- @field sequence integer Captured non-reused packet sequence.
--- @field state "free"|"pending"|"sent"|"acked"|"lost" Packet lifecycle state.
--- @field count integer Number of captured message references.
--- @field cursor integer Next reference to emit after outcome.
--- @field owners integer[] Connection-local ID-space identities.
--- @field messages integer[] Message IDs within the corresponding ID spaces.
--- @field fragments integer[] Fragment indices, or -1 for complete messages.

--- @class SyncPacketReferencesOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field capacity integer Maximum pending, sent and unconsumed packet outcomes, through 1024.
--- @field referencesPerPacket integer Maximum message references in one packet, from 1 through 32.
--- @field maximumSequence integer Greatest non-reused packet sequence.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncPacketReferences
--- @field protected logger SyncLogger? Dedicated diagnostic handle.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _capacity integer Fixed packet slot count.
--- @field private _maximumReferences integer Maximum message references per packet.
--- @field private _maximumSequence integer Greatest permitted packet sequence.
--- @field private _slots SyncPacketReferenceSlot[]? Preallocated packet records.
--- @field private _pending integer? Slot of the one pre-send packet transaction.
--- @field private _rejected boolean Whether the pending transaction must be canceled.
--- @field private _lastIssued integer? Greatest packet sequence reserved, including cancellations.
--- @field private _count integer Number of pending, sent and unconsumed packet slots.
--- @field private _cursor integer Next outcome scan starting slot.
--- @field private _closed boolean Whether retirement has begun.
--- @field private _busy boolean Whether retirement is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local PacketReferences = Class.define("SyncPacketReferences")

--- Checks a finite whole number in an inclusive range.
--- @param value any Candidate value.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether the value is a bounded integer.
function PacketReferences._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Preallocates every packet record and reference slot.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function PacketReferences:_initialize(parent)
    for index = 1, self._capacity do
        local slot = {
            sequence = 0, state = "free", count = 0, cursor = 1, owners = {}, messages = {}, fragments = {},
        }
        for reference = 1, self._maximumReferences do
            slot.owners[reference], slot.messages[reference], slot.fragments[reference] = 0, 0, -1
        end
        self._slots[index] = slot
    end
    self.logger = LoggerFactory.derive(parent, "PacketReferences")
end

--- Creates a bounded packet-association owner without capturing any messages.
--- Failed constructor rollback throws the fenced owner if cleanup also fails.
--- @param options SyncPacketReferencesOptions Borrowed budget and fixed limits.
--- @return SyncPacketReferences references Open empty association owner.
function PacketReferences:new(options)
    assert(self == PacketReferences, "invalid_packet_references_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_packet_references_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "referencesPerPacket"
            or key == "maximumSequence" or key == "logger", "invalid_packet_references_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_packet_references_budget")
    assert(options.budget:getLimits():has("items"), "packet_references_budget_requires_items")
    assert(PacketReferences._integer(options.capacity, 1, Limits.bootstrap():get("packetSendWindow")),
        "invalid_packet_references_capacity")
    assert(PacketReferences._integer(options.referencesPerPacket, 1, 32),
        "invalid_packet_references_per_packet")
    assert(PacketReferences._integer(options.maximumSequence, 0, Limits.bootstrap():get("sequenceValue")),
        "invalid_packet_references_sequence")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _capacity = options.capacity, _maximumReferences = options.referencesPerPacket,
        _maximumSequence = options.maximumSequence, _slots = {}, _count = 0, _cursor = 1,
        _closed = false, _busy = false, _rejected = false,
    }, PacketReferences)
    local admitted = Budget.reserve(options.budget, {
        items = 1 + options.capacity * (11 + 3 * options.referencesPerPacket),
    })
    assert(admitted.ok, "packet_references_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(PacketReferences._initialize, owner, parent) then
        local retired, disposed = pcall(PacketReferences.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("packet_references_initialization_failed", 2)
    end
    return owner
end

--- Reserves one outcome record before creating or submitting a datagram.
--- @param sequence any Increasing non-reused packet sequence.
--- @return boolean opened Whether a packet transaction was reserved.
--- @return string? reason Invalid sequence, full, in-use or closed refusal.
function PacketReferences:begin(sequence)
    if self._closed then return false, "packet_references_closed" end
    if self._busy or self._pending then return false, "packet_references_in_use" end
    if not PacketReferences._integer(sequence, 0, self._maximumSequence)
        or (self._lastIssued and sequence <= self._lastIssued) then return false, "invalid_packet_sequence" end
    for index = 1, self._capacity do
        local slot = self._slots[index]
        if slot.state == "free" then
            slot.sequence, slot.state, slot.count, slot.cursor = sequence, "pending", 0, 1
            self._pending, self._lastIssued, self._count = index, sequence, self._count + 1
            self._rejected = false
            return true
        end
    end
    return false, "packet_references_full"
end

--- Captures a complete message or one of its fragments before the packet is sent.
--- @param owner any Non-reused connection-local identity for one message-ID space.
--- @param message any Message ID within that identity space.
--- @param fragment integer? Zero-based fragment index; defaults to a complete unfragmented message.
--- @return boolean added Whether the reference was captured.
--- @return string? reason Missing transaction, invalid, duplicate or per-packet capacity refusal.
function PacketReferences:add(owner, message, fragment)
    if self._closed then return false, "packet_references_closed" end
    if self._busy then return false, "packet_references_in_use" end
    if not self._pending then return false, "packet_references_not_started" end
    if self._rejected then return false, "packet_references_rejected" end
    local maximum = Limits.bootstrap():get("sequenceValue")
    if not PacketReferences._integer(owner, 0, maximum) or not PacketReferences._integer(message, 0, maximum)
        or (fragment ~= nil and not PacketReferences._integer(fragment, 0, 4294967295)) then
        self._rejected = true
        return false, "invalid_packet_reference"
    end
    local fragmentValue = fragment == nil and -1 or fragment
    local slot = self._slots[self._pending]
    for index = 1, slot.count do
        if slot.owners[index] == owner and slot.messages[index] == message
            and slot.fragments[index] == fragmentValue then
            self._rejected = true
            return false, "duplicate_packet_reference"
        end
    end
    if slot.count == self._maximumReferences then
        self._rejected = true
        return false, "packet_reference_limit"
    end
    slot.count = slot.count + 1
    slot.owners[slot.count], slot.messages[slot.count], slot.fragments[slot.count] = owner, message, fragmentValue
    return true
end

--- Commits captured references after the complete datagram is accepted by transport.
--- @param sequence any Sequence of the pending transaction.
--- @return boolean committed Whether its association record became sent.
--- @return string? reason Closed, busy or stale attempt.
function PacketReferences:commit(sequence)
    if self._closed then return false, "packet_references_closed" end
    if self._busy then return false, "packet_references_in_use" end
    if not self._pending or self._slots[self._pending].sequence ~= sequence then
        return false, "stale_packet_attempt"
    end
    if self._rejected then return false, "packet_references_rejected" end
    self._slots[self._pending].state, self._pending = "sent", nil
    return true
end

--- Clears one slot only after its transaction or all of its output references retire.
--- @param slot SyncPacketReferenceSlot Slot to reclaim.
--- @return nil
function PacketReferences:_free(slot)
    for index = 1, slot.count do slot.owners[index], slot.messages[index], slot.fragments[index] = 0, 0, -1 end
    slot.sequence, slot.state, slot.count, slot.cursor = 0, "free", 0, 1
    self._count = self._count - 1
end

--- Cancels an unaccepted local submission, permanently retiring its packet sequence.
--- @param sequence any Sequence of the pending transaction.
--- @return boolean canceled Whether its association record was released.
--- @return string? reason Closed, busy or stale attempt.
function PacketReferences:cancel(sequence)
    if self._closed then return false, "packet_references_closed" end
    if self._busy then return false, "packet_references_in_use" end
    if not self._pending or self._slots[self._pending].sequence ~= sequence then
        return false, "stale_packet_attempt"
    end
    self:_free(self._slots[self._pending])
    self._pending, self._rejected = nil, false
    return true
end

--- Resolves one previously sent packet using its exactly-once tracker outcome.
--- @param sequence any Sent packet sequence.
--- @param outcome any Packet tracker outcome, "acked" or "lost".
--- @return boolean resolved Whether the packet's references became available for polling.
--- @return string? reason Invalid, absent, already-resolved, in-use or closed refusal.
function PacketReferences:resolve(sequence, outcome)
    if self._closed then return false, "packet_references_closed" end
    if self._busy or self._pending then return false, "packet_references_in_use" end
    if not PacketReferences._integer(sequence, 0, self._maximumSequence)
        or (outcome ~= "acked" and outcome ~= "lost") then return false, "invalid_packet_outcome" end
    for index = 1, self._capacity do
        local slot = self._slots[index]
        if slot.state ~= "free" and slot.sequence == sequence then
            if slot.state ~= "sent" then return false, "packet_already_resolved" end
            if slot.count == 0 then self:_free(slot) else slot.state = outcome end
            return true
        end
    end
    return false, "packet_not_tracked"
end

--- Transfers one association for an already-resolved packet to the caller.
--- @return "acked"|"lost"|nil outcome Packet outcome, absent when empty or closed.
--- @return integer? sequence Original packet sequence.
--- @return integer? owner Connection-local identity-space ID.
--- @return integer? message Message ID in that identity space.
--- @return integer? fragment Zero-based fragment index, or nil for a complete message.
--- @return string? reason Empty, in-use or closed refusal.
function PacketReferences:poll()
    if self._closed then return nil, nil, nil, nil, nil, "packet_references_closed" end
    if self._busy or self._pending then return nil, nil, nil, nil, nil, "packet_references_in_use" end
    for offset = 0, self._capacity - 1 do
        local index = (self._cursor + offset - 1) % self._capacity + 1
        local slot = self._slots[index]
        if slot.state == "acked" or slot.state == "lost" then
            local outcome, sequence = slot.state, slot.sequence
            local owner, message = slot.owners[slot.cursor], slot.messages[slot.cursor]
            local fragment = slot.fragments[slot.cursor]
            slot.cursor = slot.cursor + 1
            if slot.cursor > slot.count then self:_free(slot) end
            self._cursor = index % self._capacity + 1
            if fragment == -1 then fragment = nil end
            return outcome, sequence, owner, message, fragment
        end
    end
    return nil, nil, nil, nil, nil, "packet_references_empty"
end

--- Reads the number of retained packet records without consuming outcomes.
--- @return integer? count Pending, sent and unconsumed records, absent after closure.
--- @return integer|string capacity Fixed record capacity or closed reason.
function PacketReferences:getCounts()
    if self._closed then return nil, "packet_references_closed" end
    return self._count, self._capacity
end

--- Refuses to discard live packet records, then releases fixed storage and accounting.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function PacketReferences:dispose()
    if self._busy then return false, "packet_references_in_use" end
    if not self._reservation then return true end
    if self._count ~= 0 then return false, "packet_references_in_use" end
    self._closed, self._busy = true, true
    local retired = pcall(PacketReferences._retire, self)
    self._busy = false
    if not retired then return false, "packet_references_disposal_failed" end
    return true
end

--- Releases owned metadata and diagnostics after all packet outcomes retire.
--- @return nil
function PacketReferences:_retire()
    self._slots = nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "packet_references_reservation_release_failed")
        self._reservation = nil
    end
end

return PacketReferences
