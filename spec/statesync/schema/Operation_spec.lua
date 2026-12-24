--- Exercises operation declarations, access validation and entity composition.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

--- Registers focused schema operation cases.
--- @return nil
describe("Schema operation declarations", function()
    local budget, schema, release

    --- Creates an independently budgeted schema.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        release = Reservation.release
        schema = Schema:new({ budget = budget, maximumMessages = 2, maximumComponents = 2,
            maximumEntityClasses = 2, maximumOperations = 3, maximumFields = 2, maximumBytes = 1024,
            maxStreams = 4, poolSize = 1 })
    end)

    --- Restores injected release behavior and retires all declarations.
    --- @return nil
    after_each(function()
        Reservation.release = release
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Component and entity operations resolve in inherited composition order.
    --- @return nil
    it("freezes typed operations and resolves named streams through entity composition", function()
        local component = schema:component("Part")
        local notify = component:operation("notify"):runsOn("clients"):audience("others")
            :stream("updates"):param("value", T.uint16)
        local root = schema:entityClass("Root"):with(component)
        local command = root:operation("command"):runsOn("server"):from("controller")
            :delivery("reliable"):rateLimit(30):param("value", T.bool)
        local child = root:extend("Child")
        assert.same({ nil, "schema_not_frozen" }, { notify:getFormat() })
        assert.is_true(schema:freeze())
        assert.equals(2, child:getResolvedOperationCount())
        assert.equals(notify, child:getResolvedOperation(1))
        assert.equals(command, child:getResolvedOperation(2))
        assert.equals(1, schema:getStreamId("updates"))
        assert.same({ "clients", nil, "others", "ordered", "updates" }, { notify:getPolicy() })
        assert.same({ "server", "controller", "scope", "reliable", nil, 30 }, { command:getPolicy() })
        assert.same({ "value", T.bool }, { command:getParameter(1) })
        assert.equals(1, command:getFormat():getFieldCount())
        assert.has_error(function() command:param("late", T.bool) end, "schema_frozen")
    end)

    --- Invalid access leaves all schema definitions mutable for explicit correction.
    --- @return nil
    it("requires explicit access for server operations before freeze", function()
        local entityClass = schema:entityClass("Example")
        local operation = entityClass:operation("change"):runsOn("server")
        assert.has_error(function() schema:freeze() end, "operation_access_required")
        assert.same({ nil, "schema_not_frozen" }, { operation:getFormat() })
        assert.same({ nil, "schema_not_frozen" }, { entityClass:getFormat() })
        operation:from("owner")
        assert.is_true(schema:freeze())
        assert.equals(1, entityClass:getResolvedOperationCount())
    end)

    --- Direction-specific settings and stream policy cannot be silently ignored.
    --- @return nil
    it("rejects incompatible direction-specific and delivery settings", function()
        local operation = schema:entityClass("Example"):operation("change")
        operation:runsOn("clients"):from("owner")
        assert.has_error(function() schema:freeze() end, "operation_access_not_applicable")
        operation:from(nil):rateLimit(10)
        assert.has_error(function() schema:freeze() end, "operation_rate_not_applicable")
        operation:rateLimit(nil):audience("owner"):runsOn("server"):from("owner")
        assert.has_error(function() schema:freeze() end, "operation_audience_not_applicable")
        operation:audience(nil)
        assert.is_true(schema:freeze())
    end)

    --- Stream incompatibility and missing entity pools fail before format publication.
    --- @return nil
    it("rejects a stream on unstreamed delivery", function()
        local operation = schema:entityClass("Example"):operation("change")
            :runsOn("clients"):stream("updates"):delivery("reliable")
        assert.has_error(function() schema:freeze() end, "operation_stream_not_applicable")
        assert.same({ nil, "schema_not_frozen" }, { operation:getFormat() })
        operation:stream(nil)
        assert.is_true(schema:freeze())
    end)

    --- Default ordered operations require an admitted entity-pool stream.
    --- @return nil
    it("rejects entity-stream operations when no pool is configured", function()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumComponents = 0,
            maximumEntityClasses = 1, maximumOperations = 1, maximumFields = 0, maximumBytes = 128 })
        local operation = schema:entityClass("Example"):operation("change"):runsOn("clients")
        assert.has_error(function() schema:freeze() end, "schema_entity_pool_required")
        operation:delivery("reliable")
        assert.is_true(schema:freeze())
    end)

    --- Duplicate operation names across composition must fail the whole schema freeze.
    --- @return nil
    it("rejects inherited and component operation collisions", function()
        local component = schema:component("Part")
        component:operation("change"):runsOn("clients")
        local root = schema:entityClass("Root"):with(component)
        local child = root:extend("Child")
        child:operation("change"):runsOn("server"):from("scope")
        assert.has_error(function() schema:freeze() end, "duplicate_resolved_entity_operation")
        assert.same({ nil, "schema_not_frozen" }, { root:getFormat() })
    end)

    --- Resolved operations and attributes share the entity member namespace.
    --- @return nil
    it("rejects operation and attribute name collisions", function()
        local component = schema:component("Part"):attribute("change", T.bool)
        local entityClass = schema:entityClass("Example"):with(component)
        entityClass:operation("change"):runsOn("clients")
        assert.has_error(function() schema:freeze() end, "entity_attribute_operation_collision")
    end)

    --- Built-in runtime entity members cannot be shadowed by composed attributes or operations.
    --- @return nil
    it("rejects reserved entity member names", function()
        local entityClass = schema:entityClass("Example")
        entityClass:operation("owner"):runsOn("clients")
        assert.has_error(function() schema:freeze() end, "reserved_entity_member")
    end)

    --- Failed operation cleanup retains its admission in the fenced schema.
    --- @return nil
    it("retries operation reservation cleanup", function()
        local operation = schema:component("Part"):operation("change")
        local lease = operation._reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() schema:dispose() end, "schema_disposal_failed")
        assert.same({ nil, "schema_closed" }, { operation:getName() })
        Reservation.release = release
        schema:dispose()
        assert.is_nil(operation._reservation)
    end)
end)
