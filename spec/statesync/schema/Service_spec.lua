--- Exercises service declarations and entity-independent operation policies.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

--- Registers focused service declaration cases.
--- @return nil
describe("Schema service declarations", function()
    local budget, schema, release

    --- Creates an independently budgeted schema without an entity-pool stream.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        release = Reservation.release
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumServices = 2,
            maximumOperations = 2, maximumFields = 2, maximumBytes = 1024, maxStreams = 4 })
    end)

    --- Restores injected release behavior and retires all declarations.
    --- @return nil
    after_each(function()
        Reservation.release = release
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Service operations do not require entity access or an entity-pool stream.
    --- @return nil
    it("freezes service operations with a canonical service-name stream", function()
        local service = schema:service("Example")
        local request = service:operation("request"):runsOn("server"):rateLimit(2):param("value", T.uint8)
        local notify = service:operation("notify"):runsOn("clients"):param("value", T.bool)
        assert.equals(service, schema:service("Example"))
        assert.equals(service, schema:getService("Example"))
        assert.equals(service, schema:getServiceAt(1))
        assert.equals(1, schema:getServiceCount())
        assert.is_true(schema:freeze())
        assert.equals(1, schema:getStreamId("Example"))
        assert.same({ "server", nil, "scope", "ordered", "Example", 2 }, { request:getPolicy() })
        assert.equals(1, notify:getFormat():getFieldCount())
        assert.equals(service, schema:service("Example"))
        assert.has_error(function() service:operation("late") end, "schema_frozen")
    end)

    --- Entity access and entity-pool streams are not meaningful for services.
    --- @return nil
    it("rejects entity-specific access and streams without publishing formats", function()
        local operation = schema:service("Example"):operation("request"):runsOn("server"):from("owner")
        assert.has_error(function() schema:freeze() end, "operation_access_not_applicable")
        operation:from(nil):stream("entity")
        assert.has_error(function() schema:freeze() end, "operation_stream_not_applicable")
        operation:stream("calls")
        assert.is_true(schema:freeze())
        assert.equals(1, schema:getStreamId("calls"))
    end)

    --- The reserved entity selector cannot silently become a service stream.
    --- @return nil
    it("requires an explicit stream for a service named entity", function()
        local operation = schema:service("entity"):operation("request"):runsOn("server")
        assert.has_error(function() schema:freeze() end, "operation_stream_not_applicable")
        operation:stream("calls")
        assert.is_true(schema:freeze())
    end)

    --- Service admissions remain owned across retryable cleanup failure.
    --- @return nil
    it("retries service reservation cleanup", function()
        local service = schema:service("Example")
        local lease = service._reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() schema:dispose() end, "schema_disposal_failed")
        assert.same({ nil, "schema_closed" }, { service:getName() })
        Reservation.release = release
        schema:dispose()
        assert.is_nil(service._reservation)
    end)
end)
