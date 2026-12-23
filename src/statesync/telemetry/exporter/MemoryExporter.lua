--- Samples a bounded local memory meter into a finite, explicitly driven history.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local MemoryMeter = require("statesync.telemetry.MemoryMeter")
local limits = Limits.bootstrap()

--- @class SyncMemoryExporterOptions
--- @field budget SyncBudget Borrowed accounting scope with items and bytes.
--- @field meter SyncMemoryMeter Borrowed local aggregate source.
--- @field clock SyncClock Borrowed monotonic source.
--- @field logger SyncLogger? Diagnostic parent; defaults to the budget logger.
--- @field interval number? Seconds between observations; defaults to one.
--- @field maximumFrames integer? Retained frame ceiling; defaults to 60.

--- @class SyncMemoryMetricPageOptions
--- @field after integer? Exclusive local sample cursor; defaults to the retained floor.
--- @field limit integer? Maximum returned frames, at most eight; defaults to eight.

--- @class SyncMemoryMetricPage
--- @field frames SyncMemoryMetricFrame[] Independent retained frame copies.
--- @field cursor integer Exclusive cursor after the returned frames.
--- @field gap boolean Whether the supplied cursor predates evicted frames.

--- @class SyncMemoryMetricFrame
--- @field sequence integer Monotonically increasing local sample id.
--- @field time number Guarded monotonic seconds captured by update.
--- @field series SyncMemoryMetricSnapshot[] Private independent aggregate snapshots.

--- @class SyncMemoryExporter
--- @field protected logger SyncLogger? Dedicated diagnostic owner until cleanup.
--- @field private _meter SyncMemoryMeter? Borrowed source until cleanup.
--- @field private _clock SyncGuardedClock? Owned wrapper over a borrowed clock.
--- @field private _reservation SyncReservation? Owned fixed history reservation.
--- @field private _frames table<integer, SyncMemoryMetricFrame> Fixed-capacity ring.
--- @field private _maximumFrames integer Retained frame ceiling.
--- @field private _interval number Minimum elapsed seconds between captures.
--- @field private _head integer Oldest ring position.
--- @field private _count integer Number of retained frames.
--- @field private _nextSequence integer Next non-reusing sample id.
--- @field private _nextTime number? Next due time, absent before first update.
--- @field private _busy boolean Whether sampling, inspection or cleanup is active.
--- @field private _closing boolean Whether cleanup has fenced sampling and inspection.
--- @field private _disposed boolean Whether retirement succeeded.
--- @field private _fault string? Safe latched source or clock failure.
--- @field private _driver table? Exact exclusive update owner; absent when unclaimed.
--- @field private _done SyncResult Shared retirement outcome.
--- @field private _captured SyncResult Shared sample outcome.
--- @field private _waiting SyncResult Shared not-yet-due outcome.
--- @field private _inUse SyncResult Shared reentrancy refusal.
--- @field private _closed SyncResult Shared retired-owner refusal.
--- @field private _cleanup SyncResult Shared retained diagnostic cleanup failure.
--- @field private _options SyncResult Shared malformed page options refusal.
--- @field private _cursor SyncResult Shared invalid page cursor refusal.
--- @field private _pageLimit SyncResult Shared invalid page size refusal.
--- @field private _readFailed SyncResult Shared inspection failure.
--- @diagnostic disable-next-line: assign-type-mismatch
local MemoryExporter = Class.define("SyncMemoryExporter")
MemoryExporter._done = Result.success()
MemoryExporter._captured = Result.success("captured")
MemoryExporter._waiting = Result.success("waiting")
MemoryExporter._inUse = Result.failure("metric_exporter_in_use")
MemoryExporter._closed = Result.failure("metric_exporter_closed")
MemoryExporter._cleanup = Result.failure("metric_exporter_disposal_failed")
MemoryExporter._options = Result.failure("invalid_metric_history_options")
MemoryExporter._cursor = Result.failure("invalid_metric_history_cursor")
MemoryExporter._pageLimit = Result.failure("invalid_metric_history_page_limit")
MemoryExporter._readFailed = Result.failure("metric_history_read_failed")
MemoryExporter._driverMismatch = Result.failure("metric_exporter_driver_mismatch")
MemoryExporter._driverClaimed = Result.failure("metric_exporter_driver_claimed")
MemoryExporter._invalidDriver = Result.failure("invalid_metric_exporter_driver")

--- Reserves all retained frames plus one replacement before acquiring diagnostics.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncMemoryExporterOptions Budget, meter, clock and optional history limits.
--- @return SyncMemoryExporter exporter Open local inspection owner, not yet sampled.
function MemoryExporter:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_metric_exporter_options")
    for key in next, options do
        assert(key == "budget" or key == "meter" or key == "clock" or key == "logger"
            or key == "interval" or key == "maximumFrames", "invalid_metric_exporter_option")
    end
    local budget, meter, source = options.budget, options.meter, options.clock
    assert(Class.isInstance(budget, Budget), "invalid_metric_exporter_budget")
    assert(Class.isInstance(meter, MemoryMeter) and not meter._closing, "invalid_metric_exporter_meter")
    Clock.validate(source)
    local maximumFrames, interval = options.maximumFrames, options.interval
    if maximumFrames == nil then maximumFrames = 60 end
    if interval == nil then interval = 1 end
    assert(MemoryMeter._validLimit(maximumFrames, limits:get("metricHistoryFrames")), "invalid_metric_history_limit")
    assert(type(interval) == "number" and interval > 0 and interval <= limits:get("clockSeconds")
        and interval == interval, "invalid_metric_history_interval")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _meter = meter, _maximumFrames = maximumFrames, _interval = interval, _frames = {},
        _head = 1, _count = 0, _nextSequence = 1, _busy = false, _closing = false, _disposed = false,
    }, self)
    assert(Class.isInstance(owner, MemoryExporter), "invalid_metric_exporter_class")
    local perSeries = limits:get("metricNameBytes") + limits:get("metricUnitBytes")
        + limits:get("metricDescriptionBytes") + limits:get("metricAttributes")
        * (limits:get("metricNameBytes") + limits:get("metricAttributeBytes")) + 64
        + 8 * (2 * limits:get("metricHistogramBoundaries") + 1)
    local admission = budget:reserve({
        items = 1 + (maximumFrames + 1) * (meter._maximumSeries + 1),
        bytes = (maximumFrames + 1) * meter._maximumSeries * perSeries,
    })
    assert(admission.ok, "metric_exporter_capacity_unavailable")
    owner._reservation = admission.value
    local initialized = pcall(MemoryExporter._initialize, owner, source, parent)
    if not initialized then
        owner._closing, owner._busy = true, true
        local retired = pcall(MemoryExporter._retire, owner)
        owner._busy = false
        if not retired then error(owner, 0) end
        error("metric_exporter_initialization_failed", 2)
    end
    return owner
end

--- Creates owned diagnostics and a guarded wrapper without sampling the borrowed clock.
--- @param source SyncClock Borrowed validated clock.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function MemoryExporter:_initialize(source, parent)
    self.logger = LoggerFactory.derive(parent, "MemoryExporter")
    self._clock = GuardedClock:new({ source = source, logger = self.logger })
end

--- Claims exclusive update ownership by exact caller identity.
--- @param driver table Opaque caller-owned identity.
--- @return SyncResult result Claim success or explicit lifecycle/ownership refusal.
function MemoryExporter:claimDriver(driver)
    if self._closing then return MemoryExporter._closed end
    if self._busy then return MemoryExporter._inUse end
    if type(driver) ~= "table" then return MemoryExporter._invalidDriver end
    if self._driver and not rawequal(self._driver, driver) then return MemoryExporter._driverClaimed end
    self._driver = driver
    return MemoryExporter._done
end

--- Releases an idle exact driver without closing the exporter or its borrowed meter.
--- @param driver table Exact current driver identity.
--- @return SyncResult result Successful release or explicit lifecycle/ownership refusal.
function MemoryExporter:releaseDriver(driver)
    if self._closing then return MemoryExporter._closed end
    if self._busy then return MemoryExporter._inUse end
    if not self._driver or not rawequal(self._driver, driver) then return MemoryExporter._driverMismatch end
    self._driver = nil
    return MemoryExporter._done
end

--- Captures at most one frame, skipping elapsed intervals rather than replaying them.
--- @param force boolean Whether to capture before the normal interval elapses.
--- @return SyncResult result Captured, not due or explicit source/time/counter failure.
function MemoryExporter:_update(force)
    if self._fault then return Result.failure(self._fault) end
    local now, reason = self._clock:now()
    if now == nil then
        self._fault = reason
        return Result.failure(reason)
    end
    if not force and self._nextTime and now < self._nextTime then return MemoryExporter._waiting end
    if self._nextSequence > limits:get("sequenceValue") then return Result.failure("metric_history_exhausted") end
    local nextTime = now + self._interval
    if nextTime <= now or nextTime > limits:get("clockSeconds") then
        return Result.failure("metric_history_time_exhausted")
    end
    local snapshot = MemoryMeter.snapshot(self._meter)
    if not snapshot.ok then
        if snapshot.error == "meter_closed" then
            self._fault = "metric_source_unavailable"
            return Result.failure(self._fault)
        end
        return snapshot
    end
    local frame = { sequence = self._nextSequence, time = now, series = snapshot.value }
    if self._count == self._maximumFrames then
        self._frames[self._head] = frame
        self._head = self._head % self._maximumFrames + 1
    else
        local position = (self._head + self._count - 1) % self._maximumFrames + 1
        self._frames[position] = frame
        self._count = self._count + 1
    end
    self._nextSequence = self._nextSequence + 1
    self._nextTime = nextTime
    return MemoryExporter._captured
end

--- Performs one exclusively driven periodic or immediate sampling attempt.
--- @param driver table? Exact claimed identity, or nil when unclaimed.
--- @param force boolean Whether to capture before the next periodic deadline.
--- @return SyncResult result Captured, waiting, unavailable or explicit failure.
function MemoryExporter:_drive(driver, force)
    if self._closing then return MemoryExporter._closed end
    if self._busy then return MemoryExporter._inUse end
    if self._driver ~= nil then
        if not rawequal(self._driver, driver) then return MemoryExporter._driverMismatch end
    elseif driver ~= nil then
        return MemoryExporter._driverMismatch
    end
    self._busy = true
    local ok, result = pcall(MemoryExporter._update, self, force)
    self._busy = false
    if not ok then
        self._fault = "metric_exporter_update_failed"
        return Result.failure(self._fault)
    end
    return result
end

--- Samples at most once when the periodic interval is due.
--- @param driver table? Exact claimed identity, or nil when unclaimed.
--- @return SyncResult result Captured, waiting, unavailable or explicit failure.
function MemoryExporter:update(driver)
    return MemoryExporter._drive(self, driver, false)
end

--- Captures one immediate snapshot and schedules the next periodic interval from its time.
--- @param driver table? Exact claimed identity, or nil when unclaimed.
--- @return SyncResult result Captured or explicit source, time, ownership or capacity failure.
function MemoryExporter:captureNow(driver)
    return MemoryExporter._drive(self, driver, true)
end

--- Copies a retained frame and its bounded label maps without exposing internal history.
--- @param frame SyncMemoryMetricFrame Private retained sample.
--- @return SyncMemoryMetricFrame copy Independent caller-owned sample.
function MemoryExporter._copyFrame(frame)
    local series = {}
    for index, value in ipairs(frame.series) do
        local attributes = {}
        for key, label in next, value.attributes do attributes[key] = label end
        series[index] = {
            name = value.name, kind = value.kind, unit = value.unit, description = value.description,
            attributes = attributes, value = value.value, count = value.count, sum = value.sum,
            minimum = value.minimum, maximum = value.maximum,
            boundaries = MemoryMeter._copyArray(value.boundaries),
            bucketCounts = MemoryMeter._copyArray(value.bucketCounts),
        }
    end
    return { sequence = frame.sequence, time = frame.time, series = series }
end

--- Captures a page of at most eight retained frames after a local exclusive cursor.
--- @param options SyncMemoryMetricPageOptions? Plain page options; defaults to retained floor and eight frames.
--- @return SyncResult result Caller-owned page or explicit validation/lifecycle failure.
function MemoryExporter:readPage(options)
    if self._closing then return MemoryExporter._closed end
    if self._busy then return MemoryExporter._inUse end
    if options == nil then options = {} end
    if type(options) ~= "table" or getmetatable(options) ~= nil then return MemoryExporter._options end
    for key in next, options do
        if key ~= "after" and key ~= "limit" then return MemoryExporter._options end
    end
    local after, maximum = options.after, options.limit
    if maximum == nil then maximum = 8 end
    if not MemoryMeter._validLimit(maximum, 8) then return MemoryExporter._pageLimit end
    if after ~= nil then
        if type(after) ~= "number" or after < 0 or after >= self._nextSequence
            or after % 1 ~= 0 then return MemoryExporter._cursor end
    end
    self._busy = true
    local ok, page = pcall(MemoryExporter._readPage, self, after, maximum)
    self._busy = false
    if not ok then return MemoryExporter._readFailed end
    return Result.success(page)
end

--- Copies one bounded oldest-first page while excluding mutation and nested inspection.
--- @param after integer? Exclusive cursor; nil starts at the retained floor.
--- @param maximum integer Maximum number of returned frames.
--- @return SyncMemoryMetricPage page Independent frames and local retention evidence.
function MemoryExporter:_readPage(after, maximum)
    local oldest = self._count > 0 and self._frames[self._head].sequence or self._nextSequence
    local cursor = after == nil and oldest - 1 or after
    local gap = after ~= nil and after < oldest - 1
    local frames = {}
    for offset = 0, self._count - 1 do
        local position = (self._head + offset - 1) % self._maximumFrames + 1
        local frame = self._frames[position]
        if frame.sequence > cursor then
            frames[#frames + 1] = MemoryExporter._copyFrame(frame)
            cursor = frame.sequence
            if #frames == maximum then break end
        end
    end
    return { frames = frames, cursor = cursor, gap = gap }
end

--- Reports cached local history and fault state without reading the clock.
--- @return table status Independent passive scalar status.
function MemoryExporter:status()
    local oldest = self._count > 0 and self._frames[self._head].sequence or nil
    return {
        state = self._disposed and "disposed" or (self._closing and "closing" or "open"),
        frames = self._count, oldest = oldest, newest = self._nextSequence - 1,
        maximumFrames = self._maximumFrames, interval = self._interval,
        nextTime = self._nextTime, fault = self._fault, driverClaimed = self._driver ~= nil,
    }
end

--- Releases retained frames, owned clock and diagnostics before accounting.
--- @return nil
function MemoryExporter:_retire()
    self._frames, self._count = {}, 0
    if self._clock then self._clock:dispose(); self._clock = nil end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "metric_exporter_reservation_release_failed")
    end
    self._reservation, self._meter, self._disposed = nil, nil, true
end

--- Fences sampling and retains unsuccessful cleanup for explicit retry.
--- @return SyncResult result Success or retained/reentrant cleanup refusal.
function MemoryExporter:dispose()
    if self._disposed then return MemoryExporter._done end
    if self._busy then return MemoryExporter._inUse end
    if self._driver then return MemoryExporter._driverClaimed end
    self._closing, self._busy = true, true
    local retired = pcall(MemoryExporter._retire, self)
    self._busy = false
    if not retired then return MemoryExporter._cleanup end
    return MemoryExporter._done
end

return MemoryExporter
