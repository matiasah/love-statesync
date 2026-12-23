--- Provides a bounded caller-driven host with explicitly selected local scoped signals.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local GuardedClock = require("statesync.core.GuardedClock")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local NoopLogger = require("statesync.core.NoopLogger")
local Result = require("statesync.core.Result")
local Logging = require("statesync.telemetry.logging.Logging")
local NoopMeter = require("statesync.telemetry.NoopMeter")
local NoopTracer = require("statesync.telemetry.NoopTracer")
local limits = Limits.bootstrap()

--- @class SyncTelemetryMetricSelection
--- @field mode "disabled"|"memory" Explicit metric provider selection.
--- @field provider SyncNoopMeter|SyncMemoryMeter Concrete class selected without caller callbacks.
--- @field maximumInstruments integer? Per-meter declaration ceiling, for memory only.
--- @field maximumSeries integer? Per-meter series ceiling, for memory only.

--- @class SyncTelemetryTraceSelection
--- @field mode "disabled"|"memory" Explicit trace provider selection.
--- @field provider SyncNoopTracer|SyncMemoryTracer Concrete class selected without caller callbacks.
--- @field clock SyncClock? Borrowed source for memory scopes.
--- @field maximumActiveSpans integer? Per-tracer active span ceiling, for memory only.
--- @field maximumFinishedSpans integer? Per-tracer retained frame ceiling, for memory only.

--- @class SyncTelemetryMetricOptions
--- @field mode "disabled"|"memory" Explicit signal provider.
--- @field maximumInstruments integer? Memory declaration limit; defaults to 32.
--- @field maximumSeries integer? Memory series limit; defaults to 128.

--- @class SyncTelemetryTraceOptions
--- @field mode "disabled"|"memory" Explicit signal provider.
--- @field clock SyncClock? Required borrowed clock for memory, forbidden for disabled.
--- @field maximumActiveSpans integer? Memory active limit; defaults to 16.
--- @field maximumFinishedSpans integer? Memory retained limit; defaults to 128.

--- @class SyncTelemetryLoggingOptions
--- @field capture SyncLogCapture Borrowed routed capture.
--- @field pump SyncLogRoutePump Borrowed pump claiming every capture route.

--- @class SyncTelemetryLoggingSelection
--- @field capture SyncLogCapture Borrowed routed capture.
--- @field pump SyncLogRoutePump Borrowed all-route pump.
--- @field captureClass SyncLogCapture Concrete capture class.
--- @field pumpClass SyncLogRoutePump Concrete pump class.

--- @class SyncTelemetryMetricExportSelection
--- @field exporter SyncMemoryExporter Borrowed single-meter history exporter.
--- @field exporterClass SyncMemoryExporter Exact exporter class.
--- @field meter SyncMemoryMeter Borrowed local aggregate source.
--- @field meterClass SyncMemoryMeter Exact meter class.
--- @field clock SyncGuardedClock Exact exporter-owned clock wrapper.
--- @field clockSource SyncClock Borrowed source behind that wrapper.

--- @class SyncTelemetrySignalFlushReceipt
--- @field metricIndex integer One-based selected exporter index.
--- @field metricSequence integer Local history sequence captured before log admission.
--- @field logAdmission SyncResult Exact log-barrier admission, including any retained handle.

--- @class SyncTelemetryAllSignalsReceipt
--- @field metricSequences integer[] Captured history sequences in exporter order.
--- @field logAdmission SyncResult? Exact log-barrier admission after all captures, absent on capture failure.
--- @field failedIndex integer? First failed metric capture, absent when all captures succeeded.
--- @field captureFailure SyncResult? Failed metric capture, absent when all captures succeeded.

--- @class SyncTelemetryJob
--- @field kind "start"|"flush"|"stop" Requested lifecycle operation.
--- @field expectedId integer Exact completion ID reserved for interrupted admission recovery.
--- @field handle SyncHandle? Caller-owned completion handle.
--- @field admissionState SyncResultState Private preallocated uncertain-admission envelope.
--- @field admissionFailure SyncResult Failure carrying an admitted handle when needed.
--- @field admissionUnknown boolean? Whether admission was interrupted after creating the handle.
--- @field result SyncResult? Latched decision retained until completion publication.
--- @field delegated boolean? Whether the pump owns completion publication.

--- @class SyncTelemetryOptions
--- @field budget SyncBudget Borrowed resource scope, which must outlive the host and its scoped meters and tracers.
--- @field completions SyncCompletionQueue Borrowed exact completion owner, dispatched independently by its owner.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget's logger.
--- @field metrics SyncTelemetryMetricOptions? Fixed metrics selection; defaults to disabled.
--- @field tracing SyncTelemetryTraceOptions? Fixed tracing selection; defaults to disabled.
--- @field logging SyncTelemetryLoggingOptions? Borrowed active capture and all-route pump; defaults to disabled.
--- @field metricExporter SyncMemoryExporter? Borrowed local single-meter exporter; defaults to disabled.
--- @field metricExporters SyncMemoryExporter[]? Bounded ordered borrowed exporters; mutually exclusive with metricExporter.

--- @class SyncTelemetryStatus
--- @field state "constructed"|"running"|"stopping"|"stopped"|"disposed" Current host state.
--- @field busy boolean Whether a guarded host operation is executing.
--- @field pending boolean Whether a lifecycle handle still awaits publication.
--- @field driverClaimed boolean Whether an exact lifecycle identity is currently retained.
--- @field format SyncLogFormatInfo? Frozen metadata, absent after incomplete initialization.
--- @field metrics "disabled"|"memory" Fixed metrics selection.
--- @field tracing "disabled"|"memory" Fixed tracing selection.
--- @field logging "disabled"|"capture" Fixed logging selection.
--- @field metricExport "disabled"|"memory" Fixed local metric-export selection.
--- @field metricExportCount integer Number of selected local exporters.

--- @class SyncTelemetry
--- @field protected logger SyncLogger? Owned diagnostic child, absent after retirement.
--- @field private _budget SyncBudget? Borrowed accounting scope.
--- @field private _completions SyncCompletionQueue? Borrowed completion owner.
--- @field private _capacity SyncReservation? Owned bounded host and operation slots.
--- @field private _format SyncLogFormatInfo? Frozen metadata, absent during failed initialization.
--- @field private _metrics SyncTelemetryMetricSelection Fixed scoped meter selection.
--- @field private _tracing SyncTelemetryTraceSelection Fixed scoped tracer selection and borrowed clock.
--- @field private _logging SyncTelemetryLoggingSelection? Borrowed capture and pump with exclusive lifecycle claims.
--- @field private _loggingMode "disabled"|"capture" Construction-fixed passive logging selection.
--- @field private _logIdentity table? Private exact identity for borrowed logging lifecycle claims.
--- @field private _metricExports table<integer, SyncTelemetryMetricExportSelection|false> Ordered borrowed exporters and sources.
--- @field private _metricCount integer Fixed number of selected exporters.
--- @field private _metricCursor integer Next exporter selected by round-robin update.
--- @field private _metricExportMode "disabled"|"memory" Fixed local metric-export selection.
--- @field private _metricIdentity table? Private identity protecting exporter and source lifetimes.
--- @field private _driver table? Exact exclusive lifecycle driver identity.
--- @field private _job SyncTelemetryJob? Single pending lifecycle publication.
--- @field private _state "constructed"|"running"|"stopping"|"stopped"|"disposed" Host state.
--- @field private _busy boolean Reentrancy guard.
--- @field private _retiring boolean Whether retryable retirement has fenced new driver claims.
--- @field private _results table<string, SyncResult> Shared finite outcomes.
--- @diagnostic disable-next-line: assign-type-mismatch
local Telemetry = Class.define("SyncTelemetry")
Telemetry._results = {
    done = Result.success(), busy = Result.failure("telemetry_in_use"),
    closed = Result.failure("telemetry_closed"), driver = Result.failure("telemetry_driver_mismatch"),
    driverClaimed = Result.failure("telemetry_driver_claimed"),
    invalidDriver = Result.failure("invalid_telemetry_driver"),
    state = Result.failure("telemetry_invalid_state"),
    options = Result.failure("unsupported_telemetry_options"),
    admission = Result.failure("telemetry_admission_failed"),
    uncertain = Result.failure("telemetry_admission_unknown"),
    cancelled = Result.failure("telemetry_cancelled"),
    publication = Result.failure("telemetry_publication_failed"),
    cleanup = Result.failure("telemetry_disposal_failed"),
    logAdmission = Result.failure("telemetry_log_admission_failed"),
    logPump = Result.failure("telemetry_log_pump_failed"),
    metricExporter = Result.failure("telemetry_metric_export_failed"),
    metricUnavailable = Result.failure("telemetry_metric_export_unavailable"),
    metricIndex = Result.failure("invalid_telemetry_metric_export_index"),
    signalUnavailable = Result.failure("telemetry_signal_flush_unavailable"),
}

--- Validates a concrete local exporter and its source in the host's exact budget domain.
--- @param exporter SyncMemoryExporter? Borrowed local exporter, or nil when disabled.
--- @param budget SyncBudget Exact host accounting owner.
--- @param identity table? Existing host claim identity during post-claim revalidation.
--- @return SyncTelemetryMetricExportSelection? selection Copied borrowed owners, absent when disabled.
function Telemetry._captureMetricExport(exporter, budget, identity)
    if exporter == nil then return nil end
    local Exporter = require("statesync.telemetry.exporter.MemoryExporter")
    local Meter = require("statesync.telemetry.MemoryMeter")
    assert(getmetatable(exporter) == Exporter and getmetatable(exporter._meter) == Meter,
        "invalid_telemetry_metric_exporter")
    local meter = exporter._meter
    assert(exporter._reservation and rawequal(exporter._reservation._owner, budget)
        and meter._reservation and rawequal(meter._reservation._owner, budget),
        "invalid_telemetry_metric_export_scope")
    assert(not exporter._closing and not exporter._disposed and not exporter._busy and not exporter._fault
        and getmetatable(exporter._clock) == GuardedClock and not exporter._clock._closing
        and not exporter._clock._fault and not meter._closing
        and not meter._disposed and not meter._busy, "invalid_telemetry_metric_export_state")
    Clock.validate(exporter._clock._source)
    assert((not exporter._driver or rawequal(exporter._driver, identity))
        and (not meter._lifecycle or rawequal(meter._lifecycle, identity)),
        "invalid_telemetry_metric_export_claim")
    return {
        exporter = exporter, exporterClass = Exporter, meter = meter, meterClass = Meter,
        clock = exporter._clock, clockSource = exporter._clock._source,
    }
end

--- Copies a bounded ordered exporter selection and rejects duplicate sources or exporters.
--- @param single SyncMemoryExporter? Optional legacy single exporter.
--- @param multiple SyncMemoryExporter[]? Optional dense nonempty ordered exporter list.
--- @param budget SyncBudget Exact host accounting owner.
--- @return SyncTelemetryMetricExportSelection[] selections Validated independent selection array.
function Telemetry._captureMetricExports(single, multiple, budget)
    assert(single == nil or multiple == nil, "invalid_telemetry_metric_exporters")
    if single ~= nil then return { Telemetry._captureMetricExport(single, budget) } end
    if multiple == nil then return {} end
    assert(type(multiple) == "table" and getmetatable(multiple) == nil,
        "invalid_telemetry_metric_exporters")
    local count = #multiple
    assert(type(count) == "number" and count >= 1 and count <= limits:get("telemetryMetricExporters"),
        "invalid_telemetry_metric_exporters")
    for key in next, multiple do
        assert(type(key) == "number" and key >= 1 and key <= count and key % 1 == 0,
            "invalid_telemetry_metric_exporters")
    end
    local selections = {}
    for index = 1, count do
        assert(multiple[index] ~= nil, "invalid_telemetry_metric_exporters")
        local selected = Telemetry._captureMetricExport(multiple[index], budget)
        for previous = 1, index - 1 do
            assert(not rawequal(selected.exporter, selections[previous].exporter)
                and not rawequal(selected.meter, selections[previous].meter),
                "duplicate_telemetry_metric_exporter")
        end
        selections[index] = selected
    end
    return selections
end

--- Validates one complete routed capture/pump pair without acquiring ownership.
--- @param options SyncTelemetryLoggingOptions? Active logging selection; defaults to disabled.
--- @param budget SyncBudget Exact borrowed accounting owner.
--- @param completions SyncCompletionQueue Exact borrowed completion owner.
--- @return SyncTelemetryLoggingSelection? selection Copied borrowed capabilities, absent when disabled.
function Telemetry._captureLogging(options, budget, completions)
    if options == nil then return nil end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_telemetry_logging")
    for key in next, options do
        assert(key == "capture" or key == "pump", "invalid_telemetry_logging")
    end
    local Capture = require("statesync.telemetry.logging.LogCapture")
    local Pump = require("statesync.telemetry.logging.LogRoutePump")
    local Fanout = require("statesync.telemetry.logging.LogFanout")
    local capture, pump = options.capture, options.pump
    assert(getmetatable(capture) == Capture and getmetatable(pump) == Pump,
        "invalid_telemetry_logging")
    assert(capture._budget == budget and capture._fanout ~= nil
        and capture._fanout == pump._fanout and pump._completions == completions
        and pump._source ~= nil and pump._source == capture._source,
        "invalid_telemetry_logging_scope")
    assert(not capture._disposed and not capture._closing and not pump._disposed
        and not pump._closing and not pump._stopping and not pump._retiring
        and not capture._fanout._closing and pump._clock and not pump._clock._fault,
        "invalid_telemetry_logging_state")
    local eligible = Fanout._checkFence(pump._fanout, pump._consumer)
    assert(Class.isInstance(eligible, Result) and eligible.ok, "invalid_telemetry_logging_routes")
    for _, entry in ipairs(pump._routes) do
        assert(getmetatable(entry.adapter._completions) == Completions
            and getmetatable(entry.adapter._clock) == GuardedClock
            and rawequal(entry.adapter._clock._source, pump._source),
            "invalid_telemetry_logging_clock")
        assert(not entry.fault and not entry.disabled and not entry.uncertain
            and entry.adapter._state == "running" and not entry.adapter._busy
            and not entry.adapter._fault and not entry.adapter._clock._fault
            and not entry.adapter._write and not entry.adapter._control
            and rawequal(entry.adapter._consumer, pump._consumer),
            "invalid_telemetry_logging_state")
    end
    return { capture = capture, pump = pump, captureClass = Capture, pumpClass = Pump }
end

--- Captures validated signal selections without retaining the caller's option tables.
--- @param metrics SyncTelemetryMetricOptions? Metric profile; defaults to disabled.
--- @param tracing SyncTelemetryTraceOptions? Trace profile; defaults to disabled.
--- @return SyncTelemetryMetricSelection metric Captured metric selection.
--- @return SyncTelemetryTraceSelection trace Captured trace selection.
function Telemetry._captureSignals(metrics, tracing)
    if metrics == nil then metrics = { mode = "disabled" } end
    assert(type(metrics) == "table" and getmetatable(metrics) == nil, "invalid_telemetry_metrics")
    for key in next, metrics do
        assert(key == "mode" or key == "maximumInstruments" or key == "maximumSeries",
            "invalid_telemetry_metrics")
    end
    local metric = { mode = metrics.mode }
    if metric.mode == "disabled" then
        assert(metrics.maximumInstruments == nil and metrics.maximumSeries == nil, "invalid_telemetry_metrics")
        metric.provider = NoopMeter
    else
        assert(metric.mode == "memory", "unsupported_telemetry_metrics")
        local provider = require("statesync.telemetry.MemoryMeter")
        local instruments, series = metrics.maximumInstruments, metrics.maximumSeries
        if instruments == nil then instruments = 32 end
        if series == nil then series = 128 end
        assert(provider._validLimit(instruments, limits:get("metricInstruments"))
            and provider._validLimit(series, limits:get("metricSeries")) and instruments <= series,
            "invalid_telemetry_metrics")
        metric.provider, metric.maximumInstruments, metric.maximumSeries = provider, instruments, series
    end
    if tracing == nil then tracing = { mode = "disabled" } end
    assert(type(tracing) == "table" and getmetatable(tracing) == nil, "invalid_telemetry_tracing")
    for key in next, tracing do
        assert(key == "mode" or key == "clock" or key == "maximumActiveSpans"
            or key == "maximumFinishedSpans", "invalid_telemetry_tracing")
    end
    local trace = { mode = tracing.mode }
    if trace.mode == "disabled" then
        assert(tracing.clock == nil and tracing.maximumActiveSpans == nil
            and tracing.maximumFinishedSpans == nil, "invalid_telemetry_tracing")
        trace.provider = NoopTracer
    else
        assert(trace.mode == "memory", "unsupported_telemetry_tracing")
        local provider = require("statesync.telemetry.MemoryTracer")
        local active, finished = tracing.maximumActiveSpans, tracing.maximumFinishedSpans
        if active == nil then active = 16 end
        if finished == nil then finished = 128 end
        assert(provider._validLimit(active, limits:get("traceActiveSpans"))
            and provider._validLimit(finished, limits:get("traceHistorySpans")), "invalid_telemetry_tracing")
        trace.provider, trace.clock = provider, Clock.validate(tracing.clock)
        trace.maximumActiveSpans, trace.maximumFinishedSpans = active, finished
    end
    return metric, trace
end

--- Constructs one fixed-profile host and freezes the library-copy format selection.
--- A failed rollback throws the fenced owner for explicit disposal retry.
--- @param options SyncTelemetryOptions Borrowed owners and optional diagnostics.
--- @return SyncTelemetry telemetry Constructed, not yet started host.
function Telemetry:new(options)
    assert(self == Telemetry, "invalid_telemetry_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_telemetry_options")
    for key in next, options do
        assert(key == "budget" or key == "completions" or key == "logger"
            or key == "metrics" or key == "tracing" or key == "logging"
            or key == "metricExporter" or key == "metricExporters", "unsupported_telemetry_option")
    end
    local budget, completions = options.budget, options.completions
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_telemetry_budget")
    assert(getmetatable(completions) == Completions and completions._budget == budget
        and not completions._closing, "invalid_telemetry_completions")
    local parent = options.logger or budget.logger
    Logger.validate(parent)
    local metrics, tracing = Telemetry._captureSignals(options.metrics, options.tracing)
    local logging = Telemetry._captureLogging(options.logging, budget, completions)
    local metricExports = Telemetry._captureMetricExports(options.metricExporter, options.metricExporters, budget)
    local metricCount = #metricExports
    local owner = setmetatable({
        _budget = budget, _completions = completions, _state = "constructed", _busy = false, _retiring = false,
        _metrics = metrics, _tracing = tracing, _logging = logging,
        _loggingMode = logging and "capture" or "disabled", _logIdentity = logging and {} or nil,
        _metricExports = metricExports, _metricCount = metricCount, _metricCursor = 1,
        _metricExportMode = metricCount > 0 and "memory" or "disabled",
        _metricIdentity = metricCount > 0 and {} or nil,
    }, Telemetry)
    local reserved = budget:reserve({ items = 2 + (logging and 2 or 0) + metricCount * 2 })
    assert(reserved.ok, "telemetry_capacity_unavailable")
    owner._capacity = reserved.value
    local ok = pcall(Telemetry._initialize, owner, parent)
    if not ok then
        owner._state = "stopped"
        local retired = owner:dispose()
        if not retired.ok then error(owner, 0) end
        error("telemetry_initialization_failed", 2)
    end
    return owner
end

--- Acquires diagnostics before irreversibly selecting the shared library format.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function Telemetry:_initialize(parent)
    self.logger = LoggerFactory.derive(parent, "Telemetry")
    if self._logging then
        local logging = self._logging
        local identity = self._logIdentity
        local claimed = logging.captureClass.claimLifecycle(logging.capture, identity)
        assert(Class.isInstance(claimed, Result) and claimed.ok
            and rawequal(logging.capture._lifecycle, identity), "telemetry_capture_claim_failed")
        claimed = logging.pumpClass.claimDriver(logging.pump, identity)
        assert(Class.isInstance(claimed, Result) and claimed.ok
            and rawequal(logging.pump._driver, identity), "telemetry_pump_claim_failed")
        Telemetry._captureLogging({ capture = logging.capture, pump = logging.pump },
            self._budget, self._completions)
        assert(rawequal(logging.capture._lifecycle, identity) and rawequal(logging.pump._driver, identity),
            "telemetry_logging_claim_lost")
    end
    for index = 1, self._metricCount do
        local selected, identity = self._metricExports[index], self._metricIdentity
        local claimed = selected.meterClass.claimLifecycle(selected.meter, identity)
        assert(Class.isInstance(claimed, Result) and claimed.ok
            and rawequal(selected.meter._lifecycle, identity), "telemetry_metric_source_claim_failed")
        claimed = selected.exporterClass.claimDriver(selected.exporter, identity)
        assert(Class.isInstance(claimed, Result) and claimed.ok
            and rawequal(selected.exporter._driver, identity), "telemetry_metric_export_claim_failed")
    end
    for index = 1, self._metricCount do
        local selected, identity = self._metricExports[index], self._metricIdentity
        local checked = Telemetry._captureMetricExport(selected.exporter, self._budget, identity)
        assert(rawequal(checked.meter, selected.meter) and rawequal(checked.clock, selected.clock)
            and rawequal(checked.clockSource, selected.clockSource), "telemetry_metric_source_changed")
        assert(rawequal(selected.meter._lifecycle, identity) and rawequal(selected.exporter._driver, identity),
            "telemetry_metric_claim_lost")
    end
    if self._logging and self._metricCount > 0 then
        local selected = self._logging
        Telemetry._captureLogging({ capture = selected.capture, pump = selected.pump },
            self._budget, self._completions)
        assert(rawequal(selected.capture._lifecycle, self._logIdentity)
            and rawequal(selected.pump._driver, self._logIdentity), "telemetry_logging_claim_lost")
    end
    self._format = Logging:_freeze()
end

--- Claims the sole lifecycle driver by exact identity.
--- @param driver table Opaque caller-owned identity, retained until release.
--- @return SyncResult result Claim success or explicit refusal.
function Telemetry:claimDriver(driver)
    if self._state == "disposed" or self._retiring then return Telemetry._results.closed end
    if self._busy then return Telemetry._results.busy end
    if type(driver) ~= "table" then return Telemetry._results.invalidDriver end
    if self._driver and not rawequal(self._driver, driver) then return Telemetry._results.driverClaimed end
    self._driver = driver
    return Telemetry._results.done
end

--- Releases an idle driver's exact identity without closing borrowed owners.
--- @param driver table Exact current driver identity.
--- @return SyncResult result Release success or retained-operation refusal.
function Telemetry:releaseDriver(driver)
    if self._state == "disposed" then return Telemetry._results.closed end
    if self._busy or self._job then return Telemetry._results.busy end
    if not self._driver or not rawequal(self._driver, driver) then return Telemetry._results.driver end
    if self._logging and not self._logging.pumpClass._driverIdle(self._logging.pump) then
        return Telemetry._results.busy
    end
    self._driver = nil
    return Telemetry._results.done
end

--- Creates a bounded single operation slot before completion admission.
--- @param kind "start"|"flush"|"stop" Lifecycle request.
--- @return SyncResult result Caller-owned handle or explicit admission refusal.
function Telemetry:_admit(kind)
    local state = { ok = false, error = "telemetry_admission_unknown", value = false }
    local job = {
        kind = kind, expectedId = self._completions._nextId,
        admissionState = state, admissionFailure = Result._create(state),
    }
    self._job = job
    local admitted = Completions.createHandle(self._completions)
    local candidate = self._completions._handles[job.expectedId]
    if not Class.isInstance(admitted, Result) or not admitted.ok
        or not candidate or not rawequal(admitted.value, candidate) then
        if candidate then
            job.handle, job.admissionUnknown, state.value = candidate, true, candidate
            return job.admissionFailure
        end
        self._job = nil
        if Class.isInstance(admitted, Result) and not admitted.ok then return admitted end
        return Telemetry._results.admission
    end
    job.handle = candidate
    if kind == "stop" then self._state = "stopping" end
    return admitted
end

--- Finds the exact pump operation admitted for a guarded host request.
--- @param job SyncTelemetryJob Host request with the expected completion identity.
--- @return SyncHandle? handle Matching pump-owned publication handle, if admitted.
function Telemetry:_logCandidate(job)
    local pump = self._logging.pump
    local candidate
    if job.kind == "stop" then
        local operation = pump._stop
        if operation and operation.expectedId == job.expectedId then candidate = operation.handle end
    else
        for _, operation in ipairs(pump._barriers) do
            if operation.expectedId == job.expectedId then candidate = operation.handle; break end
        end
    end
    if candidate and rawequal(candidate, self._completions._handles[job.expectedId]) then return candidate end
    return nil
end

--- Admits a pump barrier and returns its own caller-owned handle without creating a second handle.
--- @param kind "flush"|"stop" Requested log barrier.
--- @param options table? Optional absolute deadline; defaults to the pump deadline.
--- @return SyncResult result Pump admission or explicit retained-handle uncertainty.
function Telemetry:_admitLog(kind, options)
    local state = { ok = false, error = "telemetry_log_admission_unknown", value = false }
    local job = {
        kind = kind, delegated = true, expectedId = self._completions._nextId,
        admissionState = state, admissionFailure = Result._create(state),
    }
    self._job = job
    local logging = self._logging
    local admitted
    if kind == "flush" then
        admitted = logging.pumpClass.flush(logging.pump, options, self._logIdentity)
    else
        admitted = logging.pumpClass.stop(logging.pump, {
            deadline = options and options.deadline, stopAdapters = false,
        }, self._logIdentity)
    end
    local candidate = Telemetry._logCandidate(self, job)
    if candidate then
        job.handle = candidate
        if kind == "stop" and logging.pump._stopping then self._state = "stopping" end
        if Class.isInstance(admitted, Result) and rawequal(admitted.value, candidate) then return admitted end
        state.value = candidate
        return job.admissionFailure
    end
    self._job = nil
    if Class.isInstance(admitted, Result) and not admitted.ok then return admitted end
    return Telemetry._results.logAdmission
end

--- Checks exact driver and operation state, retaining handles after interrupted admission.
--- @param driver table Exact current lifecycle driver.
--- @param kind "start"|"flush"|"stop" Requested operation.
--- @param options table? Optional pump deadline; defaults to none.
--- @return SyncResult result Admission and caller-owned handle or refusal.
function Telemetry:_request(driver, kind, options)
    if self._state == "disposed" then return Telemetry._results.closed end
    if self._busy or self._job then return Telemetry._results.busy end
    if not self._driver or not rawequal(self._driver, driver) then return Telemetry._results.driver end
    if (kind == "start" and self._state ~= "constructed")
        or (kind ~= "start" and self._state ~= "running") then return Telemetry._results.state end
    self._busy = true
    local delegated = self._logging ~= nil and kind ~= "start"
    local ok, result
    if delegated then ok, result = pcall(Telemetry._admitLog, self, kind, options)
    else ok, result = pcall(Telemetry._admit, self, kind) end
    if not ok then
        local job = self._job
        local candidate
        if job and delegated then candidate = job.handle or Telemetry._logCandidate(self, job)
        elseif job then candidate = job.handle or self._completions._handles[job.expectedId] end
        if candidate then
            job.handle, job.admissionUnknown, job.admissionState.value = candidate, true, candidate
            if delegated and kind == "stop" and self._logging.pump._stopping then self._state = "stopping" end
            result = job.admissionFailure
        else
            self._job = nil
            result = delegated and Telemetry._results.logAdmission or Telemetry._results.admission
        end
    end
    self._busy = false
    return result
end

--- Admits a caller-driven transition from constructed to running.
--- @param driver table Exact current lifecycle driver.
--- @param options table? Unsupported operation options; defaults to none.
--- @return SyncResult result Admission containing a caller-owned completion handle.
function Telemetry:start(driver, options)
    if options ~= nil then return Telemetry._results.options end
    return Telemetry._request(self, driver, "start")
end

--- Admits a routed log barrier or a host-only barrier when logging is disabled.
--- @param driver table Exact current lifecycle driver.
--- @param options table? Optional deadline with active logging; defaults to the pump deadline.
--- @return SyncResult result Admission containing a caller-owned completion handle.
function Telemetry:flush(driver, options)
    if options ~= nil and not self._logging then return Telemetry._results.options end
    return Telemetry._request(self, driver, "flush", options)
end

--- Fences new scoped factories and, with active logging, drains without stopping borrowed adapters.
--- @param driver table Exact current lifecycle driver.
--- @param options table? Optional deadline with active logging; defaults to the pump deadline.
--- @return SyncResult result Admission containing a caller-owned completion handle.
function Telemetry:stop(driver, options)
    if options ~= nil then
        if not self._logging or type(options) ~= "table" or getmetatable(options) ~= nil then
            return Telemetry._results.options
        end
        for key in next, options do if key ~= "deadline" then return Telemetry._results.options end end
    end
    return Telemetry._request(self, driver, "stop", options)
end

--- Latches one cancellation-aware decision and retries publication without repeating it.
--- @return boolean published Whether the operation was conclusively published.
function Telemetry:_advance()
    local job, completions = self._job, self._completions
    if not job then return true end
    local handle = job.handle
    if job.delegated then
        local result = handle:result()
        if result then
            if job.kind == "stop" then
                self._state = self._logging.pump._stopping and "stopped" or "running"
            end
            self._job = nil
        end
        return true
    end
    if not job.result then
        local sealed = Completions.makeIrreversible(completions, handle, handle:getGeneration())
        if not Class.isInstance(sealed, Result) then return false end
        if not sealed.ok then
            if sealed.error ~= "cancellation_pending" or not handle:isCancellationRequested() then return false end
            job.result = Telemetry._results.cancelled
            if job.kind == "stop" and not job.admissionUnknown then self._state = "running" end
        elseif not handle._sealed then
            return false
        elseif job.admissionUnknown then
            job.result = Telemetry._results.uncertain
        else
            if job.kind == "start" then self._state = "running" end
            if job.kind == "stop" then self._state = "stopped" end
            job.result = Telemetry._results.done
        end
    end
    Completions.complete(completions, handle, handle:getGeneration(), job.result)
    if rawequal(handle:result(), job.result) then
        self._job = nil
        return true
    end
    return false
end

--- Advances at most one lifecycle decision and publication without dispatching callbacks.
--- @param driver table Exact current lifecycle driver.
--- @return SyncResult result Success or retryable publication failure.
function Telemetry:update(driver)
    if self._state == "disposed" then return Telemetry._results.closed end
    if self._busy then return Telemetry._results.busy end
    if not self._driver or not rawequal(self._driver, driver) then return Telemetry._results.driver end
    self._busy = true
    local metricOk, metricResult = true, nil
    local metricDriven = self._metricCount > 0 and (self._state == "running" or self._state == "stopping")
    local metricIndex = self._metricCursor
    if metricDriven then
        local selected = self._metricExports[metricIndex]
        self._metricCursor = metricIndex % self._metricCount + 1
        metricOk, metricResult = pcall(selected.exporterClass.update, selected.exporter, self._metricIdentity)
    end
    local pumpOk, pumpResult = true, nil
    local pumpDriven = self._logging ~= nil and self._state ~= "constructed"
    if pumpDriven then
        pumpOk, pumpResult = pcall(self._logging.pumpClass.update, self._logging.pump, self._logIdentity)
    end
    local ok, published = pcall(Telemetry._advance, self)
    self._busy = false
    local publicationFailed = not ok or not published
    local pumpFailed = not pumpOk or (pumpDriven
        and (not Class.isInstance(pumpResult, Result) or not pumpResult.ok))
    local metricFailed = not metricOk
        or (metricDriven and (not Class.isInstance(metricResult, Result) or not metricResult.ok))
    if (publicationFailed and (pumpFailed or metricFailed)) or (pumpFailed and metricFailed) then
        return Result.failure("telemetry_update_failed", {
            publication = publicationFailed, logPump = pumpFailed, metricExporter = metricFailed,
            metricIndex = metricFailed and metricIndex or nil,
        })
    end
    if publicationFailed then return Telemetry._results.publication end
    if pumpFailed then return Telemetry._results.logPump end
    if metricFailed then
        if self._metricCount > 1 then
            return Result.failure("telemetry_metric_export_failed", {
                index = metricIndex, error = metricOk and Class.isInstance(metricResult, Result)
                    and metricResult.error or nil,
            })
        end
        if metricOk and Class.isInstance(metricResult, Result) then
            return Result.failure("telemetry_metric_export_failed", metricResult.error)
        end
        return Telemetry._results.metricExporter
    end
    return Telemetry._results.done
end

--- Immediately captures one selected local meter without creating a cross-signal barrier.
--- @param driver table Exact current lifecycle driver.
--- @param index integer? One-based exporter index; defaults to one.
--- @return SyncResult result Captured or explicit state, source, ownership or export failure.
function Telemetry:captureMetrics(driver, index)
    if self._state == "disposed" then return Telemetry._results.closed end
    if self._busy then return Telemetry._results.busy end
    if not self._driver or not rawequal(self._driver, driver) then return Telemetry._results.driver end
    if self._state ~= "running" then return Telemetry._results.state end
    if self._metricCount == 0 then return Telemetry._results.metricUnavailable end
    if index == nil then index = 1 end
    if type(index) ~= "number" or index < 1 or index > self._metricCount or index % 1 ~= 0 then
        return Telemetry._results.metricIndex
    end
    self._busy = true
    local selected = self._metricExports[index]
    local ok, result = pcall(selected.exporterClass.captureNow, selected.exporter, self._metricIdentity)
    self._busy = false
    if not ok or not Class.isInstance(result, Result) then return Telemetry._results.metricExporter end
    if not result.ok then return Result.failure("telemetry_metric_export_failed", result.error) end
    if result.value ~= "captured" then return Telemetry._results.metricExporter end
    return result
end

--- Validates a selected-signal flush without capturing or admitting any work.
--- @param driver table Exact current lifecycle driver.
--- @param options table? Optional log-barrier deadline; defaults to the pump deadline.
--- @return SyncResult? failure Explicit preflight refusal, or nil when eligible.
function Telemetry:_signalFlushPreflight(driver, options)
    if self._state == "disposed" then return Telemetry._results.closed end
    if self._busy or self._job then return Telemetry._results.busy end
    if not self._driver or not rawequal(self._driver, driver) then return Telemetry._results.driver end
    if self._state ~= "running" then return Telemetry._results.state end
    if self._metricCount == 0 or not self._logging then return Telemetry._results.signalUnavailable end
    if options ~= nil then
        if type(options) ~= "table" or getmetatable(options) ~= nil then return Telemetry._results.options end
        for key in next, options do if key ~= "deadline" then return Telemetry._results.options end end
        local deadline = options.deadline
        if deadline ~= nil and (type(deadline) ~= "number" or deadline ~= deadline
            or deadline < 0 or deadline > limits:get("clockSeconds")) then return Telemetry._results.options end
    end
end

--- Captures one local meter, then admits a log barrier without claiming an atomic cross-signal cut.
--- @param driver table Exact current lifecycle driver.
--- @param options table? Optional log-barrier deadline; defaults to the pump deadline.
--- @param index integer? One-based exporter index; defaults to one.
--- @return SyncResult result Receipt or explicit failure; failed log admission retains the receipt.
function Telemetry:flushSignals(driver, options, index)
    local failure = Telemetry._signalFlushPreflight(self, driver, options)
    if failure then return failure end
    if index == nil then index = 1 end
    if type(index) ~= "number" or index < 1 or index > self._metricCount or index % 1 ~= 0 then
        return Telemetry._results.metricIndex
    end
    local exporter = self._metricExports[index].exporter
    local sequence = exporter._nextSequence
    local captured = Telemetry.captureMetrics(self, driver, index)
    if not captured.ok then return captured end
    local admitted = Telemetry.flush(self, driver, options)
    local receipt = { metricIndex = index, metricSequence = sequence, logAdmission = admitted }
    if not admitted.ok then return Result.failure("telemetry_signal_flush_log_admission_failed", receipt) end
    return Result.success(receipt)
end

--- Captures all selected meters in order, then admits one log barrier without claiming an atomic cut.
--- @param driver table Exact current lifecycle driver.
--- @param options table? Optional log-barrier deadline; defaults to the pump deadline.
--- @return SyncResult result Receipt, including partial captures on failure or any retained log handle.
function Telemetry:flushAllSignals(driver, options)
    local failure = Telemetry._signalFlushPreflight(self, driver, options)
    if failure then return failure end
    local receipt = { metricSequences = {} }
    for index = 1, self._metricCount do
        local sequence = self._metricExports[index].exporter._nextSequence
        local captured = Telemetry.captureMetrics(self, driver, index)
        if not captured.ok then
            receipt.failedIndex, receipt.captureFailure = index, captured
            return Result.failure("telemetry_signal_flush_metric_capture_failed", receipt)
        end
        receipt.metricSequences[index] = sequence
    end
    local admitted = Telemetry.flush(self, driver, options)
    receipt.logAdmission = admitted
    if not admitted.ok then return Result.failure("telemetry_signal_flush_log_admission_failed", receipt) end
    return Result.success(receipt)
end

--- Creates an independent selected logger, not retained or retired by this host.
--- @param component string Fixed component name.
--- @param context table? Bounded scalar context; defaults to none.
--- @return SyncNoopLogger|SyncCaptureLogger logger Caller-owned independent component handle.
function Telemetry:getLogger(component, context)
    assert(self._state == "running" and not self._busy, "telemetry_unavailable")
    if self._logging then
        self._busy = true
        local logging = self._logging
        local ok, logger = pcall(logging.captureClass.getLogger, logging.capture, component, context)
        self._busy = false
        if not ok then error(logger, 0) end
        return logger
    end
    return NoopLogger:new({ component = component, context = context })
end

--- Creates an independently owned scoped meter using the fixed host selection.
--- @param name string Fixed instrumentation scope.
--- @param options table? Unsupported recording/provider options; defaults to none.
--- @return SyncNoopMeter|SyncMemoryMeter meter Caller-owned meter borrowing the host budget.
function Telemetry:getMeter(name, options)
    assert(options == nil, "unsupported_telemetry_meter_options")
    assert(self._state == "running" and not self._busy, "telemetry_unavailable")
    self._busy = true
    local selected = self._metrics
    local optionsForMeter = { budget = self._budget, name = name, logger = self.logger }
    if selected.mode == "memory" then
        optionsForMeter.maximumInstruments, optionsForMeter.maximumSeries =
            selected.maximumInstruments, selected.maximumSeries
    end
    local ok, value = pcall(selected.provider.new, selected.provider, optionsForMeter)
    self._busy = false
    if not ok then error(value, 0) end
    return value
end

--- Creates an independently owned scoped tracer using the fixed host selection.
--- @param name string Fixed instrumentation scope.
--- @param options table? Unsupported recording/provider options; defaults to none.
--- @return SyncNoopTracer|SyncMemoryTracer tracer Caller-owned tracer borrowing the host budget and optional clock.
function Telemetry:getTracer(name, options)
    assert(options == nil, "unsupported_telemetry_tracer_options")
    assert(self._state == "running" and not self._busy, "telemetry_unavailable")
    self._busy = true
    local selected = self._tracing
    local optionsForTracer = { budget = self._budget, name = name, logger = self.logger }
    if selected.mode == "memory" then
        optionsForTracer.clock = selected.clock
        optionsForTracer.maximumActiveSpans = selected.maximumActiveSpans
        optionsForTracer.maximumFinishedSpans = selected.maximumFinishedSpans
    end
    local ok, value = pcall(selected.provider.new, selected.provider, optionsForTracer)
    self._busy = false
    if not ok then error(value, 0) end
    return value
end

--- Reads state and the frozen format without advancing lifecycle or dispatching callbacks.
--- @return SyncTelemetryStatus status Independent passive status snapshot.
function Telemetry:status()
    return { state = self._state, busy = self._busy, pending = self._job ~= nil,
        driverClaimed = self._driver ~= nil, format = self._format,
        metrics = self._metrics.mode, tracing = self._tracing.mode,
        logging = self._loggingMode, metricExport = self._metricExportMode, metricExportCount = self._metricCount }
end

--- Retires only owned host resources; callers separately retire their scopes and handles.
--- @return SyncResult result Success or explicit busy/cleanup refusal.
function Telemetry:dispose()
    if self._state == "disposed" then return Telemetry._results.done end
    if self._busy or self._job or self._driver then return Telemetry._results.busy end
    if self._state ~= "constructed" and self._state ~= "stopped" then return Telemetry._results.state end
    self._state, self._busy, self._retiring = "stopped", true, true
    local ok = pcall(Telemetry._retire, self)
    self._busy = false
    if not ok then return Telemetry._results.cleanup end
    return Telemetry._results.done
end

--- Releases diagnostics before the host reservation, retaining partial cleanup for retry.
--- @return nil
function Telemetry:_retire()
    for index = 1, self._metricCount do
        local selected, identity = self._metricExports[index], self._metricIdentity
        if selected then
            if rawequal(selected.exporter._driver, identity) then
                local released = selected.exporterClass.releaseDriver(selected.exporter, identity)
                assert(Class.isInstance(released, Result) and released.ok
                    and not rawequal(selected.exporter._driver, identity), "telemetry_metric_export_release_failed")
            end
            if rawequal(selected.meter._lifecycle, identity) then
                local released = selected.meterClass.releaseLifecycle(selected.meter, identity)
                assert(Class.isInstance(released, Result) and released.ok
                    and not rawequal(selected.meter._lifecycle, identity), "telemetry_metric_source_release_failed")
            end
            self._metricExports[index] = false
        end
    end
    self._metricIdentity = nil
    if self._logging then
        local logging = self._logging
        local identity = self._logIdentity
        if rawequal(logging.pump._driver, identity) then
            local released = logging.pumpClass.releaseDriver(logging.pump, identity)
            assert(Class.isInstance(released, Result) and released.ok
                and not rawequal(logging.pump._driver, identity), "telemetry_pump_release_failed")
        end
        if rawequal(logging.capture._lifecycle, identity) then
            local released = logging.captureClass.releaseLifecycle(logging.capture, identity)
            assert(Class.isInstance(released, Result) and released.ok
                and not rawequal(logging.capture._lifecycle, identity), "telemetry_capture_release_failed")
        end
        self._logging, self._logIdentity = nil, nil
    end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._capacity then assert(self._capacity:release().ok, "telemetry_reservation_release_failed") end
    self._tracing.clock = nil
    self._capacity, self._budget, self._completions, self._state = nil, nil, nil, "disposed"
end

return Telemetry
