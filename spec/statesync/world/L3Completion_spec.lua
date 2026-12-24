--- Exercises systems, behaviours, control, atomic scopes and typed event runtime.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Class = require("statesync.core.Class")
local System = require("statesync.world.System")
local World = require("statesync.world.World")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local Behaviour = require("statesync.world.Behaviour")
local EventHub = require("statesync.event.EventHub")
local EventListener = require("statesync.event.EventListener")
local Peer = require("statesync.session.Peer")
local ControlRegistry = require("statesync.world.ControlRegistry")

--- Registers the remaining L3 acceptance cases.
--- @return nil
describe("L3 completion", function()
    local budget, schema, world

    --- Creates a frozen world fixture.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 4,
            maximumFields = 8, maximumBytes = 8192, maximumOperations = 8, poolSize = 1 })
        schema:entityClass("Base")
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "default", schema = schema,
            maximumEntities = 16 })
    end)

    --- Retires fixture owners.
    --- @return nil
    after_each(function()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- World systems run explicit phases and removal is generation-fenced.
    --- @return nil
    it("runs phased world systems and removes exact handles", function()
        local Seen = Class.define("SeenSystem", System)
        Seen.phase = "postSimulate"
        --- Creates the fixture system.
        --- @return table system Fixture instance.
        function Seen:new()
            return setmetatable({ seen = 0 }, self)
        end
        function Seen:update(_world, _dt)
            self.seen = self.seen + 1
        end
        local system = Seen:new()
        local handle = world:addSystem(system).value
        assert.is_true(world:update(1 / 30))
        assert.equals(1, system.seen)
        assert.is_true(world:removeSystem(handle).ok)
        assert.is_true(world:update(1 / 30))
        assert.equals(1, system.seen)
    end)

    --- Failed atomic commands leave all staged writes unchanged.
    --- @return nil
    it("rolls back failed atomic mutations", function()
        world:dispose()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumFields = 4, maximumBytes = 4096, maximumOperations = 4, poolSize = 1 })
        local entityClass = schema:entityClass("Player")
            :attribute("health", T.uint16, { default = 100 })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "default", schema = schema,
            maximumEntities = 16 })
        local entity = world:spawn(entityClass)
        local command = {
            execute = function(_command, scope)
                assert.is_true(scope:set(entity, "health", 50))
                return false
            end,
        }
        assert.is_false(world:atomic(command).ok)
        assert.equals(100, entity:get("health"))
    end)

    --- Authority behaviours activate and provide no per-entity update loop.
    --- @return nil
    it("activates authority behaviours only through entity lifecycle", function()
        world:dispose()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumFields = 4, maximumBytes = 4096, maximumOperations = 4, poolSize = 1 })
        local Door = Class.define("DoorBehaviour", Behaviour)
        Door.requiredComponents = {}
        Door.version = "1"
        function Door:onActivate(context)
            self.context = context
            self._active = true
            return require("statesync.core.Result").success(true)
        end
        local class = schema:entityClass("Door"):behaviour("interaction", Door, {
            role = "authority",
            config = { allowLockedOpening = false },
        })
        assert.is_true(schema:freeze())
        world:dispose()
        world = World:new({ budget = budget, name = "default", schema = schema,
            maximumEntities = 16 })
        local entity, entityReason = world:spawn(class)
        assert.is_true(entity ~= nil, entityReason)
        local behaviour = entity:getBehaviour("interaction")
        assert.is_table(behaviour)
        assert.is_true(behaviour:isActive())
        assert.is_true(world:despawn(entity))
        assert.same({ nil, "entity_gone" }, { entity:getBehaviour("interaction") })
    end)

    --- Control grants are entity/world scoped and revision-fenced.
    --- @return nil
    it("grants and revokes server-authorized entity control", function()
        world:dispose()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumFields = 4, maximumBytes = 4096, maximumOperations = 4, poolSize = 1 })
        local class = schema:entityClass("Player")
            :attribute("health", T.uint16, { default = 100 })
        class:operation("heal"):runsOn("server"):from("controller"):param("amount", T.uint16)
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "default", schema = schema,
            maximumEntities = 16 })
        local peer = Peer:new({ id = 1, world = world })
        local entity, entityReason = world:spawn(class)
        assert.is_true(entity ~= nil, entityReason)
        assert.is_true(peer.world == world)
        assert.is_true(entity.world == world)
        local controls = ControlRegistry:new({ budget = budget, maximumGrants = 8 })
        local granted = controls:grant(peer, entity, {
            operations = { "heal" },
            attributes = { "health" },
        })
        assert.same({ true, nil }, { granted.ok, granted.error })
        local grant = granted.value
        assert.is_true(grant:allowsOperation("heal"))
        assert.is_true(grant:allowsAttribute("health"))
        assert.is_true(controls:revoke(peer, entity).ok)
        assert.is_false(grant:allowsOperation("heal"))
        assert.is_true(controls:dispose())
    end)

    --- Typed event publishing dispatches only after a bounded update.
    --- @return nil
    it("queues and isolates typed-event listeners", function()
        local hub = EventHub:new({ budget = budget, maximumListeners = 8,
            maximumQueued = 16 })
        local CountListener = Class.define("CountListener", EventListener)
        function CountListener:new()
            local listener = EventListener.new(self, {})
            listener.count = 0
            return listener
        end
        function CountListener:onEvent(_occurrence)
            self.count = self.count + 1
        end
        local listener = CountListener:new()
        local subscribed = hub:subscribe("Chat", listener)
        assert.same({ true, nil }, { subscribed.ok, subscribed.error })
        local published = hub:publish("Chat", { text = "hello" })
        assert.same({ true }, { published.ok })
        assert.equals(0, listener.count)
        assert.equals(1, hub:update(1))
        assert.equals(1, listener.count)
        assert.same({ true, nil }, { hub:dispose() })
    end)
end)
