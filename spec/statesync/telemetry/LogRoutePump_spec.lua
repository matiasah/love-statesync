--- Exercises bounded claimed route delivery, failure evidence and ownership cleanup.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Pump = require("statesync.telemetry.logging.LogRoutePump")
local RouteQueue = require("statesync.telemetry.logging.LogRouteQueue")
local Records = require("spec.support.LogRecords")

--- @class SyncPumpTestClock:SyncClock
--- @field time number Controlled source time.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncPumpTestClock", Clock)

--- Samples the explicit test time.
--- @return number seconds Current source time.
function TestClock:now()
    return self.time
end

--- Registers focused real-adapter integration tests.
--- @return nil
describe("LogRoutePump", function()
    local budget, clock, completions, fanout, adapters, pump, quarantined
    local write, delivery, detach, release, complete, returnBatch, releaseBatch, handleClass, handleDispose

    --- Creates bounded owners and already-started concrete memory destinations.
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
                { name = "first", maximumRecords = 8, maximumBytes = 8192 },
                { name = "second", maximumRecords = 8, maximumBytes = 8192 },
            },
        })
        adapters = {}
        for index = 1, 2 do
            local adapter = Memory:new({
                budget = budget, clock = clock, completions = completions, streamId = "s1",
                maximumRecords = 8, maximumBytes = 8192,
            })
            adapters[index] = adapter
            local started = assert(adapter:start().value)
            assert.is_true(adapter:update().ok)
            assert.is_true(started:result().ok)
            assert.is_true(started:dispose().ok)
        end
        write, delivery, detach, release = Memory.writeBatch, Memory._delivery, Memory.detachConsumer, RouteQueue.releaseBatch
        complete = Completions.complete
        returnBatch = Fanout.returnBatch
        releaseBatch = Fanout.releaseBatch
        pump, quarantined, handleClass, handleDispose = nil, false, nil, nil
    end)

    --- Restores injected methods and retires only safely resolved fixtures.
    --- @return nil
    after_each(function()
        Memory.writeBatch, Memory._delivery, Memory.detachConsumer = write, delivery, detach
        RouteQueue.releaseBatch = release
        Completions.complete = complete
        Fanout.returnBatch = returnBatch
        Fanout.releaseBatch = releaseBatch
        if handleClass then handleClass.dispose = handleDispose end
        if quarantined then
            -- The scenario intentionally leaves an uncertain delivery owned, not replayed or abandoned.
            return
        end
        if pump then
            if pump:status().state ~= "disposed" then assert.is_true(pump:close().ok) end
            assert.is_true(pump:dispose().ok)
        end
        for _, adapter in ipairs(adapters) do
            if adapter:status().state == "running" then
                local stopped = assert(adapter:stop().value)
                adapter:update()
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
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Claims both fixture routes with their independent started destinations.
    --- @return SyncLogRoutePump owner Test-owned fixed pump.
    local function create()
        pump = Pump:new({
            budget = budget, fanout = fanout,
            routes = {
                { name = "first", adapter = adapters[1] },
                { name = "second", adapter = adapters[2] },
            },
        })
        return pump
    end

    --- Admits one ordered structured record to both independent queues.
    --- @param sequence integer Increasing source sequence.
    --- @return nil
    local function admit(sequence)
        assert.is_true(fanout:admit(Records.make({}, {}, nil, {
            streamId = "s1", sequence = sequence,
        })).ok)
    end

    --- Round robin submits and progresses one route at a time using real async handles.
    --- @return nil
    it("fairly delivers and releases accepted prefixes without manual access", function()
        admit(0)
        local owner = create()
        assert.equals("log_route_consumer_owned", fanout:peekBatch("first").error)
        assert.equals("log_route_consumer_owned", fanout:peekBatch("first", owner).error)
        assert.equals("log_adapter_consumer_owned", adapters[1]:update().error)
        assert.equals("log_adapter_consumer_owned", adapters[1]:update(owner).error)
        assert.is_true(owner:update().ok)
        assert.is_true(owner:status().routes[1].writing)
        assert.equals(0, adapters[1]:status().history.records)
        assert.is_true(owner:update().ok)
        assert.is_true(owner:status().routes[2].writing)
        assert.is_true(owner:update().ok)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(0, adapters[2]:status().history.records)
        assert.equals(0, fanout:status().routes[1].records)
        assert.is_true(owner:update().ok)
        assert.equals(1, adapters[2]:status().history.records)
        assert.equals(0, fanout:status().routes[2].records)
        assert.equals(0, completions._handleCount)
    end)

    --- Closing fences future submissions but allows already admitted writes to finish.
    --- @return nil
    it("closes without submitting later records and retires the in-flight write", function()
        admit(0)
        local owner = create()
        assert.is_true(owner:update().ok)
        assert.is_true(owner:close().ok)
        admit(1)
        assert.equals("log_pump_pending", owner:dispose().error)
        assert.is_true(owner:update().ok)
        assert.is_true(owner:update().ok)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals(2, fanout:status().routes[2].records)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(0, adapters[2]:status().history.records)
    end)

    --- Claim failure unwinds every binding already acquired.
    --- @return nil
    it("rolls back earlier claims when a later adapter belongs to another consumer", function()
        local other = {}
        assert.is_true(adapters[2]:claimConsumer(other).ok)
        local ok = pcall(create)
        assert.is_false(ok)
        assert.is_false(fanout:status().routes[1].consumerClaimed)
        assert.is_false(fanout:status().routes[2].consumerClaimed)
        assert.is_false(adapters[1]:status().consumerClaimed)
        assert.is_true(adapters[2]:detachConsumer(other).ok)
    end)

    --- A constructor unable to unwind transfers its fenced owner for retryable cleanup.
    --- @return nil
    it("returns the fenced constructor owner when rollback must be retried", function()
        local other = {}
        assert.is_true(adapters[2]:claimConsumer(other).ok)
        --- Refuses fixture adapter cleanup without changing ownership.
        --- @return SyncResult result Explicit transient failure.
        Memory.detachConsumer = function() return Result.failure("injected_detach_failure") end
        local ok, owner = pcall(create)
        assert.is_false(ok)
        assert.is_true(Class.isInstance(owner, Pump))
        pump = owner
        assert.equals("closing", owner:status().state)
        assert.is_true(adapters[1]:status().consumerClaimed)
        assert.is_true(fanout:status().routes[1].consumerClaimed)
        Memory.detachConsumer = detach
        assert.is_true(adapters[2]:detachConsumer(other).ok)
        assert.is_true(owner:dispose().ok)
    end)

    --- A failure envelope carrying a real admitted handle must still be progressed and retired.
    --- @return nil
    it("preserves failure-result handles and releases only proved acceptance", function()
        admit(0)
        local owner = create()
        --- Reports a failure while transferring the actual admitted write handle.
        --- @param adapter SyncMemoryLogAdapter Bound destination.
        --- @param batch SyncLogRecordBatch Captured route prefix.
        --- @param options table? Adapter options.
        --- @param consumer table Exact pump identity.
        --- @return SyncResult result Failure carrying the real handle.
        Memory.writeBatch = function(adapter, batch, options, consumer)
            local admitted = write(adapter, batch, options, consumer)
            return Result.failure("injected_admission_failure", admitted.value)
        end
        assert.equals("log_pump_failed", owner:update().error)
        Memory.writeBatch = write
        assert.is_true(owner:status().routes[1].writing)
        owner:update()
        assert.equals("log_pump_failed", owner:update().error)
        assert.equals("accepted", owner:status().routes[1].outcome)
        assert.is_false(owner:status().routes[1].retained)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(0, fanout:status().routes[1].records)
        owner:update()
        assert.equals(0, completions._handleCount)
    end)

    --- Expiry proves no write effect; returning the lease keeps its route records intact.
    --- @return nil
    it("returns a proved deadline rejection without retry or record loss", function()
        admit(0)
        local owner = create()
        assert.is_true(owner:update().ok)
        clock.time = 3
        assert.is_true(owner:update().ok)
        assert.equals("log_pump_failed", owner:update().error)
        assert.equals("rejected", owner:status().routes[1].outcome)
        assert.equals(0, adapters[1]:status().history.records)
        --- Simulates a route owner busy before any lease mutation.
        --- @return SyncResult result Retryable busy response.
        Fanout.returnBatch = function() return Result.failure("log_fanout_in_use") end
        assert.equals("log_pump_in_use", owner:returnRejected("first").error)
        assert.is_false(owner:status().routes[1].uncertain)
        Fanout.returnBatch = returnBatch
        assert.is_true(owner:returnRejected("first").ok)
        assert.is_true(owner:status().routes[1].disabled)
        assert.equals(1, fanout:status().routes[1].records)
        owner:update()
        owner:update()
        assert.equals(0, adapters[1]:status().history.records)
    end)

    --- A transient handle retirement refusal retains the exact lease until retirement succeeds.
    --- @return nil
    it("retries terminal handle retirement before releasing an accepted batch", function()
        admit(0)
        local owner = create()
        assert.is_true(owner:update().ok)
        local handle = owner._routes[1].handle
        handleClass, handleDispose = getmetatable(handle), getmetatable(handle).dispose
        --- Refuses terminal handle retirement before changing its state.
        --- @return SyncResult result Retryable cleanup failure.
        handleClass.dispose = function() return Result.failure("injected_cleanup_failure") end
        owner:update()
        assert.equals("log_pump_failed", owner:update().error)
        assert.is_true(owner:status().routes[1].cleanupPending)
        assert.equals(1, fanout:status().routes[1].records)
        handleClass.dispose = handleDispose
        owner:update()
        assert.is_true(owner:update().ok)
        assert.equals(0, fanout:status().routes[1].records)
        assert.equals(1, adapters[1]:status().history.records)
    end)

    --- A known-busy prefix release did not mutate the queue and can be retried.
    --- @return nil
    it("retries a known busy release without replaying accepted delivery", function()
        admit(0)
        local owner = create()
        assert.is_true(owner:update().ok)
        assert.is_true(owner:update().ok)
        --- Refuses prefix release before any route mutation.
        --- @return SyncResult result Retryable busy response.
        Fanout.releaseBatch = function() return Result.failure("log_fanout_in_use") end
        assert.equals("log_pump_failed", owner:update().error)
        assert.is_true(owner:status().routes[1].cleanupPending)
        assert.is_false(owner:status().routes[1].writing)
        assert.equals(1, fanout:status().routes[1].records)
        Fanout.releaseBatch = releaseBatch
        assert.equals("log_pump_failed", owner:update().error)
        assert.is_true(owner:update().ok)
        assert.equals(0, fanout:status().routes[1].records)
        assert.equals(1, adapters[1]:status().history.records)
    end)

    --- A failed publication keeps its admitted handle and never repeats committed delivery.
    --- @return nil
    it("retries publication without replay after an adapter fault", function()
        admit(0)
        local owner = create()
        assert.is_true(owner:update().ok)
        assert.is_true(owner:update().ok)
        --- Refuses publication before touching the completion handle.
        --- @return SyncResult result Retryable publication failure.
        Completions.complete = function() return Result.failure("injected_publication_failure") end
        assert.equals("log_pump_failed", owner:update().error)
        assert.is_true(owner:status().routes[1].writing)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(1, fanout:status().routes[1].records)
        Completions.complete = complete
        owner:update()
        assert.equals("log_pump_failed", owner:update().error)
        assert.equals("accepted", owner:status().routes[1].outcome)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals(0, fanout:status().routes[1].records)
        assert.is_false(owner:status().routes[1].writing)
    end)

    --- Unknown completed effects remain quarantined while the other route makes progress.
    --- @return nil
    it("retains uncertain effects without replay, release or false success", function()
        admit(0)
        local owner = create()
        --- Reports unknown terminal evidence for an otherwise successful retention.
        --- @param job SyncMemoryLogOperation Actual adapter operation.
        --- @param code string? Existing rejection code.
        --- @param unknown boolean Existing uncertainty.
        --- @return SyncResult result Injected or original terminal evidence.
        Memory._delivery = function(job, code, unknown)
            if not code then return delivery(job, "injected_unknown", true) end
            return delivery(job, code, unknown)
        end
        assert.is_true(owner:update().ok)
        assert.is_true(owner:update().ok)
        assert.equals("log_pump_failed", owner:update().error)
        Memory._delivery = delivery
        assert.equals("log_pump_failed", owner:update().error)
        assert.equals("unknown", owner:status().routes[1].outcome)
        assert.is_true(owner:status().routes[1].retained)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals(0, fanout:status().routes[2].records)
        assert.equals("log_pump_pending", owner:returnRejected("first").error)
        assert.is_true(owner:close().ok)
        assert.equals("log_pump_pending", owner:dispose().error)
        quarantined = true
    end)

    --- A malformed published result is not acceptance evidence even if retention occurred.
    --- @return nil
    it("quarantines malformed terminal evidence and retires its handle", function()
        admit(0)
        local owner = create()
        assert.is_true(owner:update().ok)
        local first = owner._routes[1].handle
        assert.is_true(owner:update().ok)
        --- Publishes malformed evidence for one real completed operation.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @param handle SyncHandle Actual terminal handle.
        --- @param generation integer Captured handle generation.
        --- @param result SyncResult Actual adapter evidence.
        --- @return SyncResult result Completion publication outcome.
        Completions.complete = function(queue, handle, generation, result)
            if handle == first then result = Result.success("not delivery evidence") end
            return complete(queue, handle, generation, result)
        end
        assert.equals("log_pump_failed", owner:update().error)
        Completions.complete = complete
        owner:update()
        assert.equals("unknown", owner:status().routes[1].outcome)
        assert.is_false(owner:status().routes[1].writing)
        assert.is_true(owner:status().routes[1].retained)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals("log_pump_pending", owner:returnRejected("first").error)
        assert.is_true(owner:close().ok)
        assert.equals("log_pump_pending", owner:dispose().error)
        quarantined = true
    end)

    --- Interrupted prefix removal is not proof that the route was unchanged.
    --- @return nil
    it("quarantines interrupted release after accepted delivery", function()
        admit(0)
        local owner = create()
        assert.is_true(owner:update().ok)
        assert.is_true(owner:update().ok)
        --- Interrupts route removal before returning reliable evidence.
        --- @return nil
        RouteQueue.releaseBatch = function() error("injected_release_interruption") end
        assert.equals("log_pump_failed", owner:update().error)
        RouteQueue.releaseBatch = release
        assert.equals("log_pump_release_unknown", owner:status().routes[1].fault)
        assert.is_true(owner:status().routes[1].retained)
        assert.equals(1, adapters[1]:status().history.records)
        assert.equals("log_pump_pending", owner:returnRejected("first").error)
        owner:update()
        assert.is_true(owner:close().ok)
        assert.equals("log_pump_pending", owner:dispose().error)
        quarantined = true
    end)

    --- Failed detachment leaves claims and resources available for an explicit retry.
    --- @return nil
    it("retries owner detachment without losing its claims", function()
        local owner = create()
        assert.is_true(owner:close().ok)
        --- Refuses fixture adapter detachment without changing ownership.
        --- @return SyncResult result Explicit transient failure.
        Memory.detachConsumer = function() return Result.failure("injected_detach_failure") end
        assert.equals("log_pump_disposal_failed", owner:dispose().error)
        assert.is_true(adapters[1]:status().consumerClaimed)
        assert.is_true(fanout:status().routes[1].consumerClaimed)
        Memory.detachConsumer = detach
        assert.is_true(owner:dispose().ok)
    end)
end)
