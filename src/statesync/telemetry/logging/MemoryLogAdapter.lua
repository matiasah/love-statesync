--- Drives bounded asynchronous structured memory delivery with explicit barriers, deadlines and reclamation.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Completions = require("statesync.core.CompletionQueue")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Adapter = require("statesync.telemetry.logging.LogAdapter")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Record = require("statesync.telemetry.logging.LogRecord")
local History = require("statesync.telemetry.logging.LogHistory")
local limits = Limits.bootstrap()

--- @class SyncMemoryLogDelivery
--- @field outcome "accepted"|"rejected"|"unknown" Proven complete retention, known zero retention or uncertain effects.
--- @field records integer Complete submitted record count.
--- @field bytes integer Complete submitted logical canonical bytes.
--- @field acceptedRecords integer Proven accepted records.
--- @field rejectedRecords integer Proven rejected records.
--- @field unknownRecords integer Records whose retention cannot safely be classified.
--- @field firstSequence integer First submitted sequence.
--- @field lastSequence integer Last submitted sequence.

--- @class SyncMemoryLogBarrier
--- @field watermark integer? Latest admitted sequence captured before later writes.
--- @field delivery SyncMemoryLogDelivery? Captured latest write's terminal evidence.
--- @field priorFailure SyncMemoryLogDelivery? First earlier write failure, excluding later admissions.
--- @field acceptedRecords integer Saturating accepted count through this barrier.
--- @field rejectedRecords integer Saturating known rejected count through this barrier.
--- @field unknownRecords integer Saturating unknown-effect count through this barrier.
--- @field unresolvedRecords integer Captured records without terminal delivery evidence.
--- @field countsSaturated boolean Whether any cumulative count exceeded exact48-bit reporting.

--- @class SyncMemoryLogOperation
--- @field kind "start"|"write"|"flush"|"stop" Admitted bounded operation.
--- @field deadline number Captured absolute monotonic deadline.
--- @field handle SyncHandle? Borrowed caller-owned operation, cleared after publication.
--- @field batch SyncLogRecordBatch? Retained immutable input until publication.
--- @field target SyncMemoryLogOperation? Captured write barrier, never a later operation.
--- @field watermark integer? Captured latest admitted sequence, excluding future writes.
--- @field count integer Submitted records, zero for lifecycle operations.
--- @field bytes integer Submitted logical bytes, zero for lifecycle operations.
--- @field firstSequence integer? Submitted first sequence.
--- @field lastSequence integer? Submitted last sequence.
--- @field result SyncResult? Latched terminal evidence, never recomputed/replayed on publication failure.
--- @field published boolean Whether completion ownership accepted the terminal outcome.
--- @field attempted boolean Whether history retention began, requiring conservative unknown classification after interruption.
--- @field priorFailure SyncResult? First earlier write failure captured by a barrier, excluding future writes.
--- @field accounted boolean Whether this write's evidence has been added to cumulative counters.
--- @field includeTarget boolean Whether barrier counters must include a not-yet-accounted target.
--- @field acceptedRecords integer Captured cumulative accepted count.
--- @field rejectedRecords integer Captured cumulative known rejection count.
--- @field unknownRecords integer Captured cumulative unknown-effect count.
--- @field countsSaturated boolean Captured cumulative counter precision status.
--- @field expectedCompletionId integer? Completion id used to recover interrupted admission.

--- @class SyncMemoryLogAdapter:SyncLogAdapter
--- @field protected logger SyncLogger? Dedicated owner, absent before initialization/after disposal.
--- @field private _capacity SyncReservation? Fixed component/in-flight reservation.
--- @field private _clock SyncGuardedClock? Owned wrapper over a borrowed host source.
--- @field private _history SyncLogHistory? Owned completed structured retention.
--- @field private _completions SyncCompletionQueue? Borrowed notification/handle owner.
--- @field private _streamId string Fixed generation shared with retained records.
--- @field private _maximumRecordBytes integer Configured empty-history fit bound.
--- @field private _state "constructed"|"starting"|"running"|"stopping"|"stopped"|"failed"|"disposed" Lifecycle state.
--- @field private _write SyncMemoryLogOperation|false Single in-flight immutable write.
--- @field private _control SyncMemoryLogOperation|false Single lifecycle/barrier operation.
--- @field private _lastWrite SyncMemoryLogOperation|false Latest admitted write; terminal retention contains only scalar evidence.
--- @field private _writeFailure SyncResult? First write failure, preventing later flush from forgetting rejected records.
--- @field private _acceptedRecords integer Saturating accepted record-attempt count.
--- @field private _rejectedRecords integer Saturating known rejection record-attempt count.
--- @field private _unknownRecords integer Saturating unknown-effect record-attempt count.
--- @field private _countsSaturated boolean Whether a cumulative record counter exceeded exact48-bit reporting.
--- @field private _consumer table? Exclusive consumer identity, absent when unclaimed.
--- @field private _consumerWrite SyncHandle? Claimed write handle until its caller disposes it.
--- @field private _consumerControl SyncHandle? Claimed lifecycle handle until its caller disposes it.
--- @field private _busy boolean Shared mutation/read/cleanup guard.
--- @field private _fault string? Latched safe fault, never an exception object.
--- @field private _results table<string, SyncResult> Shared finite admission outcomes.
local Memory = Class.define("SyncMemoryLogAdapter", Adapter)
Memory._results = {
    accepted = Result.success(), closed = Result.failure("logging_closed"),
    busy = Result.failure("log_adapter_in_use"), unavailable = Result.failure("log_adapter_not_running"),
    batch = Result.failure("invalid_log_record_batch"), options = Result.failure("invalid_log_operation_options"),
    deadline = Result.failure("invalid_log_deadline"), expired = Result.failure("log_operation_timeout"),
    stream = Result.failure("log_history_stream"), order = Result.failure("log_history_order"),
    capacity = Result.failure("log_history_record_capacity"), failed = Result.failure("memory_log_adapter_failed"),
    cleanup = Result.failure("memory_log_disposal_failed"),
    consumer = Result.failure("log_adapter_consumer_owned"), identity = Result.failure("invalid_log_consumer"),
    handles = Result.failure("log_adapter_consumer_handles"),
}

--- Rejects ordinary writes to terminal evidence without retaining an owner or global registry.
--- @param _self table Evidence proxy, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function Memory._immutable(_self, _key, _value)
    error("log_delivery_is_immutable", 2)
end

--- Publishes bounded owned scalar evidence, not a mutable lifecycle/job table.
--- @param state table Owned copied evidence fields.
--- @return table view Read-only evidence with only scalar or already immutable nested values.
function Memory._view(state)
    return setmetatable({}, { __index = state, __newindex = Memory._immutable, __metatable = false })
end

--- Initializes already-reserved resources, preserving a history owner if its rollback requires retry.
--- @param owner SyncMemoryLogAdapter Cold component.
--- @param budget SyncBudget Borrowed resource scope.
--- @param source SyncClock Borrowed validated clock.
--- @param parent SyncLogger Validated logging parent.
--- @param records integer? History slot override; nil uses its default.
--- @param bytes integer? History byte override; nil uses its default.
--- @return nil
function Memory._initialize(owner, budget, source, parent, records, bytes)
    owner.logger = LoggerFactory.derive(parent, "MemoryLogAdapter")
    owner._clock = GuardedClock:new({ source = source, logger = owner.logger })
    local ok, history = pcall(History.new, History, {
        budget = budget, streamId = owner._streamId, logger = owner.logger,
        maximumRecords = records, maximumBytes = bytes,
    })
    if not ok then
        if Class.isInstance(history, History) then owner._history = history end
        error("memory_log_history_initialization_failed", 2)
    end
    owner._history = history
end

--- Reserves one component and a separate64-record/64-KiB in-flight capacity before publication.
--- @param options table Budget/clock/completions/streamId plus optional logger/history maximumRecords/maximumBytes.
--- @return SyncMemoryLogAdapter adapter Constructed owner; samples no clock and starts no work.
function Memory:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_memory_log_options")
    for key in next, options do
        assert(key == "budget" or key == "clock" or key == "completions" or key == "streamId"
            or key == "logger" or key == "maximumRecords" or key == "maximumBytes", "invalid_memory_log_option")
    end
    local budget, source, completions = options.budget, options.clock, options.completions
    local stream, records, bytes, parent = options.streamId, options.maximumRecords, options.maximumBytes, options.logger
    assert(Class.isInstance(budget, Budget), "invalid_memory_log_budget")
    Clock.validate(source)
    assert(Class.isInstance(completions, Completions), "invalid_memory_log_completions")
    assert(Record._validStream(stream), "invalid_log_stream")
    assert(records == nil or History._positive(records, limits:get("logHistoryRecords")), "invalid_log_history_record_limit")
    assert(bytes == nil or History._positive(bytes, limits:get("logHistoryBytes")), "invalid_log_history_byte_limit")
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _streamId = stream, _completions = completions, _state = "constructed", _write = false,
        _control = false, _lastWrite = false, _busy = false,
        _acceptedRecords = 0, _rejectedRecords = 0, _unknownRecords = 0, _countsSaturated = false,
        _maximumRecordBytes = bytes or limits:get("logHistoryBytes"),
    }, self)
    assert(Class.isInstance(owner, Memory), "invalid_memory_log_class")
    local admission = budget:reserve({ items = 1 + limits:get("logBatchRecords"), bytes = limits:get("logBatchBytes") })
    assert(admission.ok, "memory_log_capacity_unavailable")
    owner._capacity = admission.value
    if not pcall(Memory._initialize, owner, budget, source, parent, records, bytes) then
        owner._state, owner._fault = "failed", "memory_log_initialization_failed"
        if not pcall(Memory._retire, owner) then error(owner, 0) end
        error("memory_log_initialization_failed", 2)
    end
    return owner
end

--- Describes actual structured bounded input without choosing a byte format or starting work.
--- @return SyncLogAdapterDescriptor descriptor Independent immutable destination metadata.
function Memory:describe()
    return Memory._view({
        inputKind = "records", maximumInFlight = 1,
        maximumBatchRecords = limits:get("logBatchRecords"), maximumBatchBytes = limits:get("logBatchBytes"),
        maximumRecordBytes = math.min(self._maximumRecordBytes, limits:get("logRecordBytes")),
    })
end

--- Claims an idle adapter for one exact table identity without advancing its lifecycle.
--- @param consumer table Consumer identity retained until explicit detachment.
--- @return SyncResult result Claim or explicit identity, ownership, or pending-operation refusal.
function Memory:claimConsumer(consumer)
    if self._state == "disposed" then return Memory._results.closed end
    if self._busy or self._write or self._control then return Memory._results.busy end
    if type(consumer) ~= "table" then return Memory._results.identity end
    if self._consumer then return Memory._results.consumer end
    self._consumer = consumer
    return Memory._results.accepted
end

--- Detaches the exact consumer only after operation publication and caller handle retirement.
--- @param consumer table Exact currently attached identity.
--- @return SyncResult result Detachment or retryable ownership/operation/handle refusal.
function Memory:detachConsumer(consumer)
    if self._state == "disposed" then return Memory._results.closed end
    if self._busy then return Memory._results.busy end
    if type(consumer) ~= "table" or not rawequal(self._consumer, consumer) then return Memory._results.consumer end
    if self._write or self._control then return Memory._results.busy end
    if (self._consumerWrite and self._consumerWrite:status() ~= "disposed")
        or (self._consumerControl and self._consumerControl:status() ~= "disposed") then
        return Memory._results.handles
    end
    self._consumerWrite, self._consumerControl, self._consumer = nil, nil, nil
    return Memory._results.accepted
end

--- Captures one absolute deadline after exact option validation.
--- @param options table? Optional absolute deadline; defaults to now plus two seconds.
--- @return number? deadline Admitted deadline.
--- @return SyncResult? failure Validation, expired or clock failure.
function Memory:_deadline(options)
    local deadline
    if options ~= nil then
        if type(options) ~= "table" or getmetatable(options) ~= nil then return nil, Memory._results.options end
        for key in next, options do if key ~= "deadline" then return nil, Memory._results.options end end
        deadline = options.deadline
        if deadline ~= nil and (type(deadline) ~= "number" or deadline ~= deadline
            or deadline < 0 or deadline > limits:get("clockSeconds")) then return nil, Memory._results.deadline end
    end
    local now, reason = self._clock:now()
    if now == nil then
        self._state, self._fault = "failed", reason
        return nil, Result.failure(reason)
    end
    if deadline == nil then
        if now > limits:get("clockSeconds") - 2 then return nil, Memory._results.deadline end
        deadline = now + 2
    end
    if deadline <= now then return nil, Memory._results.expired end
    return deadline
end

--- Validates and admits one write or lifecycle barrier without retaining caller option tables.
--- @param kind "start"|"write"|"flush"|"stop" Requested operation.
--- @param batch SyncLogRecordBatch? Input only for writes.
--- @param options table? Absolute deadline override; defaults to two seconds.
--- @return SyncResult result Admission carrying a caller-owned pending handle.
function Memory:_admit(kind, batch, options)
    local state = self._state
    if state == "disposed" or state == "stopped" or state == "stopping" then return Memory._results.closed end
    if kind == "start" then
        if state ~= "constructed" or self._control then return Memory._results.busy end
    elseif state ~= "running" then return Memory._results.unavailable end
    if kind == "write" then
        if self._write then return Memory._results.busy end
        if not Class.isInstance(batch, Batch) then return Memory._results.batch end
        if batch.streamId ~= self._streamId then return Memory._results.stream end
        local newest = self._history:status().newestSequence
        if newest ~= nil and batch.firstSequence <= newest then return Memory._results.order end
        if batch:getMaximumRecordBytes() > self._maximumRecordBytes then return Memory._results.capacity end
    elseif self._control then return Memory._results.busy end
    local deadline, failure = Memory._deadline(self, options)
    if deadline == nil then return failure end
    local job = {
        kind = kind, deadline = deadline, batch = batch, published = false, attempted = false, accounted = false,
        count = batch and batch:getCount() or 0, bytes = batch and batch:getBytes() or 0,
        firstSequence = batch and batch.firstSequence, lastSequence = batch and batch.lastSequence,
        target = kind ~= "write" and self._lastWrite or nil,
        watermark = kind ~= "write" and self._lastWrite and self._lastWrite.lastSequence or nil,
        priorFailure = kind ~= "write" and self._writeFailure or nil,
        includeTarget = kind ~= "write" and self._lastWrite and not self._lastWrite.accounted or false,
        acceptedRecords = self._acceptedRecords, rejectedRecords = self._rejectedRecords,
        unknownRecords = self._unknownRecords, countsSaturated = self._countsSaturated,
    }
    local admission
    if getmetatable(self._completions) == Completions then
        job.expectedCompletionId = self._completions._nextId
        if kind == "write" then self._write = job else self._control = job end
        admission = self._completions:createHandle()
        local candidate = self._completions._handles[job.expectedCompletionId]
        if not Class.isInstance(admission, Result) or not admission.ok then
            if candidate then job.handle = candidate; error("memory_log_handle_admission_unknown") end
            if kind == "write" then self._write = false else self._control = false end
            if Class.isInstance(admission, Result) then return admission end
            error("invalid_memory_log_completion_admission")
        end
        assert(candidate and rawequal(admission.value, candidate), "invalid_memory_log_completion_handle")
        job.handle = candidate
    else
        admission = self._completions:createHandle()
        if not admission.ok then return admission end
        job.handle = admission.value
        if kind == "write" then self._write = job else self._control = job end
    end
    if kind == "write" then self._lastWrite = job end
    if kind == "start" then self._state = "starting"
    elseif kind == "stop" then
        self._state = "stopping"
        assert(self._completions:makeIrreversible(job.handle, job.handle:getGeneration()).ok, "log_stop_sealing_failed")
    end
    return admission
end

--- Guards synchronous mutation admission, fencing unexpected exceptions without discarding admitted owners.
--- @param kind "start"|"write"|"flush"|"stop" Requested operation.
--- @param batch SyncLogRecordBatch? Input for writes.
--- @param options table? Absolute deadline options; defaults to two seconds.
--- @param consumer table? Exact owner when claimed; defaults to unclaimed manual access.
--- @return SyncResult result Handle admission or explicit rejection.
function Memory:_request(kind, batch, options, consumer)
    if not rawequal(self._consumer, consumer) then return Memory._results.consumer end
    if self._busy then return Memory._results.busy end
    if self._consumer then
        local previous = kind == "write" and self._consumerWrite or self._consumerControl
        if previous and previous:status() ~= "disposed" then return Memory._results.handles end
    end
    local previousWrite, previousControl = self._write, self._control
    self._busy = true
    local ok, result = pcall(Memory._admit, self, kind, batch, options)
    if not ok then
        local job = (self._write ~= previousWrite and self._write)
            or (self._control ~= previousControl and self._control)
        if job and not job.handle and job.expectedCompletionId then
            job.handle = self._completions._handles[job.expectedCompletionId]
        end
        if job and not job.handle then
            if self._write == job then self._write = previousWrite end
            if self._control == job then self._control = previousControl end
        end
    end
    if self._consumer then
        local job = (self._write ~= previousWrite and self._write)
            or (self._control ~= previousControl and self._control)
        if job and job.handle then
            if kind == "write" then self._consumerWrite = job.handle
            else self._consumerControl = job.handle end
        end
    end
    self._busy = false
    if not ok then
        self._state, self._fault = "failed", "memory_log_admission_failed"
        local job = (self._write ~= previousWrite and self._write)
            or (self._control ~= previousControl and self._control)
        if job and job.handle then return Result.failure(self._fault, job.handle) end
        return Memory._results.failed
    end
    return result
end

--- Admits deferred startup; readiness changes only through update.
--- @param options table? Absolute deadline; defaults to now plus two seconds.
--- @param consumer table? Exact owner when claimed; defaults to unclaimed manual access.
--- @return SyncResult result Pending caller-owned startup handle.
function Memory:start(options, consumer)
    return Memory._request(self, "start", nil, options, consumer)
end

--- Retains exactly one immutable batch without committing any history inline.
--- @param batch SyncLogRecordBatch Complete ordered input.
--- @param options table? Absolute deadline; defaults to now plus two seconds.
--- @param consumer table? Exact owner when claimed; defaults to unclaimed manual access.
--- @return SyncResult result Pending write handle or explicit unchanged-input rejection.
function Memory:writeBatch(batch, options, consumer)
    return Memory._request(self, "write", batch, options, consumer)
end

--- Captures the current write watermark, never extending it for later admissions.
--- @param options table? Absolute deadline; defaults to now plus two seconds.
--- @param consumer table? Exact owner when claimed; defaults to unclaimed manual access.
--- @return SyncResult result Pending barrier handle.
function Memory:flush(options, consumer)
    return Memory._request(self, "flush", nil, options, consumer)
end

--- Fences new admission immediately and seals cancellation before returning the drain handle.
--- @param options table? Absolute deadline; defaults to now plus two seconds.
--- @param consumer table? Exact owner when claimed; defaults to unclaimed manual access.
--- @return SyncResult result Pending stop handle; stopping cannot reopen this generation.
function Memory:stop(options, consumer)
    return Memory._request(self, "stop", nil, options, consumer)
end

--- Builds immutable write evidence without retaining the batch, records or owner.
--- @param job SyncMemoryLogOperation Write being resolved.
--- @param code string? Known rejection/failure; nil means complete retention.
--- @param unknown boolean Whether all submitted record effects must be treated as uncertain.
--- @return SyncResult result Exact terminal evidence.
function Memory._delivery(job, code, unknown)
    local evidence = Memory._view({
        outcome = unknown and "unknown" or (code and "rejected" or "accepted"),
        records = job.count, bytes = job.bytes, firstSequence = job.firstSequence, lastSequence = job.lastSequence,
        acceptedRecords = code == nil and job.count or 0, rejectedRecords = code and not unknown and job.count or 0,
        unknownRecords = unknown and job.count or 0,
    })
    if code then return Result.failure(code, evidence) end
    return Result.success(evidence)
end

--- Adds bounded nonnegative counts with explicit exact-counter exhaustion rather than silent wrap.
--- @param current integer Existing exact or saturated count.
--- @param addition integer Newly resolved bounded write count.
--- @return integer count Exact sum or48-bit maximum.
--- @return boolean saturated Whether this addition exceeded exact reporting.
function Memory._sum(current, addition)
    local maximum = limits:get("sequenceValue")
    if addition > maximum - current then return maximum, true end
    return current + addition, false
end

--- Accounts terminal write evidence once, independently of retriable completion publication.
--- @param job SyncMemoryLogOperation Resolved write.
--- @return nil
function Memory:_account(job)
    if job.accounted then return end
    local evidence, saturated = job.result.value
    self._acceptedRecords, saturated = Memory._sum(self._acceptedRecords, evidence.acceptedRecords)
    self._countsSaturated = self._countsSaturated or saturated
    self._rejectedRecords, saturated = Memory._sum(self._rejectedRecords, evidence.rejectedRecords)
    self._countsSaturated = self._countsSaturated or saturated
    self._unknownRecords, saturated = Memory._sum(self._unknownRecords, evidence.unknownRecords)
    self._countsSaturated = self._countsSaturated or saturated
    job.accounted = true
end

--- Stores one terminal outcome once, retaining ownership on failed completion publication without replay.
--- @param job SyncMemoryLogOperation Job with already-latched terminal evidence.
--- @return boolean published Whether completion ownership accepted it.
function Memory:_publish(job)
    local handle = assert(job.handle, "memory_log_handle_missing")
    local result = self._completions:complete(handle, handle:getGeneration(), assert(job.result))
    if not result.ok then
        self._state, self._fault = "failed", "memory_log_completion_failed"
        return false
    end
    job.batch, job.handle, job.published = nil, nil, true
    if job.kind == "write" then self._write = false
    else
        self._control = false
        if job.kind == "start" then
            if self._state ~= "failed" then self._state = job.result.ok and "running" or "constructed" end
        elseif job.kind == "stop" then self._state = "stopped" end
    end
    return true
end

--- Resolves one bounded write before releasing its retained input or terminal operation ownership.
--- @param job SyncMemoryLogOperation Captured in-flight write.
--- @param reason string? Global safe clock/owner failure.
--- @param now number? Trusted observation, absent on clock failure.
--- @param stopExpired boolean Whether a stop deadline requires known precommit rejection.
--- @return nil
function Memory:_progressWrite(job, reason, now, stopExpired)
    if not job.result then
        local code = reason
        if job.attempted then
            self._state, self._fault = "failed", "memory_log_delivery_unknown"
            job.result = Memory._delivery(job, "memory_log_delivery_unknown", true)
        elseif job.handle:isCancellationRequested() then code = "log_operation_cancelled"
        elseif not code and (stopExpired or now >= job.deadline) then code = "log_operation_timeout" end
        if not job.result and code then job.result = Memory._delivery(job, code, false)
        elseif not job.result then
            local sealed = self._completions:makeIrreversible(job.handle, job.handle:getGeneration())
            if not sealed.ok then
                code = sealed.error == "cancellation_pending" and "log_operation_cancelled"
                    or "memory_log_completion_failed"
                if code == "memory_log_completion_failed" then self._state, self._fault = "failed", code end
                job.result = Memory._delivery(job, code, false)
            else
                job.attempted = true
                local retained = self._history:appendBatch(job.batch)
                local unknown = not retained.ok and retained.error == "log_history_failed"
                if unknown then
                    self._state, self._fault = "failed", "memory_log_delivery_unknown"
                    job.result = Memory._delivery(job, "memory_log_delivery_unknown", true)
                else job.result = Memory._delivery(job, retained.ok and nil or retained.error, false) end
            end
        end
        if not job.result.ok and not self._writeFailure then self._writeFailure = job.result end
        Memory._account(self, job)
    end
    Memory._publish(self, job)
end

--- Resolves a captured lifecycle watermark without depending on writes admitted after it.
--- @param job SyncMemoryLogOperation Control operation.
--- @param reason string? Safe global failure.
--- @param now number? Trusted observation, absent on clock failure.
--- @return nil
function Memory:_progressControl(job, reason, now)
    if not job.result then
        local target, code = job.target, reason
        if job.handle:isCancellationRequested() then code = "log_operation_cancelled"
        elseif not code and now >= job.deadline then code = "log_operation_timeout" end
        if not code and target and not target.published then return end
        if not code and target and not target.result.ok then code = target.result.error end
        if not code and job.priorFailure then code = job.priorFailure.error end
        local delivery = target and target.result and target.result.value or nil
        local accepted, rejected, unknown = job.acceptedRecords, job.rejectedRecords, job.unknownRecords
        local countsSaturated, saturated = job.countsSaturated
        if job.includeTarget and delivery then
            accepted, saturated = Memory._sum(accepted, delivery.acceptedRecords)
            countsSaturated = countsSaturated or saturated
            rejected, saturated = Memory._sum(rejected, delivery.rejectedRecords)
            countsSaturated = countsSaturated or saturated
            unknown, saturated = Memory._sum(unknown, delivery.unknownRecords)
            countsSaturated = countsSaturated or saturated
        end
        local evidence = Memory._view({
            watermark = job.watermark, delivery = delivery,
            acceptedRecords = accepted, rejectedRecords = rejected, unknownRecords = unknown,
            countsSaturated = countsSaturated,
            unresolvedRecords = job.includeTarget and not delivery and target.count or 0,
            priorFailure = job.priorFailure and job.priorFailure.value or nil,
        })
        job.result = code and Result.failure(code, evidence) or Result.success(evidence)
    end
    Memory._publish(self, job)
end

--- Advances only the initially captured write/control slots with one shared clock observation.
--- @return boolean healthy Whether this update leaves no quarantined owner failure.
function Memory:_update()
    local write, control = self._write, self._control
    if not write and not control then return self._state ~= "failed" end
    local now, reason
    if (write and not write.result) or (control and not control.result) then
        now, reason = self._clock:now()
        if now == nil then self._state, self._fault = "failed", reason end
        if self._state == "failed" then reason = self._fault end
    end
    if control and not control.target then Memory._progressControl(self, control, reason, now) end
    if write then
        Memory._progressWrite(self, write, reason, now,
            control and control.kind == "stop" and now ~= nil and now >= control.deadline or false)
    end
    if control and control.target then Memory._progressControl(self, control, reason, now) end
    return self._state ~= "failed"
end

--- Drives bounded retention and terminal publication, never borrowed completion callbacks or gameplay clocks.
--- @param consumer table? Exact owner when claimed; defaults to unclaimed manual access.
--- @return SyncResult result Update admission or explicit contained failure.
function Memory:update(consumer)
    if not rawequal(self._consumer, consumer) then return Memory._results.consumer end
    if self._state == "disposed" then return Memory._results.closed end
    if self._busy then return Memory._results.busy end
    self._busy = true
    local ok, healthy = pcall(Memory._update, self)
    self._busy = false
    if not ok then
        self._state, self._fault = "failed", "memory_log_update_failed"
        return Memory._results.failed
    end
    if not healthy then return Memory._results.failed end
    return Memory._results.accepted
end

--- Reads independent completed-history maps without driving pending deliveries or time.
--- @param options table? History page options; defaults to its retained floor and bounded limits.
--- @return SyncResult result Caller-owned page or explicit guard/history failure.
function Memory:readPage(options)
    if self._busy then return Memory._results.busy end
    if self._state == "disposed" then return Memory._results.closed end
    return self._history:readPage(options)
end

--- Reads cached bounded state without sampling time, dispatching notifications or exposing job/record references.
--- @return table status Independent lifecycle, fault, pending summary and history snapshot.
function Memory:status()
    return {
        state = self._state, busy = self._busy, fault = self._fault, streamId = self._streamId,
        consumerClaimed = self._consumer ~= nil,
        pendingRecords = self._write and self._write.count or 0,
        pendingBytes = self._write and self._write.bytes or 0,
        control = self._control and self._control.kind or nil,
        writeFailure = self._writeFailure and self._writeFailure.error or nil,
        acceptedRecords = self._acceptedRecords, rejectedRecords = self._rejectedRecords,
        unknownRecords = self._unknownRecords, countsSaturated = self._countsSaturated,
        history = self._history and self._history:status() or nil,
    }
end

--- Retires only owned history, guarded diagnostics and reservation after all operation slots are reclaimed.
--- @return nil
function Memory:_retire()
    if self._history then
        assert(self._history:dispose().ok, "memory_log_history_disposal_failed")
        self._history = nil
    end
    if self._clock then self._clock:dispose(); self._clock = nil end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._capacity then
        assert(self._capacity:release().ok, "memory_log_reservation_release_failed")
        self._capacity = nil
    end
    self._completions, self._lastWrite, self._writeFailure, self._state = nil, false, nil, "disposed"
end

--- Retires an idle constructed/stopped/failed owner, preserving pending jobs and failed cleanup for retry.
--- @return SyncResult result Retirement or explicit retained-ownership refusal.
function Memory:dispose()
    if self._state == "disposed" then return Memory._results.accepted end
    if self._consumer then return Memory._results.consumer end
    if self._busy or self._write or self._control or self._state == "running" then return Memory._results.busy end
    self._busy = true
    local ok = pcall(Memory._retire, self)
    self._busy = false
    if not ok then
        self._state, self._fault = "failed", "memory_log_disposal_failed"
        return Memory._results.cleanup
    end
    return Memory._results.accepted
end

return Memory
