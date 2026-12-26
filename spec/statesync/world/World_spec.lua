--- Exercises bounded local world entities, systems and operation routing.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Class = require("statesync.core.Class")
local Behaviour = require("statesync.world.Behaviour")
local System = require("statesync.world.System")
local World = require("statesync.world.World")
local Schema = require("statesync.schema.Schema")
local Result = require("statesync.core.Result")
local T = require("statesync.codec.WireTypes")

--- Registers focused local world lifecycle cases.
--- @return nil
describe("World", function()
    local budget, schema, world

    --- Creates one frozen schema and local world.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumFields = 4, maximumBytes = 4096, maximumOperations = 4,
            poolSize = 1 })
        schema:entityClass("Player")
            :attribute("health", T.uint16, { default = 100 })
            :attribute("name", T.uint8)
            :operation("heal"):runsOn("server"):from("controller"):param("amount", T.uint16)
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "default", schema = schema,
            maximumEntities = 8 })
    end)

    --- Retires local owners.
    --- @return nil
    after_each(function()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- A failed child admission releases every earlier world reservation.
    --- @return nil
    it("rolls back partial world construction on capacity failure", function()
        local limited = Budget:new({ limits = Limits:new({ items = 3 }) })
        local bindings = schema._bindingCount
        local ok, failure = pcall(World.new, World, {
            budget = limited, name = "limited", schema = schema, maximumEntities = 1,
        })
        assert.is_false(ok)
        assert.matches("operation_router_capacity_unavailable", failure, 1, true)
        assert.equals(bindings, schema._bindingCount)
        assert.equals(0, limited:getActiveReservations())
        assert.is_true(limited:dispose().ok)
    end)

    --- A failed rollback returns the fenced owner until its reservations can be retired.
    --- @return nil
    it("exposes a partial world for retry when rollback cannot release a reservation", function()
        local limited = Budget:new({ limits = Limits:new({ items = 3 }) })
        local bindings = schema._bindingCount
        local release = limited._release
        --- Rejects a reservation release to exercise rollback failure.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        limited._release = function(_target, _id) return Result.failure("injected_release_failure") end
        local ok, partial = pcall(World.new, World, {
            budget = limited, name = "limited", schema = schema, maximumEntities = 1,
        })
        limited._release = release
        assert.is_false(ok)
        assert.is_true(Class.isInstance(partial, World))
        assert.is_true(partial._closed)
        assert.equals(bindings + 1, schema._bindingCount)
        assert.is_true(partial:dispose())
        assert.equals(bindings, schema._bindingCount)
        assert.equals(0, limited:getActiveReservations())
        assert.is_true(limited:dispose().ok)
    end)

    --- Spawned entities expose defaults and checked attribute writes.
    --- @return nil
    it("spawns typed entities and marks validated changes", function()
        local entityClass = schema:getEntityClass("Player")
        local entity = assert(world:spawn(entityClass, { name = 7 }))
        assert.equals(1, entity.id)
        assert.equals(100, entity:get("health"))
        assert.equals(7, entity:get("name"))
        assert.is_true(entity:set("health", 75))
        assert.equals(75, entity:get("health"))
        assert.same({ false, "invalid_entity_attribute" }, { entity:set("health", -1) })
        assert.same({ 1 }, world:takeDirty())
        assert.same({}, world:takeDirty())
        assert.is_true(world:despawn(entity))
        assert.same({ false, "entity_dead" }, { entity:set("health", 20) })
        assert.equals(0, world.entities:getCount())
    end)

    --- World entities must use live declarations from the world's retained schema.
    --- @return nil
    it("retains its schema and refuses entity classes from another schema", function()
        assert.has_error(function() schema:dispose() end, "schema_binding_in_use")
        local foreign = Schema:new({ budget = budget, maximumEntityClasses = 1,
            maximumFields = 1, maximumBytes = 512, poolSize = 1 })
        local declaration = foreign:entityClass("Foreign"):attribute("value", T.uint8)
        assert.is_true(foreign:freeze())
        assert.same({ nil, "entity_class_wrong_schema" }, { world:spawn(declaration) })
        assert.equals(0, world.entities:getCount())
        assert.equals(1, assert(world:spawn(schema:getEntityClass("Player"))).id)
        foreign:dispose()
    end)

    --- Despawning during snapshot iteration does not invalidate the snapshot.
    --- @return nil
    it("supports safe snapshot iteration and dead handles", function()
        local entityClass = schema:getEntityClass("Player")
        local first = world:spawn(entityClass)
        local second = world:spawn(entityClass)
        local snapshot = world.entities:entities()
        assert.equals(2, #snapshot)
        assert.is_true(world:despawn(first))
        assert.equals(1, world.entities:getCount())
        assert.is_true(second:isAlive())
        assert.is_false(first:isAlive())
    end)

    --- Dirty attribute records remain available after world updates until drained.
    --- @return nil
    it("retains and coalesces changed attributes across world updates", function()
        local player = assert(world:spawn(schema:getEntityClass("Player")))
        assert.is_true(player:set("health", 90))
        assert.is_true(world:update(1 / 30))
        assert.is_true(player:set("name", 4))
        assert.is_true(world:update(1 / 30))
        assert.same({ [player.id] = { health = true, name = true } }, world:takeDirtyChanges())
        assert.same({}, world:takeDirtyChanges())
        assert.same({}, world:takeDirty())
    end)

    --- Deferred despawn must not discard other entities' undrained changes.
    --- @return nil
    it("preserves unrelated changes when a deferred despawn is flushed", function()
        local entityClass = schema:getEntityClass("Player")
        local first = assert(world:spawn(entityClass))
        local second = assert(world:spawn(entityClass))
        assert.is_true(first:set("health", 80))
        assert.is_true(second:set("health", 70))
        assert.is_true(world:despawnDeferred(first))
        assert.equals(1, world:flushDespawns(1))
        assert.same({ [second.id] = { health = true } }, world:takeDirtyChanges())
    end)

    --- Direct store retirement also drops the retired entity's pending changes.
    --- @return nil
    it("forgets changes when entities retire through the store", function()
        local entity = assert(world:spawn(schema:getEntityClass("Player")))
        assert.is_true(entity:set("health", 50))
        assert.is_true(world.entities:despawn(entity))
        assert.same({}, world:takeDirtyChanges())
    end)

    --- Draining replication changes must not suppress behaviour notifications.
    --- @return nil
    it("keeps behaviour notifications independent of dirty drains", function()
        assert.is_true(world:dispose())
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumFields = 4, maximumBytes = 4096, maximumOperations = 4, poolSize = 1 })
        local calls = 0
        --- @class SyncDirtyBehaviour:SyncBehaviour
        local Probe = Class.define("DirtyBehaviour", Behaviour)
        --- Changes the observed value once while a notification is dispatched.
        --- @param changes table<string, boolean> Changed attributes.
        --- @return nil
        function Probe:onStateChanged(changes)
            if changes.health then
                calls = calls + 1
                if calls == 1 then self.context.entity:set("health", 80) end
            end
        end
        local entityClass = schema:entityClass("Player")
            :attribute("health", T.uint16, { default = 100 })
            :behaviour("observer", Probe, { role = "authority", observes = { "health" } })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "default", schema = schema, maximumEntities = 8 })
        local entity = assert(world:spawn(entityClass))
        assert.is_true(entity:set("health", 90))
        assert.same({ [entity.id] = { health = true } }, world:takeDirtyChanges())
        assert.is_true(world:update(1 / 30))
        assert.equals(1, calls)
        assert.same({ [entity.id] = { health = true } }, world:takeDirtyChanges())
        assert.is_true(world:update(1 / 30))
        assert.equals(2, calls)
    end)

    --- A system exception is isolated and does not escape the world update.
    --- @return nil
    it("isolates world-system exceptions", function()
        local Bad = Class.define("BadWorldSystem", System)
        --- Creates a throwing system.
        --- @return table system Fixture instance.
        function Bad:new()
            return setmetatable({}, self)
        end
        --- Raises the fixture exception.
        --- @param _self table Unused receiver.
        --- @param _world SyncWorld Unused world.
        --- @param _dt number Unused delta.
        --- @return nil
        function Bad.update(_self, _world, _dt)
            error("bad system")
        end
        world:dispose()
        world = World:new({ budget = budget, name = "bad", schema = schema,
            maximumEntities = 8, systems = { Bad:new() } })
        assert.same({ false, "world_system_exception" }, { world:update(1 / 30) })
    end)
end)
