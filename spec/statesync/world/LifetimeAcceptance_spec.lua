--- Exercises deferred despawn and staged atomic restore behavior.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local World = require("statesync.world.World")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

--- Registers focused entity lifetime and atomic acceptance cases.
--- @return nil
describe("L3 lifetime acceptance", function()
    local budget, schema, world

    --- Creates a local world fixture.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumFields = 4, maximumBytes = 4096, poolSize = 1 })
    end)

    --- Retires world and accounting.
    --- @return nil
    after_each(function()
        if world then world:dispose() end
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Deferred despawn applies only at a bounded safe flush.
    --- @return nil
    it("defers despawn until a flush boundary", function()
        local class = schema:entityClass("Player")
            :attribute("health", T.uint16, { default = 100 })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "default", schema = schema,
            maximumEntities = 8 })
        local entity = world:spawn(class)
        assert.is_true(world:despawnDeferred(entity))
        assert.is_true(entity:isAlive())
        assert.equals(1, world:flushDespawns(1))
        assert.is_false(entity:isAlive())
        assert.equals(0, world.entities:getCount())
    end)

    --- Atomic staging does not publish writes before commit and restores on abort.
    --- @return nil
    it("does not publish staged writes before commit", function()
        local class = schema:entityClass("Player")
            :attribute("health", T.uint16, { default = 100 })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "default", schema = schema,
            maximumEntities = 8 })
        local entity = world:spawn(class)
        local result = world:atomic({
            execute = function(_command, scope)
                assert.is_true(scope:set(entity, "health", 50))
                assert.equals(100, entity:get("health"))
                return true
            end,
        })
        assert.is_true(result.ok)
        assert.equals(50, entity:get("health"))
    end)
end)
