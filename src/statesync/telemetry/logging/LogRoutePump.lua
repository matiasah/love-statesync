--- Advances exclusively claimed fanout routes into already-running memory destinations.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Completions = require("statesync.core.CompletionQueue")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local limits = Limits.bootstrap()

--- @class SyncLogRoutePumpBinding
--- @field name string Fixed fanout route identifier.
--- @field adapter SyncMemoryLogAdapter Borrowed exact concrete destination.

--- @class SyncLogRoutePumpOptions
--- @field budget SyncBudget Fanout accounting scope.
--- @field fanout SyncLogFanout Borrowed fanout owner.
--- @field routes SyncLogRoutePumpBinding[] Dense fixed route and destination bindings.
--- @field logger SyncLogger? Diagnostic parent; defaults to the budget logger.
--- @field clock SyncClock? Source for optional barrier deadlines; requires completions.
--- @field completions SyncCompletionQueue? Borrowed barrier-handle owner; requires clock.

--- @class SyncLogPumpBarrierRoute
--- @field name string Fixed claimed route.
--- @field watermark integer? Inclusive captured sequence, nil when never admitted.
--- @field done boolean Whether the captured prefix was proved delivered.

--- @class SyncLogPumpBarrier
--- @field routes SyncLogPumpBarrierRoute[] Fixed independent captured route boundaries.
--- @field deadline number Absolute guarded-clock deadline.
--- @field handle SyncHandle? Caller-owned completion until publication.
--- @field expectedId integer? Completion id used to recover interrupted admission.
--- @field result SyncResult? Latched terminal evidence awaiting publication.
--- @field admissionUnknown boolean? Whether admission returned an indeterminate failure.
--- @field admissionFailure SyncResult Preallocated failure envelope for recovered handle ownership.
--- @field admissionState SyncResultState Private pre-return failure payload backing.

--- @class SyncLogPumpStop
--- @field routes SyncLogPumpBarrierRoute[] Fixed captured route boundaries.
--- @field deadline number Absolute shared-source deadline.
--- @field handle SyncHandle? Caller-owned completion until publication.
--- @field expectedId integer Completion id used to recover interrupted admission.
--- @field admissionFailure SyncResult Preallocated failure envelope for recovered handle ownership.
--- @field admissionState SyncResultState Private pre-return failure payload backing.
--- @field phase "admitting"|"draining"|"stopping"|"failed" Current bounded operation phase.
--- @field fenceAttempted boolean Whether global fencing was attempted.
--- @field fenceState "not_fenced"|"fenced"|"unknown" Proven admission fence outcome.
--- @field captured boolean Whether route watermarks were captured after fencing.
--- @field stopAdapters boolean Whether drained borrowed adapters must also be stopped.
--- @field failureCode string? Latched admission or lifecycle failure.
--- @field result SyncResult? Latched terminal evidence awaiting publication.
--- @field published boolean Whether completion publication was proved.

--- @class SyncLogRoutePumpEntry
--- @field name string Fixed fanout route identifier.
--- @field adapter SyncMemoryLogAdapter Borrowed exact concrete destination.
--- @field route SyncLogFanoutRoute Borrowed fixed fanout entry.
--- @field batch SyncLogRecordBatch? Exact leased route prefix.
--- @field handle SyncHandle? Caller-owned adapter completion awaiting retirement.
--- @field outcome "accepted"|"rejected"|"unknown"? Last captured terminal classification.
--- @field records integer Latest leased batch record count.
--- @field firstSequence integer? Latest leased batch first sequence.
--- @field lastSequence integer? Latest leased batch last sequence.
--- @field fault string? Latched safe fault; no further writes are submitted.
--- @field cleanupFault boolean Whether handle retirement or a known-busy prefix release needs retry.
--- @field uncertain boolean Whether an unexpected interruption prevents safe retirement.
--- @field disabled boolean Whether a proved rejection has been explicitly returned to the route.
--- @field stopHandle SyncHandle? Owned adapter stop handle pending retirement.
--- @field stopOtherHandle SyncHandle? Additional indeterminate control handle retained for quarantine.
--- @field stopOutcome "stopped"|"failed"|"unknown"? Last adapter stop classification.
--- @field stopAttempted boolean? Whether this pump attempted adapter stop.
--- @field stopTarget SyncMemoryLogOperation|false|nil Captured latest adapter write, if stop was attempted.
--- @field stopDone boolean? Whether a terminal adapter handle was retired.
--- @field stopFault boolean? Whether adapter stop returned an error or uncertain result.
--- @field stopUncertain boolean? Whether adapter stop effects cannot be resolved safely.
--- @field stopCleanup boolean? Whether stop-handle disposal needs retry.

--- @class SyncLogRoutePumpRouteStatus
--- @field name string Fixed route identifier.
--- @field writing boolean Whether an adapter write handle is retained.
--- @field retained boolean Whether a batch remains leased.
--- @field records integer Number of records in the retained batch, or zero.
--- @field firstSequence integer? First sequence in the most recent leased batch.
--- @field lastSequence integer? Last sequence in the most recent leased batch.
--- @field outcome "accepted"|"rejected"|"unknown"? Latest terminal delivery classification.
--- @field fault string? Latched safe route error.
--- @field cleanupPending boolean Whether a retryable write cleanup is pending.
--- @field uncertain boolean Whether delivery or route ownership remains uncertain.
--- @field disabled boolean Whether this pump returned a known rejected batch.
--- @field stopping boolean Whether an adapter stop handle remains retained.
--- @field stopOutcome "stopped"|"failed"|"unknown"? Latest adapter stop classification.
--- @field stopDone boolean Whether the adapter stop completed and its handle retired.
--- @field stopFault boolean Whether adapter stop faulted.
--- @field stopUncertain boolean Whether adapter stop effects remain uncertain.
--- @field stopCleanupPending boolean Whether stop-handle retirement requires retry.

--- @class SyncLogRoutePumpStatus
--- @field state "open"|"closing"|"stopping"|"stopped"|"disposed" Passive lifecycle state.
--- @field busy boolean Whether an operation is guarded against reentrancy.
--- @field flushes integer Number of retained flush barriers.
--- @field stopPending boolean Whether a stop operation or its cleanup remains retained.
--- @field routes SyncLogRoutePumpRouteStatus[] Independent bounded route observations.
--- @field driverClaimed boolean Whether an exclusive lifecycle driver is retained.
--- @field retiring boolean Whether disposal is in progress or requires retry.

--- @class SyncLogRoutePump
--- @field protected logger SyncLogger? Dedicated diagnostic owner.
--- @field private _fanout SyncLogFanout? Borrowed fanout until disposal.
--- @field private _consumer table? Private binding identity until disposal.
--- @field private _driver table? Borrowed exact lifecycle driver identity, absent when unclaimed.
--- @field private _routes SyncLogRoutePumpEntry[] Fixed bounded route entries.
--- @field private _capacity SyncReservation? Owned scheduler metadata/reference reservation.
--- @field private _source SyncClock? Borrowed optional barrier clock source.
--- @field private _clock SyncGuardedClock? Owned optional guarded barrier clock.
--- @field private _completions SyncCompletionQueue? Borrowed optional completion owner.
--- @field private _barriers SyncLogPumpBarrier[] At most four admitted flush operations.
--- @field private _admitting SyncLogPumpBarrier? Flush admission being guarded.
--- @field private _stop SyncLogPumpStop? Retained stop operation and control obligations.
--- @field private _stopping boolean Whether producer fencing may have occurred.
--- @field private _stopped boolean Whether every adapter stop completed successfully.
--- @field private _cursor integer Next round-robin route index.
--- @field private _closing boolean Whether new writes have been fenced.
--- @field private _disposed boolean Whether owned cleanup completed.
--- @field private _busy boolean Shared update and cleanup guard.
--- @field private _retiring boolean Whether disposal began and exclusive cleanup must be retried.
--- @field private _results table<string, SyncResult> Shared finite runtime outcomes.
--- @diagnostic disable-next-line: assign-type-mismatch
local Pump = Class.define("SyncLogRoutePump")
Pump._results = {
    done = Result.success(), busy = Result.failure("log_pump_in_use"),
    closed = Result.failure("log_pump_closed"), failed = Result.failure("log_pump_failed"),
    driver = Result.failure("log_pump_driver_mismatch"),
    driverOwned = Result.failure("log_pump_driver_owned"),
    invalidDriver = Result.failure("invalid_log_pump_driver"),
    pending = Result.failure("log_pump_pending"), cleanup = Result.failure("log_pump_disposal_failed"),
    unsupported = Result.failure("log_pump_flush_unsupported"),
    capacity = Result.failure("log_pump_flush_capacity"),
    options = Result.failure("invalid_log_pump_flush_options"),
    deadline = Result.failure("invalid_log_pump_flush_deadline"),
    expired = Result.failure("log_pump_flush_expired"),
    admission = Result.failure("log_pump_flush_admission_failed"),
    stopUnsupported = Result.failure("log_pump_stop_unsupported"),
    stopBusy = Result.failure("log_pump_stop_in_use"),
    stopClock = Result.failure("log_pump_stop_clock_mismatch"),
    stopAdapter = Result.failure("log_pump_stop_adapter_unsupported"),
    stopOptions = Result.failure("invalid_log_pump_stop_options"),
    stopDeadline = Result.failure("invalid_log_pump_stop_deadline"),
    stopExpired = Result.failure("log_pump_stop_expired"),
    stopAdmission = Result.failure("log_pump_stop_admission_failed"),
}

--- Copies and preflights dense route declarations before acquiring any ownership.
--- @param fanout SyncLogFanout Exact borrowed fanout.
--- @param input any Caller-owned route declarations.
--- @return SyncLogRoutePumpEntry[] entries Copied bounded binding entries.
function Pump._capture(fanout, input)
    assert(type(input) == "table" and getmetatable(input) == nil, "invalid_log_pump_routes")
    local entries, names, adapters, count = {}, {}, {}, 0
    for index, value in next, input do
        count = count + 1
        assert(count <= limits:get("logRoutes") and type(index) == "number"
            and index >= 1 and index <= limits:get("logRoutes") and index % 1 == 0,
            "invalid_log_pump_route_index")
        assert(type(value) == "table" and getmetatable(value) == nil, "invalid_log_pump_route")
        for key in next, value do
            assert(key == "name" or key == "adapter", "invalid_log_pump_route_option")
        end
        local name, adapter = value.name, value.adapter
        local routeIndex = type(name) == "string" and fanout._names[name]
        local route = routeIndex and fanout._routes[routeIndex]
        assert(route and route.queue, "unknown_log_route")
        assert(not names[name], "duplicate_log_pump_route")
        assert(getmetatable(adapter) == Memory and not adapters[adapter], "invalid_log_pump_adapter")
        assert(adapter._streamId == fanout._streamId, "log_pump_stream_mismatch")
        assert(adapter._state == "running" and not adapter._busy and not adapter._write
            and not adapter._control, "log_pump_adapter_unavailable")
        local queue = route.queue
        assert(queue._batchRecords <= limits:get("logBatchRecords")
            and queue._batchBytes <= limits:get("logBatchBytes")
            and queue._recordBytes <= math.min(adapter._maximumRecordBytes, limits:get("logRecordBytes")),
            "log_pump_batch_incompatible")
        names[name], adapters[adapter] = true, true
        entries[index] = {
            name = name, adapter = adapter, route = route, records = 0,
            cleanupFault = false, uncertain = false, disabled = false,
        }
    end
    assert(count > 0, "empty_log_pump")
    for index = 1, count do assert(entries[index], "invalid_log_pump_route_index") end
    return entries
end

--- Derives diagnostics and acquires each exact route and adapter binding.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function Pump:_initialize(parent)
    self.logger = LoggerFactory.derive(parent, "LogRoutePump")
    if self._source then
        self._clock = GuardedClock:new({ source = self._source, logger = self.logger })
    end
    for _, entry in ipairs(self._routes) do
        local claimed = Fanout.claimRoute(self._fanout, entry.name, self._consumer)
        assert(Class.isInstance(claimed, Result) and claimed.ok, "log_pump_route_claim_failed")
        claimed = Memory.claimConsumer(entry.adapter, self._consumer)
        assert(Class.isInstance(claimed, Result) and claimed.ok, "log_pump_adapter_claim_failed")
    end
end

--- Claims fixed fanout routes and already-running memory adapters without submitting writes.
--- @param options SyncLogRoutePumpOptions Fixed owner, destinations, and optional diagnostics.
--- @return SyncLogRoutePump pump Cold bounded route pump.
function Pump:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_log_pump_options")
    for key in next, options do
        assert(key == "budget" or key == "fanout" or key == "routes" or key == "logger"
            or key == "clock" or key == "completions",
            "invalid_log_pump_option")
    end
    local budget, fanout = options.budget, options.fanout
    assert(Class.isInstance(budget, Budget), "invalid_log_pump_budget")
    assert(getmetatable(fanout) == Fanout and fanout._budget == budget, "invalid_log_pump_fanout")
    local entries = Pump._capture(fanout, options.routes)
    local source, completions = options.clock, options.completions
    assert((source == nil) == (completions == nil), "invalid_log_pump_flush_configuration")
    if source ~= nil then
        Clock.validate(source)
        assert(getmetatable(completions) == Completions and completions._budget == budget,
            "invalid_log_pump_completions")
    end
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _fanout = fanout, _consumer = {}, _routes = entries, _cursor = 1,
        _source = source, _completions = completions, _barriers = {},
        _closing = false, _stopping = false, _stopped = false, _disposed = false, _busy = false, _retiring = false,
    }, self)
    assert(Class.isInstance(owner, Pump), "invalid_log_pump_class")
    local capacity = budget:reserve({ items = 1 + #entries * (1 + limits:get("logBatchRecords"))
        + (source and (4 * (1 + #entries) + 1 + 2 * #entries) or 0) })
    assert(capacity.ok, "log_pump_capacity_unavailable")
    owner._capacity = capacity.value
    owner._busy = true
    local initialized = pcall(Pump._initialize, owner, parent)
    owner._busy = false
    if not initialized then
        owner._closing = true
        if not Pump.dispose(owner).ok then error(owner, 0) end
        error("log_pump_initialization_failed", 2)
    end
    return owner
end

--- Checks exact claimed-driver identity or the legacy unclaimed calling convention.
--- @param driver table? Candidate identity; nil selects the legacy unclaimed API.
--- @return boolean authorized Whether this caller may mutate the pump.
function Pump:_authorized(driver)
    if self._driver then return rawequal(self._driver, driver) end
    return driver == nil
end

--- Checks all pump-owned obligations before handing lifecycle driving to another caller.
--- @return boolean idle Whether no lease, handle, barrier or uncertain cleanup remains.
function Pump:_driverIdle()
    if #self._barriers > 0 or self._stop or self._admitting then return false end
    for _, entry in ipairs(self._routes) do
        if entry.batch or entry.handle or entry.uncertain or entry.cleanupFault or entry.stopHandle
            or entry.stopOtherHandle or entry.stopUncertain or entry.stopCleanup then return false end
    end
    return true
end

--- Claims exclusive lifecycle driving after any previous unclaimed work has retired.
--- @param driver table Opaque borrowed driver identity.
--- @return SyncResult result Claim success or explicit busy, ownership or pending refusal.
function Pump:claimDriver(driver)
    if self._disposed or self._retiring then return Pump._results.closed end
    if self._busy then return Pump._results.busy end
    if type(driver) ~= "table" then return Pump._results.invalidDriver end
    if self._driver then
        if rawequal(self._driver, driver) then return Pump._results.done end
        return Pump._results.driverOwned
    end
    if not Pump._driverIdle(self) then return Pump._results.pending end
    self._driver = driver
    return Pump._results.done
end

--- Releases an exact exclusive driver only after its pump obligations have retired.
--- @param driver table Exact currently claimed identity.
--- @return SyncResult result Release or explicit retained-ownership refusal.
function Pump:releaseDriver(driver)
    if self._disposed then return Pump._results.closed end
    if self._busy then return Pump._results.busy end
    if not self._driver or not rawequal(self._driver, driver) then return Pump._results.driver end
    if self._retiring or not Pump._driverIdle(self) then return Pump._results.pending end
    self._driver = nil
    return Pump._results.done
end

--- Copies the exact claimed route watermarks into pump binding order.
--- @return SyncLogPumpBarrierRoute[]? marks Owned route observations, absent on failure.
--- @return SyncResult? failure Snapshot refusal, absent on success.
function Pump:_watermarks()
    local snapshot = Fanout.captureRouteWatermarks(self._fanout, self._consumer)
    if not snapshot.ok then return nil, snapshot end
    assert(snapshot.value.count == #self._routes, "log_pump_watermark_count")
    local marks = {}
    for index, entry in ipairs(self._routes) do
        local found
        for cursor = 1, snapshot.value.count do
            local mark = snapshot.value.routes[cursor]
            if mark.name == entry.name then found = mark; break end
        end
        assert(found, "log_pump_watermark_missing")
        marks[index] = { name = entry.name, watermark = found.watermark, done = false }
    end
    return marks, nil
end

--- Captures an independent bounded flush request and admits its caller-owned handle.
--- @param options table? Absolute deadline override; defaults to two seconds from the guarded clock.
--- @return SyncResult result Pending handle or an explicit pre-admission refusal.
function Pump:_flush(options)
    if options ~= nil then
        if type(options) ~= "table" or getmetatable(options) ~= nil then return Pump._results.options end
        for key in next, options do if key ~= "deadline" then return Pump._results.options end end
    end
    local deadline = options and options.deadline
    if deadline ~= nil and (type(deadline) ~= "number" or deadline ~= deadline
        or deadline < 0 or deadline > limits:get("clockSeconds")) then return Pump._results.deadline end
    local now, reason = self._clock:now()
    if now == nil then return Result.failure(reason) end
    if deadline == nil then
        if now > limits:get("clockSeconds") - 2 then return Pump._results.deadline end
        deadline = now + 2
    end
    if deadline <= now then return Pump._results.expired end
    local marks, failure = Pump._watermarks(self)
    if not marks then return failure end
    local failureState = { ok = false, error = "log_pump_flush_admission_unknown", value = false }
    local barrier = {
        routes = marks, deadline = deadline, expectedId = self._completions._nextId,
        admissionState = failureState, admissionFailure = Result._create(failureState),
    }
    self._barriers[#self._barriers + 1], self._admitting = barrier, barrier
    local admitted = Completions.createHandle(self._completions)
    local candidate = self._completions._handles[barrier.expectedId]
    if not Class.isInstance(admitted, Result) or not admitted.ok
        or not candidate or not rawequal(admitted.value, candidate) then
        if candidate then
            barrier.handle, barrier.admissionUnknown = candidate, true
            barrier.admissionState.value = candidate
            return barrier.admissionFailure
        end
        self._barriers[#self._barriers] = nil
        if Class.isInstance(admitted, Result) and not admitted.ok then return admitted end
        return Pump._results.admission
    end
    barrier.handle = candidate
    return admitted
end

--- Admits an independently bounded snapshot; completion and delivery require owner updates.
--- @param options table? Optional absolute deadline; defaults to two seconds.
--- @param driver table? Exact claimed driver, or nil while unclaimed.
--- @return SyncResult result Caller-owned pending handle or explicit admission refusal.
function Pump:flush(options, driver)
    if self._disposed or self._retiring or self._closing or self._stopping then return Pump._results.closed end
    if self._busy then return Pump._results.busy end
    if not Pump._authorized(self, driver) then return Pump._results.driver end
    if not self._clock or not self._completions then return Pump._results.unsupported end
    if #self._barriers >= 4 then return Pump._results.capacity end
    self._busy = true
    local ok, result = pcall(Pump._flush, self, options)
    local barrier = self._admitting
    if not ok then result = nil end
    if not ok and barrier then
        local candidate = barrier.handle or self._completions._handles[barrier.expectedId]
        if candidate then
            barrier.handle, barrier.admissionUnknown = candidate, true
            barrier.admissionState.value = candidate
            result = barrier.admissionFailure
        else
            self._barriers[#self._barriers] = nil
        end
    end
    self._admitting, self._busy = nil, false
    if not ok and not result then return Pump._results.admission end
    return result
end

--- Preflights and admits one irreversible all-route stop with its own completion handle.
--- @param options table? Deadline and stopAdapters flag; defaults to two seconds and true.
--- @return SyncResult result Pending stop handle, or explicit refusal and any admitted handle.
function Pump:_requestStop(options)
    if options ~= nil then
        if type(options) ~= "table" or getmetatable(options) ~= nil then return Pump._results.stopOptions end
        for key in next, options do
            if key ~= "deadline" and key ~= "stopAdapters" then return Pump._results.stopOptions end
        end
    end
    local stopAdapters = options and options.stopAdapters
    if stopAdapters == nil then stopAdapters = true end
    if type(stopAdapters) ~= "boolean" then return Pump._results.stopOptions end
    local deadline = options and options.deadline
    if deadline ~= nil and (type(deadline) ~= "number" or deadline ~= deadline
        or deadline < 0 or deadline > limits:get("clockSeconds")) then return Pump._results.stopDeadline end
    local now, reason = self._clock:now()
    if now == nil then return Result.failure(reason) end
    if deadline == nil then
        if now > limits:get("clockSeconds") - 2 then return Pump._results.stopDeadline end
        deadline = now + 2
    end
    if deadline <= now then return Pump._results.stopExpired end
    local eligible = Fanout._checkFence(self._fanout, self._consumer)
    assert(Class.isInstance(eligible, Result), "invalid_log_pump_fence_check")
    if not eligible.ok then return eligible end
    for _, entry in ipairs(self._routes) do
        if getmetatable(entry.adapter._completions) ~= Completions then return Pump._results.stopAdapter end
        if getmetatable(entry.adapter._clock) ~= GuardedClock
            or not rawequal(entry.adapter._clock._source, self._source) then
            return Pump._results.stopClock
        end
    end
    local marks = {}
    for index, entry in ipairs(self._routes) do
        marks[index] = { name = entry.name, done = false }
    end
    local failureState = { ok = false, error = "log_pump_stop_admission_unknown", value = false }
    local job = {
        routes = marks, deadline = deadline, expectedId = self._completions._nextId,
        admissionState = failureState, admissionFailure = Result._create(failureState),
        phase = "admitting", fenceAttempted = false,
        fenceState = self._fanout._closing and "fenced" or "not_fenced",
        captured = false, published = false, stopAdapters = stopAdapters,
    }
    self._stop = job
    local admitted = Completions.createHandle(self._completions)
    local candidate = self._completions._handles[job.expectedId]
    if not Class.isInstance(admitted, Result) or not admitted.ok
        or not candidate or not rawequal(admitted.value, candidate) then
        if not candidate then
            self._stop = nil
            if Class.isInstance(admitted, Result) and not admitted.ok then return admitted end
            return Pump._results.stopAdmission
        end
        job.handle, job.failureCode, job.phase = candidate, "log_pump_stop_admission_unknown", "failed"
        job.admissionState.value = candidate
        return job.admissionFailure
    end
    job.handle = candidate
    local sealed = Completions.makeIrreversible(self._completions, candidate, candidate:getGeneration())
    assert(Class.isInstance(sealed, Result) and sealed.ok, "log_pump_stop_seal_failed")
    job.fenceAttempted = true
    local fenced = Fanout.fenceAdmission(self._fanout, self._consumer)
    assert(Class.isInstance(fenced, Result) and type(fenced.ok) == "boolean", "invalid_log_pump_fence")
    if not fenced.ok then
        if self._fanout._closing then
            if job.fenceState ~= "fenced" then job.fenceState = "unknown" end
            self._stopping = true
        end
        job.failureCode, job.phase = fenced.error, "failed"
        job.admissionState.error, job.admissionState.value = fenced.error, candidate
        return job.admissionFailure
    end
    local confirmed = Fanout._checkFence(self._fanout, self._consumer)
    assert(self._fanout._closing and Class.isInstance(confirmed, Result) and confirmed.ok,
        "invalid_log_pump_fence_commit")
    job.fenceState, self._stopping = "fenced", true
    local captured, failure = Pump._watermarks(self)
    if not captured then
        job.failureCode, job.phase = failure.error, "failed"
        job.admissionState.error, job.admissionState.value = failure.error, candidate
        return job.admissionFailure
    end
    confirmed = Fanout._checkFence(self._fanout, self._consumer)
    assert(self._fanout._closing and Class.isInstance(confirmed, Result) and confirmed.ok,
        "invalid_log_pump_fence_snapshot")
    for index, mark in ipairs(captured) do
        assert(mark.watermark == self._routes[index].route.queue._lastSequence, "invalid_log_pump_stop_watermark")
    end
    job.routes, job.captured, job.phase = captured, true, "draining"
    return admitted
end

--- Fences all producers and admits an independently owned asynchronous drain-and-stop barrier.
--- @param options table? Deadline and stopAdapters flag; defaults to two seconds and true.
--- @param driver table? Exact claimed driver, or nil while unclaimed.
--- @return SyncResult result Stop handle, or explicit refusal and any admitted handle.
function Pump:stop(options, driver)
    if self._disposed or self._retiring or self._closing or self._stopping then return Pump._results.closed end
    if self._busy then return Pump._results.busy end
    if not Pump._authorized(self, driver) then return Pump._results.driver end
    if self._stop then return Pump._results.stopBusy end
    if not self._clock or not self._completions then return Pump._results.stopUnsupported end
    self._busy = true
    local ok, result = pcall(Pump._requestStop, self, options)
    local job = self._stop
    if not ok then
        result = nil
        if job then
            local candidate = job.handle or self._completions._handles[job.expectedId]
            if candidate then
                job.handle, job.failureCode, job.phase = candidate, "log_pump_stop_admission_unknown", "failed"
                if job.fenceAttempted then
                    if job.fenceState ~= "fenced" then job.fenceState = "unknown" end
                    self._stopping = true
                end
                job.admissionState.value = candidate
                result = job.admissionFailure
            else self._stop = nil end
        end
    end
    self._busy = false
    if not ok and not result then return Pump._results.stopAdmission end
    return result
end

--- Creates immutable bounded per-route completion evidence without exposing any leases.
--- @param barrier SyncLogPumpBarrier Captured operation.
--- @param code string? Failure classification; defaults to success when nil.
--- @return SyncResult result Independent immutable completion outcome.
function Pump._barrierResult(barrier, code)
    local routes = {}
    for index, mark in ipairs(barrier.routes) do
        routes[index] = Fanout._view({
            name = mark.name, watermark = mark.watermark,
            outcome = mark.done and "accepted" or "unknown",
        })
    end
    local evidence = Fanout._view({
        count = #routes, routes = Fanout._view(routes),
        outcome = code and "unknown" or "accepted",
    })
    if code then return Result.failure(code, evidence) end
    return Result.success(evidence)
end

--- Creates immutable route-delivery, fence and adapter-stop evidence.
--- @param job SyncLogPumpStop Captured stop operation.
--- @param entries SyncLogRoutePumpEntry[] Fixed pump route bindings.
--- @param code string? Failure classification; defaults to success when nil.
--- @return SyncResult result Independent immutable completion outcome.
function Pump._stopResult(job, entries, code)
    local routes = {}
    for index, mark in ipairs(job.routes) do
        local entry = entries[index]
        local stopped = entry.stopDone and entry.stopOutcome
            or ((entry.stopAttempted or entry.stopUncertain) and "unknown" or "not_started")
        routes[index] = Fanout._view({
            name = mark.name, watermark = mark.watermark,
            outcome = mark.done and "accepted" or "unknown", adapter = stopped,
        })
    end
    local evidence = Fanout._view({
        count = #routes, routes = Fanout._view(routes), captured = job.captured,
        fence = job.fenceState, outcome = code and "unknown" or "stopped",
    })
    if code then return Result.failure(code, evidence) end
    return Result.success(evidence)
end

--- Advances only stop decisions after checking the shared source deadline and route evidence.
--- @param now number? One trusted observation, absent on clock failure.
--- @param clockReason string? Safe clock failure, absent with a trusted observation.
--- @return boolean healthy Whether this decision is not blocked by an internal fault.
function Pump:_decideStop(now, clockReason)
    local job = self._stop
    if not job or job.result or job.published then return true end
    local code, healthy, finished = job.failureCode, true, false
    if code then healthy = false
    elseif self._closing then code = "log_pump_stop_interrupted"
    elseif not now then code, healthy = clockReason or "log_pump_stop_clock_unknown", false
    elseif now >= job.deadline then code = "log_pump_stop_timeout"
    elseif job.phase == "draining" then
        local drained = true
        for index, mark in ipairs(job.routes) do
            local entry = self._routes[index]
            if not mark.done then
                drained = false
                if entry.fault or entry.uncertain or entry.disabled then code = "log_pump_stop_unknown" end
            end
        end
        if drained then
            if job.stopAdapters then job.phase = "stopping" else finished = true end
        end
    elseif job.phase == "stopping" then
        finished = true
        for _, entry in ipairs(self._routes) do
            if entry.stopFault or entry.stopUncertain then code = "log_pump_stop_unknown" end
            if not entry.stopDone then finished = false end
        end
    end
    if code or finished then
        local sealed = Completions.makeIrreversible(self._completions, job.handle, job.handle:getGeneration())
        if not sealed.ok and sealed.error ~= "cancellation_pending" then return false end
        if sealed.error == "cancellation_pending" then code = "log_pump_stop_cancelled" end
        job.result = Pump._stopResult(job, self._routes, code)
        if not code then self._stopped = true end
    end
    return healthy
end

--- Publishes stop evidence once and retains unresolved adapter-control ownership.
--- @return boolean healthy Whether publication was proved or no publication was attempted.
function Pump:_publishStop()
    local job = self._stop
    if not job then return true end
    if job.result and not job.published then
        local handle = job.handle
        local ok, admitted = pcall(Completions.complete, self._completions, handle,
            handle:getGeneration(), job.result)
        local published = ok and Class.isInstance(admitted, Result) and admitted.ok
        if not published then
            published = rawequal(rawget(handle, "_result"), job.result)
                and (rawget(handle, "_state") == "succeeded" or rawget(handle, "_state") == "failed")
        end
        if not published then return false end
        job.published = true
    end
    if job.published then
        for _, entry in ipairs(self._routes) do
            if entry.stopHandle or entry.stopOtherHandle or entry.stopUncertain or entry.stopCleanup then return true end
        end
        self._stop = nil
    end
    return true
end

--- Selects and seals terminal decisions without dispatching callbacks or losing pending handles.
--- @param now number? One trusted observation, absent on clock failure.
--- @param clockReason string? Safe clock failure, absent with a trusted observation.
--- @return boolean healthy Whether all terminal decisions could be sealed.
function Pump:_decideBarriers(now, clockReason)
    local healthy = true
    for _, barrier in ipairs(self._barriers) do
        if not barrier.result then
            local code, complete = nil, true
            if barrier.admissionUnknown then
                code, healthy = "log_pump_flush_admission_unknown", false
            elseif barrier.handle:isCancellationRequested() then code = "log_pump_flush_cancelled"
            elseif self._closing then code = "log_pump_flush_interrupted"
            elseif not now then
                code, healthy = clockReason or "log_pump_flush_clock_unknown", false
            elseif now >= barrier.deadline then code = "log_pump_flush_timeout"
            else
                for index, mark in ipairs(barrier.routes) do
                    if not mark.done then
                        complete = false
                        local entry = self._routes[index]
                        if entry.fault or entry.uncertain or entry.disabled then code = "log_pump_flush_unknown" end
                    end
                end
            end
            if code or complete then
                local sealed = Completions.makeIrreversible(
                    self._completions, barrier.handle, barrier.handle:getGeneration())
                if sealed.ok or sealed.error == "cancellation_pending" then
                    if sealed.error == "cancellation_pending" then code = "log_pump_flush_cancelled" end
                    barrier.result = Pump._barrierResult(barrier, code)
                else healthy = false end
            end
        end
    end
    return healthy
end

--- Publishes latched results once, retaining failed or indeterminate publication for retry.
--- @return boolean healthy Whether all attempted publications were proved complete.
function Pump:_publishBarriers()
    local healthy, index = true, 1
    while index <= #self._barriers do
        local barrier = self._barriers[index]
        if barrier.result then
            local handle = barrier.handle
            local ok, admitted = pcall(Completions.complete, self._completions, handle,
                handle:getGeneration(), barrier.result)
            local published = ok and Class.isInstance(admitted, Result) and admitted.ok
            if not published then
                published = rawequal(rawget(handle, "_result"), barrier.result)
                    and (rawget(handle, "_state") == "succeeded" or rawget(handle, "_state") == "failed")
            end
            if published then table.remove(self._barriers, index)
            else healthy, index = false, index + 1 end
        else index = index + 1 end
    end
    return healthy
end

--- Checks exact memory delivery evidence against the retained immutable batch.
--- @param entry SyncLogRoutePumpEntry Route with a retained batch.
--- @param terminal any Candidate terminal result.
--- @return "accepted"|"rejected"|"unknown" outcome Conservative complete-batch classification.
function Pump._classify(entry, terminal)
    if not Class.isInstance(terminal, Result) or type(terminal.ok) ~= "boolean" then return "unknown" end
    local evidence, batch = terminal.value, entry.batch
    if type(evidence) ~= "table" or not batch then return "unknown" end
    if evidence.records ~= batch:getCount() or evidence.bytes ~= batch:getBytes()
        or evidence.firstSequence ~= batch.firstSequence or evidence.lastSequence ~= batch.lastSequence then
        return "unknown"
    end
    if terminal.ok and evidence.outcome == "accepted" and evidence.acceptedRecords == entry.records
        and evidence.rejectedRecords == 0 and evidence.unknownRecords == 0 then return "accepted" end
    if not terminal.ok and evidence.outcome == "rejected" and evidence.acceptedRecords == 0
        and evidence.rejectedRecords == entry.records and evidence.unknownRecords == 0 then return "rejected" end
    return "unknown"
end

--- Releases a proved accepted prefix, deferring only a known no-effect busy refusal.
--- @param entry SyncLogRoutePumpEntry Binding with retired accepted write.
--- @return nil
function Pump:_release(entry)
    local released = Fanout.releaseBatch(self._fanout, entry.name, entry.batch, self._consumer)
    assert(Class.isInstance(released, Result) and type(released.ok) == "boolean", "invalid_log_pump_release")
    if not released.ok then
        if released.error == "log_fanout_in_use" then
            entry.cleanupFault = true
        else
            entry.fault, entry.uncertain = "log_pump_release_unknown", true
        end
        return
    end
    entry.batch, entry.cleanupFault = nil, false
end

--- Progresses one retained adapter handle and resolves only proved complete acceptance.
--- @param entry SyncLogRoutePumpEntry Owned in-flight binding.
--- @return nil
function Pump:_progress(entry)
    local handle = entry.handle
    if not entry.outcome then
        local terminal = handle:result()
        if not terminal then
            local updated = Memory.update(entry.adapter, self._consumer)
            if not Class.isInstance(updated, Result) or not updated.ok then entry.fault = "log_pump_adapter_failed" end
            terminal = handle:result()
        end
        if not terminal then return end
        local classified, outcome = pcall(Pump._classify, entry, terminal)
        entry.outcome = classified and outcome or "unknown"
        if entry.outcome ~= "accepted" and not entry.fault then entry.fault = "log_pump_delivery_failed" end
    end
    local retired = handle:dispose()
    if not Class.isInstance(retired, Result) or not retired.ok then
        entry.cleanupFault = true
        return
    end
    entry.handle, entry.cleanupFault = nil, false
    if entry.outcome ~= "accepted" or entry.uncertain then return end
    Pump._release(self, entry)
end

--- Attempts one idle route prefix without retrying any failed or uncertain admission.
--- @param entry SyncLogRoutePumpEntry Idle fixed route.
--- @param mark SyncLogPumpBarrierRoute? Captured boundary, or nil for ordinary pumping.
--- @return nil
function Pump:_submit(entry, mark)
    local peeked
    if mark then peeked = Fanout.peekBatchThrough(self._fanout, entry.name, mark.watermark, self._consumer)
    else peeked = Fanout.peekBatch(self._fanout, entry.name, self._consumer) end
    assert(Class.isInstance(peeked, Result), "invalid_log_pump_peek")
    if not peeked.ok then
        if peeked.error == "log_route_empty" and mark then mark.done = true
        elseif peeked.error ~= "log_route_empty" and peeked.error ~= "log_fanout_in_use" then
            entry.fault = "log_pump_peek_failed"
            entry.uncertain = true
        end
        return
    end
    local batch = peeked.value
    assert(Class.isInstance(batch, Batch), "invalid_log_pump_batch")
    entry.batch, entry.records = batch, batch:getCount()
    entry.firstSequence, entry.lastSequence, entry.outcome = batch.firstSequence, batch.lastSequence, nil
    local admitted = Memory.writeBatch(entry.adapter, batch, nil, self._consumer)
    assert(Class.isInstance(admitted, Result), "invalid_log_pump_admission")
    if admitted.ok or admitted.value ~= nil then
        entry.handle = admitted.value
        assert(entry.adapter._consumerWrite == entry.handle and entry.handle ~= nil, "invalid_log_pump_handle")
    end
    if not admitted.ok then
        entry.fault = "log_pump_admission_failed"
        if not entry.handle then entry.uncertain = true end
    end
end

--- Requests one adapter stop after every captured route prefix has been resolved.
--- @param entry SyncLogRoutePumpEntry Bound destination to stop.
--- @param job SyncLogPumpStop Current irreversible stop barrier.
--- @return nil
function Pump:_startStop(entry, job)
    entry.stopAttempted = true
    entry.stopTarget = entry.adapter._lastWrite
    local admitted = Memory.stop(entry.adapter, { deadline = job.deadline }, self._consumer)
    assert(Class.isInstance(admitted, Result) and type(admitted.ok) == "boolean", "invalid_log_pump_stop_admission")
    local actual = rawget(entry.adapter, "_consumerControl")
    if actual and rawget(actual, "_state") == "disposed" then actual = nil end
    local reported = admitted.value
    if reported ~= nil then entry.stopHandle = reported end
    if actual and not entry.stopHandle then entry.stopHandle = actual end
    if actual and entry.stopHandle and not rawequal(actual, entry.stopHandle) then
        entry.stopOtherHandle, entry.stopFault, entry.stopUncertain = actual, true, true
        return
    end
    if entry.stopHandle then
        if not rawequal(entry.stopHandle, actual) then
            entry.stopFault, entry.stopUncertain = true, true
        elseif not admitted.ok then entry.stopFault = true end
        return
    end
    if admitted.ok then
        entry.stopFault, entry.stopUncertain = true, true
    elseif admitted.error == "log_adapter_in_use" or admitted.error == "log_adapter_consumer_handles"
        or admitted.error == "handle_capacity" or admitted.error == "completion_in_use" then
        entry.stopAttempted = false
    elseif admitted.error == "log_operation_timeout" or admitted.error == "handle_initialization_failed" then
        entry.stopFault = true
    else entry.stopFault, entry.stopUncertain = true, true end
end

--- Resolves and retires a retained adapter stop handle without replaying control work.
--- @param entry SyncLogRoutePumpEntry Binding with a retained adapter stop.
--- @return nil
function Pump:_progressStop(entry)
    local handle = entry.stopHandle
    if not entry.stopOutcome then
        if entry.stopUncertain then return end
        local terminal = handle:result()
        if not terminal then
            local updated = Memory.update(entry.adapter, self._consumer)
            if not Class.isInstance(updated, Result) or not updated.ok then entry.stopFault = true end
            terminal = handle:result()
        end
        if not terminal then return end
        local valid = Class.isInstance(terminal, Result) and type(terminal.ok) == "boolean"
            and type(terminal.value) == "table" and entry.adapter._state == "stopped"
            and not entry.adapter._control and not entry.adapter._write
        if not valid then
            entry.stopOutcome, entry.stopFault, entry.stopUncertain = "unknown", true, true
        elseif terminal.ok and terminal.value.rejectedRecords == 0 and terminal.value.unknownRecords == 0
            and terminal.value.unresolvedRecords == 0 and terminal.value.priorFailure == nil
            and not entry.adapter._writeFailure
            and type(terminal.value.acceptedRecords) == "number" and terminal.value.acceptedRecords >= 0
            and terminal.value.acceptedRecords <= limits:get("sequenceValue")
            and terminal.value.acceptedRecords % 1 == 0
            and type(terminal.value.countsSaturated) == "boolean"
            and (not terminal.value.countsSaturated or terminal.value.acceptedRecords == limits:get("sequenceValue"))
            and terminal.value.watermark == (entry.stopTarget and entry.stopTarget.lastSequence or nil)
            and (not entry.stopTarget or (Class.isInstance(entry.stopTarget.result, Result)
                and entry.stopTarget.result.ok and terminal.value.acceptedRecords >= entry.stopTarget.count))
            and rawequal(terminal.value.delivery,
                entry.stopTarget and entry.stopTarget.result and entry.stopTarget.result.value or nil) then
            entry.stopOutcome = "stopped"
        elseif not terminal.ok then entry.stopOutcome, entry.stopFault = "failed", true
        else entry.stopOutcome, entry.stopFault, entry.stopUncertain = "unknown", true, true end
    end
    local retired = handle:dispose()
    if not Class.isInstance(retired, Result) or not retired.ok then
        entry.stopCleanup = true
        return
    end
    entry.stopHandle, entry.stopCleanup, entry.stopDone = nil, false, true
end

--- Contains an interrupted control visit while retaining any recoverable adapter handles.
--- @param entry SyncLogRoutePumpEntry Fixed route binding.
--- @param job SyncLogPumpStop Retained stop operation.
--- @param starting boolean Whether this visit starts rather than progresses a stop.
--- @return nil
function Pump:_visitStop(entry, job, starting)
    local ok
    if starting then ok = pcall(Pump._startStop, self, entry, job)
    else ok = pcall(Pump._progressStop, self, entry) end
    if ok then return end
    entry.stopFault = true
    local candidate = rawget(entry.adapter, "_consumerControl")
    if type(candidate) == "table" and rawget(candidate, "_state") ~= "disposed" then
        if entry.stopHandle and not rawequal(entry.stopHandle, candidate) then
            entry.stopOtherHandle, entry.stopUncertain = candidate, true
        else entry.stopHandle = candidate end
    end
    if not entry.stopHandle or (candidate and not rawequal(candidate, entry.stopHandle))
        or type(entry.stopHandle) ~= "table" then entry.stopUncertain = true end
end

--- Visits one route, preserving its owned references if an unexpected operation raises.
--- @param entry SyncLogRoutePumpEntry Fixed route selected for this update.
--- @param index integer Selected route's fixed index.
--- @return nil
function Pump:_visit(entry, index)
    local stop = self._stop
    if entry.handle then
        Pump._progress(self, entry)
    elseif entry.stopHandle then
        Pump._visitStop(self, entry, stop, false)
    elseif entry.batch and entry.outcome == "accepted" and not entry.uncertain then
        Pump._release(self, entry)
    elseif stop and stop.phase == "stopping" and not stop.result and not self._closing
        and not entry.stopDone and not entry.stopFault and not entry.stopUncertain then
        Pump._visitStop(self, entry, stop, true)
    elseif not entry.fault and not entry.disabled and not self._closing then
        for _, barrier in ipairs(self._barriers) do
            local mark = barrier.routes[index]
            if not barrier.result and not mark.done then
                Pump._submit(self, entry, mark)
                return
            end
        end
        if stop and stop.phase == "draining" and not stop.result then
            local mark = stop.routes[index]
            if not mark.done then Pump._submit(self, entry, mark) end
        elseif not self._stopping and #self._barriers == 0 then
            Pump._submit(self, entry)
        end
    end
end

--- Advances at most one round-robin route without dispatching shared completion observers.
--- @param driver table? Exact claimed driver, or nil while unclaimed.
--- @return SyncResult result Bounded progress or an explicit retained route fault.
function Pump:update(driver)
    if self._disposed or self._retiring then return Pump._results.closed end
    if self._busy then return Pump._results.busy end
    if not Pump._authorized(self, driver) then return Pump._results.driver end
    self._busy = true
    local index = self._cursor
    local entry = self._routes[index]
    self._cursor = self._cursor % #self._routes + 1
    local barrierFault, now, reason = false, nil, nil
    if #self._barriers > 0 or (self._stop and not self._stop.result) then
        local clockOk
        clockOk, now, reason = pcall(GuardedClock.now, self._clock)
        if not clockOk or (now ~= nil and (type(now) ~= "number" or now ~= now
            or now < 0 or now > limits:get("clockSeconds"))) then
            now, reason = nil, "log_pump_flush_clock_unknown"
        end
        local decided, healthy = pcall(Pump._decideBarriers, self, now, reason)
        if not decided or not healthy then barrierFault = true end
        local stopDecided, stopHealthy = pcall(Pump._decideStop, self, now, reason)
        if not stopDecided or not stopHealthy then barrierFault = true end
    end
    local ok = pcall(Pump._visit, self, entry, index)
    if not ok then
        entry.fault = "log_pump_update_failed"
        entry.uncertain = true
        if not entry.handle then
            local candidate = rawget(entry.adapter, "_consumerWrite")
            if type(candidate) == "table" and rawget(candidate, "_state") ~= "disposed" then
                entry.handle = candidate
            end
        end
    end
    if #self._barriers > 0 then
        local decided, healthy = pcall(Pump._decideBarriers, self, now, reason)
        if not decided or not healthy then barrierFault = true end
        local published, publishHealthy = pcall(Pump._publishBarriers, self)
        if not published or not publishHealthy then barrierFault = true end
    end
    if self._stop then
        local decided, healthy = pcall(Pump._decideStop, self, now, reason)
        if not decided or not healthy then barrierFault = true end
        local published, publishHealthy = pcall(Pump._publishStop, self)
        if not published or not publishHealthy then barrierFault = true end
    end
    self._busy = false
    if barrierFault then return Pump._results.failed end
    for _, route in ipairs(self._routes) do
        if route.fault or route.cleanupFault or route.stopFault or route.stopUncertain
            or route.stopCleanup then return Pump._results.failed end
    end
    return Pump._results.done
end

--- Returns a proved rejection while the pump guard excludes reentrant operations.
--- @param entry SyncLogRoutePumpEntry Binding with a terminal zero-effect rejection.
--- @return boolean returned Whether the lease was returned rather than temporarily busy.
function Pump:_returnRejected(entry)
    local returned = Fanout.returnBatch(self._fanout, entry.name, entry.batch, self._consumer)
    assert(Class.isInstance(returned, Result) and type(returned.ok) == "boolean", "log_pump_return_failed")
    if not returned.ok and returned.error == "log_fanout_in_use" then return false end
    assert(returned.ok, "log_pump_return_failed")
    entry.batch, entry.disabled = nil, true
    return true
end

--- Returns a proved zero-effect terminal rejection to its route without retrying or dropping records.
--- @param name string Fixed route identifier.
--- @param driver table? Exact claimed driver, or nil while unclaimed.
--- @return SyncResult result Explicit return or retained-ownership refusal.
function Pump:returnRejected(name, driver)
    if self._disposed or self._retiring then return Pump._results.closed end
    if self._busy then return Pump._results.busy end
    if not Pump._authorized(self, driver) then return Pump._results.driver end
    local selected
    for _, entry in ipairs(self._routes) do
        if entry.name == name then selected = entry; break end
    end
    if not selected or selected.outcome ~= "rejected" or selected.uncertain or selected.handle
        or selected.cleanupFault or not selected.batch then return Pump._results.pending end
    self._busy = true
    local ok, returned = pcall(Pump._returnRejected, self, selected)
    if not ok then selected.fault, selected.uncertain = "log_pump_return_unknown", true end
    self._busy = false
    if not ok or selected.uncertain then return Pump._results.failed end
    if not returned then return Pump._results.busy end
    return Pump._results.done
end

--- Prevents further batch admission while retaining every already leased route and handle.
--- @param driver table? Exact claimed driver, or nil while unclaimed.
--- @return SyncResult result Fence or reentrant refusal.
function Pump:close(driver)
    if self._disposed or self._retiring then return Pump._results.closed end
    if self._busy then return Pump._results.busy end
    if not Pump._authorized(self, driver) then return Pump._results.driver end
    self._closing = true
    return Pump._results.done
end

--- Reports bounded passive route progress without exposing batches or operation handles.
--- @return SyncLogRoutePumpStatus status Caller-owned lifecycle and per-route observations.
function Pump:status()
    local routes = {}
    for index, entry in ipairs(self._routes) do
        routes[index] = {
            name = entry.name, writing = entry.handle ~= nil, retained = entry.batch ~= nil,
            records = entry.batch and entry.records or 0, firstSequence = entry.firstSequence,
            lastSequence = entry.lastSequence, outcome = entry.outcome, fault = entry.fault,
            cleanupPending = entry.cleanupFault, uncertain = entry.uncertain, disabled = entry.disabled,
            stopping = entry.stopHandle ~= nil, stopOutcome = entry.stopOutcome, stopDone = entry.stopDone or false,
            stopFault = entry.stopFault or false, stopUncertain = entry.stopUncertain or false,
            stopCleanupPending = entry.stopCleanup or false,
        }
    end
    return {
        state = self._disposed and "disposed" or (self._closing and "closing"
            or (self._stopped and "stopped" or (self._stopping and "stopping" or "open"))),
        busy = self._busy, flushes = #self._barriers, stopPending = self._stop ~= nil, routes = routes,
        driverClaimed = self._driver ~= nil, retiring = self._retiring,
    }
end

--- Detaches only bindings still owned by this pump and releases owned resources in retryable order.
--- @return nil
function Pump:_retire()
    for _, entry in ipairs(self._routes) do
        if rawequal(entry.adapter._consumer, self._consumer) then
            assert(Memory.detachConsumer(entry.adapter, self._consumer).ok, "log_pump_adapter_detach_failed")
        end
        if rawequal(entry.route.consumer, self._consumer) then
            assert(Fanout.detachRoute(self._fanout, entry.name, self._consumer).ok, "log_pump_route_detach_failed")
        end
    end
    if self._clock then self._clock:dispose(); self._clock = nil end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._capacity then
        assert(self._capacity:release().ok, "log_pump_reservation_release_failed")
        self._capacity = nil
    end
    self._source, self._completions = nil, nil
    self._fanout, self._consumer, self._driver, self._routes, self._disposed = nil, nil, nil, {}, true
    self._retiring = false
end

--- Retires a closed, idle, nonquarantined pump without closing its borrowed destinations.
--- @param driver table? Exact claimed driver, or nil while unclaimed.
--- @return SyncResult result Disposal or explicit retained, reentrant, or retryable cleanup refusal.
function Pump:dispose(driver)
    if self._disposed then return Pump._results.done end
    if self._busy then return Pump._results.busy end
    if not Pump._authorized(self, driver) then return Pump._results.driver end
    if not self._closing and not self._stopped then return Pump._results.pending end
    if not Pump._driverIdle(self) then return Pump._results.pending end
    self._retiring, self._busy = true, true
    local ok = pcall(Pump._retire, self)
    self._busy = false
    if not ok then return Pump._results.cleanup end
    return Pump._results.done
end

return Pump
