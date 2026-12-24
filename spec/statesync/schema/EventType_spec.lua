--- Exercises bounded typed event declarations and freeze validation.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

--- Registers focused event declaration cases.
--- @return nil
describe("Schema event declarations", function()
    local budget, schema, release

    --- Creates an independently budgeted schema without an entity-pool stream.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        release = Reservation.release
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumEvents = 2,
            maximumFields = 2, maximumBytes = 1024, maxStreams = 4 })
    end)

    --- Restores injected release behavior and retires all declarations.
    --- @return nil
    after_each(function()
        Reservation.release = release
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Event payloads retain qualified fields and a named default stream.
    --- @return nil
    it("freezes an independent event payload and publisher", function()
        local event = schema:event("Example"):attribute("count", T.uint8, { default = 3 })
            :attribute("flag", T.bool):publishedBy("server")
        assert.equals(event, schema:event("Example"))
        assert.equals(event, schema:getEvent("Example"))
        assert.equals(event, schema:getEventAt(1))
        assert.equals(1, schema:getEventCount())
        assert.same({ "count", T.uint8, "\3" }, { event:getAttribute(1) })
        assert.same({ nil, "schema_not_frozen" }, { event:getFormat() })
        assert.is_true(schema:freeze())
        assert.same({ "server", "ordered", "Example" }, { event:getPolicy() })
        assert.equals(1, schema:getStreamId("Example"))
        assert.equals(2, event:getFormat():getFieldCount())
        assert.equals(event, schema:event("Example"))
        assert.has_error(function() event:attribute("late", T.bool) end, "schema_frozen")
    end)

    --- Missing publisher and incompatible stream settings leave the schema editable.
    --- @return nil
    it("requires a publisher and rejects streams for unstreamed events", function()
        local event = schema:event("Example"):stream("notifications"):delivery("reliable")
        assert.has_error(function() schema:freeze() end, "event_publisher_required")
        event:publishedBy("client")
        assert.has_error(function() schema:freeze() end, "event_stream_not_applicable")
        event:stream(nil)
        assert.is_true(schema:freeze())
    end)

    --- Event fields cannot silently accept replicated-state attribute policies.
    --- @return nil
    it("rejects state-only event attribute options", function()
        local event = schema:event("Example")
        assert.has_error(function() event:attribute("x", T.bool, { audience = "server" }) end,
            "unsupported_event_attribute_option")
        assert.equals(0, event:getAttributeCount())
    end)

    --- The reserved entity selector is not a valid event ordering stream.
    --- @return nil
    it("requires an explicit stream for an event named entity", function()
        local event = schema:event("entity"):publishedBy("server")
        assert.has_error(function() schema:freeze() end, "event_stream_not_applicable")
        event:stream("events")
        assert.is_true(schema:freeze())
    end)

    --- Event admission is retained if parent retirement fails.
    --- @return nil
    it("retries event reservation cleanup", function()
        local event = schema:event("Example")
        local lease = event._reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() schema:dispose() end, "schema_disposal_failed")
        assert.same({ nil, "schema_closed" }, { event:getName() })
        Reservation.release = release
        schema:dispose()
        assert.is_nil(event._reservation)
    end)
end)
