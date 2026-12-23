--- Qualifies actual asynchronous structured memory lifecycle, bounded ownership and failure evidence.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Ring = require("statesync.core.RingBuffer")
local Observer = require("statesync.core.CompletionObserver")
local NoopLogger = require("statesync.core.NoopLogger")
local Result = require("statesync.core.Result")
local Adapter = require("statesync.telemetry.logging.LogAdapter")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local History = require("statesync.telemetry.logging.LogHistory")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Records = require("spec.support.LogRecords")

--- @class SyncMemoryTestClock:SyncClock
--- @field time number Supplied local observation.
--- @field reads integer Actual source samples.
--- @field reenter SyncMemoryLogAdapter? Adapter used only for a guarded source callback.
--- @field nested SyncResult? Nested mutation refusal.
local TestClock = Class.define("SyncMemoryTestClock", Clock)

--- Creates a real class-owned borrowed source without platform time.
--- @return SyncMemoryTestClock clock Open deterministic source.
function TestClock:new()
    local clock = Clock.new(self)
    clock.time, clock.reads = 0, 0
    return clock
end

--- Samples only on explicit source calls, optionally attempting guarded adapter reentrancy.
--- @return number seconds Current fixture observation.
function TestClock:now()
    self.reads = self.reads + 1
    if self.reenter then self.nested = self.reenter:flush() end
    return self.time
end

--- @class SyncMemoryTestObserver:SyncCompletionObserver
--- @field calls integer Deferred callback attempts.
local TestObserver = Class.define("SyncMemoryTestObserver", Observer)

--- Creates a class-owned observer whose source lifetime remains fixture-owned.
--- @return SyncMemoryTestObserver observer Open callback owner.
function TestObserver:new()
    local observer = Observer.new(self)
    observer.calls = 0
    return observer
end

--- Counts actual host completion dispatch, never adapter-internal progress.
--- @param _handle SyncHandle Terminal handle, ignored.
--- @param _result SyncResult Terminal evidence, ignored.
--- @return nil
function TestObserver:onComplete(_handle, _result)
    self.calls = self.calls + 1
end

--- @class SyncMemoryFaultLogger:SyncNoopLogger
--- @field private failChild boolean Whether history ring construction fails.
--- @field private failDispose boolean Whether history diagnostic retirement fails.
local FaultLogger = Class.define("SyncMemoryFaultLogger", NoopLogger)
FaultLogger.failChild, FaultLogger.failDispose = false, false

--- Derives actual dedicated diagnostics except at the selected history storage boundary.
--- @param component string Requested child component.
--- @param context table? Additional scalar context; defaults to none.
--- @return SyncLogger child Dedicated fault-capable child.
function FaultLogger:child(component, context)
    if FaultLogger.failChild and component == "RingBuffer" then error("injected_memory_child_failure") end
    return setmetatable(NoopLogger.child(self, component, context), FaultLogger)
end

--- Retires real diagnostics unless history cleanup is deliberately unavailable.
--- @return nil
function FaultLogger:dispose()
    if FaultLogger.failDispose and self._scope:find("LogHistory", 1, true) then error("injected_memory_disposal_failure") end
    NoopLogger.dispose(self)
end

--- @class SyncMemoryFailureSpy
--- @field private create function? Original completion handle admission method.
--- @field private complete function? Original shared completion publication method.
--- @field private delivery function? Original immutable delivery constructor.
--- @field private retain function? Original history retention method.
--- @field private seal function? Original completion sealing method.
--- @field private push function? Original notification FIFO append method.
--- @field private calls integer Publication/retention attempts.
local Spy = Class.define("SyncMemoryFailureSpy")
Spy.calls = 0

--- Refuses one publication before any terminal mutation.
--- @param _owner SyncCompletionQueue Fixture completion owner, ignored.
--- @param _handle SyncHandle Pending handle, ignored.
--- @param _generation integer Captured generation, ignored.
--- @param _result SyncResult Already proved outcome, ignored.
--- @return SyncResult result Explicit transient publication failure.
function Spy.refuse(_owner, _handle, _generation, _result)
    Spy.calls = Spy.calls + 1
    return Result.failure("completion_queue_unavailable")
end

--- Throws after actual history retention but before outcome allocation, requiring conservative no-replay recovery.
--- @param _job SyncMemoryLogOperation Already-attempted write, ignored.
--- @param _code string? Proposed evidence code, ignored.
--- @param _unknown boolean Proposed uncertainty, ignored.
--- @return SyncResult result Never returned.
function Spy.interrupt(_job, _code, _unknown)
    error({ private = true }, 0)
end

--- Commits an actual prefix, then fails the next immutable record before retention.
--- @param owner SyncLogHistory Fixture history.
--- @param record SyncLogRecord Candidate immutable record.
--- @param bytes integer Validated logical cost.
--- @return nil
function Spy.partial(owner, record, bytes)
    Spy.calls = Spy.calls + 1
    if Spy.calls == 2 then error({ private = true }, 0) end
    Spy.retain(owner, record, bytes)
end

--- Builds real ordered immutable inputs.
--- @param first integer Initial sequence.
--- @param count integer? Count; defaults to two.
--- @param stream string? Stream override; defaults to s1.
--- @return SyncLogRecordBatch batch Captured complete batch.
local function batch(first, count, stream)
    local records = {}
    for sequence = first, first + (count or 2) - 1 do
        records[#records + 1] = Records.make({}, {}, nil, { sequence = sequence, streamId = stream or "s1" })
    end
    return Batch:new(records)
end

--- Admits a temporary value whose only continuing batch owner must be the adapter operation.
--- @param owner SyncMemoryLogAdapter Running adapter.
--- @return SyncResult admission Pending write.
--- @return table weak Weak batch/record witnesses.
local function witnessed(owner)
    local value = batch(0)
    return owner:writeBatch(value), setmetatable({ value, value:getRecord(1) }, { __mode = "v" })
end

--- Registers focused lifecycle, retention, deadline, barrier and quarantine cases.
--- @return nil
describe("MemoryLogAdapter", function()
    local budget, clock, completions, adapters, handles, observers, loggers

    --- Tracks one caller-owned admitted handle.
    --- @param admission SyncResult Successful operation admission.
    --- @return SyncHandle handle Pending/terminal caller-owned handle.
    local function track(admission)
        assert.is_true(admission.ok)
        handles[#handles + 1] = admission.value
        return admission.value
    end

    --- Creates and tracks an actual component, optionally starting through its real update.
    --- @param options table? Constructor overrides; defaults to two retained records.
    --- @param idle boolean? Whether to leave constructed; defaults to false.
    --- @return SyncMemoryLogAdapter owner Fixture-owned adapter.
    local function create(options, idle)
        options = options or {}
        options.budget, options.clock, options.completions, options.streamId = budget, clock, completions, "s1"
        if options.maximumRecords == nil then options.maximumRecords = 2 end
        local owner = Memory:new(options)
        adapters[#adapters + 1] = owner
        if not idle then
            local started = track(owner:start())
            assert.equals("pending", started:status())
            assert.is_true(owner:update().ok)
            assert.is_true(started:result().ok)
        end
        return owner
    end

    --- Supplies separately bounded completion, pending and completed-history capacities.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 8192, bytes = 2097152, handles = 32, observers = 64 }) })
        clock = TestClock:new()
        completions = Completions:new({
            budget = budget, maximumHandles = 32, maximumObservers = 64, callbacksPerUpdate = 4,
        })
        adapters, handles, observers, loggers = {}, {}, {}, {}
        FaultLogger.failChild, FaultLogger.failDispose, Spy.calls = false, false, 0
    end)

    --- Restores only fixture-owned injected methods, then drains fixed job slots and explicit caller capabilities.
    --- @return nil
    after_each(function()
        if Spy.create then Completions.createHandle, Spy.create = Spy.create, nil end
        if Spy.complete then Completions.complete, Spy.complete = Spy.complete, nil end
        if Spy.seal then Completions.makeIrreversible, Spy.seal = Spy.seal, nil end
        if Spy.push then Ring.push, Spy.push = Spy.push, nil end
        if Spy.delivery then Memory._delivery, Spy.delivery = Spy.delivery, nil end
        if Spy.retain then History._retain, Spy.retain = Spy.retain, nil end
        FaultLogger.failChild, FaultLogger.failDispose, clock.reenter = false, false, nil
        for _, owner in ipairs(adapters) do
            for _ = 1, 3 do
                if owner:status().state == "running" then
                    local stopped = owner:stop()
                    if stopped.ok then track(stopped)
                    else assert.equals("log_adapter_in_use", stopped.error) end
                end
                owner:update()
            end
        end
        assert.is_true(completions:update().ok)
        for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
        for _, owner in ipairs(adapters) do assert.is_true(owner:dispose().ok) end
        for _, observer in ipairs(observers) do observer:dispose() end
        for _, logger in ipairs(loggers) do logger:dispose() end
        assert.is_true(completions:dispose().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- A completion handle admitted before an interrupted return remains owned by the write.
    --- @return nil
    it("recovers a write handle interrupted inside completion admission", function()
        local owner = create()
        Spy.create = Completions.createHandle
        --- Admits the actual write handle before interrupting its return.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @return nil
        Completions.createHandle = function(queue)
            assert.is_true(Spy.create(queue).ok)
            error("injected_write_handle_interruption")
        end
        local admitted = owner:writeBatch(batch(0, 1))
        Completions.createHandle, Spy.create = Spy.create, nil
        assert.equals("memory_log_admission_failed", admitted.error)
        local handle = assert(admitted.value)
        handles[#handles + 1] = handle
        assert.equals(1, owner:status().pendingRecords)
        assert.is_false(owner:update().ok)
        assert.equals("rejected", handle:result().value.outcome)
        assert.equals("memory_log_admission_failed", handle:result().error)
        assert.equals(0, owner:status().history.records)
    end)

    --- A completion failure carrying an admitted handle remains a real retained write obligation.
    --- @return nil
    it("recovers a write handle carried by a completion failure Result", function()
        local owner = create()
        Spy.create = Completions.createHandle
        --- Wraps the real admitted completion handle in a failure Result.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @return SyncResult result Failure carrying the real handle.
        Completions.createHandle = function(queue)
            local admitted = Spy.create(queue)
            return Result.failure("injected_handle_failure", admitted.value)
        end
        local admitted = owner:writeBatch(batch(0, 1))
        Completions.createHandle, Spy.create = Spy.create, nil
        assert.equals("memory_log_admission_failed", admitted.error)
        local handle = assert(admitted.value)
        handles[#handles + 1] = handle
        assert.equals(1, owner:status().pendingRecords)
        assert.is_false(owner:update().ok)
        assert.equals("rejected", handle:result().value.outcome)
        assert.equals(0, owner:status().history.records)
    end)

    for _, mode in ipairs({ "refuse", "throw", "seal_then_throw" }) do
        --- A failed stop-sealing boundary must return its already-created handle for retirement.
        --- @return nil
        it("preserves the stop handle when sealing can " .. mode, function()
            local owner = create()
            local write = track(owner:writeBatch(batch(0, 1)))
            Spy.seal = Completions.makeIrreversible
            --- Injects a failure before stop cancellation can be sealed.
            --- @param queue SyncCompletionQueue Fixture completion owner.
            --- @param handle SyncHandle Stop handle.
            --- @param generation integer Captured generation.
            --- @return SyncResult result Explicit failure or injected exception.
            Completions.makeIrreversible = function(queue, handle, generation)
                if mode == "throw" then error("injected_stop_seal_failure") end
                if mode == "seal_then_throw" then
                    assert.is_true(Spy.seal(queue, handle, generation).ok)
                    error("injected_stop_seal_failure")
                end
                return Result.failure("completion_queue_unavailable")
            end
            local stopped = owner:stop()
            assert.is_false(stopped.ok)
            assert.equals("memory_log_admission_failed", stopped.error)
            assert.is_not_nil(stopped.value)
            handles[#handles + 1] = stopped.value
            Completions.makeIrreversible, Spy.seal = Spy.seal, nil
            assert.is_true(owner:update().ok)
            assert.equals("memory_log_admission_failed", write:result().error)
            assert.equals("rejected", write:result().value.outcome)
            assert.equals("memory_log_admission_failed", stopped.value:result().error)
            assert.equals(1, stopped.value:result().value.rejectedRecords)
            assert.equals(0, owner:status().history.records)
        end)
    end

    --- Construction/getters must not advance clocks, startup or host-owned callback delivery.
    --- @return nil
    it("starts only on update and defers notifications to its borrowed completion owner", function()
        local owner = create(nil, true)
        assert.equals(owner, Adapter.validate(owner))
        assert.equals(0, clock.reads)
        local observer = TestObserver:new()
        observers[#observers + 1] = observer
        local started = track(owner:start())
        assert.is_true(started:onComplete(observer).ok)
        local reads = clock.reads
        assert.equals("starting", owner:status().state)
        assert.equals("pending", started:status())
        assert.is_nil(started:result())
        assert.equals("records", owner:describe().inputKind)
        assert.equals(0, #owner:readPage().value.records)
        assert.equals(reads, clock.reads)
        assert.is_true(owner:update().ok)
        assert.equals("running", owner:status().state)
        assert.equals(0, observer.calls)
        assert.is_true(completions:update().ok)
        assert.equals(1, observer.calls)
    end)

    --- Pending input and completed history have distinct ownership and different eviction policies.
    --- @return nil
    it("retains one batch until terminal publication and releases it independently of history records", function()
        local owner = create()
        local admission, weak = witnessed(owner)
        local write = track(admission)
        collectgarbage("collect"); collectgarbage("collect")
        assert.is_not_nil(weak[1])
        assert.equals(2, owner:status().pendingRecords)
        assert.equals("log_adapter_in_use", owner:writeBatch(batch(2)).error)
        assert.equals("log_adapter_in_use", owner:dispose().error)
        assert.equals(0, #owner:readPage().value.records)
        assert.is_true(owner:update().ok)
        assert.equals(2, write:result().value.acceptedRecords)
        assert.equals("accepted", write:result().value.outcome)
        collectgarbage("collect"); collectgarbage("collect")
        assert.is_nil(weak[1])
        assert.is_not_nil(weak[2])
        local stop = track(owner:stop())
        assert.is_true(owner:update().ok)
        assert.is_true(stop:result().ok)
        assert.is_true(owner:dispose().ok)
        collectgarbage("collect"); collectgarbage("collect")
        assert.is_nil(weak[2])
        assert.is_false(clock._disposed)
    end)

    --- Whole-input incompatibility must refuse synchronously without claiming queue admission or changing history.
    --- @return nil
    it("rejects foreign unordered malformed and individually oversized batches before admission", function()
        local owner = create({ maximumBytes = 256 })
        assert.equals("invalid_log_record_batch", owner:writeBatch({}).error)
        assert.equals("log_history_stream", owner:writeBatch(batch(0, 1, "other")).error)
        local large = Records.make({ v = string.rep("x", 1024) }, {}, nil, { sequence = 0 })
        assert.equals("log_history_record_capacity", owner:writeBatch(Batch:new({ large })).error)
        local write = track(owner:writeBatch(batch(0, 1)))
        assert.is_true(owner:update().ok)
        assert.is_true(write:result().ok)
        assert.equals("log_history_order", owner:writeBatch(batch(0)).error)
        assert.equals(1, owner:status().history.records)
    end)

    --- Flush cannot include future writes or forget already rejected admissions.
    --- @return nil
    it("captures flush watermarks independently of later writes and preserves prior write failure", function()
        local owner = create()
        local empty = track(owner:flush())
        local expired = track(owner:writeBatch(batch(0), { deadline = 1 }))
        clock.time = 1
        assert.is_true(owner:update().ok)
        assert.is_true(empty:result().ok)
        assert.equals(0, empty:result().value.acceptedRecords)
        assert.equals(0, empty:result().value.rejectedRecords)
        assert.equals("log_operation_timeout", expired:result().error)
        assert.equals(2, expired:result().value.rejectedRecords)
        local retry = track(owner:writeBatch(batch(0)))
        assert.is_true(owner:update().ok)
        assert.is_true(retry:result().ok)
        local barrier = track(owner:flush())
        assert.is_true(owner:update().ok)
        assert.equals("log_operation_timeout", barrier:result().error)
        assert.equals(1, barrier:result().value.watermark)
        assert.equals(2, barrier:result().value.priorFailure.rejectedRecords)
        assert.equals(2, barrier:result().value.acceptedRecords)
        assert.equals(2, barrier:result().value.rejectedRecords)
        assert.equals(0, barrier:result().value.unknownRecords)
        assert.equals(0, barrier:result().value.unresolvedRecords)
    end)

    --- A barrier accepted with a pending write must resolve its actual outcome rather than a later replacement.
    --- @return nil
    it("flushes the admitted pending write and reports immutable complete evidence", function()
        local owner = create()
        local write = track(owner:writeBatch(batch(0, 4)))
        local flush = track(owner:flush())
        assert.equals("pending", flush:status())
        assert.is_true(owner:update().ok)
        assert.is_true(flush:result().ok)
        assert.equals(3, flush:result().value.watermark)
        assert.equals(write:result().value, flush:result().value.delivery)
        assert.equals(4, write:result().value.acceptedRecords)
        assert.equals(4, flush:result().value.acceptedRecords)
        assert.equals(2, owner:status().history.overwritten)
        --- Ordinary mutation must not change later observers' terminal evidence.
        --- @return nil
        assert.has_error(function() write:result().value.acceptedRecords = 0 end, "log_delivery_is_immutable")
    end)

    --- Exact exhaustion must be distinguishable from overflow, and later saturation cannot alter an old barrier.
    --- @return nil
    it("saturates cumulative counts without wrapping or contaminating captured flush evidence", function()
        local owner = create()
        owner._acceptedRecords = 281474976710654
        local first = track(owner:writeBatch(batch(0, 1)))
        assert.is_true(owner:update().ok)
        assert.is_true(first:result().ok)
        assert.equals(281474976710655, owner:status().acceptedRecords)
        assert.is_false(owner:status().countsSaturated)
        local beforeOverflow = track(owner:flush())
        local second = track(owner:writeBatch(batch(1, 1)))
        assert.is_true(owner:update().ok)
        assert.is_true(second:result().ok)
        assert.equals(281474976710655, owner:status().acceptedRecords)
        assert.is_true(owner:status().countsSaturated)
        assert.is_false(beforeOverflow:result().value.countsSaturated)
        local afterOverflow = track(owner:flush())
        assert.is_true(owner:update().ok)
        assert.is_true(afterOverflow:result().value.countsSaturated)
    end)

    --- Cancellation before commit is a known zero-effect write, not implicit disposal or success.
    --- @return nil
    it("reclaims cancelled input only on update and keeps history unchanged", function()
        local owner = create()
        local write = track(owner:writeBatch(batch(0)))
        assert.is_true(write:cancel().ok)
        assert.equals("pending", write:status())
        assert.equals("handle_pending", write:dispose().error)
        assert.is_true(owner:update().ok)
        assert.equals("log_operation_cancelled", write:result().error)
        assert.equals(2, write:result().value.rejectedRecords)
        assert.equals(0, owner:status().history.records)
    end)

    --- Stop closes admission before returning and cannot undo that fence by cancellation.
    --- @return nil
    it("seals stop and rejects an uncommitted write at the captured stop deadline", function()
        local owner = create()
        local write = track(owner:writeBatch(batch(0)))
        local stop = track(owner:stop({ deadline = 1 }))
        assert.equals("stopping", owner:status().state)
        assert.equals("cancellation_unavailable", stop:cancel().error)
        assert.equals("logging_closed", owner:writeBatch(batch(2)).error)
        clock.time = 1
        assert.is_true(owner:update().ok)
        assert.equals("log_operation_timeout", write:result().error)
        assert.equals("log_operation_timeout", stop:result().error)
        assert.equals(0, stop:result().value.unresolvedRecords)
        assert.equals("stopped", owner:status().state)
        assert.equals("logging_closed", owner:start().error)
    end)

    --- A failed borrowed source must not silently reset clocks or commit previously pending records.
    --- @return nil
    it("fences clock regression and explicitly resolves untouched pending input as rejected", function()
        local owner = create()
        clock.time = 1
        local write = track(owner:writeBatch(batch(0)))
        clock.time = 0
        assert.equals("clock_regressed", owner:flush().error)
        assert.is_false(owner:update().ok)
        assert.equals("clock_regressed", write:result().error)
        assert.equals(2, write:result().value.rejectedRecords)
        assert.equals("failed", owner:status().state)
        assert.equals(0, owner:status().history.records)
    end)

    --- An externally failed completion stage must not cause another history commit on retry.
    --- @return nil
    it("quarantines completion publication and retries only that stage without replay", function()
        local owner = create()
        local write = track(owner:writeBatch(batch(0)))
        Spy.complete, Completions.complete = Completions.complete, Spy.refuse
        assert.is_false(owner:update().ok)
        assert.equals("pending", write:status())
        assert.equals(2, owner:status().history.records)
        assert.equals(2, owner:status().pendingRecords)
        assert.equals("log_adapter_in_use", owner:dispose().error)
        Completions.complete, Spy.complete = Spy.complete, nil
        assert.is_false(owner:update().ok)
        assert.is_true(write:result().ok)
        assert.equals(0, owner:status().pendingRecords)
        assert.equals(0, owner:status().history.overwritten)
        assert.equals(2, owner:status().acceptedRecords)
        assert.equals("memory_log_completion_failed", owner:status().fault)
    end)

    --- An interrupted observer enqueue must keep the actual adapter handle retryable without another write.
    --- @return nil
    it("retries an interrupted observed publication without replaying retained records", function()
        local owner, observer = create(), TestObserver:new()
        observers[#observers + 1] = observer
        local write = track(owner:writeBatch(batch(0)))
        local registration = write:onComplete(observer).value
        Spy.push = Ring.push
        --- Interrupts after the real notification append has mutated the FIFO.
        --- @param queue SyncRingBuffer Candidate FIFO.
        --- @param value any Pending notification.
        --- @param bytes integer Accounted bytes.
        --- @return SyncResult result Actual append result for other FIFOs.
        Ring.push = function(queue, value, bytes)
            local result = Spy.push(queue, value, bytes)
            if queue == completions._queue then error("injected_publication_interruption") end
            return result
        end
        assert.is_false(owner:update().ok)
        assert.equals("pending", write:status())
        assert.equals("pending", registration:status())
        assert.equals(2, owner:status().history.records)
        Ring.push, Spy.push = Spy.push, nil
        assert.is_false(owner:update().ok)
        assert.is_true(write:result().ok)
        assert.equals(0, owner:status().pendingRecords)
        assert.equals(0, owner:status().history.overwritten)
        assert.equals(0, observer.calls)
        assert.is_true(completions:update().ok)
        assert.equals(1, observer.calls)
        assert.equals("delivered", registration:status())
    end)

    --- Unknown commit effects must survive a failure before terminal-evidence allocation.
    --- @return nil
    it("never relabels interrupted post-retention work as known rejection or replays it", function()
        local owner = create()
        local write = track(owner:writeBatch(batch(0)))
        Spy.delivery, Memory._delivery = Memory._delivery, Spy.interrupt
        assert.is_false(owner:update().ok)
        assert.equals("pending", write:status())
        assert.equals(2, owner:status().history.records)
        Memory._delivery, Spy.delivery = Spy.delivery, nil
        assert.is_false(owner:update().ok)
        assert.equals("memory_log_delivery_unknown", write:result().error)
        assert.equals(2, write:result().value.unknownRecords)
        assert.equals(0, write:result().value.rejectedRecords)
        assert.equals(0, owner:status().history.overwritten)
    end)

    --- History may know a prefix internally, but whole-batch acceptance is not established after failure.
    --- @return nil
    it("returns explicit unknown delivery and failed flush for a fenced partial history commit", function()
        local owner = create()
        local write = track(owner:writeBatch(batch(0)))
        local flush = track(owner:flush())
        Spy.retain, History._retain = History._retain, Spy.partial
        assert.is_false(owner:update().ok)
        History._retain, Spy.retain = Spy.retain, nil
        assert.equals("unknown", write:result().value.outcome)
        assert.equals(2, write:result().value.unknownRecords)
        assert.equals("memory_log_delivery_unknown", flush:result().error)
        assert.equals(1, owner:status().history.records)
        assert.equals("logging_closed", owner:readPage().error)
    end)

    --- Capacity refusal must not create another retained batch or bypass terminal-handle ownership.
    --- @return nil
    it("propagates actual borrowed handle exhaustion without retaining rejected input", function()
        local owner = create()
        local occupied = {}
        for _ = 1, 31 do occupied[#occupied + 1] = track(completions:createHandle()) end
        assert.equals("handle_capacity", owner:writeBatch(batch(0)).error)
        assert.equals(0, owner:status().pendingRecords)
        for _, handle in ipairs(occupied) do
            assert.is_true(completions:complete(handle, handle:getGeneration(), Result.success()).ok)
            assert.is_true(handle:dispose().ok)
        end
        local write = track(owner:writeBatch(batch(0)))
        assert.is_true(owner:update().ok)
        assert.is_true(write:result().ok)
    end)

    --- Faulty history initialization plus faulty rollback must hand back the owning adapter for explicit retry.
    --- @return nil
    it("preserves constructor and retirement accounting through nested cleanup failure", function()
        local logger = setmetatable(NoopLogger:new({ component = "Fixture" }), FaultLogger)
        loggers[#loggers + 1] = logger
        local used = budget:getUsage("bytes")
        FaultLogger.failChild, FaultLogger.failDispose = true, true
        local ok, owner = pcall(Memory.new, Memory, {
            budget = budget, clock = clock, completions = completions, streamId = "s1", logger = logger,
        })
        if Class.isInstance(owner, Memory) then adapters[#adapters + 1] = owner end
        assert.is_false(ok)
        assert.is_true(Class.isInstance(owner, Memory))
        assert.is_true(budget:getUsage("bytes") > used)
        assert.equals("memory_log_disposal_failed", owner:dispose().error)
        FaultLogger.failChild, FaultLogger.failDispose = false, false
        assert.is_true(owner:dispose().ok)
        assert.equals(used, budget:getUsage("bytes"))
        assert.is_false(clock._disposed)
    end)

    --- Invalid options must not sample a source; admitted source calls share the adapter guard.
    --- @return nil
    it("validates deadlines before sampling and refuses source-driven reentrant mutation", function()
        local owner = create(nil, true)
        assert.equals("invalid_log_operation_options", owner:start({ timeout = 1 }).error)
        assert.equals("invalid_log_deadline", owner:start({ deadline = 0 / 0 }).error)
        assert.equals(0, clock.reads)
        clock.reenter = owner
        local start = track(owner:start())
        assert.equals("log_adapter_in_use", clock.nested.error)
        clock.reenter = nil
        clock.time = 2
        assert.is_true(owner:update().ok)
        assert.equals("log_operation_timeout", start:result().error)
        assert.equals("constructed", owner:status().state)
        local retry = track(owner:start())
        assert.is_true(owner:update().ok)
        assert.is_true(retry:result().ok)
    end)
end)
