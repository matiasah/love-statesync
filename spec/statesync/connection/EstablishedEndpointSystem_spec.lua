--- Exercises bounded server-tick scheduling of an established endpoint.

local Class = require("statesync.core.Class")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Schema = require("statesync.schema.Schema")
local Server = require("statesync.Server")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local EstablishedEndpoint = require("statesync.connection.EstablishedEndpoint")
local EstablishedEndpointSystem = require("statesync.adapter.EstablishedEndpointSystem")

--- @class TestEndpointSystemClock:SyncClock
--- @field time number Deterministic active seconds.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("TestEndpointSystemClock", Clock)

--- Creates a deterministic source clock.
--- @return TestEndpointSystemClock clock Source clock.
function TestClock:new()
    local clock = Clock.new(self, {})
    clock.time = 1
    return clock
end

--- Reads the deterministic time.
--- @return number seconds Current source observation.
function TestClock:now()
    return self.time
end

--- Registers endpoint scheduling and lifecycle cases.
--- @return nil
describe("EstablishedEndpointSystem", function()
    local budget, schema, server, network, transport, endpoint, source, clock, system, handle

    --- Creates an empty bound endpoint and its server-tick driver.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 10000, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumFields = 1,
            maximumEntityClasses = 1, maximumBytes = 512 })
        schema:entityClass("Marker")
        assert.is_true(schema:freeze())
        server = Server:new({ budget = budget, schema = schema, maximumEntities = 1, tickRate = 30 })
        assert.is_true(server:start().ok)
        network = MemoryNetwork:new()
        transport = MemoryTransport:new({ network = network })
        assert.is_true(transport:bind("server", 25001).ok)
        endpoint = EstablishedEndpoint:new({ budget = budget, transport = transport, capacity = 1 })
        source = TestClock:new()
        clock = GuardedClock:new({ source = source })
        system = EstablishedEndpointSystem:new({ budget = budget, server = server, endpoint = endpoint,
            clock = clock, maximumDatagrams = 2, maximumConnections = 1, connectionWork = 2 })
        handle = assert(server:addSystem(system).value)
    end)

    --- Removes the driver before releasing its borrowed endpoint and server.
    --- @return nil
    after_each(function()
        assert.is_true(server:removeSystem(handle).ok)
        assert.is_true(server:update(1 / 30))
        assert.is_true(system:dispose())
        endpoint:dispose()
        clock:dispose()
        source:dispose()
        assert.is_true(transport:close().ok)
        assert.is_true(network:dispose().ok)
        assert.is_true(server:stop("test").ok)
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- A driver owns its endpoint and surfaces a regressing source clock.
    --- @return nil
    it("drives bounded polling and fences clock regression", function()
        assert.same({ false, "established_endpoint_in_use" }, { endpoint:update(1, 2, 1, 2) })
        assert.has_error(function() endpoint:dispose() end, "established_endpoint_in_use")
        assert.has_error(function()
            EstablishedEndpointSystem:new({ budget = budget, server = server, endpoint = endpoint,
                clock = clock, maximumDatagrams = 2, maximumConnections = 1, connectionWork = 2 })
        end, "invalid_established_endpoint_system_endpoint")
        assert.is_true(server:update(1 / 30))
        assert.same({ 0, 0, 0, true }, { system:getLastProgress() })
        source.time = 0
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("clock_regressed", system:getFailure())
    end)

    --- An invalid endpoint completion cannot masquerade as successful progress.
    --- @return nil
    it("rejects malformed endpoint progress", function()
        --- Simulates an invalid successful endpoint result.
        --- @return boolean updated Invalid incomplete success.
        endpoint.update = function() return true end
        local updated, reason = server:update(1 / 30)
        endpoint.update = nil
        assert.same({ false, "server_system_failed" }, { updated, reason })
        assert.equals("endpoint_system_invalid_progress", system:getFailure())
    end)

    --- A clock callback cannot drive an endpoint after server shutdown begins.
    --- @return nil
    it("fences endpoint progress when the clock closes the server", function()
        --- Simulates shutdown during an untrusted time observation.
        --- @return number seconds Current time.
        source.now = function()
            server._closed = true
            return 1
        end
        local called = false
        --- Detects any endpoint update after the shutdown observation.
        --- @return boolean updated Unexpected progress.
        endpoint.update = function() called = true; return true, 0, 0, 0, true end
        local updated, reason = server:update(1 / 30)
        source.now, endpoint.update, server._closed = nil, nil, false
        assert.same({ false, "server_system_failed" }, { updated, reason })
        assert.is_false(called)
        assert.equals("endpoint_system_server_inactive", system:getFailure())
    end)

    --- A callback cannot publish progress after endpoint ownership was lost.
    --- @return nil
    it("fences endpoint progress when ownership changes during an update", function()
        --- Simulates ownership loss from an endpoint callback.
        --- @return boolean updated Supposed completion.
        --- @return integer received Polled datagrams.
        --- @return integer dropped Rejected datagrams.
        --- @return integer advanced Advanced connections.
        --- @return boolean drained Whether input was drained.
        endpoint.update = function()
            endpoint._systemOwner = nil
            return true, 0, 0, 0, true
        end
        local updated, reason = server:update(1 / 30)
        endpoint.update, endpoint._systemOwner = nil, system
        assert.same({ false, "server_system_failed" }, { updated, reason })
        assert.equals("endpoint_system_ownership_lost", system:getFailure())
        assert.is_nil(system:getLastProgress())
    end)

    --- A clock callback cannot recursively advance server ticks.
    --- @return nil
    it("rejects recursive server updates without advancing an extra tick", function()
        local nested, failure
        --- Attempts a nested tick while observing time.
        --- @return number seconds Current time.
        source.now = function()
            nested, failure = server:update(1 / 30)
            return 1
        end
        local updated, reason = server:update(1 / 30)
        source.now = nil
        assert.same({ true }, { updated, reason })
        assert.same({ false, "server_in_use" }, { nested, failure })
        assert.equals(1, server._tick:getTick())
    end)

    --- Unexpected scheduler exceptions do not leave the server permanently busy.
    --- @return nil
    it("releases the update guard after an exception", function()
        --- Simulates an unexpected tick-clock exception.
        --- @return nil
        server._tick._accumulate = function() error("injected_tick_failure") end
        local called, failure = pcall(server.update, server, 1 / 30)
        server._tick._accumulate = nil
        assert.is_false(called)
        assert.matches("injected_tick_failure", failure)
        assert.is_true(server:update(1 / 30))
    end)

    --- Work limits are validated before the endpoint is borrowed.
    --- @return nil
    it("rejects invalid work limits without acquiring the endpoint", function()
        assert.is_true(system:dispose())
        local options = { budget = budget, server = server, endpoint = endpoint, clock = clock,
            maximumDatagrams = 0, maximumConnections = 1, connectionWork = 2 }
        assert.has_error(function() EstablishedEndpointSystem:new(options) end,
            "invalid_established_endpoint_system_work")
        options.maximumDatagrams, options.maximumConnections = 1, 2
        assert.has_error(function() EstablishedEndpointSystem:new(options) end,
            "invalid_established_endpoint_system_work")
        options.maximumConnections, options.connectionWork = 1, 33
        assert.has_error(function() EstablishedEndpointSystem:new(options) end,
            "invalid_established_endpoint_system_work")
        assert.is_nil(endpoint._systemOwner)
    end)

    --- Accounting failures preserve exclusive ownership until cleanup is retried.
    --- @return nil
    it("retries metadata cleanup before releasing endpoint ownership", function()
        local release = budget._release
        --- Simulates a retryable accounting failure.
        --- @return SyncResult result Failed release.
        budget._release = function() return Result.failure("test_release_failed") end
        local disposed, reason = system:dispose()
        budget._release = release
        assert.same({ false, "test_release_failed" }, { disposed, reason })
        assert.equals(system, endpoint._systemOwner)
        assert.is_true(system:dispose())
        assert.is_nil(endpoint._systemOwner)
    end)
end)
