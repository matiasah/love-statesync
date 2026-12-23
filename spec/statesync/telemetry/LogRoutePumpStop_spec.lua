--- Exercises all-route pump stop fencing, asynchronous control ownership and cleanup.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Observer = require("statesync.core.CompletionObserver")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Ring = require("statesync.core.RingBuffer")
local Capture = require("statesync.telemetry.logging.LogCapture")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Pump = require("statesync.telemetry.logging.LogRoutePump")
local Records = require("spec.support.LogRecords")

--- @class SyncPumpStopTestClock:SyncClock
--- @field time number Controlled source-domain time.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncPumpStopTestClock", Clock)

--- Reads the explicitly controlled source time.
--- @return number seconds Current source observation.
function TestClock:now()
    return self.time
end

--- @class SyncPumpStopObserver:SyncCompletionObserver
--- @field calls integer Number of dispatched terminal notifications.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestObserver = Class.define("SyncPumpStopObserver", Observer)

--- Records one deferred terminal completion notification.
--- @param _handle SyncHandle Observed terminal handle.
--- @param _result SyncResult Observed immutable outcome.
--- @return nil
function TestObserver:onComplete(_handle, _result)
    self.calls = self.calls + 1
end

--- Registers focused real-adapter stop scenarios.
--- @return nil
describe("LogRoutePump stop", function()
    local budget, clock, completions, fanout, adapters, pump, handles, observer, capture, logger, quarantined
    local fence, stop, complete, createHandle, snapshot, push, clockNow, handleClass, handleDispose, extraClock

    --- Creates two started adapters, an all-route pump and independent bounded completion capacity.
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
                { name = "first", maximumRecords = 8, maximumBytes = 8192, maximumBatchRecords = 1 },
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
        fence, stop, complete, push, clockNow = Fanout.fenceAdmission, Memory.stop, Completions.complete, Ring.push,
            TestClock.now
        createHandle, snapshot = Completions.createHandle, Fanout.captureRouteWatermarks
        observer, capture, logger, quarantined, handleClass, handleDispose, extraClock = nil, nil, nil, false, nil, nil, nil
    end)

    --- Retires resolved obligations while preserving intentionally quarantined effects.
    --- @return nil
    after_each(function()
        Fanout.fenceAdmission, Memory.stop, Completions.complete, Ring.push = fence, stop, complete, push
        Completions.createHandle, Fanout.captureRouteWatermarks = createHandle, snapshot
        TestClock.now = clockNow
        if handleClass then handleClass.dispose = handleDispose end
        if quarantined then return end
        if pump and pump:status().state ~= "disposed" then
            assert.is_true(pump:close().ok)
            for _ = 1, 32 do pump:update() end
            assert.is_true(pump:dispose().ok)
        end
        assert.is_true(completions:update().ok)
        for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
        if observer then observer:dispose() end
        if logger then logger:dispose() end
        if capture then assert.is_true(capture:dispose().ok) end
        for _, adapter in ipairs(adapters) do
            if adapter:status().state == "running" then
                local stopped = assert(adapter:stop().value)
                assert.is_true(adapter:update().ok)
                assert.is_true(stopped:dispose().ok)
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
        if extraClock then extraClock:dispose() end
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Admits one immutable source record to the fanout before it is fenced.
    --- @param sequence integer Increasing source sequence.
    --- @return nil
    local function admit(sequence)
        assert.is_true(fanout:admit(Records.make({}, {}, nil, {
            streamId = "s1", sequence = sequence,
        })).ok)
    end

    --- Admits and tracks one caller-owned pending stop completion.
    --- @param options table? Absolute deadline override; defaults to two seconds.
    --- @return SyncHandle handle Pending caller-owned barrier.
    local function requestStop(options)
        local admitted = pump:stop(options)
        assert.is_true(admitted.ok)
        handles[#handles + 1] = admitted.value
        return admitted.value
    end

    --- Drives a fixed maximum number of pump visits until the stop handle is terminal.
    --- @param handle SyncHandle Stop or flush completion.
    --- @return SyncResult result Terminal evidence.
    local function finish(handle)
        for _ = 1, 96 do
            if handle:result() then return handle:result() end
            assert.is_true(pump:update().ok)
        end
        error("pump_stop_did_not_finish")
    end

    --- Stop fences an attached producer, preserves prior flush and stops only after draining.
    --- @return nil
    it("fences, drains and stops both adapters without overwriting an overlapping flush", function()
        capture = Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = fanout })
        logger = capture:getLogger("Server")
        local site = logger:site({
            name = "server.stop", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } },
        })
        assert.is_true(site:emit({ value = "first" }).ok)
        local prior = assert(pump:flush().value)
        handles[#handles + 1] = prior
        assert.is_true(site:emit({ value = "second" }).ok)
        local handle = requestStop({ deadline = 10 })
        assert.equals("cancellation_unavailable", handle:cancel().error)
        assert.equals("logging_closed", site:emit({ value = "later" }).error)
        assert.equals("log_pump_closed", pump:flush().error)
        assert.equals("log_pump_closed", pump:stop().error)
        local result = finish(handle)
        assert.is_true(result.ok)
        assert.equals("fenced", result.value.fence)
        assert.is_true(result.value.captured)
        assert.equals(1, result.value.routes[1].watermark)
        assert.equals("accepted", result.value.routes[1].outcome)
        assert.equals("stopped", result.value.routes[1].adapter)
        assert.is_true(prior:result().ok)
        assert.equals(0, prior:result().value.routes[1].watermark)
        assert.equals(0, fanout:status().records)
        for _, adapter in ipairs(adapters) do
            assert.equals("stopped", adapter:status().state)
            assert.equals(2, adapter:status().history.records)
        end
        assert.equals("stopped", pump:status().state)
        assert.is_true(pump:dispose().ok)
    end)

    --- Fences producers and drains every route without stopping borrowed adapters.
    --- @return nil
    it("can drain and detach while leaving borrowed adapters running", function()
        capture = Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = fanout })
        logger = capture:getLogger("Server")
        local site = logger:site({
            name = "server.drain", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } },
        })
        assert.is_true(site:emit({ value = "first" }).ok)
        local prior = assert(pump:flush().value)
        handles[#handles + 1] = prior
        assert.is_true(site:emit({ value = "second" }).ok)
        local handle = requestStop({ deadline = 10, stopAdapters = false })
        assert.equals("cancellation_unavailable", handle:cancel().error)
        assert.equals("logging_closed", site:emit({ value = "later" }).error)
        local result = finish(handle)
        assert.is_true(result.ok)
        assert.equals("fenced", result.value.fence)
        assert.is_true(result.value.captured)
        assert.is_true(prior:result().ok)
        assert.equals(0, fanout:status().records)
        for index, adapter in ipairs(adapters) do
            assert.equals("accepted", result.value.routes[index].outcome)
            assert.equals("not_started", result.value.routes[index].adapter)
            assert.equals("running", adapter:status().state)
            assert.equals(2, adapter:status().history.records)
        end
        assert.equals("stopped", pump:status().state)
        assert.is_true(pump:dispose().ok)
        for _, adapter in ipairs(adapters) do
            local flushed = assert(adapter:flush().value)
            assert.is_true(adapter:update().ok)
            assert.is_true(flushed:result().ok)
            assert.is_true(flushed:dispose().ok)
        end
    end)

    --- Invalid adapter-stop policy is refused before fencing or handle admission.
    --- @return nil
    it("rejects malformed adapter-stop policy without touching the routes", function()
        local refused = pump:stop({ stopAdapters = "false" })
        assert.equals("invalid_log_pump_stop_options", refused.error)
        assert.equals(0, completions._handleCount)
        assert.equals("open", fanout:status().state)
        admit(0)
    end)

    --- A full flush queue cannot overwrite or consume the separate stop slot.
    --- @return nil
    it("preserves four overlapping flush handles alongside stop", function()
        admit(0)
        local flushes = {}
        for index = 1, 4 do
            flushes[index] = assert(pump:flush({ deadline = 10 }).value)
            handles[#handles + 1] = flushes[index]
        end
        admit(1)
        local handle = requestStop({ deadline = 10 })
        assert.equals(5, completions._handleCount)
        assert.is_true(finish(handle).ok)
        for _, previous in ipairs(flushes) do
            assert.is_true(previous:result().ok)
            assert.equals(0, previous:result().value.routes[1].watermark)
        end
        assert.equals(1, handle:result().value.routes[1].watermark)
        assert.equals(0, fanout:status().records)
    end)

    --- No adapter stop starts until all fanout routes have completely drained.
    --- @return nil
    it("drains every route before requesting any adapter stop", function()
        admit(0)
        admit(1)
        local calls = 0
        --- Verifies the global drain before allowing the real adapter control.
        --- @param adapter SyncMemoryLogAdapter Bound destination.
        --- @param options table? Absolute stop deadline.
        --- @param consumer table Exact pump identity.
        --- @return SyncResult result Actual asynchronous adapter admission.
        Memory.stop = function(adapter, options, consumer)
            assert.equals(0, fanout:status().records)
            for _, route in ipairs(pump:status().routes) do
                assert.is_false(route.writing)
                assert.is_false(route.retained)
            end
            calls = calls + 1
            return stop(adapter, options, consumer)
        end
        local handle = requestStop({ deadline = 10 })
        assert.is_true(finish(handle).ok)
        Memory.stop = stop
        assert.equals(2, calls)
    end)

    --- Partial route ownership cannot impose a global fence on another consumer.
    --- @return nil
    it("refuses a partial-route pump without fencing or allocating a handle", function()
        assert.is_true(pump:close().ok)
        assert.is_true(pump:dispose().ok)
        pump = Pump:new({
            budget = budget, fanout = fanout, clock = clock, completions = completions,
            routes = { { name = "first", adapter = adapters[1] } },
        })
        local rejected = pump:stop()
        assert.equals("log_route_consumer_owned", rejected.error)
        assert.is_nil(rejected.value)
        assert.equals("open", fanout:status().state)
        assert.equals(0, completions._handleCount)
        admit(0)
        assert.equals(2, fanout:status().records)
    end)

    --- Stop deadlines cannot be passed across distinct clock source domains.
    --- @return nil
    it("refuses mismatched adapter clock sources before fencing", function()
        extraClock = Clock.new(TestClock)
        extraClock.time = 0
        adapters[2]._clock._source = extraClock
        local rejected = pump:stop()
        adapters[2]._clock._source = clock
        assert.equals("log_pump_stop_clock_mismatch", rejected.error)
        assert.is_nil(rejected.value)
        assert.equals("open", fanout:status().state)
        assert.equals(0, completions._handleCount)
        admit(0)
    end)

    --- Stop controls require the known bounded completion implementation on every adapter.
    --- @return nil
    it("refuses an unsupported adapter completion owner before fencing", function()
        local original = adapters[2]._completions
        adapters[2]._completions = {}
        local refused = pump:stop()
        adapters[2]._completions = original
        assert.equals("log_pump_stop_adapter_unsupported", refused.error)
        assert.is_nil(refused.value)
        assert.equals("open", fanout:status().state)
        assert.equals(0, completions._handleCount)
    end)

    --- Invalid and expired requests are refused before any irreversible mutation.
    --- @return nil
    it("rejects malformed or expired stop options without fencing", function()
        assert.equals("invalid_log_pump_stop_options", pump:stop({ other = true }).error)
        assert.equals("invalid_log_pump_stop_deadline", pump:stop({ deadline = -1 }).error)
        assert.equals("log_pump_stop_expired", pump:stop({ deadline = 0 }).error)
        assert.equals("open", fanout:status().state)
        assert.equals(0, completions._handleCount)
        assert.is_true(finish(requestStop({ deadline = 10 })).ok)
    end)

    --- Completion capacity refusal precedes producer fencing and preserves existing handles.
    --- @return nil
    it("does not fence if its own completion handle cannot be admitted", function()
        local occupied = {}
        for index = 1, 16 do occupied[index] = assert(completions:createHandle().value) end
        local refused = pump:stop()
        assert.equals("handle_capacity", refused.error)
        assert.is_nil(refused.value)
        assert.equals("open", fanout:status().state)
        for _, handle in ipairs(occupied) do
            assert.is_true(completions:complete(handle, handle:getGeneration(), Result.failure("fixture_done")).ok)
            assert.is_true(handle:dispose().ok)
        end
        admit(0)
        assert.is_true(finish(requestStop({ deadline = 10 })).ok)
    end)

    --- Exhausted adapter-control capacity is retried without replay or early stop success.
    --- @return nil
    it("retries known no-effect adapter handle-capacity refusals", function()
        local handle = requestStop({ deadline = 10 })
        local occupied = {}
        for index = 1, 15 do occupied[index] = assert(completions:createHandle().value) end
        for _ = 1, 8 do assert.is_true(pump:update().ok) end
        assert.is_nil(handle:result())
        assert.is_false(pump:status().routes[1].stopping)
        assert.equals("running", adapters[1]:status().state)
        for _, current in ipairs(occupied) do
            assert.is_true(completions:complete(current, current:getGeneration(), Result.failure("fixture_done")).ok)
            assert.is_true(current:dispose().ok)
        end
        assert.is_true(finish(handle).ok)
    end)

    --- An expired stop does not start adapter controls or discard captured route records.
    --- @return nil
    it("times out before draining without stopping adapters or discarding records", function()
        admit(0)
        local handle = requestStop({ deadline = 1 })
        clock.time = 1
        assert.is_true(pump:update().ok)
        local result = assert(handle:result())
        assert.equals("log_pump_stop_timeout", result.error)
        assert.equals("fenced", result.value.fence)
        assert.equals("unknown", result.value.routes[1].outcome)
        assert.equals("not_started", result.value.routes[1].adapter)
        assert.equals(2, fanout:status().records)
        assert.equals("running", adapters[1]:status().state)
        assert.equals("running", adapters[2]:status().state)
        assert.equals("log_fanout_closed", fanout:admit(Records.make({}, {}, nil, {
            streamId = "s1", sequence = 1,
        })).error)
    end)

    --- A nonclosing drain timeout preserves pending records and never starts adapter controls.
    --- @return nil
    it("reports an incomplete nonclosing drain without stopping adapters", function()
        admit(0)
        local handle = requestStop({ deadline = 1, stopAdapters = false })
        clock.time = 1
        assert.is_true(pump:update().ok)
        local result = assert(handle:result())
        assert.equals("log_pump_stop_timeout", result.error)
        assert.equals("fenced", result.value.fence)
        assert.equals(2, fanout:status().records)
        for index, adapter in ipairs(adapters) do
            assert.equals("unknown", result.value.routes[index].outcome)
            assert.equals("not_started", result.value.routes[index].adapter)
            assert.equals("running", adapter:status().state)
        end
    end)

    --- A guarded-clock fault cannot be reported as a successful stop or delivery.
    --- @return nil
    it("reports a stop clock fault without claiming captured records drained", function()
        admit(0)
        local handle = requestStop({ deadline = 10 })
        clock.time = -1
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("invalid_clock_value", handle:result().error)
        assert.equals("fenced", handle:result().value.fence)
        assert.equals("unknown", handle:result().value.routes[1].outcome)
        assert.equals(2, fanout:status().records)
        clock.time = 0
    end)

    --- Stop expiry does not overwrite or cancel an earlier independent flush.
    --- @return nil
    it("lets an older flush finish after the stop deadline expires", function()
        admit(0)
        local previous = assert(pump:flush({ deadline = 10 }).value)
        handles[#handles + 1] = previous
        admit(1)
        local handle = requestStop({ deadline = 1 })
        clock.time = 1
        assert.is_true(pump:update().ok)
        assert.equals("log_pump_stop_timeout", handle:result().error)
        assert.is_true(finish(previous).ok)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals(1, fanout:status().routes[2].records)
        assert.equals("running", adapters[1]:status().state)
        assert.equals("running", adapters[2]:status().state)
    end)

    --- In-flight writes are resolved even after the stop result timed out.
    --- @return nil
    it("keeps progressing a pre-existing write after stop timeout", function()
        admit(0)
        assert.is_true(pump:update().ok)
        local handle = requestStop({ deadline = 1 })
        clock.time = 1
        assert.is_true(pump:update().ok)
        assert.equals("log_pump_stop_timeout", handle:result().error)
        assert.is_true(pump:status().routes[1].writing)
        assert.is_true(pump:update().ok)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(0, fanout:status().routes[1].records)
        assert.equals(1, fanout:status().routes[2].records)
    end)

    --- An outstanding adapter stop remains owned after the stop barrier itself times out.
    --- @return nil
    it("retains and retires a control handle after timeout", function()
        local handle = requestStop({ deadline = 1 })
        for _ = 1, 8 do
            if pump:status().routes[1].stopping then break end
            assert.is_true(pump:update().ok)
        end
        assert.is_true(pump:status().routes[1].stopping)
        clock.time = 1
        assert.is_true(pump:update().ok)
        assert.equals("log_pump_stop_timeout", handle:result().error)
        assert.equals("unknown", handle:result().value.routes[1].adapter)
        assert.is_true(pump:status().stopPending)
        assert.equals("log_pump_pending", pump:dispose().error)
        for _ = 1, 4 do pump:update() end
        assert.is_false(pump:status().routes[1].stopping)
        assert.is_false(pump:status().stopPending)
        assert.equals("stopped", adapters[1]:status().state)
        assert.equals("running", adapters[2]:status().state)
    end)

    --- The existing close fence interrupts stop without abandoning its pending control handles.
    --- @return nil
    it("preserves close semantics during a pending stop", function()
        admit(0)
        local handle = requestStop({ deadline = 10 })
        assert.is_true(pump:close().ok)
        assert.is_true(pump:update().ok)
        assert.equals("log_pump_stop_interrupted", handle:result().error)
        assert.equals(2, fanout:status().records)
        assert.equals("running", adapters[1]:status().state)
        assert.equals("running", adapters[2]:status().state)
    end)

    --- An exact captured fence refusal retains the already-admitted stop completion handle.
    --- @return nil
    it("returns a retained handle on a no-effect fence refusal", function()
        --- Refuses fencing before mutating the producer.
        --- @return SyncResult result Explicit transient refusal.
        Fanout.fenceAdmission = function() return Result.failure("log_fanout_in_use") end
        local rejected = pump:stop({ deadline = 10 })
        Fanout.fenceAdmission = fence
        assert.equals("log_fanout_in_use", rejected.error)
        local handle = assert(rejected.value)
        handles[#handles + 1] = handle
        assert.equals("open", fanout:status().state)
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("log_fanout_in_use", handle:result().error)
        assert.equals("not_fenced", handle:result().value.fence)
        assert.is_true(finish(requestStop({ deadline = 10 })).ok)
    end)

    --- A fence interrupted after its actual mutation is never mistaken for no effect.
    --- @return nil
    it("quarantines uncertain fence admission while retaining its completion handle", function()
        admit(0)
        --- Fences the actual producer before interrupting the return.
        --- @param owner SyncLogFanout Actual fanout.
        --- @param consumer table Exact pump identity.
        --- @return nil
        Fanout.fenceAdmission = function(owner, consumer)
            assert.is_true(fence(owner, consumer).ok)
            error("injected_after_fence")
        end
        local rejected = pump:stop({ deadline = 10 })
        Fanout.fenceAdmission = fence
        assert.equals("log_pump_stop_admission_unknown", rejected.error)
        local handle = assert(rejected.value)
        handles[#handles + 1] = handle
        assert.equals("closing", fanout:status().state)
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("unknown", handle:result().value.fence)
        assert.equals("log_pump_closed", pump:stop().error)
        assert.equals(2, fanout:status().records)
    end)

    --- A returned failure after actual fencing must not be reported as a no-effect refusal.
    --- @return nil
    it("detects an unexpected failure Result after the producer was fenced", function()
        --- Performs the real fence and then reports failure.
        --- @param owner SyncLogFanout Actual fanout.
        --- @param consumer table Exact pump identity.
        --- @return SyncResult result Injected failure after mutation.
        Fanout.fenceAdmission = function(owner, consumer)
            assert.is_true(fence(owner, consumer).ok)
            return Result.failure("injected_fence_failure")
        end
        local rejected = pump:stop({ deadline = 10 })
        Fanout.fenceAdmission = fence
        assert.equals("injected_fence_failure", rejected.error)
        local handle = assert(rejected.value)
        handles[#handles + 1] = handle
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("unknown", handle:result().value.fence)
        assert.equals("log_pump_closed", pump:stop().error)
    end)

    --- A false positive fence result must never authorize draining or adapter shutdown.
    --- @return nil
    it("rejects a reported fence success that did not seal admission", function()
        admit(0)
        --- Reports success without fencing the actual fanout.
        --- @return SyncResult result Malformed success.
        Fanout.fenceAdmission = function() return Result.success() end
        local rejected = pump:stop({ deadline = 10 })
        Fanout.fenceAdmission = fence
        assert.equals("log_pump_stop_admission_unknown", rejected.error)
        local handle = assert(rejected.value)
        handles[#handles + 1] = handle
        assert.equals("open", fanout:status().state)
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("unknown", handle:result().value.fence)
        assert.equals(2, fanout:status().records)
        assert.equals("running", adapters[1]:status().state)
        assert.equals("running", adapters[2]:status().state)
    end)

    --- Stop refuses an inconsistent post-fence watermark rather than missing accepted records.
    --- @return nil
    it("rejects an incorrect captured watermark after fencing", function()
        admit(0)
        --- Returns an incorrect but structurally shaped captured snapshot.
        --- @return SyncResult result Incorrect route observations.
        Fanout.captureRouteWatermarks = function()
            return Result.success({
                count = 2, routes = { { name = "first" }, { name = "second" } },
            })
        end
        local rejected = pump:stop({ deadline = 10 })
        Fanout.captureRouteWatermarks = snapshot
        assert.equals("log_pump_stop_admission_unknown", rejected.error)
        local handle = assert(rejected.value)
        handles[#handles + 1] = handle
        assert.equals("closing", fanout:status().state)
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("fenced", handle:result().value.fence)
        assert.is_false(handle:result().value.captured)
        assert.equals(2, fanout:status().records)
    end)

    --- A post-fence snapshot failure preserves the accepted handle and permanent producer fence.
    --- @return nil
    it("reports snapshot failure after fencing without dropping records", function()
        admit(0)
        --- Refuses a watermark observation without touching route storage.
        --- @return SyncResult result Explicit bounded snapshot refusal.
        Fanout.captureRouteWatermarks = function() return Result.failure("log_fanout_snapshot_failed") end
        local rejected = pump:stop({ deadline = 10 })
        Fanout.captureRouteWatermarks = snapshot
        assert.equals("log_fanout_snapshot_failed", rejected.error)
        local handle = assert(rejected.value)
        handles[#handles + 1] = handle
        assert.equals("closing", fanout:status().state)
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("fenced", handle:result().value.fence)
        assert.is_false(handle:result().value.captured)
        assert.equals("unknown", handle:result().value.routes[1].outcome)
        assert.equals(2, fanout:status().records)
    end)

    --- A completion handle admitted before an interrupted return remains caller-owned.
    --- @return nil
    it("retains a stop handle when its admission return is interrupted", function()
        --- Admits the actual handle before interrupting the caller.
        --- @param owner SyncCompletionQueue Actual completion owner.
        --- @return nil
        Completions.createHandle = function(owner)
            assert.is_true(createHandle(owner).ok)
            error("injected_stop_handle_interruption")
        end
        local rejected = pump:stop({ deadline = 10 })
        Completions.createHandle = createHandle
        assert.equals("log_pump_stop_admission_unknown", rejected.error)
        local handle = assert(rejected.value)
        handles[#handles + 1] = handle
        assert.equals("open", fanout:status().state)
        assert.equals("log_pump_failed", pump:update().error)
        assert.equals("log_pump_stop_admission_unknown", handle:result().error)
        assert.equals("not_fenced", handle:result().value.fence)
        assert.is_true(finish(requestStop({ deadline = 10 })).ok)
    end)

    --- Failure Results carrying real adapter control handles must not discard those handles.
    --- @return nil
    it("progresses an adapter stop handle carried by a failure Result", function()
        local calls = 0
        --- Admits one real control handle but returns it inside a failure.
        --- @param adapter SyncMemoryLogAdapter Bound destination.
        --- @param options table? Absolute stop deadline.
        --- @param consumer table Exact pump identity.
        --- @return SyncResult result Failure carrying the admitted control handle.
        Memory.stop = function(adapter, options, consumer)
            local admitted = stop(adapter, options, consumer)
            if rawequal(adapter, adapters[1]) then
                calls = calls + 1
                return Result.failure("injected_control_failure", admitted.value)
            end
            return admitted
        end
        local handle = requestStop({ deadline = 10 })
        for _ = 1, 16 do
            pump:update()
            if handle:result() then break end
        end
        Memory.stop = stop
        assert.equals("log_pump_stop_unknown", handle:result().error)
        assert.equals(1, calls)
        assert.is_true(pump:status().routes[1].stopping)
        assert.is_true(pump:status().stopPending)
        assert.is_true(handle:dispose().ok)
        for _ = 1, 8 do pump:update() end
        assert.equals(1, calls)
        assert.is_false(pump:status().routes[1].stopping)
        assert.is_false(pump:status().stopPending)
        assert.equals("stopped", adapters[1]:status().state)
        assert.equals("running", adapters[2]:status().state)
    end)

    --- Even a malformed failure envelope cannot hide the adapter's own admitted control slot.
    --- @return nil
    it("recovers a real adapter control handle omitted from a failure Result", function()
        local calls = 0
        --- Admits an actual control but omits its handle from an injected failure.
        --- @param adapter SyncMemoryLogAdapter Bound destination.
        --- @param options table? Absolute stop deadline.
        --- @param consumer table Exact pump identity.
        --- @return SyncResult result Failure omitting the real handle.
        Memory.stop = function(adapter, options, consumer)
            local admitted = stop(adapter, options, consumer)
            if rawequal(adapter, adapters[1]) then
                calls = calls + 1
                assert.is_true(admitted.ok)
                return Result.failure("injected_missing_control")
            end
            return admitted
        end
        local handle = requestStop({ deadline = 10 })
        for _ = 1, 16 do
            pump:update()
            if handle:result() then break end
        end
        Memory.stop = stop
        assert.equals("log_pump_stop_unknown", handle:result().error)
        assert.equals(1, calls)
        assert.is_true(pump:status().routes[1].stopping)
        for _ = 1, 8 do pump:update() end
        assert.is_false(pump:status().stopPending)
        assert.equals("stopped", adapters[1]:status().state)
    end)

    --- An exception after real adapter control admission cannot cause replay.
    --- @return nil
    it("recovers a control handle when stop admission is interrupted", function()
        local calls = 0
        --- Admits one real adapter stop before interrupting its return.
        --- @param adapter SyncMemoryLogAdapter Bound destination.
        --- @param options table? Absolute stop deadline.
        --- @param consumer table Exact pump identity.
        --- @return SyncResult result Original result for other destinations.
        Memory.stop = function(adapter, options, consumer)
            local admitted = stop(adapter, options, consumer)
            if rawequal(adapter, adapters[1]) then
                calls = calls + 1
                assert.is_true(admitted.ok)
                error("injected_after_adapter_stop")
            end
            return admitted
        end
        local handle = requestStop({ deadline = 10 })
        for _ = 1, 16 do
            pump:update()
            if handle:result() then break end
        end
        Memory.stop = stop
        assert.equals("log_pump_stop_unknown", handle:result().error)
        assert.equals(1, calls)
        assert.is_true(pump:status().routes[1].stopping)
        for _ = 1, 8 do pump:update() end
        assert.is_false(pump:status().stopPending)
        assert.equals(1, calls)
        assert.equals("stopped", adapters[1]:status().state)
    end)

    --- A completion created inside the adapter is recovered even if its return never reaches the adapter.
    --- @return nil
    it("recovers an adapter control handle interrupted inside completion admission", function()
        local handle = requestStop({ deadline = 10 })
        assert.is_true(pump:update().ok)
        assert.is_true(pump:update().ok)
        local calls = 0
        --- Admits the actual adapter control handle before interrupting its return.
        --- @param owner SyncCompletionQueue Actual completion owner.
        --- @return nil
        Completions.createHandle = function(owner)
            calls = calls + 1
            assert.is_true(createHandle(owner).ok)
            error("injected_inside_control_handle_admission")
        end
        assert.equals("log_pump_failed", pump:update().error)
        Completions.createHandle = createHandle
        assert.equals(1, calls)
        assert.equals("log_pump_stop_unknown", handle:result().error)
        assert.is_true(pump:status().routes[1].stopping)
        assert.equals(2, completions._handleCount)
        for _ = 1, 8 do pump:update() end
        assert.equals(1, calls)
        assert.is_false(pump:status().routes[1].stopping)
        assert.is_false(pump:status().stopPending)
        assert.equals(1, completions._handleCount)
        assert.equals("stopped", adapters[1]:status().state)
    end)

    --- A reentrant foreign handle admitted during the clock read must not be mistaken for control ownership.
    --- @return nil
    it("does not mistake a reentrant clock consumer's handle for the adapter control", function()
        local handle = requestStop({ deadline = 10 })
        assert.is_true(pump:update().ok)
        assert.is_true(pump:update().ok)
        local foreign
        --- Admits an unrelated handle before the adapter starts its own completion admission.
        --- @param source SyncPumpStopTestClock Controlled source.
        --- @return number seconds Current source observation.
        TestClock.now = function(source)
            if adapters[1]._busy and not foreign then
                foreign = assert(createHandle(completions).value)
                handles[#handles + 1] = foreign
                --- Interrupts only the subsequent adapter-owned completion admission.
                --- @param owner SyncCompletionQueue Actual completion owner.
                --- @return nil
                Completions.createHandle = function(owner)
                    assert.is_true(createHandle(owner).ok)
                    error("injected_after_reentrant_foreign_handle")
                end
            end
            return source.time
        end
        assert.equals("log_pump_failed", pump:update().error)
        TestClock.now, Completions.createHandle = clockNow, createHandle
        assert.is_not_nil(foreign)
        assert.is_false(rawequal(foreign, pump._routes[1].stopHandle))
        assert.equals("log_pump_stop_unknown", handle:result().error)
        assert.is_nil(foreign:result())
        assert.is_true(completions:complete(foreign, foreign:getGeneration(), Result.failure("fixture_done")).ok)
        for _ = 1, 8 do pump:update() end
        assert.is_false(pump:status().stopPending)
        assert.equals("stopped", adapters[1]:status().state)
    end)

    --- A transient disposal failure is retried before successful stop completion.
    --- @return nil
    it("retries adapter control-handle retirement without another stop request", function()
        local handle = requestStop({ deadline = 10 })
        for _ = 1, 8 do
            if pump:status().routes[1].stopping then break end
            assert.is_true(pump:update().ok)
        end
        local control = assert(pump._routes[1].stopHandle)
        handleClass, handleDispose = getmetatable(control), getmetatable(control).dispose
        --- Refuses only this control handle's retirement before changing its state.
        --- @param current SyncHandle Candidate operation.
        --- @return SyncResult result Explicit retry or original disposal.
        handleClass.dispose = function(current)
            if rawequal(current, control) then return Result.failure("injected_control_cleanup") end
            return handleDispose(current)
        end
        for _ = 1, 8 do
            pump:update()
            if pump:status().routes[1].stopCleanupPending then break end
        end
        assert.is_true(pump:status().routes[1].stopCleanupPending)
        assert.is_nil(handle:result())
        handleClass.dispose = handleDispose
        for _ = 1, 4 do
            pump:update()
            if not pump:status().routes[1].stopCleanupPending then break end
        end
        assert.is_false(pump:status().routes[1].stopCleanupPending)
        assert.is_true(finish(handle).ok)
        assert.is_false(pump:status().stopPending)
        assert.equals("stopped", adapters[1]:status().state)
        assert.equals("stopped", adapters[2]:status().state)
    end)

    --- An indeterminate terminal result is quarantined rather than treated as stop success.
    --- @return nil
    it("quarantines malformed adapter stop evidence", function()
        quarantined = true
        admit(0)
        local handle = requestStop({ deadline = 10 })
        for _ = 1, 8 do
            if pump:status().routes[1].stopping then break end
            assert.is_true(pump:update().ok)
        end
        local control = assert(pump._routes[1].stopHandle)
        --- Publishes malformed evidence for the real terminal adapter stop handle.
        --- @param owner SyncCompletionQueue Actual completion owner.
        --- @param current SyncHandle Candidate operation.
        --- @param generation integer Captured owner generation.
        --- @param result SyncResult Actual terminal evidence.
        --- @return SyncResult result Actual completion publication admission.
        Completions.complete = function(owner, current, generation, result)
            if rawequal(current, control) then
                result = Result.success({
                    acceptedRecords = 1, rejectedRecords = 0, unknownRecords = 0,
                    unresolvedRecords = 0, countsSaturated = false, watermark = 99,
                    delivery = pump._routes[1].stopTarget.result.value,
                })
            end
            return complete(owner, current, generation, result)
        end
        for _ = 1, 16 do
            pump:update()
            if handle:result() then break end
        end
        Completions.complete = complete
        assert.equals("log_pump_stop_unknown", handle:result().error)
        assert.equals("unknown", handle:result().value.routes[1].adapter)
        assert.is_true(pump:status().routes[1].stopUncertain)
        assert.is_true(pump:status().stopPending)
        assert.is_true(handle:dispose().ok)
        assert.is_true(pump:close().ok)
        assert.equals("log_pump_pending", pump:dispose().error)
    end)

    --- Failed notification staging is retried without repeating completed adapter stops.
    --- @return nil
    it("retries interrupted stop publication without replay or lost observer", function()
        local handle = requestStop({ deadline = 10 })
        observer = Observer.new(TestObserver)
        observer.calls = 0
        assert.is_true(handle:onComplete(observer).ok)
        local injected = false
        --- Interrupts only this stop's notification after its real queue append.
        --- @param queue SyncRingBuffer Candidate notification queue.
        --- @param value any Captured completion registration.
        --- @param bytes integer Accounted bytes.
        --- @return SyncResult result Original queue append admission.
        Ring.push = function(queue, value, bytes)
            local result = push(queue, value, bytes)
            if queue == completions._queue and value.handle == handle and not injected then
                injected = true
                error("injected_stop_publication")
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
        assert.equals("stopped", adapters[1]:status().state)
        assert.equals("stopped", adapters[2]:status().state)
    end)

    --- Nested pump calls cannot modify stop while its source clock is being sampled.
    --- @return nil
    it("rejects reentrant stop, flush and update during admission", function()
        local nestedStop, nestedFlush, nestedUpdate
        --- Attempts nested pump operations during the guarded source read.
        --- @param source SyncPumpStopTestClock Controlled source.
        --- @return number seconds Current source observation.
        TestClock.now = function(source)
            if not nestedStop then
                nestedStop, nestedFlush, nestedUpdate = pump:stop(), pump:flush(), pump:update()
            end
            return source.time
        end
        local handle = requestStop({ deadline = 10 })
        TestClock.now = clockNow
        assert.equals("log_pump_in_use", nestedStop.error)
        assert.equals("log_pump_in_use", nestedFlush.error)
        assert.equals("log_pump_in_use", nestedUpdate.error)
        assert.is_true(finish(handle).ok)
    end)

    --- Work admitted between preflight and the fence is included in the stop snapshot.
    --- @return nil
    it("includes a reentrant producer admission just before fencing", function()
        local nestedStop, nestedUpdate
        --- Admits one record after preflight but before the actual global fence.
        --- @param owner SyncLogFanout Actual fanout.
        --- @param consumer table Exact pump identity.
        --- @return SyncResult result Actual fence result.
        Fanout.fenceAdmission = function(owner, consumer)
            nestedStop, nestedUpdate = pump:stop(), pump:update()
            admit(0)
            return fence(owner, consumer)
        end
        local handle = requestStop({ deadline = 10 })
        Fanout.fenceAdmission = fence
        assert.equals("log_pump_in_use", nestedStop.error)
        assert.equals("log_pump_in_use", nestedUpdate.error)
        assert.is_true(finish(handle).ok)
        assert.equals(0, handle:result().value.routes[1].watermark)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(1, adapters[2]:status().history.records)
    end)
end)
