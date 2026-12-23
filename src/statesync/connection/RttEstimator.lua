--- Estimates packet round-trip time from explicit monotonic observations without sampling a clock.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncRttEstimatorOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field minimumTimeout number Positive minimum retransmission timeout in seconds.
--- @field maximumTimeout number Maximum retransmission timeout in seconds.
--- @field initialTimeout number Initial timeout within the supplied bounds.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncRttEstimator
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned estimator admission.
--- @field private _minimumTimeout number Inclusive timeout floor in seconds.
--- @field private _maximumTimeout number Inclusive timeout ceiling in seconds.
--- @field private _timeout number Current bounded retransmission timeout.
--- @field private _rtt number? Smoothed round-trip seconds after the first sample.
--- @field private _variance number? Smoothed variation seconds after the first sample.
--- @field private _lastAck number? Last accepted acknowledgement observation.
--- @field private _closed boolean Whether sampling has been fenced.
--- @field private _retiring boolean Whether cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local RttEstimator = Class.define("SyncRttEstimator")

--- Tests a bounded finite time value without sampling a clock.
--- @param value any Candidate seconds.
--- @return boolean valid Whether it is finite, nonnegative and within the clock horizon.
function RttEstimator._validTime(value)
    return type(value) == "number" and value == value and value >= 0
        and value <= Limits.bootstrap():get("clockSeconds")
end

--- Creates a bounded estimator without taking a sample or advancing time.
--- Failed constructor rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncRttEstimatorOptions Borrowed budget and explicit timeout bounds.
--- @return SyncRttEstimator estimator Empty estimator.
function RttEstimator:new(options)
    assert(self == RttEstimator, "invalid_rtt_estimator_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_rtt_estimator_options")
    for key in next, options do
        assert(key == "budget" or key == "minimumTimeout" or key == "maximumTimeout"
            or key == "initialTimeout" or key == "logger", "invalid_rtt_estimator_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_rtt_estimator_budget")
    local minimum, maximum, initial = options.minimumTimeout, options.maximumTimeout, options.initialTimeout
    assert(RttEstimator._validTime(minimum) and minimum > 0
        and RttEstimator._validTime(maximum) and maximum >= minimum
        and RttEstimator._validTime(initial) and initial >= minimum and initial <= maximum,
        "invalid_rtt_timeout_bounds")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _minimumTimeout = minimum, _maximumTimeout = maximum, _timeout = initial,
        _closed = false, _retiring = false,
    }, RttEstimator)
    local admitted = Budget.reserve(options.budget, { items = 1 })
    assert(admitted.ok, "rtt_estimator_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "RttEstimator")
    if not initialized then
        local retired, disposed = pcall(RttEstimator.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("rtt_estimator_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Applies one newly acknowledged packet's elapsed time after subtracting its reported hold.
--- @param sentAt any Guarded monotonic packet-send observation in seconds.
--- @param ackAt any Guarded monotonic acknowledgement observation in seconds.
--- @param hold any? Nonnegative receiver hold in seconds; defaults to zero.
--- @return boolean accepted Whether the complete sample updated the estimate.
--- @return string? reason Stable invalid-sample or closed refusal.
function RttEstimator:observe(sentAt, ackAt, hold)
    if self._closed then return false, "rtt_estimator_closed" end
    if hold == nil then hold = 0 end
    if not RttEstimator._validTime(sentAt) or not RttEstimator._validTime(ackAt)
        or not RttEstimator._validTime(hold) or sentAt > ackAt
        or (self._lastAck and ackAt < self._lastAck) or hold > ackAt - sentAt then
        return false, "invalid_rtt_sample"
    end
    local sample = ackAt - sentAt - hold
    local rtt, variance = self._rtt, self._variance
    if rtt == nil then
        rtt, variance = sample, sample / 2
    else
        variance = variance * 0.75 + math.abs(rtt - sample) * 0.25
        rtt = rtt * 0.875 + sample * 0.125
    end
    self._rtt, self._variance, self._lastAck = rtt, variance, ackAt
    self._timeout = math.max(self._minimumTimeout, math.min(self._maximumTimeout, rtt + 4 * variance))
    return true
end

--- Inspects the current estimate without reading a clock or changing state.
--- @return number? rtt Smoothed seconds, absent before a sample or after closure.
--- @return number? variance Smoothed variation, absent before a sample or after closure.
--- @return number? timeout Bounded timeout, absent after closure.
--- @return string? reason rtt_estimator_closed after retirement begins.
function RttEstimator:get()
    if self._closed then return nil, nil, nil, "rtt_estimator_closed" end
    return self._rtt, self._variance, self._timeout
end

--- Calculates a capped exponential delay for an initial send or a later retry.
--- @param attempts any Previously transport-accepted attempts for the same message or fragment.
--- @return number? timeout Bounded retransmission delay, absent on refusal.
--- @return string? reason Invalid attempt count or closed estimator.
function RttEstimator:getBackoff(attempts)
    if self._closed then return nil, "rtt_estimator_closed" end
    if type(attempts) ~= "number" or attempts < 0
        or attempts > Limits.bootstrap():get("orderedStreamWindow") or attempts % 1 ~= 0 then
        return nil, "invalid_rtt_attempts"
    end
    local timeout = self._timeout
    for _ = 1, attempts do
        if timeout >= self._maximumTimeout / 2 then return self._maximumTimeout end
        timeout = timeout * 2
    end
    return timeout
end

--- Fences sampling and retires the owned diagnostic handle and accounting.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function RttEstimator:dispose()
    if self._retiring then return false, "rtt_estimator_in_use" end
    if not self._reservation then return true end
    self._closed, self._retiring = true, true
    local retired = pcall(RttEstimator._retire, self)
    self._retiring = false
    if not retired then return false, "rtt_estimator_disposal_failed" end
    return true
end

--- Releases only owned diagnostics and accounting.
--- @return nil
function RttEstimator:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "rtt_estimator_reservation_release_failed")
        self._reservation = nil
    end
end

return RttEstimator
