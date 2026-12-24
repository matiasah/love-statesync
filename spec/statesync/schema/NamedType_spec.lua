--- Exercises bounded schema-local named wire type declarations.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

--- Registers focused named-type declaration cases.
--- @return nil
describe("Schema named type declarations", function()
    local budget, schema, release

    --- Creates an independently budgeted schema.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        release = Reservation.release
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumTypes = 2,
            maximumFields = 2, maximumBytes = 1024 })
    end)

    --- Restores injected release behavior and retires all declarations.
    --- @return nil
    after_each(function()
        Reservation.release = release
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Named types remain schema-local and can be used in ordinary declarations.
    --- @return nil
    it("interns canonical named types and freezes their consumers", function()
        local underlying = T.array(T.uint8, 3)
        local named = schema:namedType("Numbers", underlying)
        assert.equals(named, schema:namedType("Numbers", T.array(T.uint8, 3)))
        assert.equals(named, schema:getNamedType("Numbers"))
        assert.equals(named, schema:getNamedTypeAt(1))
        assert.equals(1, schema:getNamedTypeCount())
        schema:component("Part"):attribute("values", named)
        assert.is_true(schema:freeze())
        assert.equals(named, schema:namedType("Numbers", underlying))
        assert.has_error(function() schema:namedType("Other", T.bool) end, "schema_frozen")
        assert.has_error(function() schema:namedType("Numbers", T.bool) end, "named_type_configuration_mismatch")
    end)

    --- Invalid names, incompatible definitions and count limits leave existing records intact.
    --- @return nil
    it("rejects malformed, incompatible and over-capacity declarations", function()
        assert.has_error(function() schema:namedType("bad name", T.bool) end, "invalid_named_type_name")
        assert.has_error(function() schema:namedType("Bad", {}) end, "unqualified_named_type")
        local named = schema:namedType("One", T.bool)
        assert.has_error(function() schema:namedType("One", T.uint8) end, "named_type_configuration_mismatch")
        schema:namedType("Two", T.uint8)
        assert.has_error(function() schema:namedType("Three", T.bool) end, "schema_type_capacity")
        assert.equals(named, schema:getNamedType("One"))
        assert.same({ nil, "invalid_named_type_index" }, { schema:getNamedTypeAt(0) })
        assert.same({ nil, "named_type_not_found" }, { schema:getNamedType("Unknown") })
    end)

    --- A type that exceeds the codec depth limit cannot publish a registry entry.
    --- @return nil
    it("rolls back a failed named-type construction", function()
        local nested = T.bool
        for index = 1, 16 do nested = T.named("N" .. index, nested) end
        local count = budget:getActiveReservations()
        assert.has_error(function() schema:namedType("TooDeep", nested) end, "codec_type_depth_limit")
        assert.equals(0, schema:getNamedTypeCount())
        assert.equals(count, budget:getActiveReservations())
    end)

    --- Admission and cleanup failure keep the type reservation reachable.
    --- @return nil
    it("retries named-type reservation cleanup", function()
        schema:namedType("One", T.bool)
        local lease = schema._types[1].reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() schema:dispose() end, "schema_disposal_failed")
        assert.same({ nil, "schema_closed" }, { schema:getNamedType("One") })
        Reservation.release = release
        schema:dispose()
    end)
end)
