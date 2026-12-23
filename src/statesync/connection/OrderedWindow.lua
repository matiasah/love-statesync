--- Retains ordered reliable messages in a bounded window with packet-level staging.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncOrderedWindowOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field capacity integer Maximum retained message IDs, 1 through 256.
--- @field maximumBytes integer Maximum retained payload bytes, at most 262144.
--- @field maximumSequence integer Greatest non-reused ordered message ID.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncOrderedWindow
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _budget SyncBudget Borrowed payload accounting scope.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _capacity integer Fixed slot count and sequence horizon.
--- @field private _maximumBytes integer Aggregate staged and committed payload byte ceiling.
--- @field private _maximumSequence integer Greatest permitted message ID.
--- @field private _ids integer[]? Committed message IDs or -1 in empty slots.
--- @field private _payloads table<integer, string|false>? Committed immutable payloads.
--- @field private _leases table<integer, SyncReservation|false>? Committed payload reservations.
--- @field private _pendingIds integer[]? Staged message IDs or -1 in empty slots.
--- @field private _pendingPayloads table<integer, string|false>? Staged payloads.
--- @field private _pendingLeases table<integer, SyncReservation|false>? Staged payload reservations.
--- @field private _pendingSlots integer[]? Slot indexes in staging order.
--- @field private _pendingCount integer Number of newly staged messages.
--- @field private _count integer Number of committed retained messages.
--- @field private _bytes integer Bytes retained across committed and staged messages.
--- @field private _next integer Next deliverable ID, or maximum plus one after exhaustion.
--- @field private _staging boolean Whether a packet transaction is open.
--- @field private _rejected boolean Whether a staging error requires rollback.
--- @field private _aborting boolean Whether staged rollback must be retried.
--- @field private _failed boolean Whether terminal connection failure fenced the window.
--- @field private _closed boolean Whether final retirement has begun.
--- @field private _busy boolean Whether admission or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local OrderedWindow = Class.define("SyncOrderedWindow")

--- Initializes fixed slots and derives the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function OrderedWindow:_initialize(parent)
    for index = 1, self._capacity do
        self._ids[index], self._payloads[index], self._leases[index] = -1, false, false
        self._pendingIds[index], self._pendingPayloads[index], self._pendingLeases[index] = -1, false, false
        self._pendingSlots[index] = 0
    end
    self.logger = LoggerFactory.derive(parent, "OrderedWindow")
end

--- Creates a bounded ordered receive window whose first required message ID is zero.
--- Failed constructor rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncOrderedWindowOptions Borrowed budget and finite receive limits.
--- @return SyncOrderedWindow window Open empty ordered stream.
function OrderedWindow:new(options)
    assert(self == OrderedWindow, "invalid_ordered_window_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_ordered_window_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "maximumBytes"
            or key == "maximumSequence" or key == "logger", "invalid_ordered_window_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_ordered_window_budget")
    local budgetLimits = options.budget:getLimits()
    assert(budgetLimits:has("items") and budgetLimits:has("bytes"),
        "ordered_window_budget_requires_items_and_bytes")
    local capacity, bytes, maximum = options.capacity, options.maximumBytes, options.maximumSequence
    assert(type(capacity) == "number" and capacity >= 1
        and capacity <= Limits.bootstrap():get("orderedStreamWindow") and capacity % 1 == 0,
        "invalid_ordered_window_capacity")
    assert(type(bytes) == "number" and bytes >= 0
        and bytes <= Limits.bootstrap():get("codecBufferBytes") and bytes % 1 == 0,
        "invalid_ordered_window_bytes")
    assert(type(maximum) == "number" and maximum >= 0
        and maximum <= Limits.bootstrap():get("sequenceValue") and maximum % 1 == 0,
        "invalid_ordered_window_maximum")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = options.budget, _capacity = capacity, _maximumBytes = bytes, _maximumSequence = maximum,
        _ids = {}, _payloads = {}, _leases = {}, _pendingIds = {}, _pendingPayloads = {},
        _pendingLeases = {}, _pendingSlots = {}, _pendingCount = 0, _count = 0, _bytes = 0,
        _next = 0, _staging = false, _rejected = false, _aborting = false,
        _failed = false, _closed = false, _busy = false,
    }, OrderedWindow)
    local admitted = Budget.reserve(options.budget, { items = capacity * 7 + 1 })
    assert(admitted.ok, "ordered_window_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(OrderedWindow._initialize, owner, parent)
    if not initialized then
        local retired, disposed = pcall(OrderedWindow.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("ordered_window_initialization_failed", 2)
    end
    return owner
end

--- Opens one packet transaction without making staged messages visible to consumers.
--- @return boolean opened Whether staging began.
--- @return string? reason Stable closed, busy or already-staging refusal.
function OrderedWindow:beginPacket()
    if self._closed or self._failed then return false, "ordered_window_closed" end
    if self._busy or self._staging then return false, "ordered_window_in_use" end
    self._staging, self._rejected = true, false
    return true
end

--- Fences the current packet after any frame admission failure.
--- @param reason string Stable admission refusal.
--- @return boolean accepted Always false.
--- @return string reason Original admission refusal.
function OrderedWindow:_reject(reason)
    self._rejected = true
    return false, reason
end

--- Stages one validated ordered frame, retaining bytes before packet acknowledgement.
--- @param id any Exact non-wrapping ordered message ID.
--- @param payload any Complete immutable message bytes, not a borrowed mutable buffer.
--- @return boolean accepted Whether the frame is staged or already known.
--- @return string status new, duplicate, or a stable validation/capacity refusal.
function OrderedWindow:stage(id, payload)
    if self._closed or self._failed then return false, "ordered_window_closed" end
    if self._busy or self._aborting then return false, "ordered_window_in_use" end
    if not self._staging then return false, "ordered_packet_not_started" end
    if self._rejected then return false, "ordered_packet_rejected" end
    if type(id) ~= "number" or id < 0 or id > self._maximumSequence or id % 1 ~= 0 then
        return self:_reject("invalid_ordered_sequence")
    end
    if type(payload) ~= "string" or #payload > self._maximumBytes then return self:_reject("invalid_ordered_payload") end
    if id < self._next - self._capacity then return self:_reject("ordered_sequence_stale") end
    if id < self._next then return true, "duplicate" end
    if id - self._next >= self._capacity then return self:_reject("ordered_window_full") end
    local slot = id % self._capacity + 1
    if self._ids[slot] == id then
        if self._payloads[slot] ~= payload then return self:_reject("conflicting_ordered_message") end
        return true, "duplicate"
    end
    if self._pendingIds[slot] == id then
        if self._pendingPayloads[slot] ~= payload then return self:_reject("conflicting_ordered_message") end
        return true, "duplicate"
    end
    if self._ids[slot] ~= -1 or self._pendingIds[slot] ~= -1 then return self:_reject("ordered_window_invariant") end
    if #payload > self._maximumBytes - self._bytes then return self:_reject("ordered_bytes_full") end
    self._busy = true
    local called, admitted = pcall(Budget.reserve, self._budget, { items = 1, bytes = #payload })
    self._busy = false
    if not called then self._rejected = true; error(admitted, 0) end
    if not admitted.ok then return self:_reject("ordered_payload_capacity") end
    self._pendingIds[slot], self._pendingPayloads[slot], self._pendingLeases[slot] = id, payload, admitted.value
    self._pendingCount = self._pendingCount + 1
    self._pendingSlots[self._pendingCount] = slot
    self._bytes = self._bytes + #payload
    return true, "new"
end

--- Publishes all newly staged messages without allocating or calling external code.
--- @return boolean committed Whether the complete staged set became retained.
--- @return string? reason Stable closed, busy or missing-transaction refusal.
function OrderedWindow:commitPacket()
    if self._closed or self._failed then return false, "ordered_window_closed" end
    if self._busy or self._aborting then return false, "ordered_window_in_use" end
    if not self._staging then return false, "ordered_packet_not_started" end
    if self._rejected then return false, "ordered_packet_rejected" end
    for index = 1, self._pendingCount do
        local slot = self._pendingSlots[index]
        self._ids[slot], self._payloads[slot], self._leases[slot] =
            self._pendingIds[slot], self._pendingPayloads[slot], self._pendingLeases[slot]
        self._pendingIds[slot], self._pendingPayloads[slot], self._pendingLeases[slot] = -1, false, false
        self._pendingSlots[index] = 0
    end
    self._count = self._count + self._pendingCount
    self._pendingCount, self._staging = 0, false
    return true
end

--- Releases staged payload reservations in reverse order, keeping failed ownership for retry.
--- @return boolean released Whether all staged payloads were retired.
function OrderedWindow:_rollback()
    self._aborting = true
    while self._pendingCount > 0 do
        local index = self._pendingCount
        local slot = self._pendingSlots[index]
        local lease = self._pendingLeases[slot]
        local called, result = pcall(lease.release, lease)
        if not called or type(result) ~= "table" or not result.ok then return false end
        self._bytes = self._bytes - #self._pendingPayloads[slot]
        self._pendingIds[slot], self._pendingPayloads[slot], self._pendingLeases[slot] = -1, false, false
        self._pendingSlots[index], self._pendingCount = 0, index - 1
    end
    self._aborting, self._staging, self._rejected = false, false, false
    return true
end

--- Aborts a rejected packet without publishing any staged messages.
--- @return boolean aborted Whether all staged resources were released.
--- @return string? reason Missing transaction, busy, closed or retryable rollback failure.
function OrderedWindow:abortPacket()
    if self._closed or self._failed then return false, "ordered_window_closed" end
    if self._busy then return false, "ordered_window_in_use" end
    if not self._staging then return false, "ordered_packet_not_started" end
    self._busy = true
    local released = self:_rollback()
    self._busy = false
    if not released then return false, "ordered_rollback_failed" end
    return true
end

--- Transfers the next in-order payload and its reservation to an already-admitted consumer.
--- @return integer? id Next ordered message ID, absent on refusal.
--- @return string? payload Immutable payload; caller retains its accounting reservation.
--- @return SyncReservation? reservation Transferred payload lease, which the consumer must release.
--- @return string? reason Empty, staging, failed or closed refusal.
function OrderedWindow:pop()
    if self._closed or self._failed then return nil, nil, nil, "ordered_window_closed" end
    if self._busy or self._staging then return nil, nil, nil, "ordered_window_in_use" end
    if self._next > self._maximumSequence then return nil, nil, nil, "ordered_sequence_exhausted" end
    local slot = self._next % self._capacity + 1
    if self._ids[slot] ~= self._next then return nil, nil, nil, "ordered_message_pending" end
    local id, payload, lease = self._next, self._payloads[slot], self._leases[slot]
    self._ids[slot], self._payloads[slot], self._leases[slot] = -1, false, false
    self._next, self._count, self._bytes = id + 1, self._count - 1, self._bytes - #payload
    return id, payload, lease
end

--- Fences the window after terminal connection failure and releases all retained payloads.
--- @return boolean released Whether all staged and committed payloads were retired.
--- @return string? reason Busy or retryable cleanup failure.
function OrderedWindow:fail()
    if self._closed then return false, "ordered_window_closed" end
    if self._busy then return false, "ordered_window_in_use" end
    self._failed, self._busy = true, true
    if not self:_rollback() then self._busy = false; return false, "ordered_cleanup_failed" end
    for slot = 1, self._capacity do
        if self._ids[slot] ~= -1 then
            local lease = self._leases[slot]
            local called, result = pcall(lease.release, lease)
            if not called or type(result) ~= "table" or not result.ok then
                self._busy = false
                return false, "ordered_cleanup_failed"
            end
            self._bytes, self._count = self._bytes - #self._payloads[slot], self._count - 1
            self._ids[slot], self._payloads[slot], self._leases[slot] = -1, false, false
        end
    end
    self._busy = false
    return true
end

--- Inspects retained occupancy and the next required ID without delivering messages.
--- @return integer? nextId Next required ordered ID, absent after failure or retirement.
--- @return integer|string count Committed message count or closed reason.
--- @return integer? bytes Staged plus committed retained payload bytes.
--- @return integer? staged Newly staged message count.
function OrderedWindow:getStatus()
    if self._closed or self._failed then return nil, "ordered_window_closed" end
    return self._next, self._count, self._bytes, self._pendingCount
end

--- Refuses to discard live messages, then retires fixed storage and accounting.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function OrderedWindow:dispose()
    if self._busy then return false, "ordered_window_in_use" end
    if not self._reservation then return true end
    if self._staging or self._count ~= 0 or self._pendingCount ~= 0 then
        return false, "ordered_window_in_use"
    end
    self._closed, self._busy = true, true
    local retired = pcall(OrderedWindow._retire, self)
    self._busy = false
    if not retired then return false, "ordered_window_disposal_failed" end
    return true
end

--- Releases only owned fixed metadata and diagnostics after payload obligations retire.
--- @return nil
function OrderedWindow:_retire()
    self._ids, self._payloads, self._leases = nil, nil, nil
    self._pendingIds, self._pendingPayloads, self._pendingLeases, self._pendingSlots = nil, nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "ordered_window_reservation_release_failed")
        self._reservation = nil
    end
end

return OrderedWindow
