--- Exercises bounded, audience-filtered world dirty-change fan-out.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local World = require("statesync.world.World")
local PendingChanges = require("statesync.replication.PendingChanges")
local ReplicationFanout = require("statesync.replication.ReplicationFanout")

--- Registers focused fan-out lifecycle and scheduler cases.
--- @return nil
describe("ReplicationFanout", function()
    local budget, schema, world, entity, owner, other, fanout

    --- Creates two authorized recipient views of one entity.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 1,
            maximumFields = 5, maximumBytes = 4096, maximumOperations = 1, poolSize = 1 })
        local declaration = schema:entityClass("Player")
            :attribute("common", T.uint8)
            :attribute("privateValue", T.uint8, { audience = "owner" })
            :attribute("publicValue", T.uint8, { audience = "others" })
            :attribute("initial", T.uint8, { send = "initial" })
            :attribute("server", T.uint8, { audience = "server" })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "test", schema = schema, maximumEntities = 2 })
        entity = assert(world:spawn(declaration))
        owner = PendingChanges:new({ budget = budget, attributes = 5, packets = 2 })
        other = PendingChanges:new({ budget = budget, attributes = 5, packets = 2 })
        fanout = ReplicationFanout:new({ budget = budget, world = world, maximumViews = 2, workPerUpdate = 2 })
        assert.is_true(fanout:add(entity, owner, "owner"))
        assert.is_true(fanout:add(entity, other, "other"))
    end)

    --- Retires all borrowed and owned resources.
    --- @return nil
    after_each(function()
        assert.is_true(fanout:dispose())
        assert.is_true(owner:dispose())
        assert.is_true(other:dispose())
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Each recipient gets only eligible resolved slots, and public drains cannot steal them.
    --- @return nil
    it("fans changes out by audience without exposing initial or server attributes", function()
        for _, name in ipairs({ "common", "privateValue", "publicValue", "initial", "server" }) do
            assert.is_true(entity:set(name, 1))
        end
        assert.same({ nil, "world_dirty_consumer_in_use" }, { world:takeDirtyChanges() })
        assert.same({ nil, "world_dirty_consumer_in_use" }, { world:takeDirty() })
        assert.same({ false, "world_dirty_consumer_in_use" }, { world:dispose() })
        assert.same({ "pending", 1 }, { fanout:step(1) })
        assert.same({ false, "replication_fanout_in_use" }, { fanout:dispose() })
        assert.same({ "ready", 9 }, { fanout:step(32) })
        assert.same({ 1, 2 }, owner:pending())
        assert.same({ 1, 3 }, other:pending())
    end)

    --- New writes during a partially processed snapshot remain available for the next pass.
    --- @return nil
    it("retains concurrent changes and resumes failed marking at the same slot", function()
        assert.is_true(entity:set("common", 1))
        local mark = PendingChanges.mark
        PendingChanges.mark = function() error("injected_mark_failure") end
        local state, reason = fanout:step(1)
        PendingChanges.mark = mark
        assert.same({ nil, "replication_fanout_mark_exception" }, { state, reason })
        owner._versions[1] = Limits.bootstrap():get("sequenceValue")
        assert.same({ nil, "attribute_revision_exhausted" }, { fanout:step(1) })
        assert.is_true(entity:set("common", 2))
        owner._versions[1] = 0
        assert.same({ "ready", 10 }, { fanout:step(32) })
        assert.equals(1, owner._versions[1])
        assert.equals(1, other._versions[1])
        assert.same({ "ready", 10 }, { fanout:step(32) })
        assert.equals(2, owner._versions[1])
        assert.equals(2, other._versions[1])
    end)

    --- Claims are exclusive and cleanup preserves changes that have not yet been captured.
    --- @return nil
    it("releases exclusive ownership without discarding uncaptured changes", function()
        local ok = pcall(ReplicationFanout.new, ReplicationFanout, {
            budget = budget, world = world, maximumViews = 1,
        })
        assert.is_false(ok)
        assert.is_true(entity:set("common", 3))
        assert.is_true(fanout:dispose())
        assert.same({ [entity.id] = { common = true } }, world:takeDirtyChanges())
    end)

    --- A tracker cannot carry changes from unrelated worlds or outlive its registration.
    --- @return nil
    it("claims each tracker across fan-outs and releases it on removal", function()
        local secondWorld = World:new({ budget = budget, name = "other", schema = schema, maximumEntities = 1 })
        local secondEntity = assert(secondWorld:spawn(schema:getEntityClass("Player")))
        local second = ReplicationFanout:new({ budget = budget, world = secondWorld, maximumViews = 1 })
        assert.same({ false, "pending_changes_fanout_in_use" }, { second:add(secondEntity, owner, "other") })
        assert.same({ false, "pending_changes_fanout_in_use" }, { owner:dispose() })
        assert.is_true(fanout:remove(owner))
        assert.is_true(second:add(secondEntity, owner, "other"))
        assert.is_true(second:dispose())
        assert.is_true(secondWorld:dispose())
    end)

    --- The world scheduler advances bounded fan-out after simulation.
    --- @return nil
    it("advances in bounded post-simulation steps when registered", function()
        local registration = world:addSystem(fanout)
        assert.is_true(registration.ok)
        assert.is_true(entity:set("publicValue", 1))
        for _ = 1, 5 do assert.is_true(world:update(1 / 30)) end
        assert.same({}, owner:pending())
        assert.same({ 3 }, other:pending())
        assert.is_true(world:removeSystem(registration.value).ok)
        assert.is_true(world:update(1 / 30))
    end)

    --- Scheduler errors retain their reason and the exact slot for retry.
    --- @return nil
    it("reports a failed scheduler mark and resumes after the tracker recovers", function()
        local registration = world:addSystem(fanout)
        assert.is_true(registration.ok)
        assert.is_true(entity:set("common", 1))
        owner._versions[1] = Limits.bootstrap():get("sequenceValue")
        assert.same({ false, "world_system_failed" }, { world:update(1 / 30) })
        assert.equals("attribute_revision_exhausted", fanout:getFailure())
        owner._versions[1] = 0
        for _ = 1, 5 do assert.is_true(world:update(1 / 30)) end
        assert.is_nil(fanout:getFailure())
        assert.same({ 1 }, owner:pending())
        assert.same({ 1 }, other:pending())
        assert.is_true(world:removeSystem(registration.value).ok)
        assert.is_true(world:update(1 / 30))
    end)
end)
