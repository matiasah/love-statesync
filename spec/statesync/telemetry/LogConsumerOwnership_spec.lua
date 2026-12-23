--- Exercises exclusive fanout-route and memory-adapter consumer ownership and reclamation.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local RouteQueue = require("statesync.telemetry.logging.LogRouteQueue")
local Records = require("spec.support.LogRecords")

--- @class SyncLogConsumerTestClock:SyncClock
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncLogConsumerTestClock", Clock)

--- Observes fixed finite fixture time.
--- @param _self SyncLogConsumerTestClock Fixture receiver, ignored.
--- @return number seconds Controlled source-domain time.
function TestClock.now(_self)
    return 0
end

--- Registers focused ownership cases against actual fanout and memory owners.
--- @return nil
describe("logging consumer ownership", function()
    local budget, clock, completions, fanout, memory, handles, seal, release, peek

    --- Creates bounded real owners with separately tracked caller-owned handles.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({
            items = 2000, bytes = 500000, handles = 16, observers = 16,
        }) })
        clock = Clock.new(TestClock)
        completions = Completions:new({ budget = budget, maximumHandles = 8, maximumObservers = 8 })
        fanout = Fanout:new({
            budget = budget, streamId = "s1",
            routes = {
                { name = "first", maximumRecords = 4, maximumBytes = 8192 },
                { name = "second", maximumRecords = 4, maximumBytes = 8192 },
            },
        })
        memory = Memory:new({
            budget = budget, clock = clock, completions = completions, streamId = "s1",
            maximumRecords = 4, maximumBytes = 8192,
        })
        handles, seal, release, peek = {}, Completions.makeIrreversible, RouteQueue.releaseBatch, RouteQueue.peekBatch
    end)

    --- Retires fixture handles and prefixes after assuring no fixture peek remains in use.
    --- @return nil
    after_each(function()
        Completions.makeIrreversible = seal
        RouteQueue.releaseBatch = release
        RouteQueue.peekBatch = peek
        for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
        assert.is_true(memory:dispose().ok)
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

    --- A claimed prefix remains charged and cannot be consumed or detached by another identity.
    --- @return nil
    it("isolates each route and retains its exact leased prefix until release", function()
        local owner, other = {}, {}
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1" })).ok)
        assert.is_true(fanout:claimRoute("first", owner).ok)
        assert.equals("log_route_consumer_owned", fanout:claimRoute("first", other).error)
        assert.equals("log_route_consumer_owned", fanout:peekBatch("first").error)
        assert.equals("log_route_consumer_owned", fanout:peekBatch("first", other).error)
        local batch = fanout:peekBatch("first", owner).value
        assert.is_not_nil(batch)
        assert.equals(batch, fanout:peekBatch("first", owner).value)
        assert.equals("log_route_consumer_owned", fanout:releaseBatch("first", batch).error)
        assert.equals("log_route_consumer_owned", fanout:releaseBatch("first", batch, other).error)
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        assert.equals("log_route_consumer_owned", fanout:dispose().error)
        assert.is_true(fanout:releaseBatch("first", batch, owner).ok)
        assert.is_true(fanout:detachRoute("first", owner).ok)
        assert.is_true(fanout:peekBatch("second").ok)
        assert.equals("log_route_consumer_owned", fanout:peekBatch("first", owner).error)
    end)

    --- Only the exact owner may return its exact lease after assuring no downstream effects.
    --- @return nil
    it("returns a proved zero-effect lease without consuming its records", function()
        local owner, other = {}, {}
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1" })).ok)
        assert.is_true(fanout:claimRoute("first", owner).ok)
        local batch = assert(fanout:peekBatch("first", owner).value)
        assert.equals("log_route_consumer_owned", fanout:returnBatch("first", batch, other).error)
        assert.equals("log_route_consumer_pending", fanout:returnBatch("first", {}, owner).error)
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        assert.is_true(fanout:returnBatch("first", batch, owner).ok)
        assert.equals(1, fanout:status().routes[1].records)
        assert.is_true(fanout:detachRoute("first", owner).ok)
        assert.is_true(fanout:claimRoute("first", other).ok)
        assert.equals(1, fanout:peekBatch("first", other).value:getCount())
        assert.is_true(fanout:returnBatch("first", fanout:peekBatch("first", other).value, other).ok)
        assert.is_true(fanout:detachRoute("first", other).ok)
    end)

    --- A manual release cannot retire other possibly in-flight overlapping snapshots.
    --- @return nil
    it("requires explicit assurance after overlapping peeks even when the larger prefix was released", function()
        local owner = {}
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1", sequence = 0 })).ok)
        local first = fanout:peekBatch("first").value
        assert.is_not_nil(first)
        assert.equals("log_route_consumer_pending", fanout:claimRoute("first", owner).error)
        assert.is_true(fanout:claimRoute("second", owner).ok)
        assert.is_true(fanout:detachRoute("second", owner).ok)
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1", sequence = 1 })).ok)
        local longer = fanout:peekBatch("first").value
        assert.equals(2, longer:getCount())
        assert.equals(1, fanout:status().routes[1].manualPeekThrough)
        assert.is_true(fanout:releaseBatch("first", longer).ok)
        assert.equals(0, fanout:status().routes[1].records)
        assert.equals(0, first:getRecord(1).sequence)
        assert.equals("log_route_consumer_pending", fanout:claimRoute("first", owner).error)
        assert.equals("log_route_consumer_pending", fanout:dispose().error)
        first, longer = nil, nil
        assert.is_nil(first)
        assert.is_nil(longer)
        assert.is_true(fanout:abandonRoutePeeks("first").ok)
        assert.is_nil(fanout:status().routes[1].manualPeekThrough)
        assert.is_true(fanout:claimRoute("first", owner).ok)
        assert.is_true(fanout:detachRoute("first", owner).ok)
    end)

    --- The manual owner may explicitly relinquish peeks without dropping pending route records.
    --- @return nil
    it("permits explicitly safe abandonment without consuming records", function()
        local owner = {}
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1" })).ok)
        assert.is_true(fanout:peekBatch("first").ok)
        assert.equals("log_route_consumer_pending", fanout:claimRoute("first", owner).error)
        assert.is_true(fanout:abandonRoutePeeks("first").ok)
        assert.equals(1, fanout:status().routes[1].records)
        assert.is_true(fanout:claimRoute("first", owner).ok)
        assert.equals("log_route_consumer_owned", fanout:abandonRoutePeeks("first").error)
        assert.is_true(fanout:detachRoute("first", owner).ok)
        assert.is_true(fanout:peekBatch("first").ok)
        assert.equals("log_route_consumer_pending", fanout:claimRoute("first", owner).error)
        assert.is_true(fanout:abandonRoutePeeks("first").ok)
    end)

    --- Identity comparison cannot be bypassed by equal-valued tables or equality metamethods.
    --- @return nil
    it("uses raw identity and permits retrying detachment after closure", function()
        local equal = { __eq = function() return true end }
        local owner, impostor = setmetatable({}, equal), setmetatable({}, equal)
        assert.is_true(fanout:claimRoute("first", owner).ok)
        assert.equals("log_route_consumer_owned", fanout:detachRoute("first", impostor).error)
        assert.is_true(fanout:close().ok)
        assert.equals("log_route_consumer_owned", fanout:dispose().error)
        assert.is_true(fanout:detachRoute("first", owner).ok)
    end)

    --- Unexpected release interruption keeps the same lease and blocks consumer abandonment.
    --- @return nil
    it("retains a leased prefix across a failed release for explicit retry", function()
        local owner = {}
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1" })).ok)
        assert.is_true(fanout:claimRoute("first", owner).ok)
        local batch = fanout:peekBatch("first", owner).value
        RouteQueue.releaseBatch = function() error("injected_release_failure") end
        assert.equals("log_fanout_unknown", fanout:releaseBatch("first", batch, owner).error)
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        assert.equals("log_fanout_unknown", fanout:returnBatch("first", batch, owner).error)
        RouteQueue.releaseBatch = release
        assert.is_true(fanout:releaseBatch("first", batch, owner).ok)
        assert.is_true(fanout:detachRoute("first", owner).ok)
    end)

    --- Malformed peek outcomes fence the fanout while keeping its consumer binding usable for cleanup.
    --- @return nil
    it("contains malformed peek returns without leaving the fanout busy", function()
        local owner = {}
        assert.is_true(fanout:claimRoute("first", owner).ok)
        RouteQueue.peekBatch = function() return nil end
        local result = fanout:peekBatch("first", owner)
        assert.equals("log_fanout_unknown", result.error)
        assert.equals("log_fanout_peek_failed", fanout:status().fault)
        assert.is_true(fanout:status().routes[1].consumerClaimed)
        RouteQueue.peekBatch = peek
        assert.is_true(fanout:detachRoute("first", owner).ok)
    end)

    --- A success envelope must contain an actual canonical batch, not an arbitrary payload.
    --- @return nil
    it("fences malformed successful peek payloads without losing consumer ownership", function()
        local owner = {}
        assert.is_true(fanout:claimRoute("first", owner).ok)
        RouteQueue.peekBatch = function() return Result.success("not a batch") end
        assert.equals("log_fanout_unknown", fanout:peekBatch("first", owner).error)
        assert.equals("log_fanout_peek_failed", fanout:status().fault)
        assert.is_true(fanout:status().routes[1].consumerClaimed)
        RouteQueue.peekBatch = peek
        assert.is_true(fanout:detachRoute("first", owner).ok)
    end)

    --- A result-like object with a throwing lookup cannot escape or discard a leased prefix.
    --- @return nil
    it("contains malformed release results and retains the exact lease for retry", function()
        local owner = {}
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1" })).ok)
        assert.is_true(fanout:claimRoute("first", owner).ok)
        local batch = fanout:peekBatch("first", owner).value
        RouteQueue.releaseBatch = function()
            return setmetatable({}, { __metatable = Result, __index = function() error("injected_result") end })
        end
        local result = fanout:releaseBatch("first", batch, owner)
        assert.equals("log_fanout_unknown", result.error)
        assert.equals("log_fanout_release_failed", fanout:status().fault)
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        RouteQueue.releaseBatch = release
        assert.is_true(fanout:releaseBatch("first", batch, owner).ok)
        assert.is_true(fanout:detachRoute("first", owner).ok)
    end)

    --- A malformed response after mutation must not silently erase the manual handoff obligation.
    --- @return nil
    it("retains manual tracking when a release mutates before returning a malformed result", function()
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1" })).ok)
        local batch = fanout:peekBatch("first").value
        RouteQueue.releaseBatch = function(route, submitted)
            assert.is_true(release(route, submitted).ok)
            return nil
        end
        assert.equals("log_fanout_unknown", fanout:releaseBatch("first", batch).error)
        assert.equals(0, fanout:status().routes[1].records)
        assert.equals(0, fanout:status().routes[1].manualPeekThrough)
        assert.equals("log_route_consumer_pending", fanout:dispose().error)
        RouteQueue.releaseBatch = release
        assert.is_true(fanout:abandonRoutePeeks("first").ok)
    end)

    --- All mutating adapter operations and progress require the exact owner while claimed.
    --- @return nil
    it("blocks independent lifecycle, writes, updates and disposal until detach", function()
        local owner, other = {}, {}
        assert.equals("invalid_log_consumer", memory:claimConsumer(nil).error)
        assert.is_true(memory:claimConsumer(owner).ok)
        assert.equals("log_adapter_consumer_owned", memory:claimConsumer(other).error)
        assert.equals("log_adapter_consumer_owned", memory:start().error)
        assert.equals("log_adapter_consumer_owned", memory:writeBatch(nil).error)
        assert.equals("log_adapter_consumer_owned", memory:flush().error)
        assert.equals("log_adapter_consumer_owned", memory:stop().error)
        assert.equals("log_adapter_consumer_owned", memory:update().error)
        assert.equals("log_adapter_consumer_owned", memory:dispose().error)
        local start = memory:start(nil, owner).value
        handles[#handles + 1] = start
        assert.equals("log_adapter_in_use", memory:detachConsumer(owner).error)
        assert.is_true(memory:update(owner).ok)
        assert.equals("log_adapter_consumer_handles", memory:detachConsumer(owner).error)
        assert.equals("log_adapter_consumer_handles", memory:stop(nil, owner).error)
        assert.is_true(start:dispose().ok)
        local stop = memory:stop(nil, owner).value
        handles[#handles + 1] = stop
        assert.is_true(memory:update(owner).ok)
        assert.is_true(stop:dispose().ok)
        assert.equals("log_adapter_consumer_owned", memory:detachConsumer(other).error)
        assert.is_true(memory:detachConsumer(owner).ok)
        assert.is_true(memory:dispose().ok)
    end)

    --- A claim cannot take over an already admitted unclaimed adapter operation.
    --- @return nil
    it("refuses a claim until existing unclaimed operations reach publication", function()
        local owner = {}
        local start = memory:start().value
        handles[#handles + 1] = start
        assert.equals("log_adapter_in_use", memory:claimConsumer(owner).error)
        assert.is_true(memory:update().ok)
        assert.is_true(memory:claimConsumer(owner).ok)
        assert.is_true(memory:detachConsumer(owner).ok)
        local stop = memory:stop().value
        handles[#handles + 1] = stop
        assert.is_true(memory:update().ok)
    end)

    --- A failed admission that returns a live handle cannot be detached or silently abandoned.
    --- @return nil
    it("retains a failure-result handle until publication and explicit retirement", function()
        local owner = {}
        assert.is_true(memory:claimConsumer(owner).ok)
        local start = memory:start(nil, owner).value
        handles[#handles + 1] = start
        assert.is_true(memory:update(owner).ok)
        assert.is_true(start:dispose().ok)
        Completions.makeIrreversible = function() return Result.failure("injected") end
        local failed = memory:stop(nil, owner)
        assert.equals("memory_log_admission_failed", failed.error)
        assert.is_not_nil(failed.value)
        handles[#handles + 1] = failed.value
        assert.equals("log_adapter_in_use", memory:detachConsumer(owner).error)
        Completions.makeIrreversible = seal
        memory:update(owner)
        assert.is_not_nil(failed.value:result())
        assert.equals("log_adapter_consumer_handles", memory:detachConsumer(owner).error)
        assert.is_true(failed.value:dispose().ok)
        assert.is_true(memory:detachConsumer(owner).ok)
    end)

    --- An actual memory write keeps both route and adapter ownership until individually resolved.
    --- @return nil
    it("retains route and write ownership through a real asynchronous delivery", function()
        local owner = {}
        assert.is_true(fanout:admit(Records.make({}, {}, nil, { streamId = "s1" })).ok)
        assert.is_true(fanout:claimRoute("first", owner).ok)
        assert.is_true(memory:claimConsumer(owner).ok)
        local start = memory:start(nil, owner).value
        handles[#handles + 1] = start
        assert.is_true(memory:update(owner).ok)
        assert.is_true(start:dispose().ok)
        local batch = fanout:peekBatch("first", owner).value
        local write = memory:writeBatch(batch, nil, owner).value
        handles[#handles + 1] = write
        assert.equals("log_adapter_in_use", memory:detachConsumer(owner).error)
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        assert.is_true(memory:update(owner).ok)
        assert.is_true(write:result().ok)
        assert.equals("log_adapter_consumer_handles", memory:detachConsumer(owner).error)
        assert.is_true(write:dispose().ok)
        assert.is_true(fanout:releaseBatch("first", batch, owner).ok)
        assert.is_true(fanout:detachRoute("first", owner).ok)
        local stop = memory:stop(nil, owner).value
        handles[#handles + 1] = stop
        assert.is_true(memory:update(owner).ok)
        assert.is_true(stop:dispose().ok)
        assert.is_true(memory:detachConsumer(owner).ok)
    end)
end)
