--- Exercises generated service-operation and event payload bindings.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local MessageBinding = require("statesync.schema.MessageBinding")

--- Registers focused generated-binding cases.
--- @return nil
describe("Generated message bindings", function()
    local budget, schema, binding, second

    --- Creates frozen definitions whose separate namespaces contain the same name.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 8192, bytes = 16384 }) })
        schema = Schema:new({ budget = budget, maximumMessages = 2, maximumFields = 2,
            maximumServices = 2, maximumEvents = 2, maximumBytes = 2048 })
        schema:message("Shared", "unreliable")
        schema:service("First"):operation("Shared"):runsOn("clients"):param("value", T.uint16)
        schema:service("Second"):operation("Shared"):runsOn("server"):delivery("reliable"):param("flag", T.bool)
        schema:event("Shared"):attribute("number", T.uint8):publishedBy("server")
        assert.is_true(schema:freeze())
        binding = MessageBinding:new({ schema = schema, budget = budget, includeServiceEvents = true,
            maximumTypeId = 19, maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
    end)

    --- Retires independent codecs and their declaration owner in dependency order.
    --- @return nil
    after_each(function()
        if second then second:dispose(); second = nil end
        binding:dispose()
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Separate origin namespaces receive stable IDs and independently compiled codecs.
    --- @return nil
    it("binds explicit, service and event messages without name collisions", function()
        assert.same({ nil, "message_binding_pending" }, { binding:getEventId("Shared") })
        assert.same({ "pending", 1 }, { binding:step(1) })
        assert.same({ nil, "message_binding_pending" }, { binding:getServiceOperationId("First", "Shared") })
        assert.same({ "ready", 3 }, { binding:step(3) })
        assert.equals(16, binding:getId("Shared"))
        assert.equals(17, binding:getServiceOperationId("First", "Shared"))
        assert.equals(18, binding:getServiceOperationId("Second", "Shared"))
        assert.equals(19, binding:getEventId("Shared"))
        assert.same({ "message", nil, "Shared" }, { binding:getOrigin(16) })
        assert.same({ "service_operation", "First", "Shared" }, { binding:getOrigin(17) })
        assert.same({ "event", nil, "Shared" }, { binding:getOrigin(19) })
        assert.equals(schema:getStreamId("First"), binding:getStreamId(17))
        assert.same({ nil, "message_unstreamed" }, { binding:getStreamId(18) })
        assert.equals(schema:getStreamId("Shared"), binding:getStreamId(19))
        assert.same({ nil, "service_operation_not_found" }, { binding:getServiceOperationId("First", "Missing") })
        assert.same({ nil, "event_message_not_found" }, { binding:getEventId("Missing") })

        second = MessageBinding:new({ schema = schema, budget = budget, includeServiceEvents = true,
            maximumTypeId = 19, maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ "ready", 4 }, { second:step(4) })
        local writer = Writer:new({ budget = budget, capacity = 8 })
        local reader = Reader:new({ budget = budget, maximumBytes = 8 })
        assert.is_true(binding:get(17):write(writer, 513))
        assert.is_true(reader:reset(writer:finish()))
        assert.equals(513, second:get(17):readExact(reader))
        assert.is_true(writer:reset())
        assert.is_true(binding:get(19):write(writer, 73))
        assert.is_true(reader:reset(writer:finish()))
        assert.equals(73, second:get(19):readExact(reader))
        writer:dispose()
        reader:dispose()
    end)

    --- A later generated body that exceeds its selected profile publishes no IDs.
    --- @return nil
    it("fences all generated lookups when profile compilation fails", function()
        binding:dispose()
        binding = MessageBinding:new({ schema = schema, budget = budget, includeServiceEvents = true,
            maximumTypeId = 19, maximumUnreliableBytes = 8, maximumReliableBytes = 1 })
        assert.same({ "pending", 1 }, { binding:step(1) })
        assert.same({ nil, "message_body_profile_exceeded" }, { binding:step(1) })
        assert.same({ nil, "message_body_profile_exceeded" }, { binding:getId("Shared") })
        assert.same({ nil, "message_body_profile_exceeded" }, { binding:getEventId("Shared") })
    end)

    --- Generated declarations are opt-in and count against the selected ID ceiling.
    --- @return nil
    it("preserves message-only binding by default and preflights generated IDs", function()
        second = MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = 16,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ "ready", 1 }, { second:step(1) })
        assert.same({ nil, "event_message_not_found" }, { second:getEventId("Shared") })
        assert.has_error(function()
            MessageBinding:new({ schema = schema, budget = budget, includeServiceEvents = true,
                maximumTypeId = 18, maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        end, "message_type_capacity_exceeded")
        assert.has_error(function()
            MessageBinding:new({ schema = schema, budget = budget, includeServiceEvents = "yes",
                maximumTypeId = 19, maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        end, "invalid_generated_message_option")
    end)

    --- The aggregate generated set cannot exceed the bootstrap message ceiling.
    --- @return nil
    it("rejects generated messages beyond the schema bootstrap ceiling", function()
        binding:dispose()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumEvents = 256,
            maximumFields = 0, maximumBytes = 4096 })
        schema:message("Explicit", "unreliable")
        for index = 1, 256 do
            schema:event(string.format("Event%d", index)):publishedBy("server"):delivery("unreliable")
        end
        assert.is_true(schema:freeze())
        assert.has_error(function()
            MessageBinding:new({ schema = schema, budget = budget, includeServiceEvents = true,
                maximumTypeId = 271, maximumUnreliableBytes = 0, maximumReliableBytes = 0 })
        end, "generated_message_capacity_exceeded")
    end)
end)
