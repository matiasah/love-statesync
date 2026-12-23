--- Admits immutable log records independently into a bounded owned set of route queues.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Declaration = require("statesync.core.LogDeclaration")
local Result = require("statesync.core.Result")
local Record = require("statesync.telemetry.logging.LogRecord")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local RouteQueue = require("statesync.telemetry.logging.LogRouteQueue")
local limits = Limits.bootstrap()

--- @class SyncLogFanoutRouteOptions
--- @field name string Unique fixed route identifier.
--- @field maximumRecords integer? Pending count ceiling; defaults to 1024.
--- @field maximumBytes integer? Pending logical-byte ceiling; defaults to 1048576.
--- @field maximumBatchRecords integer? Batch count ceiling; defaults to 64.
--- @field maximumBatchBytes integer? Batch logical-byte ceiling; defaults to 65536.
--- @field maximumRecordBytes integer? Record ceiling; defaults to the smaller of 8192 and batch bytes.

--- @class SyncLogFanoutOptions
--- @field budget SyncBudget Borrowed resource admission scope.
--- @field streamId string Fixed generation shared by all route records.
--- @field routes SyncLogFanoutRouteOptions[] One through eight fixed independent route declarations.
--- @field logger SyncLogger? Diagnostic parent; defaults to the budget logger.
--- @field maximumRecords integer? Global pending deliveries, one through 4096; defaults to 4096.
--- @field maximumBytes integer? Global pending logical bytes, one through 4194304; defaults to 4194304.

--- @class SyncLogFanoutRoute
--- @field name string Fixed route identifier.
--- @field queue SyncLogRouteQueue? Owned queue, absent during initialization or after cleanup.
--- @field consumer table? Exclusive consumer identity, absent when unclaimed.
--- @field lease SyncLogRecordBatch? Exact prefix exposed to the current consumer.
--- @field manualThrough integer? Greatest manually peeked sequence since explicit assurance.

--- @class SyncLogFanoutDetail
--- @field route string Fixed route identifier.
--- @field outcome "accepted"|"rejected"|"unknown"|"unattempted" Local admission outcome.
--- @field reason string? Safe local refusal code, absent for acceptance and unattempted routes.

--- @class SyncLogFanoutEvidence
--- @field outcome "accepted"|"partial"|"rejected"|"unknown" Combined local admission outcome.
--- @field accepted integer Proven route admissions.
--- @field rejected integer Proven route refusals.
--- @field unknown integer Routes whose admission effects are uncertain.
--- @field unattempted integer Routes skipped after an uncertain failure.
--- @field count integer Number of route details.
--- @field routes table<integer, SyncLogFanoutDetail> Read-only route-order evidence.

--- @class SyncLogRouteWatermark
--- @field name string Fixed claimed route identifier.
--- @field watermark integer? Inclusive last admitted sequence, or nil if none was admitted.

--- @class SyncLogRouteWatermarks
--- @field streamId string Captured stream generation.
--- @field count integer Number of claimed routes in declaration order.
--- @field routes table<integer, SyncLogRouteWatermark> Read-only bounded route observations.

--- @class SyncLogFanout
--- @field protected logger SyncLogger? Dedicated diagnostic owner.
--- @field private _budget SyncBudget? Borrowed accounting scope.
--- @field private _capacity SyncReservation? Fixed component/route metadata reservation.
--- @field private _routes SyncLogFanoutRoute[] Owned route entries.
--- @field private _names table<string, integer> Fixed route name-to-index mapping.
--- @field private _count integer Number of initialized route entries.
--- @field private _streamId string Fixed local generation.
--- @field private _maximumRecords integer Global pending delivery ceiling.
--- @field private _maximumBytes integer Global pending logical-byte ceiling.
--- @field private _lastSequence integer? Last accepted or uncertain sequence.
--- @field private _captureOwner SyncLogCapture? Exclusive borrowed producer, absent when detached.
--- @field private _closing boolean Whether admission has permanently closed.
--- @field private _busy boolean Whether an owner operation is active.
--- @field private _disposed boolean Whether owned cleanup completed.
--- @field private _fault string? Latched safe failure code.
--- @field private _results table<string, SyncResult> Shared finite non-evidence outcomes.
--- @diagnostic disable-next-line: assign-type-mismatch
local Fanout = Class.define("SyncLogFanout")
Fanout._results = {
    done = Result.success(), closed = Result.failure("log_fanout_closed"),
    busy = Result.failure("log_fanout_in_use"), record = Result.failure("invalid_log_fanout_record"),
    stream = Result.failure("log_fanout_stream"), order = Result.failure("log_fanout_order"),
    route = Result.failure("unknown_log_route"), pending = Result.failure("log_fanout_pending"),
    cleanup = Result.failure("log_fanout_disposal_failed"), unknown = Result.failure("log_fanout_unknown"),
    owned = Result.failure("log_fanout_owned"),
    consumer = Result.failure("log_route_consumer_owned"), identity = Result.failure("invalid_log_consumer"),
    lease = Result.failure("log_route_consumer_pending"), watermark = Result.failure("invalid_log_watermark"),
    snapshot = Result.failure("log_fanout_snapshot_failed"),
}

--- Rejects ordinary mutation of returned local admission evidence.
--- @param _self any Target evidence, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function Fanout._immutable(_self, _key, _value)
    error("log_fanout_evidence_is_immutable", 2)
end

--- Publishes an owner-free read-only view over captured bounded evidence.
--- @param state table Owned evidence fields.
--- @return table view Immutable lookup proxy.
function Fanout._view(state)
    return setmetatable({}, { __index = state, __newindex = Fanout._immutable, __metatable = false })
end

--- Copies a fixed dense route declaration before acquiring resources or invoking diagnostics.
--- @param input any Candidate plain route array.
--- @return table[] routes Owned validated options in route order.
function Fanout._captureRoutes(input)
    assert(type(input) == "table" and getmetatable(input) == nil, "invalid_log_fanout_routes")
    local copied, names, count = {}, {}, 0
    for index, value in next, input do
        count = count + 1
        assert(count <= limits:get("logRoutes"), "log_fanout_route_capacity")
        assert(type(index) == "number" and index >= 1 and index <= limits:get("logRoutes")
            and index % 1 == 0, "invalid_log_fanout_route_index")
        assert(type(value) == "table" and getmetatable(value) == nil, "invalid_log_fanout_route")
        local route = {}
        for key, option in next, value do
            assert(key == "name" or key == "maximumRecords" or key == "maximumBytes"
                or key == "maximumBatchRecords" or key == "maximumBatchBytes"
                or key == "maximumRecordBytes", "invalid_log_fanout_route_option")
            route[key] = option
        end
        copied[index] = route
    end
    assert(count > 0, "empty_log_fanout")
    for index = 1, count do
        local route = assert(copied[index], "invalid_log_fanout_route_index")
        Declaration.validateName(route.name, false)
        assert(not names[route.name], "duplicate_log_fanout_route")
        names[route.name] = true
        route.maximumRecords, route.maximumBytes, route.maximumBatchRecords,
            route.maximumBatchBytes, route.maximumRecordBytes = RouteQueue._captureLimits(route)
    end
    return copied
end

--- Initializes dedicated diagnostics and retains any nested failed queue owner for cleanup retry.
--- @param parent SyncLogger Validated diagnostic parent.
--- @param declarations table[] Owned copied route declarations.
--- @return nil
function Fanout:_initialize(parent, declarations)
    self.logger = LoggerFactory.derive(parent, "LogFanout")
    for index, config in ipairs(declarations) do
        local entry = { name = config.name }
        self._routes[index], self._names[entry.name], self._count = entry, index, index
        local ok, queue = pcall(RouteQueue.new, RouteQueue, {
            budget = self._budget, streamId = self._streamId, logger = self.logger,
            maximumRecords = config.maximumRecords, maximumBytes = config.maximumBytes,
            maximumBatchRecords = config.maximumBatchRecords, maximumBatchBytes = config.maximumBatchBytes,
            maximumRecordBytes = config.maximumRecordBytes,
        })
        if not ok then
            if Class.isInstance(queue, RouteQueue) then entry.queue = queue end
            error("log_fanout_route_initialization_failed", 2)
        end
        entry.queue = queue
    end
end

--- Constructs fixed independent pending routes without attaching adapters, clocks or output.
--- @param options SyncLogFanoutOptions Fixed budget, generation, route declarations and limits.
--- @return SyncLogFanout fanout Empty owner of independently reserved route queues.
function Fanout:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_log_fanout_options")
    for key in next, options do
        assert(key == "budget" or key == "streamId" or key == "routes" or key == "logger"
            or key == "maximumRecords" or key == "maximumBytes", "invalid_log_fanout_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget), "invalid_log_fanout_budget")
    assert(Record._validStream(options.streamId), "invalid_log_stream")
    local routes = Fanout._captureRoutes(options.routes)
    local maxRecords, maxBytes = options.maximumRecords, options.maximumBytes
    if maxRecords == nil then maxRecords = limits:get("logCaptureRecords") * 4 end
    if maxBytes == nil then maxBytes = limits:get("logCaptureBytes") * 4 end
    assert(RouteQueue._validLimit(maxRecords, 1, limits:get("logCaptureRecords") * 4), "invalid_log_fanout_record_limit")
    assert(RouteQueue._validLimit(maxBytes, 1, limits:get("logCaptureBytes") * 4), "invalid_log_fanout_byte_limit")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _streamId = options.streamId, _routes = {}, _names = {}, _count = 0,
        _maximumRecords = maxRecords, _maximumBytes = maxBytes,
        _closing = false, _busy = false, _disposed = false,
    }, self)
    assert(Class.isInstance(owner, Fanout), "invalid_log_fanout_class")
    local admission = budget:reserve({ items = #routes + 1 })
    assert(admission.ok, "log_fanout_capacity_unavailable")
    owner._capacity = admission.value
    if not pcall(Fanout._initialize, owner, parent, routes) then
        owner._closing, owner._fault = true, "log_fanout_initialization_failed"
        if not pcall(Fanout._retire, owner) then error(owner, 0) end
        error("log_fanout_initialization_failed", 2)
    end
    return owner
end

--- Counts all route-held deliveries without advancing queues, clocks or adapters.
--- @return integer records Sum of pending route records.
--- @return integer bytes Sum of pending route logical bytes.
function Fanout:_totals()
    local records, bytes = 0, 0
    for index = 1, self._count do
        local queue = self._routes[index].queue
        if queue then
            local status = queue:status()
            records, bytes = records + status.records, bytes + status.bytes
        end
    end
    return records, bytes
end

--- Exclusively binds one same-scope producer without transferring fanout ownership.
--- @param capture SyncLogCapture Prospective borrowed producer.
--- @return nil
function Fanout:_attach(capture)
    assert(not self._closing and not self._busy and not self._captureOwner, "log_fanout_unavailable")
    assert(capture._budget == self._budget and capture._streamId == self._streamId, "log_fanout_scope_mismatch")
    self._captureOwner = capture
end

--- Removes the exact producer binding without releasing any pending route records.
--- @param capture SyncLogCapture Bound producer.
--- @return nil
function Fanout:_detach(capture)
    assert(not self._busy and self._captureOwner == capture, "log_fanout_binding_invalid")
    self._captureOwner = nil
end

--- Checks known count/byte availability without reserving or inspecting dynamic values.
--- @param level string Registered severity.
--- @return boolean enabled Whether at least one route might accept a record.
function Fanout:_enabled(level)
    if self._closing or self._busy then return false end
    local records, bytes = Fanout._totals(self)
    local recordLimit, byteLimit = self._maximumRecords, self._maximumBytes
    if level ~= "error" then
        recordLimit, byteLimit = math.floor(recordLimit * 0.75), math.floor(byteLimit * 0.75)
    end
    if records >= recordLimit or bytes >= byteLimit then return false end
    for index = 1, self._count do
        local route = self._routes[index].queue
        if route and not route._closing then
            local status = route:status()
            local routeRecords, routeBytes = route._maximumRecords, route._maximumBytes
            if level ~= "error" then
                routeRecords, routeBytes = math.floor(routeRecords * 0.75), math.floor(routeBytes * 0.75)
            end
            if status.records < routeRecords and status.bytes < routeBytes then return true end
        end
    end
    return false
end

--- Publishes immutable per-route evidence after a bounded admission attempt.
--- @param details table[] Owned detail values in fixed route order.
--- @param accepted integer Proven admitted routes.
--- @param rejected integer Proven refused routes.
--- @param unknown integer Uncertain routes.
--- @param unattempted integer Routes not visited after uncertainty.
--- @return SyncResult result Explicit local fan-out evidence.
function Fanout._evidence(details, accepted, rejected, unknown, unattempted)
    local outcome = unknown > 0 and "unknown" or (accepted == 0 and "rejected"
        or (rejected > 0 and "partial" or "accepted"))
    local evidence = Fanout._view({
        outcome = outcome, accepted = accepted, rejected = rejected, unknown = unknown,
        unattempted = unattempted, count = #details, routes = Fanout._view(details),
    })
    if unknown > 0 then return Result.failure("log_fanout_unknown", evidence) end
    if accepted == 0 then return Result.failure("log_fanout_unavailable", evidence) end
    return Result.success(evidence)
end

--- Performs independent route admission with global error reserve and ordered bounded evidence.
--- @param record SyncLogRecord Already sanitized immutable canonical record.
--- @return SyncResult result Local fan-out evidence, never sink delivery.
function Fanout:_admit(record)
    if not Class.isInstance(record, Record) then return Fanout._results.record end
    if record.streamId ~= self._streamId then return Fanout._results.stream end
    if self._lastSequence ~= nil and record.sequence <= self._lastSequence then return Fanout._results.order end
    local records, bytes = Fanout._totals(self)
    local recordBytes, recordLimit, byteLimit = record:getScalarBytes(), self._maximumRecords, self._maximumBytes
    if record.level ~= "error" then
        recordLimit, byteLimit = math.floor(recordLimit * 0.75), math.floor(byteLimit * 0.75)
    end
    local details, accepted, rejected, unknown, unattempted = {}, 0, 0, 0, 0
    for index = 1, self._count do
        local entry = self._routes[index]
        local outcome, reason
        if unknown > 0 then
            outcome, unattempted = "unattempted", unattempted + 1
        elseif records >= recordLimit or recordBytes > byteLimit - bytes then
            outcome, reason, rejected = "rejected", "log_fanout_full", rejected + 1
        else
            local result = entry.queue:admit(record)
            if result.ok then
                outcome, accepted = "accepted", accepted + 1
                records, bytes = records + 1, bytes + recordBytes
            elseif result.error == "log_route_unknown" then
                outcome, reason, unknown = "unknown", result.error, unknown + 1
            else
                outcome, reason, rejected = "rejected", result.error, rejected + 1
            end
        end
        details[index] = Fanout._view({ route = entry.name, outcome = outcome, reason = reason })
    end
    if accepted > 0 or unknown > 0 then self._lastSequence = record.sequence end
    if unknown > 0 then self._closing, self._fault = true, "log_fanout_admission_unknown" end
    return Fanout._evidence(details, accepted, rejected, unknown, unattempted)
end

--- Guards one immediate route admission without advancing any destination.
--- @param record SyncLogRecord Already sanitized immutable canonical record.
--- @return SyncResult result Full/partial admission evidence or explicit refusal/uncertainty.
function Fanout:_admitGuarded(record)
    if self._closing then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    self._busy = true
    local ok, result = pcall(Fanout._admit, self, record)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_fanout_admission_failed"
        return Fanout._results.unknown
    end
    return result
end

--- Attempts manual route admission when no capture producer is bound.
--- @param record SyncLogRecord Already sanitized immutable canonical record.
--- @return SyncResult result Local evidence or explicit ownership/refusal failure.
function Fanout:admit(record)
    if self._captureOwner then return Fanout._results.owned end
    return Fanout._admitGuarded(self, record)
end

--- Admits a record only for the exact exclusively bound capture producer.
--- @param capture SyncLogCapture Bound producer identity.
--- @param record SyncLogRecord Already sanitized immutable canonical record.
--- @return SyncResult result Local evidence or explicit ownership/refusal failure.
function Fanout:_admitFrom(capture, record)
    if self._captureOwner ~= capture then return Fanout._results.owned end
    return Fanout._admitGuarded(self, record)
end

--- Claims one route for an exact table identity without changing its pending records.
--- @param name string Fixed route identifier.
--- @param consumer table Consumer identity retained until explicit detachment.
--- @return SyncResult result Claim or explicit identity, ownership, or lifecycle refusal.
function Fanout:claimRoute(name, consumer)
    if self._disposed or self._closing then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    if type(consumer) ~= "table" then return Fanout._results.identity end
    local index = type(name) == "string" and self._names[name]
    local entry = index and self._routes[index]
    if not entry or not entry.queue then return Fanout._results.route end
    if entry.consumer then return Fanout._results.consumer end
    if entry.manualThrough ~= nil then return Fanout._results.lease end
    entry.consumer = consumer
    return Fanout._results.done
end

--- Clears unclaimed peek tracking only on the caller's explicit no-outstanding-effects assurance.
--- @param name string Fixed route identifier.
--- @return SyncResult result Cleared tracking, claimed-route refusal, or lifecycle failure.
function Fanout:abandonRoutePeeks(name)
    if self._disposed then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    local index = type(name) == "string" and self._names[name]
    local entry = index and self._routes[index]
    if not entry or not entry.queue then return Fanout._results.route end
    if entry.consumer then return Fanout._results.consumer end
    entry.manualThrough = nil
    return Fanout._results.done
end

--- Detaches an exact route consumer only after its exposed prefix is released.
--- @param name string Fixed route identifier.
--- @param consumer table Exact currently attached identity.
--- @return SyncResult result Detachment, wrong-owner refusal, or retained-prefix refusal.
function Fanout:detachRoute(name, consumer)
    if self._disposed then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    local index = type(name) == "string" and self._names[name]
    local entry = index and self._routes[index]
    if not entry or not entry.queue then return Fanout._results.route end
    if type(consumer) ~= "table" or not rawequal(entry.consumer, consumer) then return Fanout._results.consumer end
    if entry.lease then return Fanout._results.lease end
    entry.consumer = nil
    return Fanout._results.done
end

--- Checks all-route fence eligibility without changing producer admission.
--- @param consumer table Exact identity currently claiming all fixed routes.
--- @return SyncResult result Eligibility, busy/ownership refusal, or retained fault.
function Fanout:_checkFence(consumer)
    if self._disposed then return Fanout._results.closed end
    if self._busy or (self._captureOwner and self._captureOwner._busy) then return Fanout._results.busy end
    if type(consumer) ~= "table" then return Fanout._results.identity end
    local capture = self._captureOwner
    if self._fault or (capture and (capture._fault or (capture._clock and capture._clock._fault))) then
        return Fanout._results.unknown
    end
    for index = 1, self._count do
        local entry = self._routes[index]
        if not entry.queue or entry.queue._fault then return Fanout._results.unknown end
        if not rawequal(entry.consumer, consumer) then return Fanout._results.consumer end
    end
    return Fanout._results.done
end

--- Permanently fences producer admission only for the exact consumer of every route.
--- @param consumer table Exact identity currently claiming all fixed routes.
--- @return SyncResult result Fence, busy/ownership refusal, or retained fault.
function Fanout:fenceAdmission(consumer)
    local checked = Fanout._checkFence(self, consumer)
    if not checked.ok then return checked end
    self._closing = true
    return Fanout._results.done
end

--- Copies the exact consumer's route watermarks while the fanout admission guard is held.
--- @param consumer table Exact currently attached route consumer.
--- @return SyncResult result Immutable snapshot or explicit ownership/fault refusal.
function Fanout:_captureRouteWatermarks(consumer)
    local routes = {}
    for index = 1, self._count do
        local entry = self._routes[index]
        if rawequal(entry.consumer, consumer) then
            local queue = assert(entry.queue, "log_route_missing")
            if queue._fault then return Fanout._results.unknown end
            assert(RouteQueue._validWatermark(queue._lastSequence), "log_route_watermark_unknown")
            routes[#routes + 1] = Fanout._view({ name = entry.name, watermark = queue._lastSequence })
        end
    end
    if #routes == 0 then return Fanout._results.consumer end
    return Result.success(Fanout._view({
        streamId = self._streamId, count = #routes, routes = Fanout._view(routes),
    }))
end

--- Atomically observes all routes claimed by one exact consumer without sealing producers.
--- @param consumer table Exact route consumer with at least one current claim.
--- @return SyncResult result Caller-owned bounded watermarks or explicit failure.
function Fanout:captureRouteWatermarks(consumer)
    if self._disposed then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    if type(consumer) ~= "table" then return Fanout._results.identity end
    if self._fault then return Fanout._results.unknown end
    self._busy = true
    local ok, result = pcall(Fanout._captureRouteWatermarks, self, consumer)
    self._busy = false
    if not ok then return Fanout._results.snapshot end
    return result
end

--- Validates and captures a concrete route result while the caller's guard is held.
--- @param result any Candidate route outcome.
--- @return boolean success Whether the route reported success.
--- @return any value Captured success value, absent on failure.
--- @return string? reason Captured safe failure code, absent on success.
function Fanout._routeResult(result)
    assert(Class.isInstance(result, Result), "invalid_log_route_result")
    local success = result.ok
    assert(type(success) == "boolean", "invalid_log_route_result")
    if success then return true, result.value, nil end
    local reason = result.error
    assert(type(reason) == "string" and reason ~= "log_route_unknown", "invalid_log_route_result")
    return false, nil, reason
end

--- Peeks and records claimed or manual ownership while the fanout guard is held.
--- @param entry SyncLogFanoutRoute Fixed route entry.
--- @return SyncResult result Validated route prefix or refusal.
function Fanout._peekRoute(entry)
    local success, batch, reason = Fanout._routeResult(entry.queue:peekBatch())
    if success then
        assert(Class.isInstance(batch, Batch), "invalid_log_route_batch")
        local last = batch.lastSequence
        assert(batch.streamId == entry.queue._streamId and type(last) == "number"
            and last >= 0 and last <= limits:get("sequenceValue")
            and last % 1 == 0, "invalid_log_route_batch")
        if entry.consumer then entry.lease = batch
        elseif entry.manualThrough == nil or last > entry.manualThrough then
            entry.manualThrough = last
        end
        return Result.success(batch)
    end
    return Result.failure(reason)
end

--- Validates an exact live queue prefix and every included sequence while the fanout is guarded.
--- @param entry SyncLogFanoutRoute Claimed fixed route.
--- @param batch any Candidate immutable prefix.
--- @param watermark integer? Inclusive boundary, or nil for an empty capture.
--- @return nil
function Fanout._validateRoutePrefix(entry, batch, watermark)
    assert(watermark ~= nil and Class.isInstance(batch, Batch), "invalid_log_route_batch")
    local queue = entry.queue
    local count, bytes = batch:getCount(), batch:getBytes()
    assert(type(count) == "number" and count >= 1 and count <= queue._batchRecords and count % 1 == 0
        and type(bytes) == "number" and bytes >= 0 and bytes <= queue._batchBytes,
        "invalid_log_route_batch")
    local first, last, actualBytes
    actualBytes = 0
    for index = 1, count do
        local record = batch:getRecord(index)
        local queued = queue._queue:peekAt(index)
        assert(rawequal(record, queued) and Class.isInstance(record, Record), "invalid_log_route_batch")
        assert(record.streamId == queue._streamId and record.sequence <= watermark
            and (last == nil or record.sequence > last), "invalid_log_route_batch")
        if not first then first = record.sequence end
        last, actualBytes = record.sequence, actualBytes + record:getScalarBytes()
    end
    assert(batch.streamId == queue._streamId and batch.firstSequence == first
        and batch.lastSequence == last and last <= watermark and bytes == actualBytes,
        "invalid_log_route_batch")
end

--- Validates a bounded queue prefix and grants its exact lease while the fanout guard is held.
--- @param entry SyncLogFanoutRoute Claimed fixed route.
--- @param watermark integer? Inclusive captured boundary, or nil for an empty capture.
--- @return SyncResult result Exact claimed prefix or explicit empty/refusal.
function Fanout._peekRouteThrough(entry, watermark)
    if entry.lease then
        if watermark == nil or entry.lease.lastSequence > watermark then return Fanout._results.lease end
        Fanout._validateRoutePrefix(entry, entry.lease, watermark)
        return Result.success(entry.lease)
    end
    local success, batch, reason = Fanout._routeResult(entry.queue:peekBatchThrough(watermark))
    if not success then
        if reason == "log_route_empty" and watermark ~= nil then
            local head = entry.queue._queue:peek()
            assert(head == nil or (Class.isInstance(head, Record) and head.sequence > watermark),
                "invalid_log_route_empty")
        end
        return Result.failure(reason)
    end
    Fanout._validateRoutePrefix(entry, batch, watermark)
    entry.lease = batch
    return Result.success(batch)
end

--- Releases an exact prefix and clears only a claimed lease after validated successful completion.
--- @param entry SyncLogFanoutRoute Fixed route entry.
--- @param batch SyncLogRecordBatch Candidate exact prefix.
--- @return SyncResult result Validated route release outcome.
function Fanout._releaseRoute(entry, batch)
    local success, value, reason = Fanout._routeResult(entry.queue:releaseBatch(batch))
    if success then
        assert(Class.isInstance(batch, Batch) and value == nil, "invalid_log_route_release")
        entry.lease = nil
        return Fanout._results.done
    end
    return Result.failure(reason)
end

--- Reads one route's bounded immutable prefix without releasing delivery responsibility.
--- @param name string Fixed route identifier.
--- @param consumer table? Exact owner when claimed; defaults to unclaimed manual access.
--- @return SyncResult result Route prefix, empty, unavailable or guarded failure.
function Fanout:peekBatch(name, consumer)
    if self._disposed then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    local index = type(name) == "string" and self._names[name]
    local entry = index and self._routes[index]
    if not entry or not entry.queue then return Fanout._results.route end
    if not rawequal(entry.consumer, consumer) then return Fanout._results.consumer end
    if entry.lease then return Result.success(entry.lease) end
    self._busy = true
    local ok, result = pcall(Fanout._peekRoute, entry)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_fanout_peek_failed"
        return Fanout._results.unknown
    end
    return result
end

--- Leases only an exact claimed prefix at or below an inclusive captured boundary.
--- @param name string Fixed route identifier.
--- @param watermark integer? Inclusive captured sequence, or nil for an empty capture.
--- @param consumer table Exact currently attached consumer.
--- @return SyncResult result Exact lease, empty prefix, conflict, or guarded failure.
function Fanout:peekBatchThrough(name, watermark, consumer)
    if self._disposed then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    local index = type(name) == "string" and self._names[name]
    local entry = index and self._routes[index]
    if not entry or not entry.queue then return Fanout._results.route end
    if type(consumer) ~= "table" or not rawequal(entry.consumer, consumer) then return Fanout._results.consumer end
    if not RouteQueue._validWatermark(watermark) then return Fanout._results.watermark end
    self._busy = true
    local ok, result = pcall(Fanout._peekRouteThrough, entry, watermark)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_fanout_peek_failed"
        return Fanout._results.unknown
    end
    return result
end

--- Releases one exact route prefix only after the caller resolves downstream effects.
--- @param name string Fixed route identifier.
--- @param batch SyncLogRecordBatch Previously peeked prefix.
--- @param consumer table? Exact owner when claimed; defaults to unclaimed manual access.
--- @return SyncResult result Exact release or explicit local failure.
function Fanout:releaseBatch(name, batch, consumer)
    if self._disposed then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    local index = type(name) == "string" and self._names[name]
    local entry = index and self._routes[index]
    if not entry or not entry.queue then return Fanout._results.route end
    if not rawequal(entry.consumer, consumer) then return Fanout._results.consumer end
    if entry.consumer and not rawequal(entry.lease, batch) then return Fanout._results.lease end
    self._busy = true
    local ok, result = pcall(Fanout._releaseRoute, entry, batch)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_fanout_release_failed"
        return Fanout._results.unknown
    end
    return result
end

--- Returns an exact claimed lease without removing records after proved zero downstream effects.
--- @param name string Fixed route identifier.
--- @param batch SyncLogRecordBatch Exact leased prefix.
--- @param consumer table Exact currently attached consumer.
--- @return SyncResult result Returned lease or explicit ownership, busy, or stale refusal.
function Fanout:returnBatch(name, batch, consumer)
    if self._disposed then return Fanout._results.closed end
    if self._busy then return Fanout._results.busy end
    if self._fault then return Fanout._results.unknown end
    local index = type(name) == "string" and self._names[name]
    local entry = index and self._routes[index]
    if not entry or not entry.queue then return Fanout._results.route end
    if type(consumer) ~= "table" or not rawequal(entry.consumer, consumer) then return Fanout._results.consumer end
    if not entry.lease or not rawequal(entry.lease, batch) then return Fanout._results.lease end
    entry.lease = nil
    return Fanout._results.done
end

--- Permanently seals admission while retaining every pending route record.
--- @return SyncResult result Successful seal or reentrant refusal.
function Fanout:close()
    if self._captureOwner then return Fanout._results.owned end
    if self._busy then return Fanout._results.busy end
    self._closing = true
    return Fanout._results.done
end

--- Reports passive global and independent route ownership without advancing any destination.
--- @return table status Caller-owned state and bounded route observations.
function Fanout:status()
    local records, bytes = Fanout._totals(self)
    local routes = {}
    for index = 1, self._count do
        local entry = self._routes[index]
        local status = entry.queue and entry.queue:status() or { state = "disposed", records = 0, bytes = 0 }
        status.name = entry.name
        status.consumerClaimed = entry.consumer ~= nil
        status.consumerPending = entry.lease ~= nil
        status.manualPeekThrough = entry.manualThrough
        routes[index] = status
    end
    return {
        state = self._disposed and "disposed" or (self._closing and "closing" or "open"),
        records = records, bytes = bytes, lastSequence = self._lastSequence, fault = self._fault, routes = routes,
        captureAttached = self._captureOwner ~= nil,
    }
end

--- Retires already empty route queues and other owned resources in retryable order.
--- @return nil
function Fanout:_retire()
    for index = 1, self._count do
        local entry = self._routes[index]
        if entry.queue then
            assert(entry.queue:dispose().ok, "log_fanout_route_disposal_failed")
            entry.queue = nil
        end
    end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._capacity then
        assert(self._capacity:release().ok, "log_fanout_reservation_release_failed")
        self._capacity = nil
    end
    self._budget, self._disposed = nil, true
end

--- Retires only after all route records are explicitly released; retries owned cleanup.
--- @return SyncResult result Success or explicit busy, pending or retryable cleanup refusal.
function Fanout:dispose()
    if self._disposed then return Fanout._results.done end
    if self._captureOwner then return Fanout._results.owned end
    if self._busy then return Fanout._results.busy end
    for index = 1, self._count do
        if self._routes[index].consumer then return Fanout._results.consumer end
        if self._routes[index].manualThrough ~= nil then return Fanout._results.lease end
    end
    if Fanout._totals(self) > 0 then return Fanout._results.pending end
    self._closing, self._busy = true, true
    local ok = pcall(Fanout._retire, self)
    self._busy = false
    if not ok then return Fanout._results.cleanup end
    return Fanout._results.done
end

return Fanout
