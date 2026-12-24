--- Exercises selected entity attribute serialization and audience boundaries.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local AttributeCodec = require("statesync.replication.AttributeCodec")

--- Registers focused attribute payload cases.
--- @return nil
describe("AttributeCodec", function()
    local budget, schema, world, player, entityClass, writer, reader

    --- Creates a typed entity and bounded reusable codecs.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 1, maximumFields = 5,
            maximumBytes = 4096, poolSize = 1 })
        entityClass = schema:entityClass("Player")
            :attribute("active", T.bool)
            :attribute("ownerValue", T.uint16, { audience = "owner" })
            :attribute("otherValue", T.uint8, { audience = "others" })
            :attribute("secret", T.uint8, { audience = "server" })
            :attribute("initialValue", T.uint8, { send = "initial" })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "test", schema = schema, maximumEntities = 2 })
        player = assert(world:spawn(entityClass, {
            active = false, ownerValue = 321, otherValue = 8, secret = 99, initialValue = 42,
        }))
        writer = Writer:new({ budget = budget, capacity = 32 })
        reader = Reader:new({ budget = budget, maximumBytes = 32 })
    end)

    --- Retires all resource owners.
    --- @return nil
    after_each(function()
        reader:dispose()
        writer:dispose()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Round-trips packed and aligned attribute values in schema order.
    --- @return nil
    it("round-trips an authorized selection including false", function()
        local slots = { 1, 2, 5 }
        local bytes = assert(AttributeCodec.encode(player, slots, "owner", "initial", writer))
        local values = assert(AttributeCodec.decode(entityClass, slots, "owner", "initial", reader, bytes))
        assert.same({ n = 3, false, 321, 42 }, values)
    end)

    --- Authorization and phase checks run before output state is reset.
    --- @return nil
    it("rejects hidden and initial-only values before encoding", function()
        assert.is_true(writer:writeBytes("preserve"))
        assert.same({ nil, "attribute_not_visible" },
            { AttributeCodec.encode(player, { 1, 4 }, "owner", "initial", writer) })
        assert.equals("preserve", writer:finish())
        assert.same({ nil, "attribute_not_visible" },
            { AttributeCodec.encode(player, { 2 }, "other", "initial", writer) })
        assert.same({ nil, "attribute_not_visible" },
            { AttributeCodec.encode(player, { 3 }, "owner", "initial", writer) })
        assert.same({ nil, "attribute_initial_only" },
            { AttributeCodec.encode(player, { 5 }, "server", "change", writer) })
        local bytes = assert(AttributeCodec.encode(player, { 2, 3, 4 }, "server", "change", writer))
        assert.same({ n = 3, 321, 8, 99 },
            AttributeCodec.decode(entityClass, { 2, 3, 4 }, "server", "change", reader, bytes))
    end)

    --- Decode errors never publish a partially decoded value array.
    --- @return nil
    it("rejects truncated, trailing and unauthorized payloads", function()
        assert.same({ nil, "truncated_input" },
            { AttributeCodec.decode(entityClass, { 2 }, "owner", "change", reader, "\1") })
        assert.same({ nil, "trailing_input" },
            { AttributeCodec.decode(entityClass, { 2 }, "owner", "change", reader, "\1\0\0") })
        assert.same({ nil, "nonzero_padding" },
            { AttributeCodec.decode(entityClass, { 1 }, "other", "change", reader, "\2") })
        assert.same({ nil, "attribute_not_visible" },
            { AttributeCodec.decode(entityClass, { 4 }, "other", "initial", reader, "\99") })
    end)

    --- Duplicate, sparse and unordered selections do not define a canonical payload.
    --- @return nil
    it("rejects malformed attribute selections", function()
        for _, slots in ipairs({ { 1, 1 }, { 2, 1 }, { [2] = 1 }, { 6 } }) do
            assert.same({ nil, "invalid_attribute_slots" },
                { AttributeCodec.encode(player, slots, "server", "initial", writer) })
        end
        assert.same({ nil, "invalid_attribute_slots" },
            { AttributeCodec.encode(player, {}, "server", "change", writer) })
    end)
end)
