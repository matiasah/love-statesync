--- Exercises per-session view identities and ordered lifecycle acknowledgement.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local EntityViews = require("statesync.replication.EntityViews")
local ReliableSender = require("statesync.connection.ReliableSender")

--- Registers bounded view lifecycle cases.
--- @return nil
describe("EntityViews", function()
    local budget, schema, world, first, second, views

    --- Creates two entities and a single reusable network ID.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 10000, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumFields = 1,
            maximumEntityClasses = 1, maximumBytes = 512 })
        local marker = schema:entityClass("Marker")
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, schema = schema, name = "test", maximumEntities = 2 })
        first, second = assert(world:spawn(marker)), assert(world:spawn(marker))
        views = EntityViews:new({ budget = budget, capacity = 1, generationMaximum = 2,
            exposureMaximum = 3, orderedMaximum = 7 })
    end)

    --- Retires all test owners after fencing any remaining views.
    --- @return nil
    after_each(function()
        if not views._closed then assert.is_true(views:abandon()) end
        assert.is_true(views:dispose())
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Leaving while spawning must retain the ID until the later despawn is acknowledged.
    --- @return nil
    it("orders despawn after spawn and delays ID reuse until contiguous acknowledgement", function()
        assert.same({ 1, 1 }, { views:reserve(first, 1) })
        assert.is_true(views:queueSpawn(1, 1, 2))
        assert.is_true(views:leave(1, 1))
        assert.same({ "despawning" }, { views:acknowledge(1, 1, 3) })
        assert.same({ false, "invalid_entity_view_message" }, { views:queueDespawn(1, 1, 2) })
        assert.is_true(views:queueDespawn(1, 1, 4))
        assert.same({ nil, "entity_views_full_or_exhausted" }, { views:reserve(second, 1) })
        assert.same({ "despawning" }, { views:acknowledge(1, 1, 4) })
        assert.same({ "retired" }, { views:acknowledge(1, 1, 5) })
        assert.same({ 1, 2 }, { views:reserve(second, 2) })
        assert.same({ nil, "entity_view_not_found" }, { views:get(1, 1) })
        assert.same({ false, "invalid_entity_view_message" }, { views:queueSpawn(1, 2, 4) })
        assert.is_true(views:queueSpawn(1, 2, 5))
        assert.same({ nil, "invalid_entity_view_horizon" }, { views:acknowledge(1, 2, 4) })
        assert.same({ "spawning" }, { views:acknowledge(1, 2, 5) })
        assert.same({ "alive" }, { views:acknowledge(1, 2, 6) })
        assert.same({ "alive", second, 2 }, { views:get(1, 2) })
    end)

    --- Unissued assignments can be canceled, but generations never wrap.
    --- @return nil
    it("cancels only unissued views and retires an exhausted generation", function()
        assert.same({ 1, 1 }, { views:reserve(first, 1) })
        assert.same({ nil, "entity_view_already_tracked" }, { views:reserve(first, 1) })
        assert.is_true(views:cancelUnissued(1, 1))
        assert.same({ 1, 2 }, { views:reserve(second, 1) })
        assert.is_true(views:queueSpawn(1, 2, 0))
        assert.same({ false, "invalid_entity_view_transition" }, { views:cancelUnissued(1, 2) })
        assert.same({ false, "entity_views_in_use" }, { views:dispose() })
        assert.is_true(views:leave(1, 2))
        assert.is_true(views:queueDespawn(1, 2, 1))
        assert.same({ "retired" }, { views:acknowledge(1, 2, 2) })
        assert.same({ 0, 0 }, { views:getCounts() })
        assert.same({ nil, "entity_views_full_or_exhausted" }, { views:reserve(first, 1) })
    end)

    --- Destruction does not discard an outstanding reliable lifecycle.
    --- @return nil
    it("retains a destroyed entity until its ordered despawn is acknowledged", function()
        assert.same({ 1, 1 }, { views:reserve(first, 3) })
        assert.is_true(views:queueSpawn(1, 1, 0))
        assert.same({ "alive" }, { views:acknowledge(1, 1, 1) })
        assert.is_true(world:despawn(first))
        assert.is_true(views:leave(1, 1))
        assert.is_true(views:queueDespawn(1, 1, 1))
        assert.same({ "despawning", first, 3 }, { views:get(1, 1) })
        assert.same({ "retired" }, { views:acknowledge(1, 1, 2) })
        assert.same({ nil, "invalid_entity_view" }, { views:reserve(first, 1) })
    end)

    --- A later acknowledged despawn cannot bypass an unacknowledged spawn.
    --- @return nil
    it("uses the reliable sender's contiguous horizon under reordered acknowledgements", function()
        local sender = ReliableSender:new({ budget = budget, capacity = 2, maximumBytes = 16,
            maximumSequence = 7, maximumRetries = 2 })
        assert.same({ 1, 1 }, { views:reserve(first, 1) })
        local spawn = assert(sender:enqueue("spawn", 0, 10))
        assert.is_true(views:queueSpawn(1, 1, spawn))
        assert.is_true(views:leave(1, 1))
        local despawn = assert(sender:enqueue("despawn", 0, 10))
        assert.is_true(views:queueDespawn(1, 1, despawn))
        assert.equals("spawn", sender:prepare(spawn, 0, 1))
        assert.is_true(sender:commit(spawn))
        assert.equals("despawn", sender:prepare(despawn, 0, 1))
        assert.is_true(sender:commit(despawn))
        assert.is_true(sender:acknowledge(despawn))
        assert.same({ "despawning" }, { views:acknowledge(1, 1, sender:getStatus()) })
        assert.same({ nil, "entity_views_full_or_exhausted" }, { views:reserve(second, 1) })
        assert.is_true(sender:acknowledge(spawn))
        assert.same({ "retired" }, { views:acknowledge(1, 1, sender:getStatus()) })
        assert.is_true(sender:dispose())
    end)

    --- A baseline uses its own application acknowledgement, not the entity-stream horizon.
    --- @return nil
    it("activates a confirmed baseline before scheduling its entity-stream despawn", function()
        assert.same({ 1, 1 }, { views:reserve(first, 1) })
        assert.same({ false, "invalid_entity_view_transition" }, { views:leave(1, 1) })
        assert.is_true(views:activateBaseline(1, 1))
        assert.same({ false, "invalid_entity_view_transition" }, { views:activateBaseline(1, 1) })
        assert.same({ false, "invalid_entity_view_transition" }, { views:cancelUnissued(1, 1) })
        assert.is_true(views:leave(1, 1))
        assert.is_true(views:queueDespawn(1, 1, 0))
        assert.same({ "despawning" }, { views:acknowledge(1, 1, 0) })
        assert.same({ "retired" }, { views:acknowledge(1, 1, 1) })
    end)

    --- Constructor initialization failures preserve ownership if rollback cannot complete.
    --- @return nil
    it("retains a fenced constructor on rollback failure", function()
        local initialize, release = EntityViews._initialize, budget._release
        --- Simulates interrupted initialization.
        --- @return nil
        EntityViews._initialize = function() error("test_initialization_failed") end
        --- Simulates a retryable accounting failure.
        --- @return SyncResult result Failed release.
        budget._release = function() return Result.failure("test_release_failed") end
        local called, owner = pcall(EntityViews.new, EntityViews, { budget = budget, capacity = 1,
            generationMaximum = 1, exposureMaximum = 1, orderedMaximum = 1 })
        EntityViews._initialize, budget._release = initialize, release
        assert.is_false(called)
        assert.is_table(owner)
        assert.is_true(owner:dispose())
    end)

    --- A failed accounting release leaves fenced metadata available for retry.
    --- @return nil
    it("retries retirement accounting failures", function()
        assert.is_true(views:abandon())
        local release = budget._release
        --- Simulates a retryable accounting failure.
        --- @return SyncResult result Failed release.
        budget._release = function() return Result.failure("test_release_failed") end
        local disposed, reason = views:dispose()
        budget._release = release
        assert.same({ false, "test_release_failed" }, { disposed, reason })
        assert.is_true(views:dispose())
    end)
end)
