--- Exercises independently captured asynchronous pump flush barriers and retained outcomes.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Observer = require("statesync.core.CompletionObserver")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Ring = require("statesync.core.RingBuffer")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Capture = require("statesync.telemetry.logging.LogCapture")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Pump = require("statesync.telemetry.logging.LogRoutePump")
local Records = require("spec.support.LogRecords")

--- @class SyncPumpFlushTestClock:SyncClock
--- @field time number Controlled monotonic source value.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncPumpFlushTestClock", Clock)

--- Returns the fixture's controlled time.
--- @return number seconds Current source observation.
function TestClock:now()
    return self.time
end

--- @class SyncPumpFlushObserver:SyncCompletionObserver
--- @field calls integer Number of dispatched notifications.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestObserver = Class.define("SyncPumpFlushObserver", Observer)

--- Counts one deferred completion notification.
--- @param _handle SyncHandle Observed terminal handle.
--- @param _result SyncResult Terminal evidence.
--- @return nil
function TestObserver:onComplete(_handle, _result)
    self.calls = self.calls + 1
end

--- Registers bounded real-memory-adapter flush scenarios.
--- @return nil
describe("LogRoutePump flush", function()
    local budget, clock, completions, fanout, adapters, pump, handles, observer, capture, logger, quarantined
    local createHandle, complete, push, clockNow, derive, delivery, snapshot

    --- Creates two running destinations and a flush-enabled pump.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({
            items = 8192, bytes = 2097152, handles = 32, observers = 32,
        }) })
        clock = Clock.new(TestClock)
        clock.time = 0
        completions = Completions:new({ budget = budget, maximumHandles = 16, maximumObservers = 16 })
        fanout = Fanout:new({
            budget = budget, streamId = "s1",
            routes = {
                { name = "first", maximumRecords = 4, maximumBytes = 8192, maximumBatchRecords = 1 },
                { name = "second", maximumRecords = 8, maximumBytes = 8192, maximumBatchRecords = 1 },
            },
        })
        adapters, handles = {}, {}
        for index = 1, 2 do
            local adapter = Memory:new({
                budget = budget, clock = clock, completions = completions, streamId = "s1",
                maximumRecords = 8, maximumBytes = 8192,
            })
            adapters[index] = adapter
            local start = assert(adapter:start().value)
            assert.is_true(adapter:update().ok)
            assert.is_true(start:result().ok)
            assert.is_true(start:dispose().ok)
        end
        pump = Pump:new({
            budget = budget, fanout = fanout, clock = clock, completions = completions,
            routes = {
                { name = "first", adapter = adapters[1] },
                { name = "second", adapter = adapters[2] },
            },
        })
        createHandle, complete, push, clockNow = Completions.createHandle, Completions.complete, Ring.push, TestClock.now
        derive = LoggerFactory.derive
        delivery, snapshot, quarantined = Memory._delivery, Fanout.captureRouteWatermarks, false
    end)

    --- Retires all terminal fixture handles and independently borrowed resources.
    --- @return nil
    after_each(function()
        Completions.createHandle, Completions.complete, Ring.push = createHandle, complete, push
        TestClock.now = clockNow
        LoggerFactory.derive = derive
        Memory._delivery, Fanout.captureRouteWatermarks = delivery, snapshot
        if quarantined then return end
        if pump and pump:status().state ~= "disposed" then
            assert.is_true(pump:close().ok)
            for _ = 1, 32 do pump:update() end
            assert.is_true(pump:dispose().ok)
        end
        assert.is_true(completions:update().ok)
        for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
        if observer then observer:dispose(); observer = nil end
        if logger then logger:dispose(); logger = nil end
        if capture then assert.is_true(capture:dispose().ok); capture = nil end
        for _, adapter in ipairs(adapters) do
            if adapter:status().state == "running" then
                local stop = assert(adapter:stop().value)
                assert.is_true(adapter:update().ok)
                assert.is_true(stop:dispose().ok)
            end
            assert.is_true(adapter:dispose().ok)
        end
        for _, route in ipairs(fanout:status().routes) do
            while route.records > 0 do
                local batch = assert(fanout:peekBatch(route.name).value)
                assert.is_true(fanout:releaseBatch(route.name, batch).ok)
                route.records = route.records - batch:getCount()
            end
            assert.is_true(fanout:abandonRoutePeeks(route.name).ok)
        end
        assert.is_true(fanout:dispose().ok)
        assert.is_true(completions:dispose().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Offers one ordered record to both independent route queues.
    --- @param sequence integer Increasing source sequence.
    --- @return SyncResult result Actual route admission evidence.
    local function admit(sequence)
        return fanout:admit(Records.make({}, {}, nil, { streamId = "s1", sequence = sequence }))
    end

    --- Tracks one caller-owned flush handle returned by a successful admission.
    --- @param options table? Optional absolute deadline; defaults to two seconds.
    --- @return SyncHandle handle Pending operation.
    local function flush(options)
        local result = pump:flush(options)
        assert.is_true(result.ok)
        handles[#handles + 1] = result.value
        return result.value
    end

    --- Drives a bounded number of route visits until the exact handle is terminal.
    --- @param handle SyncHandle Caller-owned barrier handle.
    --- @return SyncResult result Captured terminal outcome.
    local function finish(handle)
        for _ = 1, 64 do
            if handle:result() then return handle:result() end
            assert.is_true(pump:update().ok)
        end
        error("flush_did_not_finish")
    end

    --- Later arrivals never enter the first flush's leased prefixes.
    --- @return nil
    it("drains captured prefixes while leaving later arrivals pending", function()
        assert.is_true(admit(0).ok)
        local handle = flush()
        assert.is_nil(handle:result())
        assert.is_true(admit(1).ok)
        local outcome = finish(handle)
        assert.is_true(outcome.ok)
        assert.equals(0, outcome.value.routes[1].watermark)
        assert.equals(0, outcome.value.routes[2].watermark)
        assert.equals("accepted", outcome.value.routes[1].outcome)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(1, adapters[2]:status().history.records)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals(1, fanout:status().routes[2].records)
        assert.has_error(function() outcome.value.routes[1].outcome = "unknown" end)
    end)

    --- Empty captured boundaries exclude records admitted after the request.
    --- @return nil
    it("keeps empty capture boundaries separate from later admissions", function()
        local handle = flush()
        assert.is_true(admit(0).ok)
        local outcome = finish(handle)
        assert.is_true(outcome.ok)
        assert.is_nil(outcome.value.routes[1].watermark)
        assert.equals(0, adapters[1]:status().history.records)
        assert.equals(0, adapters[2]:status().history.records)
        assert.equals(2, fanout:status().records)
    end)

    --- Overlapping requests retain distinct immutable boundaries and bounded capacity.
    --- @return nil
    it("keeps overlapping watermarks independent and bounds admitted operations", function()
        assert.is_true(admit(0).ok)
        local first = flush()
        assert.is_true(admit(1).ok)
        local second, third, fourth = flush(), flush(), flush()
        assert.equals("log_pump_flush_capacity", pump:flush().error)
        assert.is_true(admit(2).ok)
        local a, b = finish(first), finish(second)
        assert.is_true(finish(third).ok)
        assert.is_true(finish(fourth).ok)
        assert.equals(0, a.value.routes[1].watermark)
        assert.equals(1, b.value.routes[1].watermark)
        assert.equals(2, adapters[1]:status().history.records)
        assert.equals(2, adapters[2]:status().history.records)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals(1, fanout:status().routes[2].records)
    end)

    --- One expired request does not replace or cancel another overlapping operation.
    --- @return nil
    it("expires one overlapping barrier while continuing the later barrier", function()
        assert.is_true(admit(0).ok)
        local first, second = flush({ deadline = 1 }), flush({ deadline = 10 })
        assert.is_true(pump:update().ok)
        clock.time = 1
        assert.is_true(pump:update().ok)
        assert.equals("log_pump_flush_timeout", first:result().error)
        assert.is_nil(second:result())
        assert.is_true(finish(second).ok)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(1, adapters[2]:status().history.records)
    end)

    --- Invalid or already-expired deadlines do not consume a barrier or completion slot.
    --- @return nil
    it("rejects malformed or expired requests before handle admission", function()
        assert.equals("invalid_log_pump_flush_options", pump:flush({ other = true }).error)
        assert.equals("invalid_log_pump_flush_deadline", pump:flush({ deadline = -1 }).error)
        assert.equals("log_pump_flush_expired", pump:flush({ deadline = 0 }).error)
        assert.equals(0, pump:status().flushes)
        assert.equals(0, completions._handleCount)
        assert.is_true(finish(flush()).ok)
    end)

    --- Flush configuration must supply valid clock and completion owners together.
    --- @return nil
    it("rejects false and incomplete flush configuration", function()
        local options = {
            budget = budget, fanout = fanout,
            routes = { { name = "first", adapter = adapters[1] } },
            clock = false, completions = false,
        }
        assert.has_error(function() Pump:new(options) end)
        options.clock, options.completions = clock, nil
        assert.has_error(function() Pump:new(options) end)
        options.clock, options.completions = false, completions
        assert.has_error(function() Pump:new(options) end)
        assert.is_true(finish(flush()).ok)
    end)

    --- Existing pumps without clock/completion configuration keep ordinary delivery only.
    --- @return nil
    it("keeps flush explicitly unsupported when not configured", function()
        assert.is_true(pump:close().ok)
        assert.is_true(pump:dispose().ok)
        pump = Pump:new({
            budget = budget, fanout = fanout,
            routes = {
                { name = "first", adapter = adapters[1] },
                { name = "second", adapter = adapters[2] },
            },
        })
        assert.equals("log_pump_flush_unsupported", pump:flush().error)
        assert.is_true(admit(0).ok)
        for _ = 1, 4 do assert.is_true(pump:update().ok) end
        assert.equals(0, fanout:status().records)
    end)

    --- Route-specific partial admissions produce distinct captured watermarks.
    --- @return nil
    it("captures distinct route watermarks after a partial fanout", function()
        assert.is_true(pump:close().ok)
        assert.is_true(pump:dispose().ok)
        for sequence = 0, 2 do assert.is_true(admit(sequence).ok) end
        for _ = 1, 3 do
            local batch = assert(fanout:peekBatch("second").value)
            assert.is_true(fanout:releaseBatch("second", batch).ok)
        end
        assert.is_true(fanout:abandonRoutePeeks("second").ok)
        local partial = admit(3)
        assert.is_true(partial.ok)
        assert.equals("partial", partial.value.outcome)
        pump = Pump:new({
            budget = budget, fanout = fanout, clock = clock, completions = completions,
            routes = {
                { name = "first", adapter = adapters[1] },
                { name = "second", adapter = adapters[2] },
            },
        })
        local outcome = finish(flush())
        assert.is_true(outcome.ok)
        assert.equals(2, outcome.value.routes[1].watermark)
        assert.equals(3, outcome.value.routes[2].watermark)
        assert.equals(3, adapters[1]:status().history.records)
        assert.equals(1, adapters[2]:status().history.records)
    end)

    --- An attached capture remains enabled while a flush excludes subsequent emissions.
    --- @return nil
    it("leaves an attached capture open for later emissions", function()
        capture = Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = fanout })
        logger = capture:getLogger("Server")
        local site = logger:site({
            name = "server.flush", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } },
        })
        assert.is_true(site:emit({ value = "before" }).ok)
        local handle = flush()
        assert.is_true(site:emit({ value = "after" }).ok)
        assert.is_true(finish(handle).ok)
        assert.equals("open", capture:status().state)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals(1, fanout:status().routes[2].records)
    end)

    --- A pre-existing write is retained and completed before its captured route is declared done.
    --- @return nil
    it("includes a write already admitted when the barrier is captured", function()
        assert.is_true(admit(0).ok)
        assert.is_true(pump:update().ok)
        assert.is_true(pump:status().routes[1].writing)
        local handle = flush()
        assert.is_true(finish(handle).ok)
        assert.equals(0, fanout:status().records)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(1, adapters[2]:status().history.records)
    end)

    --- Expiry reports uncertainty but retains and progresses any already admitted write.
    --- @return nil
    it("times out without abandoning or replaying an in-flight write", function()
        assert.is_true(admit(0).ok)
        local handle = flush({ deadline = 1 })
        assert.is_true(pump:update().ok)
        clock.time = 1
        assert.is_true(pump:update().ok)
        local terminal = assert(handle:result())
        assert.equals("log_pump_flush_timeout", terminal.error)
        assert.equals("unknown", terminal.value.outcome)
        assert.equals("unknown", terminal.value.routes[1].outcome)
        assert.is_true(pump:status().routes[1].writing)
        assert.is_true(pump:close().ok)
        for _ = 1, 4 do pump:update() end
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(0, fanout:status().routes[1].records)
        assert.equals(1, fanout:status().routes[2].records)
    end)

    --- Cancelling the barrier never cancels or abandons a separately admitted write.
    --- @return nil
    it("classifies cancellation separately from retained route delivery", function()
        assert.is_true(admit(0).ok)
        local handle = flush()
        assert.is_true(pump:update().ok)
        assert.is_true(handle:cancel().ok)
        assert.is_true(pump:update().ok)
        assert.equals("log_pump_flush_cancelled", handle:result().error)
        assert.is_true(pump:status().routes[1].writing)
    end)

    --- A proved zero-effect write failure makes the barrier unknown, never successful.
    --- @return nil
    it("fails conservatively when a captured write is rejected", function()
        assert.is_true(admit(0).ok)
        local handle = flush({ deadline = 10 })
        assert.is_true(pump:update().ok)
        clock.time = 3
        pump:update()
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("log_pump_flush_unknown", handle:result().error)
        assert.equals("unknown", handle:result().value.routes[1].outcome)
        assert.equals("rejected", pump:status().routes[1].outcome)
        assert.is_true(pump:returnRejected("first").ok)
        assert.equals(1, fanout:status().routes[1].records)
    end)

    --- A latched source clock fault fails the barrier without claiming the routes drained.
    --- @return nil
    it("reports a guarded clock fault without claiming delivery", function()
        assert.is_true(admit(0).ok)
        local handle = flush()
        clock.time = -1
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("invalid_clock_value", handle:result().error)
        assert.equals("unknown", handle:result().value.outcome)
        clock.time = 0
    end)

    --- Unknown delivered effects remain quarantined after the barrier itself is resolved.
    --- @return nil
    it("fails and retains a route whose adapter effects are unknown", function()
        quarantined = true
        assert.is_true(admit(0).ok)
        local handle = flush()
        --- Converts one retained write to explicitly unknown terminal evidence.
        --- @param job SyncMemoryLogOperation Actual adapter operation.
        --- @param code string? Original write refusal.
        --- @param unknown boolean Original uncertainty.
        --- @return SyncResult result Conservative terminal delivery evidence.
        Memory._delivery = function(job, code, unknown)
            if not code then return delivery(job, "injected_unknown", true) end
            return delivery(job, code, unknown)
        end
        assert.is_true(pump:update().ok)
        assert.is_true(pump:update().ok)
        assert.equals("log_pump_failed", pump:update().error)
        Memory._delivery = delivery
        assert.equals("log_pump_flush_unknown", handle:result().error)
        assert.equals("unknown", handle:result().value.routes[1].outcome)
        assert.is_true(pump:status().routes[1].retained)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals("log_pump_pending", pump:returnRejected("first").error)
        assert.is_true(handle:dispose().ok)
        assert.is_true(pump:close().ok)
        assert.equals("log_pump_pending", pump:dispose().error)
    end)

    --- Explicit close keeps its existing no-new-submission contract and interrupts the barrier.
    --- @return nil
    it("interrupts outstanding barriers when the existing close fence is requested", function()
        assert.is_true(admit(0).ok)
        local handle = flush()
        assert.is_true(pump:close().ok)
        assert.equals("log_pump_pending", pump:dispose().error)
        assert.is_true(pump:update().ok)
        assert.equals("log_pump_flush_interrupted", handle:result().error)
        assert.equals(0, adapters[1]:status().history.records)
        assert.equals(2, fanout:status().records)
    end)

    --- Interrupted observer staging must be retryable without repeating route delivery.
    --- @return nil
    it("retries interrupted completion publication without replay or lost observer", function()
        assert.is_true(admit(0).ok)
        local handle = flush()
        observer = Observer.new(TestObserver)
        observer.calls = 0
        assert.is_true(handle:onComplete(observer).ok)
        local injected = false
        --- Interrupts only this barrier's notification after its actual FIFO append.
        --- @param queue SyncRingBuffer Candidate notification queue.
        --- @param value any Retained completion registration.
        --- @param bytes integer Accounted bytes.
        --- @return SyncResult result Original append result.
        Ring.push = function(queue, value, bytes)
            local result = push(queue, value, bytes)
            if queue == completions._queue and value.handle == handle and not injected then
                injected = true
                error("injected_barrier_publication")
            end
            return result
        end
        for _ = 1, 32 do
            local updated = pump:update()
            if not updated.ok then break end
        end
        assert.is_true(injected)
        assert.is_nil(handle:result())
        assert.equals(0, observer.calls)
        assert.equals(0, completions._queue:getCount())
        Ring.push = push
        assert.is_true(pump:update().ok)
        assert.is_true(handle:result().ok)
        assert.is_true(completions:update().ok)
        assert.equals(1, observer.calls)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(1, adapters[2]:status().history.records)
    end)

    --- A publication that completes before its caller raises is recognized exactly once.
    --- @return nil
    it("recognizes publication completed before an interrupted return", function()
        local handle = flush()
        local injected, nested = false, nil
        --- Publishes the real outcome before interrupting the immediate return.
        --- @param queue SyncCompletionQueue Borrowed real owner.
        --- @param current SyncHandle Candidate completion handle.
        --- @param generation integer Captured queue generation.
        --- @param result SyncResult Actual terminal evidence.
        --- @return SyncResult result Original completion admission.
        Completions.complete = function(queue, current, generation, result)
            if rawequal(current, handle) and not injected then
                injected = true
                nested = pump:flush()
                assert.is_true(complete(queue, current, generation, result).ok)
                error("injected_after_publication")
            end
            return complete(queue, current, generation, result)
        end
        local outcome = finish(handle)
        Completions.complete = complete
        assert.is_true(injected)
        assert.equals("log_pump_in_use", nested.error)
        assert.is_true(outcome.ok)
        assert.equals(0, pump:status().flushes)
    end)

    --- A handle admitted before an interrupted return remains available in the failure envelope.
    --- @return nil
    it("retains a completion handle after interrupted flush admission", function()
        --- Interrupts the request after its actual completion handle was admitted.
        --- @param queue SyncCompletionQueue Borrowed real completion owner.
        --- @return nil
        Completions.createHandle = function(queue)
            assert.is_true(createHandle(queue).ok)
            error("injected_after_handle_admission")
        end
        local admitted = pump:flush()
        Completions.createHandle = createHandle
        assert.equals("log_pump_flush_admission_unknown", admitted.error)
        local handle = assert(admitted.value)
        handles[#handles + 1] = handle
        assert.is_nil(handle:result())
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("log_pump_flush_admission_unknown", handle:result().error)
        assert.equals(0, pump:status().flushes)
    end)

    --- A failure Result carrying a real admitted handle retains the same ownership obligation.
    --- @return nil
    it("retains an admitted completion handle returned in a failure Result", function()
        --- Wraps the actual successful handle admission in a failure envelope.
        --- @param queue SyncCompletionQueue Borrowed real completion owner.
        --- @return SyncResult result Failure carrying the real handle.
        Completions.createHandle = function(queue)
            local admitted = createHandle(queue)
            return Result.failure("injected_handle_failure", admitted.value)
        end
        local admitted = pump:flush()
        Completions.createHandle = createHandle
        assert.equals("log_pump_flush_admission_unknown", admitted.error)
        local handle = assert(admitted.value)
        handles[#handles + 1] = handle
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("log_pump_flush_admission_unknown", handle:result().error)
        assert.equals(0, pump:status().flushes)
    end)

    --- Exceptions before handle admission remain ordinary non-admission Results.
    --- @return nil
    it("contains interrupted watermark capture before admitting a handle", function()
        --- Interrupts a passive snapshot without touching any route.
        --- @return nil
        Fanout.captureRouteWatermarks = function() error("injected_snapshot_interruption") end
        local admitted = pump:flush()
        Fanout.captureRouteWatermarks = snapshot
        assert.equals("log_pump_flush_admission_failed", admitted.error)
        assert.is_nil(admitted.value)
        assert.equals(0, pump:status().flushes)
        assert.equals(0, completions._handleCount)
        assert.is_true(finish(flush()).ok)
    end)

    --- A reentrant logger cannot create another handle with the same completion identity.
    --- @return nil
    it("prevents recursive completion creation and disposal during handle initialization", function()
        local nested, disposal
        --- Attempts completion operations while the actual handle logger is initialized.
        --- @param parent SyncLogger Parent diagnostic handle.
        --- @param component string Requested child component.
        --- @param context table? Optional copied context.
        --- @return SyncLogger child Original derived diagnostic owner.
        LoggerFactory.derive = function(parent, component, context)
            if component == "Handle" and not nested then
                nested, disposal = completions:createHandle(), completions:dispose()
            end
            return derive(parent, component, context)
        end
        local handle = flush()
        LoggerFactory.derive = derive
        assert.equals("completion_in_use", nested.error)
        assert.equals("completion_in_use", disposal.error)
        assert.equals(1, completions._handleCount)
        assert.is_true(finish(handle).ok)
    end)

    --- A failed handle logger does not leave the completion creation guard or barrier slot held.
    --- @return nil
    it("releases initialization guards when completion handle construction fails", function()
        --- Refuses only the requested completion handle logger.
        --- @param parent SyncLogger Parent diagnostic handle.
        --- @param component string Requested child component.
        --- @param context table? Optional copied context.
        --- @return SyncLogger child Original derived diagnostic owner for other components.
        LoggerFactory.derive = function(parent, component, context)
            if component == "Handle" then error("injected_handle_logger_failure") end
            return derive(parent, component, context)
        end
        local admitted = pump:flush()
        LoggerFactory.derive = derive
        assert.equals("handle_initialization_failed", admitted.error)
        assert.equals(0, pump:status().flushes)
        assert.equals(0, completions._handleCount)
        assert.is_false(completions._creating)
        assert.is_true(finish(flush()).ok)
    end)

    --- The pump guard refuses nested operations during a hostile clock observation.
    --- @return nil
    it("rejects reentrant flush and update without changing the snapshot", function()
        local nestedFlush, nestedUpdate
        --- Attempts nested pump work while the guarded source is sampled.
        --- @param source SyncPumpFlushTestClock Fixture clock.
        --- @return number seconds Stable controlled time.
        TestClock.now = function(source)
            if not nestedFlush then
                nestedFlush, nestedUpdate = pump:flush(), pump:update()
            end
            return source.time
        end
        local handle = flush()
        TestClock.now = clockNow
        assert.equals("log_pump_in_use", nestedFlush.error)
        assert.equals("log_pump_in_use", nestedUpdate.error)
        assert.is_true(finish(handle).ok)
    end)
end)
