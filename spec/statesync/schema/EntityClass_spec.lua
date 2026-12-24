--- Exercises bounded entity composition and atomic schema freeze.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

--- Registers focused entity declaration cases.
--- @return nil
describe("Schema entity declarations", function()
    local budget, schema, release

    --- Creates an independently budgeted schema.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        release = Reservation.release
        schema = Schema:new({ budget = budget, maximumMessages = 2, maximumComponents = 3,
            maximumEntityClasses = 3, maximumFields = 4, maximumBytes = 1024, maxStreams = 2 })
    end)

    --- Restores injected release behavior and retires all declarations.
    --- @return nil
    after_each(function()
        Reservation.release = release
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Freeze resolves the base, components and direct fields in stable order.
    --- @return nil
    it("resolves inherited and component attributes into independent entity formats", function()
        local position = schema:component("Position"):attribute("x", T.uint16, { default = 7 })
        local label = schema:component("Label"):attribute("text", T.uint8, { audience = "owner" })
        local base = schema:entityClass("Base"):with(position):attribute("base", T.bool)
        local child = base:extend("Child"):with(label):attribute("child", T.uint8, { send = "initial" })
        assert.equals(child, base:extend("Child"))
        assert.equals(child, schema:getEntityClass("Child"))
        assert.equals(child, schema:getEntityClassAt(2))
        assert.equals(2, schema:getEntityClassCount())
        assert.equals(base, child:getBase())
        assert.same({ nil, "schema_not_frozen" }, { child:getResolvedAttributeCount() })
        assert.is_true(schema:freeze())
        assert.equals(4, child:getResolvedAttributeCount())
        assert.same({ "x", T.uint16, "all", "onChange", "\7\0" }, { child:getResolvedAttribute(1) })
        assert.same({ "base", T.bool, "all", "onChange" }, { child:getResolvedAttribute(2) })
        assert.same({ "text", T.uint8, "owner", "onChange" }, { child:getResolvedAttribute(3) })
        assert.same({ "child", T.uint8, "all", "initial" }, { child:getResolvedAttribute(4) })
        assert.equals(2, base:getFormat():getFieldCount())
        assert.equals(4, child:getFormat():getFieldCount())
        assert.has_error(function() child:with(position) end, "schema_frozen")
        assert.has_error(function() child:attribute("late", T.bool) end, "schema_frozen")
    end)

    --- Server-only fields never appear in the client projection, even through inheritance.
    --- @return nil
    it("projects client-visible fields without exposing server-only attributes", function()
        local part = schema:component("Part")
            :attribute("secret", T.uint16, { audience = "server" })
            :attribute("shared", T.uint8, { default = 5 })
        local base = schema:entityClass("Base"):with(part)
        local child = base:extend("Child")
            :attribute("private", T.bool, { audience = "owner" })
            :attribute("hidden", T.bool, { audience = "server" })
        assert.same({ nil, "schema_not_frozen" }, { child:getClientFormat() })
        assert.is_true(schema:freeze())
        assert.equals(4, child:getFormat():getFieldCount())
        assert.equals(2, child:getClientAttributeCount())
        assert.equals(2, child:getClientFormat():getFieldCount())
        assert.same({ "f1", T.uint8 }, { child:getClientFormat():getField(1) })
        assert.same({ "f2", T.bool }, { child:getClientFormat():getField(2) })
        assert.same({ "shared", T.uint8, "all", "onChange", "\5" }, { child:getClientAttribute(1) })
        assert.same({ "private", T.bool, "owner", "onChange" }, { child:getClientAttribute(2) })
        assert.same({ nil, "invalid_client_entity_attribute_index" }, { child:getClientAttribute(3) })
        assert.equals(1, base:getClientFormat():getFieldCount())
        schema:dispose()
        assert.same({ nil, "schema_closed" }, { child:getClientFormat() })
        assert.same({ nil, "schema_closed" }, { child:getClientAttribute(1) })
    end)

    --- An entirely server-only entity projects an empty positional format.
    --- @return nil
    it("supports an empty client projection", function()
        local entityClass = schema:entityClass("Example"):attribute("secret", T.bool, { audience = "server" })
        assert.is_true(schema:freeze())
        assert.equals(0, entityClass:getClientAttributeCount())
        assert.equals(0, entityClass:getClientFormat():getFieldCount())
        assert.same({ nil, "invalid_client_entity_attribute_index" }, { entityClass:getClientAttribute(1) })
    end)

    --- A projected format must fit before any entity format becomes visible.
    --- @return nil
    it("charges client projection bytes atomically", function()
        schema:dispose()
        local signatureBytes = #T.bool:getSignature()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumEntityClasses = 1,
            maximumFields = 1, maximumBytes = 2 * signatureBytes + 14 })
        local entityClass = schema:entityClass("A"):attribute("s", T.bool, { audience = "server" })
        local _, before = schema:getStatus()
        assert.equals(signatureBytes + 7, before)
        assert.has_error(function() schema:freeze() end, "schema_declaration_bytes_full")
        local _, after, frozen = schema:getStatus()
        assert.equals(before, after)
        assert.is_false(frozen)
        assert.same({ nil, "schema_not_frozen" }, { entityClass:getClientFormat() })
    end)

    --- Duplicate resolved fields fail the whole freeze without publishing any formats.
    --- @return nil
    it("rejects collisions across inherited, component and direct attributes", function()
        local component = schema:component("One"):attribute("x", T.bool)
        local base = schema:entityClass("Base"):with(component)
        local child = base:extend("Child"):attribute("x", T.uint8)
        assert.has_error(function() schema:freeze() end, "duplicate_resolved_entity_attribute")
        assert.same({ nil, "schema_not_frozen" }, { base:getFormat() })
        assert.same({ nil, "schema_not_frozen" }, { child:getFormat() })
        assert.equals(1, child:getAttributeCount())
        child:attribute("y", T.bool)
    end)

    --- Built-in runtime entity members remain unavailable to composed attributes.
    --- @return nil
    it("rejects attributes that shadow reserved entity members", function()
        local component = schema:component("Part"):attribute("world", T.bool)
        schema:entityClass("Example"):with(component)
        assert.has_error(function() schema:freeze() end, "reserved_entity_member")
    end)

    --- Foreign, repeated and over-capacity component lists must not partly mutate the entity.
    --- @return nil
    it("rejects duplicate and foreign composition atomically", function()
        local first = schema:component("One")
        local second = schema:component("Two")
        local entityClass = schema:entityClass("Example")
        assert.has_error(function() entityClass:with(first, first) end, "duplicate_entity_component")
        assert.has_error(function() entityClass:with(first, {}) end, "invalid_entity_component")
        assert.equals(entityClass, entityClass:with(first, second))
        assert.has_error(function() entityClass:with(first) end, "duplicate_entity_component")
        assert.has_error(function() schema:entityClass("Example", entityClass) end, "entity_base_mismatch")
        assert.same({ nil, "invalid_entity_attribute_index" }, { entityClass:getAttribute(1) })
    end)

    --- Repeated inherited layouts still count against configured byte capacity.
    --- @return nil
    it("refuses inherited format bytes before publishing the frozen schema", function()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumComponents = 1,
            maximumEntityClasses = 2, maximumFields = 1, maximumBytes = 15 + 2 * #T.bool:getSignature() })
        local base = schema:entityClass("A"):attribute("x", T.bool)
        local child = base:extend("B")
        assert.has_error(function() schema:freeze() end, "schema_declaration_bytes_full")
        assert.same({ nil, "schema_not_frozen" }, { base:getFormat() })
        assert.same({ nil, "schema_not_frozen" }, { child:getFormat() })
    end)

    --- A later stream-map refusal must not publish or charge tentative entity formats.
    --- @return nil
    it("keeps entity resolution tentative when a later freeze phase fails", function()
        local entityClass = schema:entityClass("Example"):attribute("x", T.bool)
        schema:message("A", "ordered", "alpha")
        schema:message("B", "ordered", "beta")
        local _, before = schema:getStatus()
        assert.has_error(function() schema:freeze() end, "stream_capacity_exceeded")
        local _, after, frozen = schema:getStatus()
        assert.equals(before, after)
        assert.is_false(frozen)
        assert.same({ nil, "schema_not_frozen" }, { entityClass:getFormat() })
    end)

    --- Failed entity accounting remains reachable through the fenced schema.
    --- @return nil
    it("retries entity reservation cleanup", function()
        local entityClass = schema:entityClass("Example")
        local lease = entityClass._reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() schema:dispose() end, "schema_disposal_failed")
        assert.same({ nil, "schema_closed" }, { entityClass:getName() })
        Reservation.release = release
        schema:dispose()
        assert.is_nil(entityClass._reservation)
    end)
end)
