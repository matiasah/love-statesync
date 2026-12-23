--- Exercises incremental local message binding, atomic publication and owned codec cleanup.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local MessageType = require("statesync.schema.MessageType")
local MessageBinding = require("statesync.schema.MessageBinding")

--- Registers focused independent local binding cases.
--- @return nil
describe("MessageBinding", function()
    local budget, schema, binding, second, release, derive, getName

    --- Creates a frozen schema with different delivery and stream requirements.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        schema = Schema:new({ budget = budget, maximumMessages = 3, maximumFields = 1,
            maximumBytes = 512, poolSize = 2 })
        schema:message("First", "unreliable"):field("value", T.uint8)
        schema:message("Second", "ordered", "events"):field("value", T.uint16)
        schema:message("Pooled", "ordered", "entity")
        assert.is_true(schema:freeze())
        release, derive, getName = Reservation.release, LoggerFactory.derive, MessageType.getName
        binding = MessageBinding:new({
            schema = schema, budget = budget, maximumTypeId = 18,
            maximumUnreliableBytes = 1, maximumReliableBytes = 2,
        })
    end)

    --- Restores injected capabilities and retires all owners in dependency order.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive, MessageType.getName = release, derive, getName
        if second then second:dispose(); second = nil end
        binding:dispose()
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Two independent bindings compile their own codecs under the same frozen definitions.
    --- @return nil
    it("publishes IDs and codecs only after incremental compilation completes", function()
        assert.same({ nil, "message_binding_pending" }, { binding:getId("First") })
        assert.same({ nil, "invalid_message_binding_work" }, { binding:step(0) })
        assert.same({ nil, "invalid_message_binding_work" }, { binding:step(33) })
        assert.same({ "pending", 1 }, { binding:step(1) })
        assert.same({ nil, "message_binding_pending" }, { binding:get(16) })
        assert.same({ "ready", 2 }, { binding:step(2) })
        assert.same({ "ready", 0 }, { binding:step(1) })
        assert.equals(16, binding:getId("First"))
        assert.equals(17, binding:getId("Second"))
        assert.equals(18, binding:getId("Pooled"))
        assert.same({ nil, "message_not_found" }, { binding:getId("Missing") })
        assert.same({ nil, "invalid_message_type_id" }, { binding:get(15) })
        assert.equals(1, binding:getStreamId(17))
        assert.equals(2, binding:getStreamId(18, 0))
        assert.same({ nil, "message_unstreamed" }, { binding:getStreamId(16) })
        assert.same({ nil, "unexpected_entity_slot" }, { binding:getStreamId(17, 0) })

        second = MessageBinding:new({
            schema = schema, budget = budget, maximumTypeId = 18,
            maximumUnreliableBytes = 1, maximumReliableBytes = 2,
        })
        assert.same({ "ready", 3 }, { second:step(3) })
        local sender, mode, name = binding:get(17)
        local receiver = assert(second:get(17))
        assert.equals("ordered", mode)
        assert.equals("Second", name)
        assert.is_not.equal(sender, receiver)
        local writer = Writer:new({ budget = budget, capacity = 4 })
        local reader = Reader:new({ budget = budget, maximumBytes = 4 })
        assert.is_true(sender:write(writer, 513))
        assert.is_true(reader:reset(writer:finish()))
        assert.equals(513, receiver:readExact(reader))
        writer:dispose()
        reader:dispose()
        assert.has_error(function() schema:dispose() end, "schema_binding_in_use")
    end)

    --- An oversized later message fences the whole unpublished binding, not only that entry.
    --- @return nil
    it("rejects a profile that cannot carry every declared body", function()
        binding:dispose()
        binding = MessageBinding:new({
            schema = schema, budget = budget, maximumTypeId = 18,
            maximumUnreliableBytes = 1, maximumReliableBytes = 1,
        })
        assert.same({ "pending", 1 }, { binding:step(1) })
        assert.same({ nil, "message_body_profile_exceeded" }, { binding:step(1) })
        assert.same({ nil, "message_body_profile_exceeded" }, { binding:get(16) })
        assert.same({ nil, "message_body_profile_exceeded" }, { binding:step(1) })
        assert.has_error(function() schema:dispose() end, "schema_binding_in_use")
    end)

    --- Invalid profile maxima fail before acquiring a schema dependency.
    --- @return nil
    it("preflights selected ID and body capacities", function()
        --- Builds one constructor probe with explicit selected capacities.
        --- @param id integer Maximum message-type ID.
        --- @param unreliable integer Maximum unreliable body bytes.
        --- @param reliable integer Maximum reliable body bytes.
        --- @return function probe Constructor invocation.
        local function candidate(id, unreliable, reliable)
            return function()
                MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = id,
                    maximumUnreliableBytes = unreliable, maximumReliableBytes = reliable })
            end
        end
        assert.has_error(candidate(17, 1, 2), "message_type_capacity_exceeded")
        assert.has_error(candidate(18, 1201, 2), "invalid_unreliable_body_maximum")
        assert.has_error(candidate(18, 1, 262145), "invalid_reliable_body_maximum")
    end)

    --- A failed codec release keeps its schema dependency and supports explicit retry.
    --- @return nil
    it("retains codec ownership and schema lifetime during failed cleanup", function()
        assert.same({ "ready", 3 }, { binding:step(3) })
        local codec = assert(binding:get(16))
        local lease = codec._reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() binding:dispose() end, "message_binding_disposal_failed")
        assert.same({ nil, "message_binding_closed" }, { binding:get(16) })
        assert.has_error(function() schema:dispose() end, "schema_binding_in_use")
        Reservation.release = release
        binding:dispose()
    end)

    --- An exception after codec creation retains the codec until explicit owner cleanup.
    --- @return nil
    it("keeps a compiled plan if metadata staging fails", function()
        MessageType.getName = function() error("injected_metadata_failure") end
        assert.same({ nil, "message_binding_compile_failed" }, { binding:step(1) })
        assert.is_not_nil(binding._pendingCodec)
        MessageType.getName = getName
        binding:dispose()
    end)

    --- Compiler construction failure unwinds the metadata and retained schema dependency.
    --- @return nil
    it("rolls back schema retention when compiler initialization fails", function()
        local before = schema._bindingCount
        LoggerFactory.derive = function(parent, component)
            if component == "FormatCompiler" then error("injected_logger_failure") end
            return derive(parent, component)
        end
        assert.has_error(function()
            MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = 18,
                maximumUnreliableBytes = 1, maximumReliableBytes = 2 })
        end, "message_binding_initialization_failed")
        LoggerFactory.derive = derive
        assert.equals(before, schema._bindingCount)
    end)
end)
