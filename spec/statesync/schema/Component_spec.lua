--- Exercises schema-owned component declarations, freeze and retryable cleanup.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Component = require("statesync.schema.Component")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

--- Registers focused component declaration cases.
--- @return nil
describe("Schema component declarations", function()
    local budget, schema, release, initialize

    --- Creates an independently budgeted schema.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        release, initialize = Reservation.release, Component._initialize
        schema = Schema:new({ budget = budget, maximumMessages = 2, maximumComponents = 2,
            maximumFields = 2, maximumBytes = 1024, maxStreams = 2 })
    end)

    --- Restores injected methods and retires all declarations.
    --- @return nil
    after_each(function()
        Reservation.release, Component._initialize = release, initialize
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Components retain independent semantic fields and immutable scalar policies.
    --- @return nil
    it("interns components and freezes their ordered attributes", function()
        local options = { audience = "owner", send = "initial" }
        local component = schema:component("État")
        assert.equals(component, component:attribute("名", T.uint16, options):attribute("flag", T.bool))
        options.audience, options.send = "all", "onChange"
        assert.equals(component, schema:component("État"))
        assert.equals(component, schema:getComponent("État"))
        assert.equals(component, schema:getComponentAt(1))
        assert.equals(1, schema:getComponentCount())
        assert.same({ "名", T.uint16, "owner", "initial" }, { component:getAttribute(1) })
        assert.same({ "flag", T.bool, "all", "onChange" }, { component:getAttribute(2) })
        assert.same({ nil, "schema_not_frozen" }, { component:getFormat() })
        assert.is_true(schema:freeze())
        assert.equals("f1", component:getFormat():getField(1))
        assert.equals(component, schema:component("État"))
        assert.has_error(function() component:attribute("late", T.bool) end, "schema_frozen")
        assert.has_error(function() schema:component("Late") end, "schema_frozen")
    end)

    --- Invalid policies and bounded capacity must not modify existing declarations.
    --- @return nil
    it("rejects malformed or unsupported attributes and component overflow", function()
        local component = schema:component("One")
        assert.has_error(function() component:attribute("x", {}) end, "unqualified_schema_attribute_type")
        assert.has_error(function() component:attribute("x", T.bool, { audience = "private" }) end,
            "invalid_attribute_audience")
        assert.has_error(function() component:attribute("x", T.bool, { send = "always" }) end,
            "invalid_attribute_send")
        assert.has_error(function() component:attribute("x", T.bool, { predicted = true }) end,
            "unsupported_attribute_option")
        assert.equals(0, component:getAttributeCount())
        component:attribute("x", T.bool):attribute("y", T.uint8)
        assert.has_error(function() component:attribute("x", T.bool) end, "duplicate_component_attribute")
        assert.has_error(function() component:attribute("z", T.bool) end, "component_attribute_capacity")
        assert.same({ nil, "invalid_component_attribute_index" }, { component:getAttribute(3) })
        assert.same({ nil, "component_not_found" }, { schema:getComponent("Missing") })
        assert.same({ nil, "invalid_component_index" }, { schema:getComponentAt(0) })
        schema:component("Two")
        assert.has_error(function() schema:component("Three") end, "schema_component_capacity")
    end)

    --- Explicit mutable defaults are captured as immutable validated encoded bytes.
    --- @return nil
    it("copies structured defaults into canonical encoded storage", function()
        local wireType = T.array(T.uint8, 3)
        local value = { 1, 2 }
        local component = schema:component("One"):attribute("values", wireType, { default = value })
        local _, _, _, _, bytes = component:getAttribute(1)
        value[1] = 9
        assert.equals(bytes, select(5, component:getAttribute(1)))
        local reader = Reader:new({ budget = budget, maximumBytes = #bytes })
        assert.is_true(reader:reset(bytes))
        assert.same({ 1, 2, n = 2 }, wireType:read(reader))
        assert.is_true(reader:finish().ok)
        reader:dispose()
        assert.has_error(function() component:attribute("bad", T.uint8, { default = 256 }) end,
            "invalid_attribute_default")
        component:attribute("flag", T.bool, { default = false })
        assert.equals("\0", select(5, component:getAttribute(2)))
        assert.equals(2, component:getAttributeCount())
    end)

    --- Failed temporary writer retirement fences the schema until cleanup is retried.
    --- @return nil
    it("retains default encoder cleanup failure without publishing an attribute", function()
        local component = schema:component("One")
        Reservation.release = function() error("injected_release_failure") end
        local ok, owner = pcall(component.attribute, component, "x", T.uint8, { default = 5 })
        assert.is_false(ok)
        assert.equals(schema, owner)
        assert.same({ nil, "schema_closed" }, { component:getAttributeCount() })
        Reservation.release = release
        schema:dispose()
    end)

    --- Failed schema freeze does not publish component formats or lock attributes.
    --- @return nil
    it("publishes component formats only after the whole schema freezes", function()
        local component = schema:component("One")
        schema:message("A", "ordered", "alpha")
        schema:message("B", "ordered", "beta")
        assert.has_error(function() schema:freeze() end, "stream_capacity_exceeded")
        assert.same({ nil, "schema_not_frozen" }, { component:getFormat() })
        assert.equals(component, component:attribute("x", T.bool))
    end)

    --- Component reservation release is retained on parent disposal failure.
    --- @return nil
    it("retries component cleanup without reopening declarations", function()
        local component = schema:component("One")
        component:attribute("x", T.bool)
        local lease = component._reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() schema:dispose() end, "schema_disposal_failed")
        assert.same({ nil, "schema_closed" }, { component:getName() })
        Reservation.release = release
        schema:dispose()
        assert.is_nil(component._reservation)
    end)

    --- Failed initialization either rolls back or exposes the fenced parent for retry.
    --- @return nil
    it("retains a failed constructor rollback for explicit cleanup", function()
        Component._initialize = function() error("injected_initialization_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, owner = pcall(schema.component, schema, "One")
        assert.is_false(ok)
        assert.equals(schema, owner)
        assert.same({ nil, "schema_closed" }, { schema:getComponentCount() })
        Component._initialize, Reservation.release = initialize, release
        schema:dispose()
    end)
end)
