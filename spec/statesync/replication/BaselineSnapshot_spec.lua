--- Exercises pinned baseline snapshots across writes, aliases and entity retirement.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local T = require("statesync.codec.WireTypes")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local AtomicScope = require("statesync.world.AtomicScope")
local BaselineRecord = require("statesync.replication.BaselineRecord")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local BaselineSnapshot = require("statesync.replication.BaselineSnapshot")

--- Registers snapshot lifecycle and consistency cases.
--- @return nil
describe("BaselineSnapshot", function()
    local budget, schema, world, player, first, second, writer, valueWriter
    local reader, valueReader, codec, snapshot, receiver

    --- Creates two live scalar entities and a staging receiver.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 20000, bytes = 100000 }) })
        schema = Schema:new({ budget = budget, maximumFields = 2,
            maximumEntityClasses = 5, maximumBytes = 4096, poolSize = 1 })
        player = schema:entityClass("Player"):attribute("position", T.uint16):attribute("name", T.string8)
        schema:entityClass("Collection"):attribute("items", T.array(T.uint8, 3))
        schema:entityClass("Native")
            :attribute("wide", T.nativeUint64(), { default = require("ffi").new("uint64_t", 123) })
            :attribute("maybe", T.optional(T.uint8))
        schema:entityClass("Flags"):attribute("list",
            T.named("Tagged", T.array(T.flags({ "first", "second" }), 2)))
        schema:entityClass("Zero"):attribute("empty", T.uintBits(0), { default = 0 })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, schema = schema, name = "test", maximumEntities = 3 })
        first = assert(world:spawn(player, { position = 1, name = "first" }))
        second = assert(world:spawn(player, { position = 2, name = "second" }))
        writer = Writer:new({ budget = budget, capacity = 512 })
        valueWriter = Writer:new({ budget = budget, capacity = 512 })
        reader = Reader:new({ budget = budget, maximumBytes = 512 })
        valueReader = Reader:new({ budget = budget, maximumBytes = 512 })
        codec = BaselineRecord:new({ budget = budget, schema = schema, idBits = 2, idMaximum = 3,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3,
            classBits = 3, classMaximum = 7 })
        snapshot = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
            writer = writer, valueWriter = valueWriter, capacity = 2, maximumBytes = 1024,
            maximumValueItems = 8, tick = 7 })
        receiver = assert(BaselineReceiver:tryNew({ budget = budget, schema = schema, capacity = 2,
            expectedEntities = 2, worldEpoch = 1, tick = 7 }))
    end)

    --- Releases all captured and borrowed resources.
    --- @return nil
    after_each(function()
        assert.is_true(snapshot:dispose())
        assert.is_true(receiver:dispose())
        assert.is_true(codec:dispose())
        reader:dispose()
        valueReader:dispose()
        writer:dispose()
        valueWriter:dispose()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Changed and despawned entities retain their values from the same boundary.
    --- @return nil
    it("captures one boundary while later writes and despawns continue", function()
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(snapshot:add(second, 2, 1, 1, "other"))
        assert.is_true(snapshot:begin())
        assert.equals(7, snapshot:getTick())
        assert.same({ false, "world_baseline_snapshot_in_use" }, { world:dispose() })
        assert.is_true(first:set("position", 10))
        assert.same({ "pending", 1 }, { snapshot:step(1) })
        assert.is_true(second:set("position", 20))
        assert.is_true(world:despawn(second))
        assert.same({ "ready", 1 }, { snapshot:step(1) })
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(2)), reader, valueReader))
        assert.is_true(receiver:finish())
        local store = assert(receiver:getStore())
        assert.equals(1, store:get(1, 1, 1, "position"))
        assert.equals(2, store:get(1, 2, 1, "position"))
        assert.equals(10, first:get("position"))
    end)

    --- An atomic rollback after capture began cannot rewrite a pinned value table.
    --- @return nil
    it("pins values before rollback writes", function()
        local scope = AtomicScope:new(world)
        assert.is_true(scope:set(first, "position", 4))
        assert.is_true(first:set("position", 3))
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(snapshot:begin())
        assert.is_true(scope:abort().ok)
        assert.same({ "ready", 1 }, { snapshot:step(1) })
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.equals(1, first:get("position"))
        assert.equals(3, receiver._store:get(1, 1, 1, "position"))
    end)

    --- A rollback staged before selection cannot reinstall an old external value alias.
    --- @return nil
    it("keeps owned composite values detached after a preexisting rollback", function()
        local original = { 1, 2 }
        local collection = assert(world:spawn(schema:getEntityClass("Collection"), { items = original }))
        local scope = AtomicScope:new(world)
        assert.is_true(scope:set(collection, "items", { 3 }))
        assert.is_true(snapshot:add(collection, 1, 1, 1, "other"))
        assert.is_true(snapshot:begin())
        assert.is_true(scope:abort().ok)
        original[1] = 9
        assert.same({ "ready", 1 }, { snapshot:step(1) })
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.same({ 1, 2, n = 2 }, receiver._store:get(1, 1, 1, "items"))
        assert.same({ 1, 2 }, collection:get("items"))
    end)

    --- Input and read aliases cannot alter a selected entity or its pinned snapshot.
    --- @return nil
    it("detaches composite aliases and preserves the boundary through later changes", function()
        local original = { 1, 2 }
        local collection = assert(world:spawn(schema:getEntityClass("Collection"), { items = original }))
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(snapshot:add(collection, 2, 1, 1, "other"))
        original[1] = 9
        assert.same({ 1, 2 }, collection:get("items"))
        assert.is_true(snapshot:begin())
        assert.same({ "pending", 1 }, { snapshot:step(1) })
        assert.same({ nil, "baseline_snapshot_not_ready" }, { snapshot:get(1) })
        local exposed = collection:get("items")
        exposed[1] = 7
        local replacement = { 3, 4 }
        assert.is_true(collection:set("items", replacement))
        replacement[1] = 8
        assert.same({ "ready", 1 }, { snapshot:step(1) })
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(2)), reader, valueReader))
        assert.is_true(receiver:finish())
        assert.same({ 1, 2, n = 2 }, receiver._store:get(1, 2, 1, "items"))
        assert.same({ 3, 4 }, collection:get("items"))
        assert.is_true(snapshot:dispose())
        local after = collection:get("items")
        after[1] = 9
        assert.same({ 3, 4 }, collection:get("items"))
    end)

    --- Native integers and explicit optional nil remain intact across snapshot encoding.
    --- @return nil
    it("captures native integer and nullable values without narrowing", function()
        local ffi = require("ffi")
        local native = assert(world:spawn(schema:getEntityClass("Native"), { maybe = 4 }))
        local scope = AtomicScope:new(world)
        assert.is_true(scope:set(native, "maybe", nil))
        assert.is_true(scope:commit().ok)
        local value, reason = native:get("maybe")
        assert.is_nil(value)
        assert.is_nil(reason)
        local nativeWriter = Writer:new({ budget = budget, capacity = 64, integer64 = "cdata" })
        local nativeValues = Writer:new({ budget = budget, capacity = 64, integer64 = "cdata" })
        local nativeReader = Reader:new({ budget = budget, maximumBytes = 64, integer64 = "cdata" })
        local nativeValueReader = Reader:new({ budget = budget, maximumBytes = 64, integer64 = "cdata" })
        local captured = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
            writer = nativeWriter, valueWriter = nativeValues, capacity = 1, maximumBytes = 32, tick = 7 })
        local staged = assert(BaselineReceiver:tryNew({ budget = budget, schema = schema, capacity = 1,
            expectedEntities = 1, worldEpoch = 1, tick = 7 }))
        assert.is_true(captured:add(native, 1, 1, 1, "other"))
        assert.is_true(captured:begin())
        assert.is_true(native:set("maybe", 8))
        assert.is_true(native:set("wide", ffi.new("uint64_t", 456)))
        assert.same({ "ready", 1 }, { captured:step(1) })
        assert.is_true(codec:stage(staged, "other", assert(captured:get(1)), nativeReader, nativeValueReader))
        assert.is_true(staged:finish())
        assert.equals(ffi.new("uint64_t", 123), staged._store:get(1, 1, 1, "wide"))
        local nullable, nullableReason = staged._store:get(1, 1, 1, "maybe")
        assert.is_nil(nullable)
        assert.is_nil(nullableReason)
        assert.is_true(captured:dispose())
        assert.is_true(staged:dispose())
        nativeWriter:dispose()
        nativeValues:dispose()
        nativeReader:dispose()
        nativeValueReader:dispose()
        assert.is_true(world:despawn(native))
        local zero = assert(world:spawn(schema:getEntityClass("Zero")))
        assert.equals(0, zero:get("empty"))
    end)

    --- Input flags maps and explicit array counts are charged independently of decoded masks.
    --- @return nil
    it("accounts nested flag maps and captures detached inputs", function()
        local flags = assert(world:spawn(schema:getEntityClass("Flags"),
            { list = { { first = true }, { second = true }, n = 2 } }))
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.same({ false, "baseline_snapshot_values_full" }, { snapshot:add(flags, 2, 1, 1, "other") })
        assert.is_true(snapshot:dispose())
        local larger = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
            writer = writer, valueWriter = valueWriter, capacity = 2, maximumBytes = 1024,
            maximumValueItems = 10, tick = 7 })
        assert.is_true(larger:add(first, 1, 1, 1, "other"))
        assert.is_true(larger:add(flags, 2, 1, 1, "other"))
        assert.is_true(larger:begin())
        local exposed = flags:get("list")
        exposed[1].first = false
        assert.same({ "ready", 2 }, { larger:step(2) })
        assert.is_true(codec:stage(receiver, "other", assert(larger:get(1)), reader, valueReader))
        assert.is_true(codec:stage(receiver, "other", assert(larger:get(2)), reader, valueReader))
        assert.is_true(receiver:finish())
        assert.same({ 1, 2, n = 2 }, receiver._store:get(1, 2, 1, "list"))
        assert.is_true(larger:dispose())
    end)

    --- Entities retired before the boundary cannot appear in the snapshot.
    --- @return nil
    it("fails when a selected entity dies before the boundary", function()
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(world:despawn(first))
        assert.is_true(snapshot:begin())
        assert.same({ nil, "baseline_snapshot_entity_gone" }, { snapshot:step(1) })
    end)

    --- Duplicate identities and concurrent world pins are rejected without losing the first pin.
    --- @return nil
    it("rejects duplicate selections and competing active snapshots", function()
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.same({ false, "duplicate_baseline_snapshot_entity" }, { snapshot:add(first, 2, 1, 1, "other") })
        assert.same({ false, "duplicate_baseline_snapshot_entity" }, { snapshot:add(second, 1, 1, 1, "other") })
        local competing = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
            writer = writer, valueWriter = valueWriter, capacity = 1, maximumBytes = 512, tick = 7 })
        assert.is_true(snapshot:begin())
        assert.same({ false, "world_baseline_snapshot_in_use" }, { competing:begin() })
        assert.is_true(competing:dispose())
        assert.is_true(first:set("position", 8))
        assert.same({ "ready", 1 }, { snapshot:step(1) })
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.equals(1, receiver._store:get(1, 1, 1, "position"))
    end)

    --- Reentrant writes preserve the pinned source while cleanup is fenced.
    --- @return nil
    it("preserves values when encoding reenters entity mutation", function()
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(snapshot:begin())
        codec.encode = function(record, ...)
            assert.same({ false, "baseline_snapshot_in_use" }, { snapshot:dispose() })
            assert.is_true(first:set("position", 8))
            return BaselineRecord.encode(record, ...)
        end
        local state, processed = snapshot:step(1)
        codec.encode = nil
        assert.same({ "ready", 1 }, { state, processed })
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.equals(1, receiver._store:get(1, 1, 1, "position"))
        assert.equals(8, first:get("position"))
    end)

    --- An unexpected codec failure releases the world while keeping the snapshot fenced.
    --- @return nil
    it("fences an unexpected capture failure and releases the world claim", function()
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(snapshot:begin())
        codec.encode = function() error("injected_capture_failure") end
        local state, reason = snapshot:step(1)
        codec.encode = nil
        assert.same({ nil, "baseline_snapshot_capture_failed" }, { state, reason })
        assert.same({ nil, "baseline_snapshot_capture_failed" }, { snapshot:step(1) })
        assert.is_true(first:set("position", 8))
        assert.is_true(world:dispose())
    end)

    --- A failed value-reservation release leaves deferred despawn queued for retry.
    --- @return nil
    it("retains a deferred despawn when value accounting cannot be released", function()
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(snapshot:dispose())
        assert.is_true(world:despawnDeferred(first))
        local release = budget._release
        budget._release = function() return Result.failure("injected_release_failure") end
        local applied, reason = world:flushDespawns(1)
        budget._release = release
        assert.same({ 0, "entity_value_release_failed" }, { applied, reason })
        assert.is_true(first:isAlive())
        assert.equals(1, world:flushDespawns(1))
        assert.is_false(first:isAlive())
    end)
end)
