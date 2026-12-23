--- Tracks connection idle, progress and keep-alive deadlines after an explicit receive drain.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncLivenessOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field now number Initial monotonic observation in seconds.
--- @field idleTimeout number Positive ordinary idle timeout in seconds.
--- @field progressTimeout number Positive uncompensated progress timeout in seconds.
--- @field keepAliveInterval number Positive keep-alive interval in seconds.
--- @field stallThreshold number Positive frame interval above which idle time is compensated.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncLiveness
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _time number Last accepted monotonic observation.
--- @field private _active number Elapsed time excluding compensated local stalls.
--- @field private _lastReceive number Active-time observation of the last accepted packet.
--- @field private _lastProgress number Wall-time observation of the last fresh progress.
--- @field private _progress integer? Greatest fresh progress value observed.
--- @field private _lastSend number Wall-time observation of the last accepted datagram send.
--- @field private _idleTimeout number Ordinary idle timeout in seconds.
--- @field private _progressTimeout number Uncompensated progress timeout in seconds.
--- @field private _keepAliveInterval number Minimum silence before a keep-alive is due.
--- @field private _stallThreshold number Frame interval above which idle time is compensated.
--- @field private _updating boolean Whether the receive-drain phase is active.
--- @field private _timedOut boolean Whether a terminal timeout was reported.
--- @field private _closed boolean Whether use has been fenced for cleanup.
--- @field private _retiring boolean Whether cleanup is in progress.
--- @diagnostic disable-next-line: assign-type-mismatch
local Liveness = Class.define("SyncLiveness")

--- Tests a bounded finite time value without observing a clock.
--- @param value any Candidate seconds.
--- @return boolean valid Whether it is finite, nonnegative and within the clock horizon.
function Liveness._validTime(value)
    return type(value) == "number" and value == value and value >= 0
        and value <= Limits.bootstrap():get("clockSeconds")
end

--- Creates independent liveness state without reading a clock or sending traffic.
--- Failed constructor rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncLivenessOptions Borrowed budget and explicit time bounds.
--- @return SyncLiveness liveness Open tracker.
function Liveness:new(options)
    assert(self == Liveness, "invalid_liveness_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_liveness_options")
    for key in next, options do
        assert(key == "budget" or key == "now" or key == "idleTimeout" or key == "progressTimeout"
            or key == "keepAliveInterval" or key == "stallThreshold" or key == "logger",
            "invalid_liveness_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_liveness_budget")
    assert(Liveness._validTime(options.now), "invalid_liveness_time")
    assert(Liveness._validTime(options.idleTimeout) and options.idleTimeout > 0
        and Liveness._validTime(options.progressTimeout) and options.progressTimeout > 0
        and Liveness._validTime(options.keepAliveInterval) and options.keepAliveInterval > 0
        and Liveness._validTime(options.stallThreshold) and options.stallThreshold > 0,
        "invalid_liveness_interval")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _time = options.now, _active = 0, _lastReceive = 0,
        _lastProgress = options.now, _lastSend = options.now,
        _idleTimeout = options.idleTimeout, _progressTimeout = options.progressTimeout,
        _keepAliveInterval = options.keepAliveInterval, _stallThreshold = options.stallThreshold,
        _updating = false, _timedOut = false, _closed = false, _retiring = false,
    }, Liveness)
    local admitted = Budget.reserve(options.budget, { items = 1 })
    assert(admitted.ok, "liveness_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "Liveness")
    if not initialized then
        local retired, disposed = pcall(Liveness.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("liveness_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Begins one update before draining received datagrams.
--- @param now any Finite nondecreasing monotonic observation in seconds.
--- @return boolean started Whether the receive phase was opened.
--- @return string? reason Closed, timed out, already updating or invalid-time refusal.
function Liveness:beginUpdate(now)
    if self._closed then return false, "liveness_closed" end
    if self._timedOut then return false, "liveness_timed_out" end
    if self._updating then return false, "liveness_update_pending" end
    if not Liveness._validTime(now) or now < self._time then return false, "invalid_liveness_time" end
    local elapsed = now - self._time
    if elapsed <= self._stallThreshold then self._active = self._active + elapsed end
    self._time, self._updating = now, true
    return true
end

--- Records a fully validated packet and optionally independently fresh peer progress.
--- @param progress any? Non-wrapping peer progress counter, or nil when absent.
--- @param fresh any? Whether freshness of the progress evidence was independently established; defaults to false.
--- @return boolean recorded Whether the packet and supplied progress were accepted.
--- @return string? reason Closed, wrong phase or invalid progress evidence.
function Liveness:recordPacket(progress, fresh)
    if self._closed then return false, "liveness_closed" end
    if self._timedOut then return false, "liveness_timed_out" end
    if not self._updating then return false, "liveness_update_not_started" end
    if fresh == nil then fresh = false end
    if type(fresh) ~= "boolean" or (fresh and progress == nil)
        or (progress ~= nil and (type(progress) ~= "number" or progress < 0
            or progress > Limits.bootstrap():get("sequenceValue") or progress % 1 ~= 0)) then
        return false, "invalid_liveness_progress"
    end
    self._lastReceive = self._active
    if fresh and (self._progress == nil or progress > self._progress) then
        self._progress, self._lastProgress = progress, self._time
    end
    return true
end

--- Finishes the update only after the caller confirms its bounded receive drain is complete.
--- @param drained any True only after the caller has reached the intended drain barrier.
--- @return boolean healthy Whether both deadlines remain valid.
--- @return string? reason Incomplete drain, idle timeout, progress timeout or lifecycle refusal.
function Liveness:finishUpdate(drained)
    if self._closed then return false, "liveness_closed" end
    if self._timedOut then return false, "liveness_timed_out" end
    if not self._updating then return false, "liveness_update_not_started" end
    if drained ~= true then return false, "liveness_receive_not_drained" end
    self._updating = false
    if self._active - self._lastReceive >= self._idleTimeout then
        self._timedOut = true
        return false, "idle_timeout"
    end
    if self._time - self._lastProgress >= self._progressTimeout then
        self._timedOut = true
        return false, "progress_timeout"
    end
    return true
end

--- Records a datagram accepted by the transport at the current update observation.
--- @return boolean recorded Whether the send observation was recorded.
--- @return string? reason Closed, timed out or receive drain still pending.
function Liveness:recordSent()
    if self._closed then return false, "liveness_closed" end
    if self._timedOut then return false, "liveness_timed_out" end
    if self._updating then return false, "liveness_update_pending" end
    self._lastSend = self._time
    return true
end

--- Inspects whether a keep-alive is due without observing a clock or sending a packet.
--- @return boolean? due Whether no accepted datagram has been sent for the configured interval.
--- @return string? reason Closed or timed-out tracker.
function Liveness:keepAliveDue()
    if self._closed then return nil, "liveness_closed" end
    if self._timedOut then return nil, "liveness_timed_out" end
    return self._time - self._lastSend >= self._keepAliveInterval
end

--- Reads locally compensated time after the receive-drain and timeout decision.
--- @return number? seconds Nondecreasing active seconds since construction, absent on refusal.
--- @return string? reason Closed, timed out or receive drain pending.
function Liveness:getActiveTime()
    if self._closed then return nil, "liveness_closed" end
    if self._timedOut then return nil, "liveness_timed_out" end
    if self._updating then return nil, "liveness_update_pending" end
    return self._active
end

--- Fences the tracker and retires only its owned logger and accounting.
--- @return boolean disposed Whether cleanup succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function Liveness:dispose()
    if self._retiring then return false, "liveness_in_use" end
    if not self._reservation then return true end
    self._closed, self._retiring = true, true
    local retired = pcall(Liveness._retire, self)
    self._retiring = false
    if not retired then return false, "liveness_disposal_failed" end
    return true
end

--- Releases owned diagnostics and accounting without closing borrowed parents.
--- @return nil
function Liveness:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "liveness_reservation_release_failed")
        self._reservation = nil
    end
end

return Liveness
