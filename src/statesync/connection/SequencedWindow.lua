--- Tracks one unreliable-sequenced stream with packet-level transactional admission.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncSequencedWindowOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field maximumSequence integer Greatest non-reused sequenced message ID.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncSequencedWindow
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _maximumSequence integer Greatest allowed non-wrapping ID.
--- @field private _highest integer? Highest committed sequenced ID.
--- @field private _pending integer? Highest staged ID in the current packet.
--- @field private _staging boolean Whether a packet transaction is open.
--- @field private _rejected boolean Whether the transaction requires rollback.
--- @field private _closed boolean Whether final retirement has begun.
--- @field private _busy boolean Whether retirement is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local SequencedWindow = Class.define("SyncSequencedWindow")

--- Initializes the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function SequencedWindow:_initialize(parent)
    self.logger = LoggerFactory.derive(parent, "SequencedWindow")
end

--- Creates a bounded per-stream sequence window with no accepted IDs.
--- Failed constructor rollback throws the fenced owner if cleanup also fails.
--- @param options SyncSequencedWindowOptions Borrowed budget and finite ID ceiling.
--- @return SyncSequencedWindow window Open empty sequence window.
function SequencedWindow:new(options)
    assert(self == SequencedWindow, "invalid_sequenced_window_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_sequenced_window_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumSequence" or key == "logger", "invalid_sequenced_window_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_sequenced_window_budget")
    assert(options.budget:getLimits():has("items"), "sequenced_window_budget_requires_items")
    local maximum = options.maximumSequence
    assert(type(maximum) == "number" and maximum >= 0
        and maximum <= Limits.bootstrap():get("sequenceValue") and maximum % 1 == 0,
        "invalid_sequenced_window_maximum")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _maximumSequence = maximum, _staging = false, _rejected = false, _closed = false, _busy = false,
    }, SequencedWindow)
    local admitted = Budget.reserve(options.budget, { items = 1 })
    assert(admitted.ok, "sequenced_window_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(SequencedWindow._initialize, owner, parent) then
        local retired, disposed = pcall(SequencedWindow.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("sequenced_window_initialization_failed", 2)
    end
    return owner
end

--- Opens one packet transaction without advancing the committed sequence.
--- @return boolean opened Whether staging began.
--- @return string? reason Closed, busy or already-staging refusal.
function SequencedWindow:beginPacket()
    if self._closed then return false, "sequenced_window_closed" end
    if self._busy or self._staging then return false, "sequenced_window_in_use" end
    self._pending, self._staging, self._rejected = self._highest, true, false
    return true
end

--- Tests and stages a newer sequence without retaining or publishing its payload.
--- @param sequence any Exact non-wrapping message ID for this stream.
--- @return boolean accepted Whether the ID was valid for this transaction.
--- @return string status new, stale, or a stable refusal reason.
function SequencedWindow:stage(sequence)
    if self._closed then return false, "sequenced_window_closed" end
    if self._busy then return false, "sequenced_window_in_use" end
    if not self._staging then return false, "sequenced_packet_not_started" end
    if self._rejected then return false, "sequenced_packet_rejected" end
    if type(sequence) ~= "number" or sequence < 0 or sequence > self._maximumSequence
        or sequence % 1 ~= 0 then
        self._rejected = true
        return false, "invalid_sequenced_sequence"
    end
    if self._pending ~= nil and sequence <= self._pending then return true, "stale" end
    self._pending = sequence
    return true, "new"
end

--- Publishes the staged highest ID after the caller admits all packet obligations.
--- @return boolean committed Whether the transaction committed.
--- @return string? reason Closed, busy, rejected or missing transaction.
function SequencedWindow:commitPacket()
    if self._closed then return false, "sequenced_window_closed" end
    if self._busy then return false, "sequenced_window_in_use" end
    if not self._staging then return false, "sequenced_packet_not_started" end
    if self._rejected then return false, "sequenced_packet_rejected" end
    self._highest, self._pending, self._staging = self._pending, nil, false
    return true
end

--- Discards the pending highest ID without changing the committed stream state.
--- @return boolean aborted Whether the transaction was discarded.
--- @return string? reason Closed, busy or missing transaction.
function SequencedWindow:abortPacket()
    if self._closed then return false, "sequenced_window_closed" end
    if self._busy then return false, "sequenced_window_in_use" end
    if not self._staging then return false, "sequenced_packet_not_started" end
    self._pending, self._staging, self._rejected = nil, false, false
    return true
end

--- Reads the last committed ID without advancing packet state.
--- @return integer? sequence Highest committed ID, or nil if no ID was accepted.
--- @return string? reason sequenced_window_closed after retirement begins.
function SequencedWindow:getHighest()
    if self._closed then return nil, "sequenced_window_closed" end
    return self._highest
end

--- Refuses an open packet transaction, then releases fixed storage and accounting.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function SequencedWindow:dispose()
    if self._busy or self._staging then return false, "sequenced_window_in_use" end
    if not self._reservation then return true end
    self._closed, self._busy = true, true
    local retired = pcall(SequencedWindow._retire, self)
    self._busy = false
    if not retired then return false, "sequenced_window_disposal_failed" end
    return true
end

--- Releases owned diagnostic and accounting handles after packet staging ends.
--- @return nil
function SequencedWindow:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "sequenced_window_reservation_release_failed")
        self._reservation = nil
    end
end

return SequencedWindow
