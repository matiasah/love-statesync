--- Exercises exact exclusive lifecycle driving and safe pump-driver handoff.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Pump = require("statesync.telemetry.logging.LogRoutePump")
local Records = require("spec.support.LogRecords")

--- @class SyncPumpDriverTestClock:SyncClock
--- @field time number Controlled monotonic source value.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncPumpDriverTestClock", Clock)

--- Reads the fixture time without advancing it.
--- @return number seconds Controlled source time.
function TestClock:now()
    return self.time
end

--- Registers focused driver ownership and retryable handoff cases.
--- @return nil
describe("LogRoutePump driver lease", function()
    local budget, clock, completions, fanout, adapter, pump, owner, handles, write, detach

    --- Creates an already running destination and a barrier-capable pump.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({
            items = 4096, bytes = 1048576, handles = 16, observers = 16,
        }) })
        clock = Clock.new(TestClock)
        clock.time = 0
        completions = Completions:new({ budget = budget, maximumHandles = 8, maximumObservers = 8 })
        fanout = Fanout:new({ budget = budget, streamId = "s1", routes = {
            { name = "route", maximumRecords = 8, maximumBytes = 8192, maximumBatchRecords = 1 },
        } })
        adapter = Memory:new({ budget = budget, clock = clock, completions = completions,
            streamId = "s1", maximumRecords = 8, maximumBytes = 8192 })
        local started = assert(adapter:start().value)
        assert.is_true(adapter:update().ok)
        assert.is_true(started:dispose().ok)
        pump = Pump:new({ budget = budget, fanout = fanout, clock = clock, completions = completions,
            routes = { { name = "route", adapter = adapter } } })
        handles, owner, write, detach = {}, nil, Memory.writeBatch, Fanout.detachRoute
    end)

    --- Retires resolved caller handles and independently owned fixture resources.
    --- @return nil
    after_each(function()
        Memory.writeBatch, Fanout.detachRoute = write, detach
        if pump:status().state ~= "disposed" then
            assert.is_true(pump:close(owner).ok)
            for _ = 1, 16 do pump:update(owner) end
            assert.is_true(pump:dispose(owner).ok)
        end
        assert.is_true(completions:update().ok)
        for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
        if adapter:status().state == "running" then
            local stopped = assert(adapter:stop().value)
            assert.is_true(adapter:update().ok)
            assert.is_true(stopped:dispose().ok)
        end
        assert.is_true(adapter:dispose().ok)
        local route = fanout:status().routes[1]
        while route.records > 0 do
            local batch = assert(fanout:peekBatch("route").value)
            assert.is_true(fanout:releaseBatch("route", batch).ok)
            route.records = route.records - batch:getCount()
        end
        assert.is_true(fanout:abandonRoutePeeks("route").ok)
        assert.is_true(fanout:dispose().ok)
        assert.is_true(completions:dispose().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Adds one canonical record to the route.
    --- @param sequence integer Increasing source sequence.
    --- @return nil
    local function admit(sequence)
        assert.is_true(fanout:admit(Records.make({}, {}, nil, {
            streamId = "s1", sequence = sequence,
        })).ok)
    end

    --- Remembers a caller-owned barrier handle.
    --- @param result SyncResult Successful barrier admission.
    --- @return SyncHandle handle Pending caller-owned handle.
    local function remember(result)
        assert.is_true(result.ok)
        handles[#handles + 1] = result.value
        return result.value
    end

    --- Requires the exact identity for every mutating pump entry point.
    --- @return nil
    it("blocks competing lifecycle and update calls while claimed", function()
        owner = {}
        assert.equals("invalid_log_pump_driver", pump:claimDriver(false).error)
        assert.is_true(pump:claimDriver(owner).ok)
        assert.is_true(pump:claimDriver(owner).ok)
        assert.is_true(pump:status().driverClaimed)
        assert.equals("log_pump_driver_owned", pump:claimDriver({}).error)
        assert.equals("log_pump_driver_mismatch", pump:update().error)
        assert.equals("log_pump_driver_mismatch", pump:update({}).error)
        assert.equals("log_pump_driver_mismatch", pump:flush().error)
        assert.equals("log_pump_driver_mismatch", pump:stop().error)
        assert.equals("log_pump_driver_mismatch", pump:close().error)
        assert.equals("log_pump_driver_mismatch", pump:returnRejected("route").error)
        assert.equals("log_pump_driver_mismatch", pump:dispose().error)
        assert.equals("log_pump_driver_mismatch", pump:releaseDriver({}).error)
        assert.equals("open", pump:status().state)
        assert.is_true(pump:update(owner).ok)
        assert.is_true(pump:releaseDriver(owner).ok)
        assert.equals("log_pump_driver_mismatch", pump:update(owner).error)
        owner = nil
        assert.is_true(pump:update().ok)
    end)

    --- Does not treat table equality metamethods as ownership identity.
    --- @return nil
    it("uses raw identity even when driver tokens compare equal", function()
        local equality = {}
        --- Claims that distinct test tokens compare equal.
        --- @param _left table First token.
        --- @param _right table Second token.
        --- @return boolean same Always true for this fixture.
        equality.__eq = function(_left, _right) return true end
        owner = setmetatable({}, equality)
        local other = setmetatable({}, equality)
        assert.is_true(owner == other)
        assert.is_true(pump:claimDriver(owner).ok)
        assert.equals("log_pump_driver_owned", pump:claimDriver(other).error)
        assert.equals("log_pump_driver_mismatch", pump:update(other).error)
        assert.equals("log_pump_driver_mismatch", pump:releaseDriver(other).error)
    end)

    --- Refuses takeover while a prior manual update still owns an asynchronous write.
    --- @return nil
    it("waits for unclaimed in-flight delivery before a claim", function()
        admit(0)
        assert.is_true(pump:update().ok)
        local candidate = {}
        assert.equals("log_pump_pending", pump:claimDriver(candidate).error)
        assert.is_false(pump:status().driverClaimed)
        assert.is_true(pump:update().ok)
        assert.is_true(pump:claimDriver(candidate).ok)
        owner = candidate
        assert.equals(1, adapter:status().history.records)
    end)

    --- Does not hand over a pump while an earlier unclaimed barrier remains unpublished.
    --- @return nil
    it("waits for an unclaimed flush before allowing takeover", function()
        local handle = remember(pump:flush())
        local candidate = {}
        assert.equals("log_pump_pending", pump:claimDriver(candidate).error)
        for _ = 1, 8 do
            if handle:result() then break end
            assert.is_true(pump:update().ok)
        end
        assert.is_true(handle:result().ok)
        assert.is_true(pump:claimDriver(candidate).ok)
        owner = candidate
    end)

    --- Retains the lease until captured flush work and internal write handles retire.
    --- @return nil
    it("refuses release until an admitted flush has published", function()
        owner = {}
        assert.is_true(pump:claimDriver(owner).ok)
        admit(0)
        local handle = remember(pump:flush(nil, owner))
        assert.equals("log_pump_pending", pump:releaseDriver(owner).error)
        assert.equals("log_pump_driver_mismatch", pump:update().error)
        for _ = 1, 12 do
            if handle:result() then break end
            assert.is_true(pump:update(owner).ok)
        end
        assert.is_true(handle:result().ok)
        assert.is_true(pump:releaseDriver(owner).ok)
        owner = nil
        assert.is_true(pump:update().ok)
    end)

    --- Preserves stop obligations until the adapter stop control and publication retire.
    --- @return nil
    it("retains the driver across an asynchronous stop", function()
        owner = {}
        assert.is_true(pump:claimDriver(owner).ok)
        admit(0)
        local handle = remember(pump:stop(nil, owner))
        assert.equals("log_pump_pending", pump:releaseDriver(owner).error)
        for _ = 1, 16 do
            if handle:result() and not pump:status().stopPending then break end
            assert.is_true(pump:update(owner).ok)
        end
        assert.is_true(handle:result().ok)
        assert.is_false(pump:status().stopPending)
        assert.is_true(pump:releaseDriver(owner).ok)
        owner = nil
    end)

    --- Prevents handoff and concurrent operations during a reentrant adapter callback.
    --- @return nil
    it("refuses reentrant claims, releases and lifecycle calls", function()
        owner = {}
        assert.is_true(pump:claimDriver(owner).ok)
        admit(0)
        local nested = {}
        --- Attempts all lifecycle operations during the real adapter admission.
        --- @param target SyncMemoryLogAdapter Memory adapter.
        --- @param batch SyncLogRecordBatch Exact retained batch.
        --- @param options table? Optional write deadline.
        --- @param consumer table? Pump's adapter consumer identity.
        --- @return SyncResult result Real adapter admission.
        Memory.writeBatch = function(target, batch, options, consumer)
            nested.claim = pump:claimDriver(owner)
            nested.release = pump:releaseDriver(owner)
            nested.update = pump:update(owner)
            nested.close = pump:close(owner)
            nested.dispose = pump:dispose(owner)
            return write(target, batch, options, consumer)
        end
        local result = pump:update(owner)
        Memory.writeBatch = write
        assert.is_true(result.ok)
        for _, refusal in pairs(nested) do assert.equals("log_pump_in_use", refusal.error) end
        assert.equals("log_pump_pending", pump:releaseDriver(owner).error)
        assert.is_true(pump:update(owner).ok)
        assert.is_true(pump:releaseDriver(owner).ok)
        owner = nil
    end)

    --- Keeps the driver until a temporarily failed internal handle retirement succeeds.
    --- @return nil
    it("retains ownership across retryable write-handle cleanup", function()
        owner = {}
        assert.is_true(pump:claimDriver(owner).ok)
        admit(0)
        assert.is_true(pump:update(owner).ok)
        local handle = pump._routes[1].handle
        local handleClass, retire = getmetatable(handle), getmetatable(handle).dispose
        --- Refuses retirement without releasing the terminal handle.
        --- @param _handle SyncHandle Terminal internal adapter handle.
        --- @return SyncResult result Explicit transient failure.
        handleClass.dispose = function(_handle) return Result.failure("injected") end
        local result = pump:update(owner)
        handleClass.dispose = retire
        assert.equals("log_pump_failed", result.error)
        assert.is_true(pump:status().routes[1].cleanupPending)
        assert.equals("log_pump_pending", pump:releaseDriver(owner).error)
        assert.is_true(pump:update(owner).ok)
        assert.is_true(pump:releaseDriver(owner).ok)
        owner = nil
    end)

    --- A partial detach retains its exact driver until cleanup is retried successfully.
    --- @return nil
    it("retains the driver through partial disposal and retries", function()
        owner = {}
        assert.is_true(pump:claimDriver(owner).ok)
        assert.is_true(pump:close(owner).ok)
        --- Refuses fanout detachment after the adapter has detached.
        --- @param _fanout SyncLogFanout Fixture route owner.
        --- @param _name string Route name.
        --- @param _consumer table Pump consumer identity.
        --- @return SyncResult result Explicit transient refusal.
        Fanout.detachRoute = function(_fanout, _name, _consumer) return Result.failure("injected") end
        local result = pump:dispose(owner)
        Fanout.detachRoute = detach
        assert.equals("log_pump_disposal_failed", result.error)
        assert.is_true(pump:status().driverClaimed)
        assert.is_true(pump:status().retiring)
        assert.is_false(adapter:status().consumerClaimed)
        assert.is_true(fanout:status().routes[1].consumerClaimed)
        assert.equals("log_pump_pending", pump:releaseDriver(owner).error)
        assert.equals("log_pump_closed", pump:claimDriver({}).error)
        assert.equals("log_pump_closed", pump:update(owner).error)
        assert.equals("log_pump_driver_mismatch", pump:dispose({}).error)
        assert.is_true(pump:dispose(owner).ok)
        assert.is_false(pump:status().driverClaimed)
    end)

    --- Keeps legacy unclaimed cleanup retryable after a partial detach.
    --- @return nil
    it("permits unclaimed cleanup retry without permitting a new claim", function()
        assert.is_true(pump:close().ok)
        --- Refuses the fixture route detach before changing its owner.
        --- @param _fanout SyncLogFanout Fixture route owner.
        --- @param _name string Route name.
        --- @param _consumer table Pump consumer identity.
        --- @return SyncResult result Explicit transient refusal.
        Fanout.detachRoute = function(_fanout, _name, _consumer) return Result.failure("injected") end
        local result = pump:dispose()
        Fanout.detachRoute = detach
        assert.equals("log_pump_disposal_failed", result.error)
        assert.is_true(pump:status().retiring)
        assert.equals("log_pump_closed", pump:claimDriver({}).error)
        assert.equals("log_pump_closed", pump:update().error)
        assert.is_true(pump:dispose().ok)
    end)
end)
