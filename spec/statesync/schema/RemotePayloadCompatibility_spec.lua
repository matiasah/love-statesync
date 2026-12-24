--- Exercises staged compatibility checks for explicitly required remote payloads.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteWriter = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local CatalogWriter = require("statesync.schema.MessageCatalogWriter")
local RemoteMessageBinding = require("statesync.schema.RemoteMessageBinding")

--- Registers focused compatibility and publication scenarios.
--- @return nil
describe("Remote payload compatibility", function()
    local budget, schema, output, encoder, required, binding

    --- Creates an independent version-three catalog and accounting scope.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 300000, bytes = 2000000 }) })
        schema = Schema:new({ budget = budget, maximumMessages = 2, maximumFields = 2, maximumBytes = 2048 })
        schema:message("First", "unreliable"):field("value", T.uint8)
        schema:message("Second", "ordered", "updates"):field("count", T.uint16)
        schema:service("Service"):operation("Call"):runsOn("clients"):param("value", T.uint8)
        schema:event("Event"):publishedBy("server"):attribute("value", T.uint16)
        schema:freeze()
        output = ByteWriter:new({ budget = budget, capacity = 2048 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget, includeServiceEvents = true })
        local state = "pending"
        while state == "pending" do state = assert(encoder:step(1)) end
    end)

    --- Retires every acquired dependency and verifies accounting.
    --- @return nil
    after_each(function()
        if binding then binding:dispose(); binding = nil end
        if required then required:dispose(); required = nil end
        encoder:dispose()
        output:dispose()
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Creates a separate expectation schema for explicitly required declarations.
    --- @return SyncSchema schema Mutable expectation declarations.
    local function requirements()
        required = Schema:new({ budget = budget, maximumMessages = 2, maximumFields = 2, maximumBytes = 2048 })
        return required
    end

    --- Starts a binding and advances one bounded transition at a time.
    --- @return string? state Ready state or nil on failure.
    --- @return integer|string outcome Work count or stable failure.
    local function bind()
        required:freeze()
        binding = RemoteMessageBinding:new({ bytes = assert(output:finish()), budget = budget,
            maximumTypeId = 19, maximumUnreliableBytes = 8, maximumReliableBytes = 8, requiredSchema = required })
        local state, outcome = "pending", 0
        local steps = 0
        while state == "pending" do
            assert.same({ nil, "remote_message_binding_pending" }, { binding:get(16) })
            state, outcome = binding:step(1)
            steps = steps + 1
            assert.is_true(steps < 1000)
        end
        return state, outcome
    end

    --- Required subsets bind by semantic identity rather than declaration position.
    --- @return nil
    it("publishes only after matching message, service and event payloads", function()
        local expected = requirements()
        expected:message("Second", "ordered", "updates"):field("count", T.uint16)
        expected:message("First", "unreliable"):field("value", T.uint8)
        expected:service("Service"):operation("Call"):runsOn("clients"):param("value", T.uint8)
        expected:event("Event"):publishedBy("server"):attribute("value", T.uint16)
        assert.equals("ready", bind())
        assert.equals(16, binding:getId("First"))
        assert.equals(18, binding:getServiceOperationId("Service", "Call"))
        assert.equals(19, binding:getEventId("Event"))
        assert.has_error(function() required:dispose() end, "schema_binding_in_use")
    end)

    --- Missing semantic identities must never expose an otherwise compiled codec.
    --- @return nil
    it("rejects a missing required identity", function()
        requirements():message("Missing", "unreliable")
        assert.same({ nil, "required_payload_missing" }, { bind() })
        assert.same({ nil, "required_payload_missing" }, { binding:get(16) })
    end)

    --- Different delivery, stream, field counts, names or types are incompatible.
    --- @return nil
    it("rejects incompatible required wire contracts", function()
        for _, case in ipairs({
            { message = "First", mode = "reliable", name = "value", wireType = T.uint8 },
            { message = "First", mode = "unreliable", name = "other", wireType = T.uint8 },
            { message = "First", mode = "unreliable", name = "value", wireType = T.uint16 },
            { message = "First", mode = "unreliable" },
            { message = "Second", mode = "ordered", stream = "other", name = "count", wireType = T.uint16 },
        }) do
            local message = requirements():message(case.message, case.mode, case.stream)
            if case.name then message:field(case.name, case.wireType) end
            assert.same({ nil, "required_payload_incompatible" }, { bind() })
            assert.same({ nil, "required_payload_incompatible" }, { binding:get(16) })
            binding:dispose()
            binding = nil
            required:dispose()
            required = nil
        end
    end)

    --- The same event or operation name under another owner is not a matching identity.
    --- @return nil
    it("does not confuse generated payload namespaces", function()
        requirements():service("Other"):operation("Call"):runsOn("clients"):param("value", T.uint8)
        assert.same({ nil, "required_payload_missing" }, { bind() })
    end)
end)
