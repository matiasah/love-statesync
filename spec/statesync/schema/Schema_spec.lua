--- Exercises bounded message declarations, atomic freeze and independent codec bindings.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Compiler = require("statesync.codec.FormatCompiler")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")

--- Registers focused schema declaration and lifecycle cases.
--- @return nil
describe("Schema message declarations", function()
    local budget, schema, derive, release

    --- Creates an independent finite message schema.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        derive, release = LoggerFactory.derive, Reservation.release
        schema = Schema:new({ budget = budget, maximumMessages = 3, maximumFields = 3,
            maximumBytes = 1024, poolSize = 2, maxStreams = 8 })
    end)

    --- Restores accounting and retires all schema-owned resources.
    --- @return nil
    after_each(function()
        LoggerFactory.derive, Reservation.release = derive, release
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Shared definitions retain semantic UTF-8 while compiled codecs belong to each binding.
    --- @return nil
    it("freezes declarations and compiles independent positional codecs", function()
        local first = schema:message("État", "ordered", "ζ")
        assert.equals(first, first:field("名", T.uint16):field("visible", T.bool))
        assert.equals(first, schema:message("État", "ordered", "ζ"))
        schema:message("Other", "sequenced", "alpha"):field("value", T.uint8)
        schema:message("Pooled", "ordered", "entity")
        assert.equals(first, schema:getMessageAt(1))
        assert.equals("Other", schema:getMessageAt(2):getName())
        assert.same({ nil, "invalid_message_index" }, { schema:getMessageAt(0) })
        assert.same({ nil, "schema_not_frozen" }, { first:getFormat() })
        assert.same({ nil, "schema_not_frozen" }, { schema:getStreamId("alpha") })
        assert.is_true(schema:freeze())
        assert.is_true(schema:freeze())
        assert.equals(1, schema:getStreamId("alpha"))
        assert.equals(2, schema:getStreamId("ζ"))
        assert.equals(3, schema:getEntityStreamId(0))
        assert.equals(first, schema:message("État", "ordered", "ζ"))
        assert.equals(2, first:getFieldCount())
        local name, wireType = first:getField(1)
        assert.equals("名", name)
        assert.equals(T.uint16, wireType)
        local format = assert(first:getFormat())
        assert.equals("f1", format:getField(1))

        local compiler = Compiler:new({ budget = budget })
        local serverCodec = assert(compiler:compile(format).value)
        local clientCodec = assert(compiler:compile(format).value)
        assert.is_not.equal(serverCodec, clientCodec)
        local writer = Writer:new({ budget = budget, capacity = 8 })
        local reader = Reader:new({ budget = budget, maximumBytes = 8 })
        assert.is_true(serverCodec:write(writer, 513, true))
        assert.is_true(reader:reset(writer:finish()))
        assert.same({ 513, true }, { clientCodec:readExact(reader) })
        writer:dispose()
        reader:dispose()
        assert.is_true(serverCodec:dispose().ok)
        assert.is_true(clientCodec:dispose().ok)
        assert.is_true(compiler:dispose().ok)
        assert.has_error(function() first:field("late", T.uint8) end, "schema_frozen")
        assert.has_error(function() schema:message("Late", "reliable") end, "schema_frozen")
    end)

    --- Malformed names, duplicates and incompatible intern requests cannot alter declarations.
    --- @return nil
    it("validates names, field types, delivery configuration and capacity", function()
        for _, name in ipairs({ "", "\0", "\194\128", "\255", string.rep("a", 65) }) do
            assert.has_error(function() schema:message(name, "reliable") end, "invalid_schema_identifier")
        end
        assert.has_error(function() schema:message("Invalid", "ordered") end, "invalid_message_stream")
        assert.has_error(function() schema:message("Invalid", "reliable", "stream") end, "invalid_message_stream")
        assert.has_error(function() schema:message("Invalid", "invalid") end, "invalid_message_delivery")
        local message = schema:message("One", "reliable")
        assert.has_error(function() schema:message("One", "unreliable") end, "message_configuration_mismatch")
        assert.has_error(function() message:field("x", {}) end, "unqualified_schema_field_type")
        assert.equals(message, message:field("x", T.bool))
        assert.has_error(function() message:field("x", T.uint8) end, "duplicate_message_field")
        assert.equals(1, message:getFieldCount())
        assert.same({ nil, "invalid_message_field_index" }, { message:getField(2) })
        assert.same({ nil, "message_not_found" }, { schema:getMessage("Missing") })
        schema:message("Two", "unreliable")
        schema:message("Three", "unreliable")
        assert.has_error(function() schema:message("Four", "unreliable") end, "schema_message_capacity")
    end)

    --- Explicit streams participate in canonical ordering even if no message uses them.
    --- @return nil
    it("interns explicit streams and freezes them with the shared stream map", function()
        assert.equals("alpha", schema:stream("alpha"))
        assert.equals("alpha", schema:stream("alpha"))
        schema:message("One", "ordered", "omega")
        assert.has_error(function() schema:stream("entity") end, "invalid_stream_name")
        assert.is_true(schema:freeze())
        assert.equals(1, schema:getStreamId("alpha"))
        assert.equals(2, schema:getStreamId("omega"))
        assert.equals("alpha", schema:stream("alpha"))
        assert.has_error(function() schema:stream("late") end, "schema_frozen")
    end)

    --- Failed named-stream lease cleanup remains reachable for explicit retry.
    --- @return nil
    it("retries explicit stream reservation cleanup", function()
        schema:stream("alpha")
        local lease = schema._declaredStreams[1].reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() schema:dispose() end, "schema_disposal_failed")
        Reservation.release = release
        schema:dispose()
    end)

    --- Pool and declared-stream limits reject overflow without mutating existing names.
    --- @return nil
    it("enforces explicit stream capacity before mutation", function()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 0,
            maximumBytes = 32, poolSize = 1, maxStreams = 3 })
        assert.equals("one", schema:stream("one"))
        assert.has_error(function() schema:stream("two") end, "schema_stream_capacity")
        assert.equals("one", schema:stream("one"))
        assert.is_true(schema:freeze())
        assert.equals(1, schema:getStreamId("one"))
        assert.equals(2, schema:getEntityStreamId(0))
    end)

    --- A failed whole-schema freeze publishes neither formats nor stream mapping.
    --- @return nil
    it("leaves all declarations mutable when stream capacity prevents freeze", function()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 2, maximumFields = 1,
            maximumBytes = 128, maxStreams = 1 })
        local message = schema:message("One", "ordered", "updates")
        assert.has_error(function() schema:freeze() end, "stream_capacity_exceeded")
        assert.same({ nil, "schema_not_frozen" }, { message:getFormat() })
        assert.same({ 1, #"One" + #"updates" + 2, false }, { schema:getStatus() })
        message:field("x", T.bool)
        schema:message("Two", "unreliable")
    end)

    --- Entity-pool use is refused until the frozen schema has a nonzero pool.
    --- @return nil
    it("rejects entity streams without a configured pool", function()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1,
            maximumBytes = 128 })
        local message = schema:message("One", "ordered", "entity")
        assert.has_error(function() schema:freeze() end, "schema_entity_pool_required")
        assert.same({ nil, "schema_not_frozen" }, { message:getFormat() })
    end)

    --- A declaration-byte limit refuses a new field before modifying its definition.
    --- @return nil
    it("enforces admitted declaration bytes before committing a field", function()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1, maximumBytes = 3 })
        local message = schema:message("X", "unreliable")
        assert.has_error(function() message:field("x", T.bool) end, "schema_declaration_bytes_full")
        assert.equals(0, message:getFieldCount())
        assert.same({ 1, 3, false }, { schema:getStatus() })
        assert.is_true(schema:freeze())
    end)

    --- A full message still diagnoses a repeated field before rejecting new fields.
    --- @return nil
    it("preserves duplicate diagnosis at the field limit", function()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1, maximumBytes = 128 })
        local message = schema:message("X", "unreliable"):field("x", T.bool)
        assert.has_error(function() message:field("x", T.bool) end, "duplicate_message_field")
        assert.has_error(function() message:field("y", T.bool) end, "message_field_capacity")
        assert.equals(1, message:getFieldCount())
    end)

    --- Frozen child definitions fence use when the owning schema begins retirement.
    --- @return nil
    it("retains a failed stream-map cleanup and retries without reopening", function()
        local message = schema:message("One", "ordered", "updates")
        assert.is_true(schema:freeze())
        local lease = schema._streamMap._reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() schema:dispose() end, "schema_disposal_failed")
        assert.same({ nil, "schema_closed" }, { message:getFormat() })
        assert.same({ nil, "schema_closed" }, { schema:getStreamId("updates") })
        Reservation.release = release
        schema:dispose()
        assert.is_nil(message._names)
        assert.is_nil(message._types)
        assert.is_nil(message._format)
    end)

    --- A failed stream-map constructor rollback exposes its fenced owner without freezing.
    --- @return nil
    it("preserves a failed stream-map construction for independent cleanup", function()
        local message = schema:message("One", "ordered", "updates")
        local expected = budget._nextId
        LoggerFactory.derive = function(parent, component)
            if component == "StreamMap" then error("injected_logger_failure") end
            return derive(parent, component)
        end
        Reservation.release = function(owner)
            if owner._id == expected then error("injected_release_failure") end
            return release(owner)
        end
        local ok, partial = pcall(schema.freeze, schema)
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        assert.same({ nil, "schema_not_frozen" }, { message:getFormat() })
        partial:dispose()
        assert.is_true(schema:freeze())
    end)

    --- Constructor rollback exposes the fenced partial owner if release also fails.
    --- @return nil
    it("preserves failed constructor cleanup for explicit retry", function()
        schema:dispose()
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(Schema.new, Schema, {
            budget = budget, maximumMessages = 1, maximumFields = 0, maximumBytes = 1,
        })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        schema = partial
        assert.same({ nil, "schema_closed" }, { schema:getStatus() })
        schema:dispose()
    end)
end)
