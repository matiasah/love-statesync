--- Exercises atomic multi-entity client baseline staging and resource ownership.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local Result = require("statesync.core.Result")
local World = require("statesync.world.World")
local AttributeCodec = require("statesync.replication.AttributeCodec")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local StateRecord = require("statesync.replication.StateRecord")

--- Registers baseline staging cases.
--- @return nil
describe("BaselineReceiver", function()
    local budget, schema, world, player, other, playerClass, otherClass, reader, writer, receiver

    --- Creates authority entities and independent decoding resources.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 8192, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumFields = 3, maximumBytes = 4096, poolSize = 1 })
        playerClass = schema:entityClass("Player")
            :attribute("position", T.uint16)
            :attribute("private", T.uint8, { audience = "owner" })
            :attribute("secret", T.uint8, { audience = "server" })
        otherClass = schema:entityClass("Other"):attribute("value", T.uint8)
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "test", schema = schema, maximumEntities = 2 })
        player = assert(world:spawn(playerClass, { position = 10, private = 20, secret = 30 }))
        other = assert(world:spawn(otherClass, { value = 40 }))
        reader = Reader:new({ budget = budget, maximumBytes = 32 })
        writer = Writer:new({ budget = budget, capacity = 32 })
    end)

    --- Releases all fixture resources.
    --- @return nil
    after_each(function()
        if receiver then assert.is_true(receiver:dispose()) end
        receiver = nil
        reader:dispose()
        writer:dispose()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Creates a receiver for an explicit entity count.
    --- @param count integer Required baseline entities.
    --- @param changes integer? Buffered change count; defaults to zero.
    --- @param bytes integer? Buffered payload limit; defaults to zero.
    --- @param live integer? Maximum live replicas; defaults to the baseline count.
    --- @return SyncBaselineReceiver receiver New receiver.
    local function stage(count, changes, bytes, live)
        receiver = assert(BaselineReceiver:tryNew({
            budget = budget, schema = schema, capacity = 4,
            worldEpoch = 5, tick = 7, expectedEntities = count,
            maximumCatchupChanges = changes, maximumCatchupBytes = bytes,
            maximumLiveEntities = live,
        }))
        return receiver
    end

    --- A baseline remains private until every entity is installed.
    --- @return nil
    it("publishes a complete isolated multi-class store atomically", function()
        local baseline = stage(2)
        local first = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local second = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, first))
        assert.same({ nil, "baseline_pending" }, { baseline:getStore() })
        assert.same({ false, "baseline_incomplete" }, { baseline:finish() })
        assert.is_true(baseline:add(3, 1, 1, otherClass, "other", { 1 }, reader, second))
        assert.is_true(baseline:finish())
        local store = assert(baseline:getStore())
        assert.equals(10, store:get(5, 1, 1, "position"))
        assert.equals(40, store:get(5, 3, 1, "value"))
        assert.same({ nil, "replica_attribute_not_visible" }, { store:get(5, 1, 1, "private") })
        assert.same({ nil, "replica_attribute_not_visible" }, { store:get(5, 1, 1, "secret") })
        assert.is_true(player:set("position", 55))
        assert.equals(10, store:get(5, 1, 1, "position"))
        local change = assert(AttributeCodec.encode(player, { 1 }, "other", "change", writer))
        assert.equals(1, store:apply(5, 1, 1, 2, 8, { 1 }, reader, change))
        assert.equals(55, store:get(5, 1, 1, "position"))
        assert.has_error(function() schema:dispose() end, "schema_binding_in_use")
    end)

    --- Published replicas can leave and reenter with a newer generation within the live budget.
    --- @return nil
    it("applies ordered live spawn and despawn without exposing partial replicas", function()
        local baseline = stage(1, nil, nil, 2)
        local first = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local second = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.same({ false, "baseline_pending" },
            { baseline:applySpawn(5, 2, 1, 1, 8, otherClass, "other", { 1 }, reader, second) })
        assert.is_true(baseline:add(1, 1, 1, playerClass, "other", { 1 }, reader, first))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ "ready", 1 }, { baseline:step(reader, 1) })
        local store = assert(baseline:getStore())
        assert.is_true(baseline:applySpawn(5, 2, 1, 1, 9, otherClass, "other", { 1 }, reader, second))
        assert.equals(40, store:get(5, 2, 1, "value"))
        assert.same({ false, "baseline_entity_capacity" },
            { baseline:applySpawn(5, 3, 1, 1, 9, otherClass, "other", { 1 }, reader, second) })
        assert.same({ false, "baseline_lifecycle_out_of_order" }, { baseline:applyDespawn(5, 2, 1, 1, 8) })
        assert.same({ false, "replica_exposure_mismatch" }, { baseline:applyDespawn(5, 2, 1, 2, 10) })
        assert.equals(40, store:get(5, 2, 1, "value"))
        assert.is_true(baseline:applyDespawn(5, 2, 1, 1, 10))
        assert.same({ nil, "replica_not_found" }, { store:get(5, 2, 1, "value") })
        assert.same({ false, "stale_replica_generation" },
            { baseline:applySpawn(5, 2, 1, 1, 11, otherClass, "other", { 1 }, reader, second) })
        assert.is_true(baseline:applySpawn(5, 2, 2, 1, 11, otherClass, "other", { 1 }, reader, second))
        assert.equals(40, store:get(5, 2, 2, "value"))
        assert.equals(10, store:get(5, 1, 1, "position"))
    end)

    --- Unexpected partial lifecycle failures fence the already published store.
    --- @return nil
    it("fences a published baseline after an unexpected lifecycle failure", function()
        local baseline = stage(1)
        local first = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:add(1, 1, 1, playerClass, "other", { 1 }, reader, first))
        assert.is_true(baseline:finish())
        local store = assert(baseline:getStore())
        local apply = BaselineReceiver._applyRecord
        --- Simulates a failure after mutation may have started.
        --- @return nil
        BaselineReceiver._applyRecord = function() error("injected_lifecycle_failure") end
        local applied, reason = baseline:applyDespawn(5, 1, 1, 1, 8)
        BaselineReceiver._applyRecord = apply
        assert.is_false(applied)
        assert.equals("baseline_live_lifecycle_failed", reason)
        assert.same({ nil, reason }, { baseline:getStore() })
        assert.same({ nil, "replica_store_failed" }, { store:get(5, 1, 1, "position") })
        assert.same({ false, reason }, { baseline:applyDespawn(5, 1, 1, 1, 8) })
    end)

    --- A failed value-reservation release fences live reads while cleanup remains retryable.
    --- @return nil
    it("fences and retries cleanup after a failed live spawn rollback", function()
        local baseline = stage(1)
        local first = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:add(1, 1, 1, playerClass, "other", { 1 }, reader, first))
        assert.is_true(baseline:finish())
        local store = assert(baseline:getStore())
        assert.is_true(baseline:applyDespawn(5, 1, 1, 1, 8))
        local internal, release = baseline._budget, baseline._budget._release
        --- Fails only the live spawn's rollback.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        internal._release = function(_target, _id) return Result.failure("injected_release_failure") end
        local applied, reason = baseline:applySpawn(5, 1, 2, 1, 9, playerClass, "other", { 1 }, reader, "")
        internal._release = release
        assert.is_false(applied)
        assert.equals("injected_release_failure", reason)
        assert.same({ nil, reason }, { baseline:getStore() })
        assert.same({ nil, "replica_store_failed" }, { store:get(5, 1, 2, "position") })
        assert.is_true(baseline:dispose())
    end)

    --- Concurrent changes are staged independently and applied before publication.
    --- @return nil
    it("catches up reordered changes without exposing a partial baseline", function()
        local baseline = stage(2, 3, 5)
        local playerBaseline = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local otherBaseline = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(player:set("position", 20))
        local newer = assert(AttributeCodec.encode(player, { 1 }, "other", "change", writer))
        assert.is_true(player:set("position", 15))
        local older = assert(AttributeCodec.encode(player, { 1 }, "other", "change", writer))
        assert.is_true(other:set("value", 80))
        local second = assert(AttributeCodec.encode(other, { 1 }, "other", "change", writer))
        local slots = { 1 }
        assert.is_true(baseline:enqueueChange(5, 1, 1, 2, 10, slots, newer))
        slots[1] = 2
        assert.is_true(baseline:enqueueChange(5, 1, 1, 2, 9, { 1 }, older))
        assert.is_true(baseline:enqueueChange(5, 3, 1, 1, 8, { 1 }, second))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, playerBaseline))
        assert.is_true(baseline:add(3, 1, 1, otherClass, "other", { 1 }, reader, otherBaseline))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "baseline_pending" }, { baseline:getStore() })
        assert.same({ false, "baseline_catchup_sealed" },
            { baseline:enqueueChange(5, 1, 1, 2, 11, { 1 }, newer) })
        assert.same({ "pending", 1 }, { baseline:step(reader, 1) })
        assert.same({ nil, "baseline_pending" }, { baseline:getStore() })
        assert.same({ "ready", 2 }, { baseline:step(reader, 2) })
        assert.is_true(baseline:finish())
        local store = assert(baseline:getStore())
        assert.equals(20, store:get(5, 1, 1, "position"))
        assert.equals(80, store:get(5, 3, 1, "value"))
    end)

    --- Encoded records wait for baseline staging and still apply per-attribute tick ordering.
    --- @return nil
    it("catches up encoded state records before publishing", function()
        local baseline = stage(1, 2, 64)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local codec = StateRecord:new({ budget = budget, schema = schema, idBits = 3, idMaximum = 4,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local frameWriter = Writer:new({ budget = budget, capacity = 32 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        assert.is_true(player:set("position", 20))
        local newer = assert(codec:encode(player, 1, 1, 2, { 1 }, "other", frameWriter, writer))
        assert.is_true(player:set("position", 15))
        local older = assert(codec:encode(player, 1, 1, 2, { 1 }, "other", frameWriter, writer))
        assert.is_true(baseline:enqueueStateRecord(codec, 5, 10, newer))
        assert.is_true(baseline:enqueueStateRecord(codec, 5, 9, older))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "invalid_baseline_record_reader" }, { baseline:step(reader, 1) })
        assert.same({ nil, "invalid_baseline_record_reader" }, { baseline:step(reader, 1, reader) })
        assert.same({ nil, "baseline_pending" }, { baseline:getStore() })
        assert.same({ "pending", 1 }, { baseline:step(reader, 1, valueReader) })
        assert.same({ "ready", 1 }, { baseline:step(reader, 1, valueReader) })
        assert.equals(20, baseline:getStore():get(5, 1, 1, "position"))
        assert.is_true(codec:dispose())
        frameWriter:dispose()
        valueReader:dispose()
    end)

    --- A state record referring to an absent lifecycle identity prevents publication.
    --- @return nil
    it("fences an encoded change for an entity that has not spawned", function()
        local baseline = stage(1, 1, 32)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local codec = StateRecord:new({ budget = budget, schema = schema, idBits = 3, idMaximum = 4,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local frameWriter = Writer:new({ budget = budget, capacity = 32 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        local change = assert(codec:encode(player, 2, 1, 2, { 1 }, "other", frameWriter, writer))
        assert.is_true(baseline:enqueueStateRecord(codec, 5, 8, change))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "replica_not_found" }, { baseline:step(reader, 1, valueReader) })
        assert.same({ nil, "replica_not_found" }, { baseline:getStore() })
        assert.is_true(codec:dispose())
        frameWriter:dispose()
        valueReader:dispose()
    end)

    --- A malformed encoded record fails the baseline rather than exposing partial values.
    --- @return nil
    it("fences catch-up on a truncated encoded state record", function()
        local baseline = stage(1, 1, 32)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local codec = StateRecord:new({ budget = budget, schema = schema, idBits = 3, idMaximum = 4,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        assert.is_true(baseline:enqueueStateRecord(codec, 5, 8, ""))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "truncated_input" }, { baseline:step(reader, 1, valueReader) })
        assert.same({ nil, "truncated_input" }, { baseline:getStore() })
        assert.is_true(codec:dispose())
        valueReader:dispose()
    end)

    --- Encoded changes follow ordered spawn and despawn records in the same queue.
    --- @return nil
    it("applies encoded changes between ordered lifecycle records", function()
        local baseline = stage(0, 3, 64, 1)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local codec = StateRecord:new({ budget = budget, schema = schema, idBits = 3, idMaximum = 4,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local frameWriter = Writer:new({ budget = budget, capacity = 32 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        assert.is_true(player:set("position", 55))
        local change = assert(codec:encode(player, 1, 1, 2, { 1 }, "other", frameWriter, writer))
        assert.is_true(baseline:enqueueSpawn(5, 1, 1, 2, 8, playerClass, "other", { 1 }, initial))
        assert.is_true(baseline:enqueueStateRecord(codec, 5, 9, change))
        assert.is_true(baseline:enqueueDespawn(5, 1, 1, 2, 10))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ "pending", 2 }, { baseline:step(reader, 2, valueReader) })
        assert.same({ nil, "baseline_pending" }, { baseline:getStore() })
        assert.same({ "ready", 1 }, { baseline:step(reader, 1) })
        assert.same({ nil, "replica_not_found" }, { baseline:getStore():get(5, 1, 1, "position") })
        assert.is_true(codec:dispose())
        frameWriter:dispose()
        valueReader:dispose()
    end)

    --- A retired borrowed codec makes catch-up fail closed instead of publishing.
    --- @return nil
    it("fences catch-up when its borrowed state codec is disposed", function()
        local baseline = stage(1, 1, 32)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local codec = StateRecord:new({ budget = budget, schema = schema, idBits = 3, idMaximum = 4,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local frameWriter = Writer:new({ budget = budget, capacity = 32 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        local change = assert(codec:encode(player, 1, 1, 2, { 1 }, "other", frameWriter, writer))
        assert.is_true(baseline:enqueueStateRecord(codec, 5, 8, change))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.is_true(codec:dispose())
        assert.same({ nil, "state_record_closed" }, { baseline:step(reader, 1, valueReader) })
        assert.same({ nil, "state_record_closed" }, { baseline:getStore() })
        frameWriter:dispose()
        valueReader:dispose()
    end)

    --- Encoded records share the existing byte and record capacity limits.
    --- @return nil
    it("fences a baseline when encoded catch-up exceeds its byte limit", function()
        local baseline = stage(1, 1, 1)
        local codec = StateRecord:new({ budget = budget, schema = schema, idBits = 3, idMaximum = 4,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        assert.same({ false, "baseline_catchup_capacity" }, { baseline:enqueueStateRecord(codec, 5, 8, "ab") })
        assert.same({ nil, "baseline_catchup_capacity" }, { baseline:getStore() })
        assert.is_true(codec:dispose())
    end)

    --- Authorized lifecycle changes are staged atomically with buffered state.
    --- @return nil
    it("applies spawn, change and despawn before publishing", function()
        local baseline = stage(1, 3, 3, 2)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local spawned = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueSpawn(5, 2, 1, 1, 8, otherClass, "other", { 1 }, spawned))
        assert.is_true(baseline:enqueueChange(5, 1, 1, 2, 9, { 1 }, initial))
        assert.is_true(baseline:enqueueDespawn(5, 1, 1, 2, 10))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ "pending", 2 }, { baseline:step(reader, 2) })
        assert.same({ nil, "baseline_pending" }, { baseline:getStore() })
        assert.same({ "ready", 1 }, { baseline:step(reader, 1) })
        local store = assert(baseline:getStore())
        assert.same({ nil, "replica_not_found" }, { store:get(5, 1, 1, "position") })
        assert.equals(40, store:get(5, 2, 1, "value"))
    end)

    --- Reused ids need a newer generation after the ordered despawn.
    --- @return nil
    it("supports despawn followed by a newer generation at full capacity", function()
        local baseline = stage(1, 2, 1, 1)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local spawned = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueDespawn(5, 1, 1, 2, 8))
        assert.is_true(baseline:enqueueSpawn(5, 1, 2, 1, 9, otherClass, "other", { 1 }, spawned))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ "ready", 2 }, { baseline:step(reader, 2) })
        local store = assert(baseline:getStore())
        assert.same({ nil, "replica_not_found" }, { store:get(5, 1, 1, "position") })
        assert.equals(40, store:get(5, 1, 2, "value"))
    end)

    --- A late earlier lifecycle record cannot publish an inconsistent world.
    --- @return nil
    it("fences an out-of-order lifecycle sequence", function()
        local baseline = stage(1, 2, 1, 1)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local spawned = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueDespawn(5, 1, 1, 2, 10))
        assert.is_true(baseline:enqueueSpawn(5, 1, 2, 1, 9, otherClass, "other", { 1 }, spawned))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "baseline_lifecycle_out_of_order" }, { baseline:step(reader, 2) })
        assert.same({ nil, "baseline_lifecycle_out_of_order" }, { baseline:getStore() })
    end)

    --- The maximum live count is enforced even when smaller records fit in the budget.
    --- @return nil
    it("fences a spawn exceeding pre-admitted live capacity", function()
        local baseline = stage(1, 1, 1, 1)
        local initial = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueSpawn(5, 2, 1, 1, 8, otherClass, "other", { 1 }, initial))
        assert.is_true(baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "baseline_entity_capacity" }, { baseline:step(reader, 1) })
        assert.same({ nil, "baseline_entity_capacity" }, { baseline:getStore() })
    end)

    --- An empty baseline can accept a pre-admitted later spawn.
    --- @return nil
    it("catches up a spawn after an empty baseline", function()
        local baseline = stage(0, 1, 1, 1)
        local spawned = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        local slots = { 1 }
        assert.is_true(baseline:enqueueSpawn(5, 2, 1, 1, 8, otherClass, "other", slots, spawned))
        slots[1] = 2
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ "ready", 1 }, { baseline:step(reader, 1) })
        assert.equals(40, baseline:getStore():get(5, 2, 1, "value"))
    end)

    --- Spare handles must not prevent later use of the published store.
    --- @return nil
    it("releases unused prepaid handles incrementally before publication", function()
        local baseline = stage(0, 0, 0, 2)
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ "pending", 1 }, { baseline:step(reader, 1) })
        assert.same({ nil, "baseline_pending" }, { baseline:getStore() })
        assert.same({ "ready", 1 }, { baseline:step(reader, 1) })
        local store = assert(baseline:getStore())
        local initial = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(store:spawn(5, 1, 1, 1, 8, otherClass, "other", { 1 }, reader, initial))
        assert.is_true(store:spawn(5, 2, 1, 1, 8, otherClass, "other", { 1 }, reader, initial))
        assert.same({ false, "reservation_capacity" },
            { store:spawn(5, 3, 1, 1, 8, otherClass, "other", { 1 }, reader, initial) })
    end)

    --- Failure while releasing spare handles must not publish the staged store.
    --- @return nil
    it("fences publication if spare-handle cleanup fails", function()
        local baseline = stage(0, 0, 0, 1)
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        local internal, release = baseline._budget, baseline._budget._release
        --- Rejects a reservation release until the test restores it.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        internal._release = function(_target, _id) return Result.failure("injected_release_failure") end
        assert.same({ nil, "injected_release_failure" }, { baseline:step(reader, 1) })
        assert.same({ nil, "injected_release_failure" }, { baseline:getStore() })
        internal._release = release
        assert.is_true(baseline:dispose())
        receiver = nil
    end)

    --- A state record arriving after its entity was removed requires a restart.
    --- @return nil
    it("fences stale state arriving after its despawn", function()
        local baseline = stage(1, 2, 1, 1)
        local initial = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueDespawn(5, 1, 1, 1, 9))
        assert.is_true(baseline:enqueueChange(5, 1, 1, 1, 8, { 1 }, initial))
        assert.is_true(baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "replica_not_found" }, { baseline:step(reader, 2) })
        assert.same({ nil, "replica_not_found" }, { baseline:getStore() })
    end)

    --- An obsolete generation cannot be installed after a despawn.
    --- @return nil
    it("rejects reused generations during catch-up", function()
        local baseline = stage(1, 2, 1, 1)
        local initial = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueDespawn(5, 1, 1, 1, 8))
        assert.is_true(baseline:enqueueSpawn(5, 1, 1, 1, 9, otherClass, "other", { 1 }, initial))
        assert.is_true(baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "stale_replica_generation" }, { baseline:step(reader, 2) })
        assert.same({ nil, "stale_replica_generation" }, { baseline:getStore() })
    end)

    --- Invalid audience or tick must fail before publication.
    --- @return nil
    it("rejects unauthorized spawn metadata", function()
        local baseline = stage(0, 1, 1, 1)
        assert.same({ false, "invalid_baseline_spawn" },
            { baseline:enqueueSpawn(5, 1, 1, 1, 8, otherClass, "server", { 1 }, "\1") })
        assert.same({ nil, "invalid_baseline_spawn" }, { baseline:getStore() })
    end)

    --- Lifecycle records share the same bounded queue as changes.
    --- @return nil
    it("fences lifecycle queue overflow", function()
        local baseline = stage(0, 1, 1, 1)
        assert.is_true(baseline:enqueueSpawn(5, 1, 1, 1, 8, otherClass, "other", { 1 }, "\1"))
        assert.same({ false, "baseline_catchup_capacity" },
            { baseline:enqueueDespawn(5, 1, 1, 1, 9) })
        assert.same({ nil, "baseline_catchup_capacity" }, { baseline:getStore() })
    end)

    --- A bad later change cannot publish previously staged and applied values.
    --- @return nil
    it("fences the entire baseline when a catch-up payload is malformed", function()
        local baseline = stage(1, 2, 3)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueChange(5, 1, 1, 2, 8, { 1 }, initial))
        assert.is_true(baseline:enqueueChange(5, 1, 1, 2, 9, { 1 }, "\1"))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "truncated_input" }, { baseline:step(reader, 2) })
        assert.same({ nil, "truncated_input" }, { baseline:getStore() })
    end)

    --- Overflow cannot silently discard a concurrent change and publish stale state.
    --- @return nil
    it("fences the baseline when the catch-up budget is exhausted", function()
        local baseline = stage(1, 1, 2)
        assert.is_true(baseline:enqueueChange(5, 1, 1, 1, 8, { 1 }, "\1\0"))
        assert.same({ false, "baseline_catchup_capacity" },
            { baseline:enqueueChange(5, 1, 1, 1, 9, { 1 }, "\2\0") })
        assert.same({ false, "baseline_catchup_capacity" }, { baseline:finish() })
        assert.same({ nil, "baseline_catchup_capacity" }, { baseline:getStore() })
    end)

    --- Byte limits are independent of the number of admitted change records.
    --- @return nil
    it("fences the baseline when catch-up payload bytes exceed the limit", function()
        local baseline = stage(1, 2, 1)
        assert.same({ false, "baseline_catchup_capacity" },
            { baseline:enqueueChange(5, 1, 1, 1, 8, { 1 }, "\1\0") })
        assert.same({ nil, "baseline_catchup_capacity" }, { baseline:getStore() })
    end)

    --- An update from another world incarnation cannot enter the staging queue.
    --- @return nil
    it("fences changes from a different world epoch", function()
        local baseline = stage(1, 1, 2)
        assert.same({ false, "invalid_baseline_change" },
            { baseline:enqueueChange(6, 1, 1, 1, 8, { 1 }, "\1\0") })
        assert.same({ nil, "invalid_baseline_change" }, { baseline:getStore() })
    end)

    --- Decoder callbacks cannot change or publish the receiver during catch-up.
    --- @return nil
    it("guards catch-up against reentrant publication and disposal", function()
        local baseline = stage(1, 1, 2)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueChange(5, 1, 1, 2, 8, { 1 }, initial))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        --- Attempts reentrant lifecycle operations before delegating the reset.
        --- @param self SyncByteReader Reader being reset.
        --- @param input string Input payload.
        --- @return boolean accepted Whether the reader accepted the payload.
        --- @return string? reason Reader failure.
        reader.reset = function(self, input)
            assert.same({ nil, "baseline_in_use" }, { baseline:getStore() })
            assert.same({ nil, "baseline_in_use" }, { baseline:step(self, 1) })
            assert.same({ false, "baseline_in_use" }, { baseline:dispose() })
            return Reader.reset(self, input)
        end
        assert.same({ "ready", 1 }, { baseline:step(reader, 1) })
        reader.reset = nil
        assert.is_table(baseline:getStore())
    end)

    --- Exposure revisions are checked against the installed entity at catch-up time.
    --- @return nil
    it("rejects a catch-up change for another exposure revision", function()
        local baseline = stage(1, 1, 2)
        local initial = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:enqueueChange(5, 1, 1, 3, 8, { 1 }, initial))
        assert.is_true(baseline:add(1, 1, 2, playerClass, "other", { 1 }, reader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ nil, "replica_exposure_mismatch" }, { baseline:step(reader, 1) })
        assert.same({ nil, "replica_exposure_mismatch" }, { baseline:getStore() })
    end)

    --- Catch-up storage is admitted before accepting any queued changes.
    --- @return nil
    it("reserves catch-up capacity before staging", function()
        local exact = Budget:new({
            limits = Limits:new({ items = 28, bytes = 7 }), maximumReservations = 6,
        })
        local baseline, reason = BaselineReceiver:tryNew({
            budget = exact, schema = schema, capacity = 1, worldEpoch = 5, tick = 7,
            expectedEntities = 1, maximumCatchupChanges = 1, maximumCatchupBytes = 1,
        })
        assert.is_nil(baseline)
        assert.equals("capacity_exhausted", reason)
        assert.equals(0, exact:getActiveReservations())
        assert.is_true(exact:dispose().ok)
    end)

    --- Retained payload bytes are independently admitted with the staging peak.
    --- @return nil
    it("requires the full catch-up byte budget at construction", function()
        local exact = Budget:new({
            limits = Limits:new({ items = 100, bytes = 6 }), maximumReservations = 6,
        })
        local baseline, reason = BaselineReceiver:tryNew({
            budget = exact, schema = schema, capacity = 1, worldEpoch = 5, tick = 7,
            expectedEntities = 1, maximumCatchupChanges = 1, maximumCatchupBytes = 1,
        })
        assert.is_nil(baseline)
        assert.equals("capacity_exhausted", reason)
        assert.equals(0, exact:getActiveReservations())
        assert.is_true(exact:dispose().ok)
    end)

    --- A malformed entity prevents publication of already staged values.
    --- @return nil
    it("fences an incomplete baseline after a malformed entity", function()
        local baseline = stage(2)
        local first = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, first))
        assert.same({ false, "truncated_input" },
            { baseline:add(2, 1, 1, playerClass, "other", { 1 }, reader, "\1") })
        assert.same({ nil, "truncated_input" }, { baseline:getStore() })
        assert.same({ false, "truncated_input" }, { baseline:finish() })
    end)

    --- Duplicate entity identities fail the entire staged baseline.
    --- @return nil
    it("rejects duplicate entity ids without publishing partial state", function()
        local baseline = stage(2)
        local bytes = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, bytes))
        assert.same({ false, "replica_already_exists" },
            { baseline:add(1, 2, 1, otherClass, "other", { 1 }, reader, bytes) })
        assert.same({ nil, "replica_already_exists" }, { baseline:getStore() })
    end)

    --- A decoder cannot retire the receiver while a record is in progress.
    --- @return nil
    it("fences reentrant publication and disposal during decoding", function()
        local baseline = stage(1)
        local bytes = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        --- Attempts reentrant lifecycle operations before delegating the reset.
        --- @param self SyncByteReader Reader being reset.
        --- @param input string Input payload.
        --- @return boolean accepted Whether the reader accepted the payload.
        --- @return string? reason Reader failure.
        reader.reset = function(self, input)
            assert.same({ false, "baseline_in_use" }, { baseline:finish() })
            assert.same({ nil, "baseline_in_use" }, { baseline:getStore() })
            assert.same({ false, "baseline_in_use" }, { baseline:dispose() })
            return Reader.reset(self, input)
        end
        assert.is_true(baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, bytes))
        reader.reset = nil
        assert.is_true(baseline:finish())
    end)

    --- Unexpected decoder exceptions release staged record accounting.
    --- @return nil
    it("fences and cleans up a decoder exception", function()
        local baseline = stage(1)
        --- Raises before decoding a fixture payload.
        --- @return boolean accepted Unreachable.
        reader.reset = function() error("fixture decoder failure") end
        assert.same({ false, "replica_decode_failed" },
            { baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, "\1") })
        reader.reset = nil
        assert.same({ nil, "replica_decode_failed" }, { baseline:getStore() })
        assert.is_true(baseline:dispose())
        receiver = nil
    end)

    --- A failed decode rollback remains reachable through the fenced receiver.
    --- @return nil
    it("retries cleanup when a staged replica cannot release its reservation", function()
        local baseline = stage(1)
        local internal = baseline._budget
        local release = internal._release
        --- Fails the decoder after injecting a reservation-release failure.
        --- @return boolean accepted Unreachable.
        reader.reset = function()
            --- Rejects a reservation release until the test restores it.
            --- @param _target SyncBudget Accounting owner.
            --- @param _id integer Reservation identity.
            --- @return SyncResult result Injected failure.
            internal._release = function(_target, _id) return Result.failure("injected_release_failure") end
            error("injected decoder failure")
        end
        assert.same({ false, "injected_release_failure" },
            { baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, "\1") })
        assert.same({ false, "injected_release_failure" }, { baseline:dispose() })
        internal._release = release
        reader.reset = nil
        assert.is_true(baseline:dispose())
        receiver = nil
    end)

    --- Cleanup callbacks cannot recursively retire the same receiver.
    --- @return nil
    it("guards cleanup against reentrant disposal", function()
        local baseline = stage(1)
        local release = budget._release
        local attempted = false
        --- Attempts reentrant cleanup before releasing a parent reservation.
        --- @param target SyncBudget Accounting owner.
        --- @param id integer Reservation identity.
        --- @return SyncResult result Reservation release result.
        budget._release = function(target, id)
            attempted = true
            assert.same({ false, "baseline_in_use" }, { baseline:dispose() })
            return release(target, id)
        end
        assert.is_true(baseline:dispose())
        budget._release = release
        assert.is_true(attempted)
        receiver = nil
    end)

    --- Unexpected release exceptions leave cleanup retryable.
    --- @return nil
    it("allows retrying cleanup after a release exception", function()
        local baseline = stage(1)
        local release = budget._release
        --- Raises before releasing a parent reservation.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Unreachable release result.
        budget._release = function(_target, _id) error("injected release exception") end
        assert.same({ false, "baseline_disposal_failed" }, { baseline:dispose() })
        budget._release = release
        assert.is_true(baseline:dispose())
        receiver = nil
    end)

    --- Client baselines never accept the server-only audience.
    --- @return nil
    it("rejects server-audience records", function()
        local baseline = stage(1)
        assert.same({ false, "invalid_baseline_audience" },
            { baseline:add(1, 1, 1, playerClass, "server", { 1, 2, 3 }, reader, "") })
        assert.same({ nil, "invalid_baseline_audience" }, { baseline:getStore() })
    end)

    --- Empty baselines are valid, but an extra record makes them fail.
    --- @return nil
    it("publishes an empty baseline without exposing one prematurely", function()
        local baseline = stage(0)
        assert.same({ nil, "baseline_pending" }, { baseline:getStore() })
        assert.is_true(baseline:finish())
        assert.is_table(baseline:getStore())
        assert.same({ false, "baseline_already_ready" },
            { baseline:add(1, 1, 1, otherClass, "other", { 1 }, reader, "") })
    end)

    --- Peak admission fails without retaining the schema or parent reservations.
    --- @return nil
    it("rejects insufficient peak capacity without leaking resources", function()
        local small = Budget:new({ limits = Limits:new({ items = 1, bytes = 65536 }) })
        local baseline, reason = BaselineReceiver:tryNew({
            budget = small, schema = schema, capacity = 4,
            worldEpoch = 5, tick = 7, expectedEntities = 2,
        })
        assert.is_nil(baseline)
        assert.equals("capacity_exhausted", reason)
        assert.equals(0, small:getUsage("items"))
        assert.equals(0, small:getActiveReservations())
        assert.is_true(small:dispose().ok)
    end)

    --- Decoded value bytes are admitted independently of item capacity.
    --- @return nil
    it("rejects insufficient decoded-value byte capacity", function()
        local small = Budget:new({ limits = Limits:new({ items = 1000, bytes = 0 }) })
        local baseline, reason = BaselineReceiver:tryNew({
            budget = small, schema = schema, capacity = 4,
            worldEpoch = 5, tick = 7, expectedEntities = 1,
        })
        assert.is_nil(baseline)
        assert.equals("capacity_exhausted", reason)
        assert.equals(0, small:getUsage("items"))
        assert.equals(0, small:getActiveReservations())
        assert.is_true(small:dispose().ok)
    end)

    --- Reservation handle limits are admitted before staging begins.
    --- @return nil
    it("rolls back when parent reservation handles are exhausted", function()
        local small = Budget:new({
            limits = Limits:new({ items = 1000, bytes = 1000 }), maximumReservations = 2,
        })
        local baseline, reason = BaselineReceiver:tryNew({
            budget = small, schema = schema, capacity = 4,
            worldEpoch = 5, tick = 7, expectedEntities = 1,
        })
        assert.is_nil(baseline)
        assert.equals("reservation_capacity", reason)
        assert.equals(0, small:getUsage("items"))
        assert.equals(0, small:getUsage("bytes"))
        assert.equals(0, small:getActiveReservations())
        assert.is_true(small:dispose().ok)
    end)

    --- The complete logical peak remains reserved through staging and publication.
    --- @return nil
    it("reserves the complete record and replacement-value budget up front", function()
        local exact = Budget:new({
            limits = Limits:new({ items = 51, bytes = 12 }), maximumReservations = 6,
        })
        receiver = assert(BaselineReceiver:tryNew({
            budget = exact, schema = schema, capacity = 4,
            worldEpoch = 5, tick = 7, expectedEntities = 2,
        }))
        assert.equals(51, exact:getUsage("items"))
        assert.equals(12, exact:getUsage("bytes"))
        assert.equals(4, exact:getActiveReservations())
        assert.equals("capacity_exhausted", exact:reserve({ items = 1 }).error)
        assert.equals("capacity_exhausted", exact:reserve({ bytes = 1 }).error)
        local first = assert(AttributeCodec.encode(player, { 1 }, "other", "initial", writer))
        local second = assert(AttributeCodec.encode(other, { 1 }, "other", "initial", writer))
        assert.is_true(receiver:add(1, 1, 1, playerClass, "other", { 1 }, reader, first))
        assert.is_true(receiver:add(2, 1, 1, otherClass, "other", { 1 }, reader, second))
        assert.is_true(receiver:finish())
        assert.equals(51, exact:getUsage("items"))
        assert.equals(12, exact:getUsage("bytes"))
        assert.is_true(receiver:dispose())
        receiver = nil
        assert.equals(0, exact:getActiveReservations())
        assert.equals(0, exact:getUsage("items"))
        assert.equals(0, exact:getUsage("bytes"))
        assert.is_true(exact:dispose().ok)
    end)
end)
