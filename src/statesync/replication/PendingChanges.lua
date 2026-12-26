--- Tracks bounded per-view attribute changes and packet outcomes without retaining values.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")

--- @class SyncPendingChangesOptions
--- @field budget SyncBudget Borrowed resource budget.
--- @field attributes integer Number of attribute slots, including zero.
--- @field packets integer Maximum concurrent packet records.

--- @class SyncPendingChanges
--- @field private _attributes integer Number of attribute slots.
--- @field private _capacity integer Maximum concurrent packet records.
--- @field private _versions integer[] Per-attribute change revisions.
--- @field private _pending boolean[] Per-attribute pending flags.
--- @field private _latest table<integer, integer> Latest committed send sequence per attribute.
--- @field private _records table<integer, table> Outstanding packet records by sequence.
--- @field private _count integer Number of outstanding packet records.
--- @field private _attempt table? Reserved packet attempt.
--- @field private _lastSequence integer? Last attempted packet sequence.
--- @field private _reservation SyncReservation? Owned resource reservation.
--- @field private _fanoutOwner table? Exclusive dirty fan-out owner.
--- @field private _closed boolean Whether this tracker is retired.
local PendingChanges = Class.define("SyncPendingChanges")

--- Constructs a bounded per-view tracker.
--- @param options SyncPendingChangesOptions Fixed capacity and accounting scope.
--- @return SyncPendingChanges tracker Empty tracker.
function PendingChanges:new(options)
    assert(self == PendingChanges, "invalid_pending_changes_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_pending_changes_options")
    for key in next, options do
        assert(key == "budget" or key == "attributes" or key == "packets", "invalid_pending_changes_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_pending_changes_budget")
    local attributes, packets = options.attributes, options.packets
    local maximum = Limits.bootstrap():get("poolItems")
    assert(type(attributes) == "number" and attributes >= 0 and attributes <= maximum
        and attributes % 1 == 0, "invalid_pending_changes_attributes")
    assert(type(packets) == "number" and packets >= 1
        and packets <= Limits.bootstrap():get("packetSendWindow") and packets % 1 == 0,
        "invalid_pending_changes_packets")
    local items = attributes * (2 * packets + 5) + packets * 2 + 3
    assert(items <= maximum, "pending_changes_capacity")
    local admitted = Budget.reserve(options.budget, { items = items })
    assert(admitted.ok, "pending_changes_capacity_unavailable")
    local owner = setmetatable({
        _attributes = attributes, _capacity = packets, _versions = {}, _pending = {},
        _latest = {}, _records = {}, _count = 0, _closed = false, _reservation = admitted.value,
    }, PendingChanges)
    for index = 1, attributes do
        owner._versions[index], owner._pending[index] = 0, false
    end
    return owner
end

--- Marks an attribute changed without storing its value.
--- @param slot integer Attribute slot, starting at one.
--- @return boolean marked Whether the change was recorded.
--- @return string? reason Stable refusal.
function PendingChanges:mark(slot)
    if self._closed then return false, "pending_changes_closed" end
    if type(slot) ~= "number" or slot < 1 or slot > self._attributes or slot % 1 ~= 0 then
        return false, "invalid_attribute_slot"
    end
    if self._versions[slot] >= Limits.bootstrap():get("sequenceValue") then
        return false, "attribute_revision_exhausted"
    end
    self._versions[slot] = self._versions[slot] + 1
    self._pending[slot] = true
    return true
end

--- Returns a snapshot of pending slots in schema order.
--- @return integer[]? slots Independent slot list, absent after retirement.
--- @return string? reason Stable refusal.
function PendingChanges:pending()
    if self._closed then return nil, "pending_changes_closed" end
    local slots = {}
    for slot = 1, self._attributes do
        if self._pending[slot] then slots[#slots + 1] = slot end
    end
    return slots
end

--- Reserves one packet record before encoding and sending selected pending slots.
--- @param sequence integer Strictly increasing packet sequence, including canceled attempts.
--- @param slots integer[] Nonempty, unique pending slots selected by the caller.
--- @return boolean reserved Whether packet capacity was reserved.
--- @return string? reason Stable refusal without changing pending slots.
function PendingChanges:begin(sequence, slots)
    if self._closed then return false, "pending_changes_closed" end
    if self._attempt then return false, "packet_send_pending" end
    if type(sequence) ~= "number" or sequence < 0
        or sequence > Limits.bootstrap():get("sequenceValue") or sequence % 1 ~= 0
        or (self._lastSequence and sequence <= self._lastSequence) then
        return false, "invalid_packet_sequence"
    end
    if self._count >= self._capacity then return false, "pending_changes_full" end
    if type(slots) ~= "table" or getmetatable(slots) ~= nil then return false, "invalid_attribute_slots" end
    local count, seen, copied, versions = 0, {}, {}, {}
    for key, slot in next, slots do
        count = count + 1
        if count > self._attributes or type(key) ~= "number" or key < 1
            or key > self._attributes or key % 1 ~= 0
            or type(slot) ~= "number" or slot < 1 or slot > self._attributes
            or slot % 1 ~= 0 or seen[slot] or not self._pending[slot] then
            return false, "invalid_attribute_slots"
        end
        seen[slot], copied[key], versions[slot] = true, slot, self._versions[slot]
    end
    if count == 0 then return false, "invalid_attribute_slots" end
    for index = 1, count do
        if not copied[index] then return false, "invalid_attribute_slots" end
    end
    self._attempt = { sequence = sequence, slots = copied, versions = versions,
        previousSequence = self._lastSequence }
    self._lastSequence = sequence
    return true
end

--- Commits an attempt only after the datagram is accepted by the transport.
--- @param sequence integer Exact reserved sequence.
--- @return boolean committed Whether the record became outstanding.
--- @return string? reason Stable stale-attempt or closed refusal.
function PendingChanges:commit(sequence)
    if self._closed then return false, "pending_changes_closed" end
    local attempt = self._attempt
    if not attempt or attempt.sequence ~= sequence then return false, "stale_packet_attempt" end
    for _, slot in ipairs(attempt.slots) do
        self._latest[slot] = sequence
        if self._versions[slot] == attempt.versions[slot] then self._pending[slot] = false end
    end
    self._records[sequence] = attempt
    self._count = self._count + 1
    self._attempt = nil
    return true
end

--- Cancels a failed local send without clearing pending changes.
--- @param sequence integer Exact reserved sequence.
--- @return boolean canceled Whether the attempt was canceled.
--- @return string? reason Stable stale-attempt or closed refusal.
function PendingChanges:cancel(sequence)
    if self._closed then return false, "pending_changes_closed" end
    if not self._attempt or self._attempt.sequence ~= sequence then return false, "stale_packet_attempt" end
    self._attempt = nil
    return true
end

--- Cancels a reservation whose candidate sequence was never issued by the connection.
--- The caller must exclusively serialize the connection and verify that no send used it.
--- @param sequence integer Exact reserved, unissued candidate sequence.
--- @return boolean canceled Whether the candidate became reusable.
--- @return string? reason Stable stale-attempt or closed refusal.
function PendingChanges:cancelUnissued(sequence)
    if self._closed then return false, "pending_changes_closed" end
    if not self._attempt or self._attempt.sequence ~= sequence then return false, "stale_packet_attempt" end
    self._lastSequence = self._attempt.previousSequence
    self._attempt = nil
    return true
end

--- Consumes an authenticated packet outcome and requeues the latest lost attributes.
--- @param sequence integer Previously committed packet sequence.
--- @param outcome "acked"|"lost" Terminal packet outcome.
--- @return boolean resolved Whether an outstanding record was consumed.
--- @return string? reason Stable invalid or unknown outcome.
function PendingChanges:resolve(sequence, outcome)
    if self._closed then return false, "pending_changes_closed" end
    if outcome ~= "acked" and outcome ~= "lost" then return false, "invalid_packet_outcome" end
    if type(sequence) ~= "number" or sequence < 0
        or sequence > Limits.bootstrap():get("sequenceValue") or sequence % 1 ~= 0 then
        return false, "invalid_packet_sequence"
    end
    local record = self._records[sequence]
    if not record then return false, "packet_not_tracked" end
    if outcome == "lost" then
        for _, slot in ipairs(record.slots) do
            if self._latest[slot] == sequence then self._pending[slot] = true end
        end
    end
    self._records[sequence] = nil
    self._count = self._count - 1
    return true
end

--- Claims exclusive fan-out ownership without changing pending slots.
--- @param owner table Fan-out identity.
--- @return boolean claimed Whether ownership was acquired.
--- @return string? reason Stable lifecycle or ownership refusal.
function PendingChanges:_claimFanout(owner)
    if self._closed then return false, "pending_changes_closed" end
    if type(owner) ~= "table" then return false, "invalid_fanout_owner" end
    if self._fanoutOwner then return false, "pending_changes_fanout_in_use" end
    self._fanoutOwner = owner
    return true
end

--- Releases the exact fan-out claim without changing pending slots.
--- @param owner table Exact fan-out identity.
--- @return boolean released Whether ownership was released.
--- @return string? reason Stable ownership refusal.
function PendingChanges:_releaseFanout(owner)
    if self._fanoutOwner ~= owner then return false, "invalid_fanout_owner" end
    self._fanoutOwner = nil
    return true
end

--- Fences the tracker and releases its fixed accounting reservation.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Outstanding work, fan-out ownership or accounting release failure.
function PendingChanges:dispose()
    if self._fanoutOwner then return false, "pending_changes_fanout_in_use" end
    if self._attempt or self._count > 0 then return false, "pending_changes_in_use" end
    self._closed = true
    if self._reservation then
        local released = self._reservation:release()
        if not released.ok then return false, released.error end
        self._reservation = nil
    end
    self._versions, self._pending, self._latest, self._records, self._attempt = {}, {}, {}, {}, nil
    self._count = 0
    return true
end

return PendingChanges
