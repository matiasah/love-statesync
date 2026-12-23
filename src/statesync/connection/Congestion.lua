--- Admits bounded datagram bytes and adapts a token-bucket rate from explicit link feedback.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncCongestionOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field minimumRate integer Minimum bytes per second.
--- @field maximumRate integer Maximum bytes per second.
--- @field initialRate integer Initial bytes per second between the bounds.
--- @field recoveryStep integer Bytes per second added for one clean feedback interval.
--- @field burst integer Maximum admitted datagram bytes held as credit.
--- @field feedbackInterval number Minimum seconds between accepted feedback observations.
--- @field now number Initial monotonic observation in seconds.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncCongestion
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _minimumRate integer Minimum bytes per second.
--- @field private _maximumRate integer Maximum bytes per second.
--- @field private _rate number Current bounded bytes per second.
--- @field private _recoveryStep integer Clean-interval rate increase.
--- @field private _burst integer Maximum credit in datagram bytes.
--- @field private _credit number Available byte credit including fractions.
--- @field private _time number Last accepted monotonic observation.
--- @field private _feedbackInterval number Minimum interval between feedback observations.
--- @field private _lastFeedback number? Last accepted feedback observation.
--- @field private _minimumRtt number? Lowest accepted round-trip sample in seconds.
--- @field private _pending integer? Bytes reserved for the only pending send.
--- @field private _closed boolean Whether use has been fenced.
--- @field private _retiring boolean Whether cleanup is in progress.
--- @diagnostic disable-next-line: assign-type-mismatch
local Congestion = Class.define("SyncCongestion")

--- Tests a bounded positive exact unit count.
--- @param value any Candidate amount.
--- @return boolean valid Whether it is a supported positive integer.
function Congestion._validUnits(value)
    return type(value) == "number" and value >= 1
        and value <= Limits.bootstrap():get("tokenBucketUnits") and value % 1 == 0
end

--- Tests a bounded finite time value without observing a clock.
--- @param value any Candidate seconds.
--- @return boolean valid Whether the value is finite and nonnegative.
function Congestion._validTime(value)
    return type(value) == "number" and value == value and value >= 0
        and value <= Limits.bootstrap():get("clockSeconds")
end

--- Creates a full-burst rate controller with no implicit clock or feedback.
--- Failed constructor rollback throws the fenced owner for cleanup retry.
--- @param options SyncCongestionOptions Explicit budget, limits and initial observation.
--- @return SyncCongestion controller Open independent controller.
function Congestion:new(options)
    assert(self == Congestion, "invalid_congestion_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_congestion_options")
    for key in next, options do
        assert(key == "budget" or key == "minimumRate" or key == "maximumRate"
            or key == "initialRate" or key == "recoveryStep" or key == "burst"
            or key == "feedbackInterval" or key == "now" or key == "logger", "invalid_congestion_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_congestion_budget")
    local minimum, maximum, initial = options.minimumRate, options.maximumRate, options.initialRate
    assert(Congestion._validUnits(minimum) and Congestion._validUnits(maximum)
        and Congestion._validUnits(initial) and minimum <= initial and initial <= maximum,
        "invalid_congestion_rate")
    assert(Congestion._validUnits(options.recoveryStep) and Congestion._validUnits(options.burst),
        "invalid_congestion_capacity")
    assert(Congestion._validTime(options.feedbackInterval) and options.feedbackInterval > 0
        and Congestion._validTime(options.now), "invalid_congestion_time")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _minimumRate = minimum, _maximumRate = maximum, _rate = initial,
        _recoveryStep = options.recoveryStep, _burst = options.burst, _credit = options.burst,
        _feedbackInterval = options.feedbackInterval, _time = options.now, _closed = false, _retiring = false,
    }, Congestion)
    local admitted = Budget.reserve(options.budget, { items = 1 })
    assert(admitted.ok, "congestion_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "Congestion")
    if not initialized then
        local retired, disposed = pcall(Congestion.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("congestion_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Applies a previously validated nondecreasing observation using the old rate.
--- @param now number Monotonic time in seconds.
--- @return nil
function Congestion:_refill(now)
    local elapsed, missing = now - self._time, self._burst - self._credit
    if elapsed >= missing / self._rate then
        self._credit = self._burst
    else
        self._credit = math.min(self._burst, self._credit + elapsed * self._rate)
    end
    self._time = now
end

--- Advances cached credit once from a caller-owned update observation.
--- @param now any Finite nondecreasing monotonic observation in seconds.
--- @return boolean updated Whether credit was updated.
--- @return string? reason Stable closed, pending or invalid-time refusal.
function Congestion:update(now)
    if self._closed then return false, "congestion_closed" end
    if self._pending then return false, "congestion_send_pending" end
    if not Congestion._validTime(now) or now < self._time then return false, "invalid_congestion_time" end
    self:_refill(now)
    return true
end

--- Reserves the entire datagram cost from cached credit before transport submission.
--- @param bytes any Positive exact datagram byte count no greater than the configured burst.
--- @return boolean reserved Whether the complete cost was reserved.
--- @return string? reason Stable closed, pending, invalid-size or rate-limit refusal.
function Congestion:begin(bytes)
    if self._closed then return false, "congestion_closed" end
    if self._pending then return false, "congestion_send_pending" end
    if not Congestion._validUnits(bytes) or bytes > self._burst then return false, "invalid_congestion_bytes" end
    if bytes > self._credit then return false, "congestion_rate_limited" end
    self._credit = self._credit - bytes
    self._pending = bytes
    return true
end

--- Commits a submitted or submission-uncertain datagram without refunding its cost.
--- @return boolean committed Whether a pending cost was consumed.
--- @return string? reason Stable closed or missing-attempt refusal.
function Congestion:commit()
    if self._closed then return false, "congestion_closed" end
    if not self._pending then return false, "congestion_no_pending_send" end
    self._pending = nil
    return true
end

--- Refunds a pending attempt only when transport submission definitely did not occur.
--- @return boolean canceled Whether pending credit was restored.
--- @return string? reason Stable closed or missing-attempt refusal.
function Congestion:cancel()
    if self._closed then return false, "congestion_closed" end
    if not self._pending then return false, "congestion_no_pending_send" end
    self._credit = math.min(self._burst, self._credit + self._pending)
    self._pending = nil
    return true
end

--- Applies at most one authenticated aggregate feedback observation per configured interval.
--- @param now any Finite nondecreasing monotonic observation in seconds.
--- @param lost any Whether the interval contained independently established packet loss.
--- @param rtt any? Validated nonnegative round-trip sample in seconds; defaults to no sample.
--- @return boolean accepted Whether the complete observation was applied.
--- @return string? reason Stable closed, pending, invalid or too-frequent feedback refusal.
function Congestion:feedback(now, lost, rtt)
    if self._closed then return false, "congestion_closed" end
    if self._pending then return false, "congestion_send_pending" end
    if not Congestion._validTime(now) or now < self._time or type(lost) ~= "boolean"
        or (rtt ~= nil and not Congestion._validTime(rtt)) then return false, "invalid_congestion_feedback" end
    if self._lastFeedback and now - self._lastFeedback < self._feedbackInterval then
        return false, "congestion_feedback_too_soon"
    end
    self:_refill(now)
    local minimumRtt = self._minimumRtt
    local rising = rtt ~= nil and minimumRtt ~= nil and rtt > minimumRtt * 1.5
    if rtt ~= nil and (minimumRtt == nil or rtt < minimumRtt) then self._minimumRtt = rtt end
    if lost or rising then
        self._rate = math.max(self._minimumRate, self._rate / 2)
    elseif rtt ~= nil then
        self._rate = math.min(self._maximumRate, self._rate + self._recoveryStep)
    end
    self._lastFeedback = now
    return true
end

--- Reads cached whole-byte availability and the current rate without advancing time.
--- @return integer? available Cached whole-byte credit, absent after closure.
--- @return number|string rate Current bytes per second or the closed reason.
function Congestion:get()
    if self._closed then return nil, "congestion_closed" end
    return math.floor(self._credit), self._rate
end

--- Fences use and retires diagnostics and accounting without discarding a pending attempt.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason Pending attempt or retryable disposal failure.
function Congestion:dispose()
    if self._retiring then return false, "congestion_in_use" end
    if not self._reservation then return true end
    if not self._closed and self._pending then return false, "congestion_send_pending" end
    self._closed, self._retiring = true, true
    local retired = pcall(Congestion._retire, self)
    self._retiring = false
    if not retired then return false, "congestion_disposal_failed" end
    return true
end

--- Releases only owned diagnostics and accounting.
--- @return nil
function Congestion:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "congestion_reservation_release_failed")
        self._reservation = nil
    end
end

return Congestion
