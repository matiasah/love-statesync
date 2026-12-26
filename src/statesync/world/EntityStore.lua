--- Stores bounded live entity instances and supports safe snapshot iteration.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteReader = require("statesync.codec.ByteReader")
local EntityClass = require("statesync.schema.EntityClass")
local Entity = require("statesync.world.Entity")

--- @class SyncEntityStoreOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field world SyncWorld Owning world.
--- @field maximumEntities integer Maximum live entities.

--- @class SyncEntityStore
--- @field private _budget SyncBudget Borrowed accounting scope.
--- @field private _reservation SyncReservation? Owned item accounting.
--- @field private _world SyncWorld Owning world.
--- @field private _entities table<integer, SyncEntity|false> Dense live entity slots.
--- @field private _maximum integer Maximum live entities.
--- @field private _count integer Live entity count.
--- @field private _nextId integer Next never-reused local identity.
--- @field private _closed boolean Whether spawning has been fenced.
--- @field private _disposing boolean Whether disposal is already active.
--- @field private _pendingDespawn table<integer, SyncEntity> Deferred despawn handles.
--- @diagnostic disable-next-line: assign-type-mismatch
local EntityStore = Class.define("SyncEntityStore")

--- Constructs a bounded live-entity store.
--- @param options SyncEntityStoreOptions Store limits and owner.
--- @return SyncEntityStore store Open entity store.
function EntityStore:new(options)
    assert(self == EntityStore, "invalid_entity_store_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_entity_store_options")
    for key in next, options do
        assert(key == "budget" or key == "world" or key == "maximumEntities", "invalid_entity_store_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_entity_store_budget")
    assert(type(options.maximumEntities) == "number" and options.maximumEntities >= 1
        and options.maximumEntities <= Limits.bootstrap():get("poolItems")
        and options.maximumEntities % 1 == 0, "invalid_entity_store_capacity")
    local owner = setmetatable({
        _budget = options.budget,
        _world = options.world,
        _entities = {},
        _maximum = options.maximumEntities,
        _count = 0,
        _nextId = 1,
        _closed = false,
        _disposing = false,
        _pendingDespawn = {},
    }, EntityStore)
    for index = 1, options.maximumEntities do owner._entities[index] = false end
    local admitted = Budget.reserve(options.budget, { items = options.maximumEntities })
    assert(admitted.ok, "entity_store_capacity_unavailable")
    owner._reservation = admitted.value
    return owner
end

--- Finds an empty slot for a new entity.
--- @return integer? index Slot index.
--- @return string? reason Capacity refusal.
function EntityStore:_slot()
    if self._closed then return nil, "entity_store_closed" end
    if self._count >= self._maximum then return nil, "entity_capacity" end
    for index = 1, self._maximum do
        if not self._entities[index] then return index end
    end
    return nil, "entity_capacity"
end

--- Decodes an explicit canonical default or supplies a validated primitive zero.
--- @param _self SyncEntityStore Unused receiver.
--- @param wireType SyncWireType Qualified attribute type.
--- @param defaultBytes string|false Canonical default bytes.
--- @param temporary SyncBudget Scratch budget for a temporary reader.
--- @return any? value Initial value.
--- @return string? reason Stable default error.
function EntityStore._default(_self, wireType, defaultBytes, temporary)
    if defaultBytes then
        local reader = ByteReader:new({ budget = temporary, maximumBytes = math.max(1, #defaultBytes),
            integer64 = wireType:getInteger64Requirement() })
        if not reader:reset(defaultBytes) then
            local resetReason = reader:getError()
            reader:dispose()
            return nil, resetReason
        end
        local value = wireType:read(reader)
        local ok = reader:ok()
        reader:dispose()
        if not ok then return nil, "invalid_entity_default" end
        return value
    end
    if wireType:validate(false) then return false end
    if wireType:validate(0) then return 0 end
    if wireType:validate("") then return "" end
    if wireType:validate(nil) then return nil end
    return nil, "entity_default_unavailable"
end

--- Spawns one entity with resolved authority defaults.
--- @param entityClass SyncEntityClass Frozen schema entity declaration.
--- @param values table<string, any>? Explicit initial values.
--- @param owner any? Optional authority owner.
--- @return SyncEntity? entity Spawned live entity.
--- @return string? reason Validation or capacity reason.
function EntityStore:spawn(entityClass, values, owner)
    if self._closed then return nil, "entity_store_closed" end
    if not Class.isInstance(entityClass, EntityClass) or not entityClass._resolved then
        return nil, "entity_class_not_frozen"
    end
    if entityClass._schema ~= self._world.schema then return nil, "entity_class_wrong_schema" end
    if values == nil then values = {} end
    if type(values) ~= "table" or getmetatable(values) ~= nil then return nil, "invalid_entity_values" end
    local resolved, initial = entityClass._resolved, {}
    local scratch = Budget:new({ limits = Limits:new({ items = 2,
        bytes = Limits.bootstrap():get("codecBufferBytes") + 8 }) })
    for index = 1, resolved.count do
        local name, wireType, _, _, defaultBytes = entityClass:getResolvedAttribute(index)
        local value = values[name]
        if value == nil then
            local defaultReason
            value, defaultReason = self:_default(wireType, defaultBytes or false, scratch)
            if defaultReason then
                scratch:dispose()
                return nil, defaultReason
            end
        end
        if not wireType:measure(value, 0) then
            scratch:dispose()
            return nil, "invalid_entity_attribute"
        end
        initial[name] = value
    end
    scratch:dispose()
    local slot, reason = self:_slot()
    if not slot then return nil, reason end
    local id = self._nextId
    if id > Limits.bootstrap():get("sequenceValue") then return nil, "entity_id_exhausted" end
    local entity = Entity:new({ id = id, world = self._world, entityClass = entityClass,
        owner = owner, values = initial })
    self._nextId, self._count = id + 1, self._count + 1
    self._entities[slot] = entity
    return entity
end

--- Despawns one live entity without invalidating unrelated slots.
--- @param entity SyncEntity Live entity handle.
--- @return boolean despawned Whether the entity was retired.
--- @return string? reason Unknown or already dead reason.
function EntityStore:despawn(entity)
    if self._closed then return false, "entity_store_closed" end
    if not Class.isInstance(entity, Entity) or not entity:isAlive() then return false, "entity_dead" end
    for index = 1, self._maximum do
        if self._entities[index] == entity then
            if entity._valueReservation then
                local called, released = pcall(entity._valueReservation.release, entity._valueReservation)
                if not called or type(released) ~= "table" or not released.ok then
                    return false, "entity_value_release_failed"
                end
            end
            self._world:_beforeSnapshotMutation(entity)
            self._entities[index] = false
            self._count = self._count - 1
            entity:_retire()
            entity._valueReservation, entity._valuesOwned = nil, false
            self._world:_forgetDirty(entity)
            return true
        end
    end
    return false, "entity_dead"
end

--- Queues deferred despawn for a later safe iteration boundary.
--- @param entity SyncEntity Live entity handle.
--- @return boolean queued Whether the deferred action was admitted.
--- @return string? reason Stable refusal.
function EntityStore:despawnDeferred(entity)
    if self._closed then return false, "entity_store_closed" end
    if not Class.isInstance(entity, Entity) or not entity:isAlive() then
        return false, "entity_dead"
    end
    for index = 1, #self._pendingDespawn do
        if self._pendingDespawn[index] == entity then
            return false, "despawn_already_pending"
        end
    end
    if #self._pendingDespawn >= self._maximum then
        return false, "despawn_queue_full"
    end
    self._pendingDespawn[#self._pendingDespawn + 1] = entity
    return true
end

--- Applies one bounded batch of deferred despawns.
--- @param maximum integer Maximum despawns to apply.
--- @return integer applied Number of entities removed.
--- @return string? reason Stable work refusal.
function EntityStore:flushDespawns(maximum)
    if self._closed then return 0, "entity_store_closed" end
    if type(maximum) ~= "number" or maximum < 1 or maximum > 256
        or maximum % 1 ~= 0 then return 0, "invalid_despawn_work" end
    local applied = 0
    while applied < maximum and #self._pendingDespawn > 0 do
        local entity = table.remove(self._pendingDespawn, 1)
        if entity:isAlive() then
            local despawned, reason = self:despawn(entity)
            if not despawned then
                table.insert(self._pendingDespawn, 1, entity)
                return applied, reason
            end
            applied = applied + 1
        end
    end
    return applied
end

--- Gets a live entity by local identifier.
--- @param id integer Entity identifier.
--- @return SyncEntity? entity Live entity.
--- @return string? reason Unknown entity reason.
function EntityStore:get(id)
    if type(id) ~= "number" or id < 1 or id % 1 ~= 0 then return nil, "invalid_entity_id" end
    for index = 1, self._maximum do
        local entity = self._entities[index]
        if entity and entity.id == id and entity:isAlive() then return entity end
    end
    return nil, "entity_not_found"
end

--- Reads a bounded snapshot of live entities.
--- @return SyncEntity[] entities Independent snapshot array.
function EntityStore:entities()
    local snapshot = {}
    for index = 1, self._maximum do
        local entity = self._entities[index]
        if entity and entity:isAlive() then snapshot[#snapshot + 1] = entity end
    end
    return snapshot
end

--- Returns the live entity count.
--- @return integer count Live entity count.
function EntityStore:getCount()
    return self._count
end

--- Fences spawning and releases owned item accounting.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function EntityStore:dispose()
    if self._disposing then return false, "entity_store_in_use" end
    self._disposing = true
    if not self._closed then
        for index = 1, self._maximum do
            if self._entities[index] then
                local despawned, reason = self:despawn(self._entities[index])
                if not despawned then self._disposing = false; return false, reason end
            end
        end
        self._closed = true
    end
    if self._reservation then
        local released = pcall(function() assert(self._reservation:release().ok) end)
        if not released then
            self._disposing = false
            return false, "entity_store_disposal_failed"
        end
        self._reservation = nil
    end
    self._disposing = false
    return true
end

return EntityStore
