--- Exercises replica identity, visibility and out-of-order state application.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local AttributeCodec = require("statesync.replication.AttributeCodec")
local ReplicaStore = require("statesync.replication.ReplicaStore")

--- Registers focused replica lifecycle cases.
--- @return nil
describe("ReplicaStore", function()
    local budget, schema, world, player, entityClass, writer, reader, replicas

    --- Creates an authority entity and independent replica store.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 8192, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 1, maximumFields = 5,
            maximumBytes = 4096, poolSize = 1 })
        entityClass = schema:entityClass("Player")
            :attribute("x", T.uint16)
            :attribute("y", T.uint16)
            :attribute("private", T.uint8, { audience = "owner" })
            :attribute("secret", T.uint8, { audience = "server" })
            :attribute("inventory", T.array(T.uint8, 3))
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "test", schema = schema, maximumEntities = 2 })
        player = assert(world:spawn(entityClass, {
            x = 10, y = 20, private = 30, secret = 40, inventory = { 1, 2 },
        }))
        writer = Writer:new({ budget = budget, capacity = 32 })
        reader = Reader:new({ budget = budget, maximumBytes = 32 })
        replicas = ReplicaStore:new({ budget = budget, schema = schema, capacity = 4, worldEpoch = 5 })
    end)

    --- Releases all borrowed and owned resources.
    --- @return nil
    after_each(function()
        assert.is_true(replicas:dispose())
        reader:dispose()
        writer:dispose()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Creates one complete visible replica.
    --- @return nil
    local function spawn()
        local slots = { 1, 2, 5 }
        local bytes = assert(AttributeCodec.encode(player, slots, "other", "initial", writer))
        assert.is_true(replicas:spawn(5, 1, 1, 2, 1, entityClass, "other", slots, reader, bytes))
    end

    --- Per-attribute ordering preserves unrelated late updates.
    --- @return nil
    it("applies out-of-order updates independently per attribute", function()
        spawn()
        assert.is_true(player:set("x", 50))
        local x = assert(AttributeCodec.encode(player, { 1 }, "other", "change", writer))
        assert.equals(1, replicas:apply(5, 1, 1, 2, 4, { 1 }, reader, x))
        assert.is_true(player:set("y", 60))
        local y = assert(AttributeCodec.encode(player, { 2 }, "other", "change", writer))
        assert.equals(1, replicas:apply(5, 1, 1, 2, 2, { 2 }, reader, y))
        assert.is_true(player:set("x", 30))
        x = assert(AttributeCodec.encode(player, { 1 }, "other", "change", writer))
        assert.equals(0, replicas:apply(5, 1, 1, 2, 3, { 1 }, reader, x))
        assert.equals(50, replicas:get(5, 1, 1, "x"))
        assert.equals(60, replicas:get(5, 1, 1, "y"))
    end)

    --- Reads expose neither hidden fields nor mutable retained composite tables.
    --- @return nil
    it("protects hidden and composite replica values", function()
        spawn()
        assert.same({ nil, "replica_attribute_not_visible" }, { replicas:get(5, 1, 1, "private") })
        assert.same({ nil, "replica_attribute_not_visible" }, { replicas:get(5, 1, 1, "secret") })
        local inventory = replicas:get(5, 1, 1, "inventory")
        inventory[1] = 99
        assert.same({ n = 2, 1, 2 }, replicas:get(5, 1, 1, "inventory"))
    end)

    --- Malformed payloads and stale epochs/revisions never alter an existing replica.
    --- @return nil
    it("rejects malformed or mismatched updates without mutation", function()
        spawn()
        assert.same({ nil, "truncated_input" }, { replicas:apply(5, 1, 1, 2, 2, { 1 }, reader, "\1") })
        assert.same({ nil, "replica_world_epoch_mismatch" },
            { replicas:apply(6, 1, 1, 2, 2, { 1 }, reader, "\1\0") })
        assert.same({ nil, "replica_exposure_mismatch" },
            { replicas:apply(5, 1, 1, 3, 2, { 1 }, reader, "\1\0") })
        assert.equals(10, replicas:get(5, 1, 1, "x"))
    end)

    --- Lifecycle identity prevents a delayed spawn or despawn from reviving an old entity.
    --- @return nil
    it("fences stale generations and requires complete spawn values", function()
        local partial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        assert.same({ false, "incomplete_replica_spawn" },
            { replicas:spawn(5, 1, 1, 2, 1, entityClass, "other", { 1 }, reader, partial) })
        local before = budget:getActiveReservations()
        assert.same({ false, "truncated_input" },
            { replicas:spawn(5, 1, 1, 2, 1, entityClass, "other", { 1, 2, 5 }, reader, "\1") })
        assert.equals(before, budget:getActiveReservations())
        spawn()
        assert.is_true(replicas:despawn(5, 1, 1, 2))
        local slots = { 1, 2, 5 }
        local bytes = assert(AttributeCodec.encode(player, slots, "other", "initial", writer))
        assert.same({ false, "stale_replica_generation" },
            { replicas:spawn(5, 1, 1, 2, 2, entityClass, "other", slots, reader, bytes) })
        assert.is_true(replicas:spawn(5, 1, 2, 2, 2, entityClass, "other", slots, reader, bytes))
        assert.same({ false, "replica_not_found" }, { replicas:despawn(5, 1, 1, 2) })
        assert.equals(10, replicas:get(5, 1, 2, "x"))
    end)

    --- Entities with no visible attributes still need an identity in a client scope.
    --- @return nil
    it("installs an identity-only replica", function()
        local hiddenSchema = Schema:new({ budget = budget, maximumEntityClasses = 1,
            maximumFields = 1, maximumBytes = 1024, poolSize = 1 })
        local hiddenClass = hiddenSchema:entityClass("Hidden")
            :attribute("secret", T.uint8, { audience = "server" })
        assert.is_true(hiddenSchema:freeze())
        local hiddenWorld = World:new({ budget = budget, name = "hidden", schema = hiddenSchema,
            maximumEntities = 1 })
        local hidden = assert(hiddenWorld:spawn(hiddenClass))
        local store = ReplicaStore:new({ budget = budget, schema = hiddenSchema, capacity = 1, worldEpoch = 5 })
        local bytes = assert(AttributeCodec.encode(hidden, {}, "other", "initial", writer))
        assert.equals("", bytes)
        assert.is_true(store:spawn(5, 1, 1, 1, 0, hiddenClass, "other", {}, reader, bytes))
        assert.same({ nil, "replica_attribute_not_visible" }, { store:get(5, 1, 1, "secret") })
        assert.is_true(store:dispose())
        assert.is_true(hiddenWorld:dispose())
        hiddenSchema:dispose()
    end)
end)
