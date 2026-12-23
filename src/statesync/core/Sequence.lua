--- Allocates bounded non-reused integer ranges within one explicitly owned local namespace.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncSequence
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed counter-slot admission.
--- @field private _maximum integer Inclusive greatest permitted identifier.
--- @field private _next integer First unissued identifier, or maximum plus one after exhaustion.
--- @field private _disposed boolean Whether the local namespace has retired.
--- @field private _retiring boolean Whether owned cleanup is active.
local Sequence = Class.define("SyncSequence")

--- Admits a finite namespace without issuing identifiers or sampling time.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options table Budget, optional first (zero), maximum (2^48-1), and parent logger.
--- @return SyncSequence sequence Open local namespace.
function Sequence:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_sequence_options")
    for key in next, options do
        assert(key == "budget" or key == "first" or key == "maximum" or key == "logger", "invalid_sequence_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_sequence_budget")
    local maximum, first = options.maximum, options.first
    if maximum == nil then maximum = Limits.bootstrap():get("sequenceValue") end
    if first == nil then first = 0 end
    assert(type(maximum) == "number" and maximum >= 0 and maximum % 1 == 0
        and maximum <= Limits.bootstrap():get("sequenceValue"), "invalid_sequence_maximum")
    assert(type(first) == "number" and first >= 0 and first <= maximum and first % 1 == 0, "invalid_sequence_first")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local sequence = setmetatable({ _maximum = maximum, _next = first, _disposed = false, _retiring = false }, self)
    assert(Class.isInstance(sequence, Sequence), "invalid_sequence_class")
    local admission = options.budget:reserve({ items = 1 })
    assert(admission.ok, "sequence_capacity_unavailable")
    sequence._reservation = admission.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "Sequence")
    if not initialized then
        local retired = pcall(Sequence.dispose, sequence)
        if not retired then error(sequence, 0) end
        error("sequence_initialization_failed", 2)
    end
    sequence.logger = logger
    return sequence
end

--- Issues an entire contiguous range atomically without per-identifier objects or callbacks.
--- @param count any Positive exact integer, at most 2^48.
--- @return integer? first Inclusive first issued value, absent on failure.
--- @return integer? last Inclusive last issued value, absent on failure.
--- @return string? reason Stable closed/count/insufficient-range/exhaustion failure.
function Sequence:takeRange(count)
    if self._disposed then return nil, nil, "sequence_closed" end
    if type(count) ~= "number" or count < 1 or count > 281474976710656 or count % 1 ~= 0 then
        return nil, nil, "invalid_sequence_count"
    end
    if self._next > self._maximum then return nil, nil, "sequence_exhausted" end
    if count > self._maximum - self._next + 1 then return nil, nil, "sequence_range_unavailable" end
    local first = self._next
    local last = first + count - 1
    self._next = last + 1
    return first, last
end

--- Issues one identifier without wrapping, reclaiming or returning an allocating receipt.
--- @return integer? value Issued identifier, absent on failure; zero is valid.
--- @return string? reason Stable closed/exhaustion failure.
function Sequence:take()
    local first, _, reason = self:takeRange(1)
    return first, reason
end

--- Inspects the next identifier without issuing it or advancing any work.
--- @return integer? value Next unissued identifier, absent after exhaustion/retirement.
--- @return string? reason Stable exhausted/closed status.
function Sequence:peek()
    if self._disposed then return nil, "sequence_closed" end
    if self._next > self._maximum then return nil, "sequence_exhausted" end
    return self._next
end

--- Reads remaining capacity, including zero after exhaustion, without issuing identifiers.
--- @return integer? count Unissued values, potentially 2^48 in the full zero-based namespace.
--- @return string? reason sequence_closed after retirement.
function Sequence:getRemaining()
    if self._disposed then return nil, "sequence_closed" end
    return self._maximum - self._next + 1
end

--- Retires the counter slot/logger without making its identifiers reusable.
--- Failed cleanup raises sequence_disposal_failed and retains the owner for retry.
--- @return nil
function Sequence:dispose()
    if self._retiring then error("sequence_in_use", 2) end
    if not self._reservation then return end
    self._disposed, self._retiring = true, true
    local ok = pcall(Sequence._retire, self)
    self._retiring = false
    if not ok then error("sequence_disposal_failed", 2) end
end

--- Retires the diagnostic and accounting capability in retryable order.
--- @return nil
function Sequence:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "sequence_reservation_release_failed")
        self._reservation = nil
    end
end

return Sequence
