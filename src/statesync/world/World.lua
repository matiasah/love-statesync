--- Owns one isolated authoritative world, entity store and world-system scheduler.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local EntityStore = require("statesync.world.EntityStore")
local OperationRouter = require("statesync.world.OperationRouter")
local System = require("statesync.world.System")
local SystemRegistration = require("statesync.world.SystemRegistration")
local AtomicScope = require("statesync.world.AtomicScope")
local Result = require("statesync.core.Result")
local BasicStiWorldEntity = require("statesync.world.BasicStiWorldEntity")

--- @class SyncWorldOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field name string Stable world configuration name.
--- @field schema SyncSchema Frozen owning schema.
--- @field maximumEntities integer? Maximum live entities.
--- @field systems table<integer, SyncWorldSystem>? Ordered world systems.
--- @field behaviourServices table<string, table>? Borrowed behaviour service map.
--- @field worldEntity table? Designated basic root entity or class.

--- @class SyncWorld
--- @field readonly name string Stable world name.
--- @field readonly schema SyncSchema Frozen schema.
--- @field readonly entities SyncEntityStore Live entity store.
--- @field readonly operations SyncOperationRouter Local operation router.
--- @field readonly behaviourServices table<string, table> Borrowed behaviour services.
--- @field readonly worldEntity table Designated world root entity.
--- @field private _systems table<integer, table|false> Ordered system and phase entries.
--- @field private _registrations table<integer, SyncSystemRegistration> Live registration handles.
--- @field private _generation integer Next scheduler registration generation.
--- @field private _pendingRemovals table<integer, boolean> Handles queued for removal.
--- @field private _dirty table<integer, boolean> Undrained dirty entities.
--- @field private _dirtyAttributes table<integer, table<string, boolean>> Undrained dirty attributes.
--- @field private _dirtyChanges table<integer, table<string, boolean>> Pending behaviour notifications.
--- @field private _dirtyConsumer table? Exclusive replication dirty-queue consumer.
--- @field private _baselineSnapshot table? Active baseline copy-on-write owner.
--- @field private _closed boolean Whether world work is fenced.
--- @field private _disposing boolean Whether disposal is already active.
--- @field private _reservation SyncReservation? Owned world resources.
--- @field private _schemaRetained boolean Whether the world holds a schema binding.
--- @diagnostic disable-next-line: assign-type-mismatch
local World = Class.define("SyncWorld")

--- Acquires the entity store and local operation router.
--- @param budget SyncBudget Borrowed accounting scope.
--- @param maximum integer Maximum live entities.
--- @return nil
function World:_initializeStorage(budget, maximum)
    Schema._acquireBinding(self.schema)
    self._schemaRetained = true
    self.entities = EntityStore:new({ budget = budget, world = self, maximumEntities = maximum })
    self.operations = OperationRouter:new({ budget = budget, maximumHandlers = 64 })
end

--- Constructs one bounded authoritative world; failed rollback throws the fenced owner.
--- @param _self SyncWorld Unused receiver.
--- @param options SyncWorldOptions World identity and limits.
--- @return SyncWorld world Open world.
function World.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_world_options")
    for key in next, options do
        assert(key == "budget" or key == "name" or key == "schema"
            or key == "maximumEntities" or key == "systems" or key == "behaviourServices"
            or key == "worldEntity", "invalid_world_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_world_budget")
    assert(type(options.name) == "string" and #options.name > 0
        and #options.name <= Limits.bootstrap():get("schemaIdentifierBytes"), "invalid_world_name")
    assert(Class.isInstance(options.schema, Schema) and options.schema._frozen
        and not options.schema._closed, "world_schema_not_frozen")
    local maximum = options.maximumEntities or 256
    assert(type(maximum) == "number" and maximum >= 1
        and maximum <= Limits.bootstrap():get("poolItems") and maximum % 1 == 0,
        "invalid_world_entity_capacity")
    local systems = options.systems or {}
    assert(type(systems) == "table" and getmetatable(systems) == nil, "invalid_world_systems")
    local behaviourServices = options.behaviourServices or {}
    assert(type(behaviourServices) == "table" and getmetatable(behaviourServices) == nil,
        "invalid_world_behaviour_services")
    local owner = setmetatable({
        name = options.name,
        schema = options.schema,
        behaviourServices = options.behaviourServices or {},
        worldEntity = options.worldEntity or BasicStiWorldEntity:new(BasicStiWorldEntity),
        _systems = {},
        _registrations = {},
        _generation = 1,
        _pendingRemovals = {},
        _dirty = {},
        _dirtyAttributes = {},
        _dirtyChanges = {},
        _closed = false,
        _disposing = false,
        _schemaRetained = false,
    }, World)
    local count = 0
    for index = 1, #systems do
        count = count + 1
        assert(count <= 64, "world_system_capacity")
        local system = System.validate(systems[index])
        local phase = rawget(system, "phase")
        if phase == nil then phase = "simulate" end
        assert(phase == "input" or phase == "simulate" or phase == "postSimulate",
            "invalid_world_system_phase")
        owner._systems[count] = { system = system, phase = phase }
        owner._generation = owner._generation + 1
        owner._registrations[count] = SystemRegistration:new(owner, owner._generation, system)
    end
    local admitted = Budget.reserve(options.budget, { items = 2 })
    assert(admitted.ok, "world_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, failure = pcall(World._initializeStorage, owner, options.budget, maximum)
    if not initialized then
        local retired, disposed = pcall(World.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error(failure, 0)
    end
    return owner
end

--- Marks one live entity dirty for bounded change tracking.
--- @param entity SyncEntity Live entity.
--- @param name string? Changed attribute name; defaults to no attribute.
--- @return nil
function World:_markDirty(entity, name)
    if entity and entity:isAlive() then
        self._dirty[entity.id] = true
        self._dirtyAttributes[entity.id] = self._dirtyAttributes[entity.id] or {}
        self._dirtyChanges[entity.id] = self._dirtyChanges[entity.id] or {}
        if name then
            self._dirtyAttributes[entity.id][name] = true
            self._dirtyChanges[entity.id][name] = true
        end
    end
end

--- Removes pending changes when a store retires an entity.
--- @param entity SyncEntity Retired entity handle.
--- @return nil
function World:_forgetDirty(entity)
    self._dirty[entity.id] = nil
    self._dirtyAttributes[entity.id] = nil
    self._dirtyChanges[entity.id] = nil
end

--- Preserves a selected entity's pinned values before an authoritative write.
--- @param entity SyncEntity Entity about to change.
--- @return nil
function World:_beforeSnapshotMutation(entity)
    if self._baselineSnapshot then self._baselineSnapshot:_capture(entity) end
end

--- Spawns one class instance.
--- @param entityClass SyncEntityClass Frozen entity declaration.
--- @param values table<string, any>? Initial values.
--- @param owner any? Authority owner.
--- @return SyncEntity? entity Spawned entity.
--- @return string? reason Stable spawn reason.
function World:spawn(entityClass, values, owner)
    if self._closed then return nil, "world_closed" end
    local entity, reason = self.entities:spawn(entityClass, values, owner)
    if not entity then return nil, reason end
    local activated, activationReason = entity:_activateBehaviours(self.behaviourServices, "authority")
    if not activated then
        self.entities:despawn(entity)
        return nil, activationReason
    end
    return entity
end

--- Despawns one live entity.
--- @param entity SyncEntity Live entity.
--- @return boolean despawned Whether it was removed.
--- @return string? reason Stable removal reason.
function World:despawn(entity)
    if self._closed then return false, "world_closed" end
    return self.entities:despawn(entity)
end

--- Queues deferred despawn until a safe iteration boundary.
--- @param entity SyncEntity Live entity.
--- @return boolean queued Whether the deferred action was admitted.
--- @return string? reason Stable refusal.
function World:despawnDeferred(entity)
    if self._closed then return false, "world_closed" end
    return self.entities:despawnDeferred(entity)
end

--- Applies a bounded batch of deferred despawns.
--- @param maximum integer Maximum despawns to apply.
--- @return integer applied Number of entities removed.
--- @return string? reason Stable work refusal.
function World:flushDespawns(maximum)
    if self._closed then return 0, "world_closed" end
    return self.entities:flushDespawns(maximum)
end

--- Advances the world once through ordered systems.
--- @param dt number Positive finite tick delta.
--- @return boolean updated Whether every system completed.
--- @return string? reason Fenced, invalid or isolated system reason.
function World:update(dt)
    if self._closed then return false, "world_closed" end
    if type(dt) ~= "number" or dt ~= dt or dt < 0
        or dt > Limits.bootstrap():get("clockSeconds") then
        return false, "invalid_world_delta"
    end
    local systemCount, reason = self:_prepareTick()
    if not systemCount then return false, reason end
    return self:_runTick(dt, systemCount)
end

--- Applies queued removals and captures the active list at a tick boundary.
--- @return integer? count Active list extent, or nil when closed.
--- @return string? reason Stable refusal.
function World:_prepareTick()
    if self._closed then return nil, "world_closed" end
    for index = #self._registrations, 1, -1 do
        if self._pendingRemovals[index] then
            self._pendingRemovals[index] = nil
            if self._registrations[index] then
                self._registrations[index]:_close()
                self._registrations[index] = false
            end
            self._systems[index] = false
        end
    end
    return #self._systems
end

--- Runs one tick against its previously captured scheduler boundary.
--- @param dt number Validated fixed tick duration.
--- @param systemCount integer Captured active-list extent.
--- @return boolean updated Whether every system completed.
--- @return string? reason Fenced or isolated system reason.
function World:_runTick(dt, systemCount)
    if self._closed then return false, "world_closed" end
    for phaseIndex = 1, 3 do
        local phase = phaseIndex == 1 and "input" or phaseIndex == 2 and "simulate" or "postSimulate"
        for index = 1, systemCount do
            local entry = self._systems[index]
            if entry and entry.phase == phase then
                local called, reason = pcall(entry.system.update, entry.system, self, dt)
                if not called then return false, "world_system_exception" end
                if reason == false then return false, "world_system_failed" end
            end
        end
    end
    local changesToNotify = self._dirtyChanges
    self._dirtyChanges = {}
    for entityId, changes in next, changesToNotify do
        local entity = self.entities:get(entityId)
        if entity then
            for name, instance in next, entity._behaviours do
                local resolved = entity.class._resolved
                for index = 1, resolved.behaviourCount do
                    local attachment = resolved.behaviours[index]
                    if attachment.name == name then
                        for observeIndex = 1, #(attachment.observes) do
                            if changes[attachment.observes[observeIndex]] then
                                if instance.onStateChanged then
                                    pcall(instance.onStateChanged, instance, changes)
                                end
                                break
                            end
                        end
                    end
                end
            end
        end
    end
    return true
end

--- Registers a compatible world system for a later scheduler boundary.
--- @param system SyncWorldSystem World-system instance.
--- @return SyncResult result Admission result containing a system registration handle.
function World:addSystem(system)
    if self._closed then return Result.failure("world_closed") end
    local called, validated = pcall(System.validate, system)
    if not called then return Result.failure("invalid_world_system") end
    if #self._systems >= 64 then return Result.failure("world_system_capacity") end
    local phase = rawget(validated, "phase")
    if phase == nil then phase = "simulate" end
    if phase ~= "input" and phase ~= "simulate" and phase ~= "postSimulate" then
        return Result.failure("invalid_world_system_phase")
    end
    for index = 1, #self._systems do
        local entry = self._systems[index]
        if entry and entry.system == validated then
            return Result.failure("duplicate_world_system")
        end
    end
    self._generation = self._generation + 1
    local handle = SystemRegistration:new(self, self._generation, validated)
    self._systems[#self._systems + 1] = { system = validated, phase = phase }
    self._registrations[#self._registrations + 1] = handle
    return Result.success(handle)
end

--- Queues removal of one exact registration at the next safe boundary.
--- @param handle SyncSystemRegistration Exact registration handle.
--- @return SyncResult result Removal admission or stable failure.
function World:removeSystem(handle)
    if self._closed then return Result.failure("world_closed") end
    if not Class.isInstance(handle, SystemRegistration) or handle.owner ~= self
        or not handle:isLive() then
        return Result.failure("invalid_system_registration")
    end
    for index = 1, #self._registrations do
        if self._registrations[index] == handle then
            if self._pendingRemovals[index] then return Result.failure("system_removal_pending") end
            self._pendingRemovals[index] = true
            return Result.success(handle)
        end
    end
    return Result.failure("invalid_system_registration")
end

--- Executes a local atomic command through a staged scope.
--- @param command table Command instance or plain table with execute(scope).
--- @return SyncResult result Commit or explicit failure result.
function World:atomic(command)
    if self._closed then return Result.failure("world_closed") end
    if type(command) ~= "table" then return Result.failure("invalid_atomic_command") end
    local execute = command.execute
    if type(execute) ~= "function" then return Result.failure("invalid_atomic_command") end
    local scope = AtomicScope:new(self)
    local called, accepted = pcall(execute, command, scope)
    if not called then
        scope:abort()
        return Result.failure("atomic_command_exception")
    end
    if accepted == false then
        scope:abort()
        return Result.failure("atomic_command_failed")
    end
    return scope:commit()
end

--- Claims exclusive ownership of the replication dirty queue.
--- @param consumer table Consumer identity.
--- @return boolean claimed Whether the queue was claimed.
--- @return string? reason Stable lifecycle or ownership refusal.
function World:_claimDirty(consumer)
    if self._closed then return false, "world_closed" end
    if type(consumer) ~= "table" then return false, "invalid_dirty_consumer" end
    if self._dirtyConsumer then return false, "world_dirty_consumer_in_use" end
    self._dirtyConsumer = consumer
    return true
end

--- Releases the exact dirty-queue claim without discarding changes.
--- @param consumer table Exact consumer identity.
--- @return boolean released Whether ownership was released.
--- @return string? reason Stable ownership refusal.
function World:_releaseDirty(consumer)
    if self._dirtyConsumer ~= consumer then return false, "invalid_dirty_consumer" end
    self._dirtyConsumer = nil
    return true
end

--- Drains dirty entity ids and their replication attribute records.
--- @return integer[]? ids Newly captured dirty entity ids, absent while claimed.
--- @return string? reason Exclusive-consumer refusal.
function World:takeDirty()
    if self._dirtyConsumer then return nil, "world_dirty_consumer_in_use" end
    local ids = {}
    for id in next, self._dirty do
        ids[#ids + 1] = id
    end
    table.sort(ids)
    self._dirty = {}
    self._dirtyAttributes = {}
    return ids
end

--- Drains dirty attribute names by entity id without consuming behaviour notifications.
--- @return table<integer, table<string, boolean>>? changes Independent attribute-name sets, absent while claimed.
--- @return string? reason Exclusive-consumer refusal.
function World:takeDirtyChanges()
    if self._dirtyConsumer then return nil, "world_dirty_consumer_in_use" end
    return self:_takeDirtyChanges(nil)
end

--- Transfers dirty attribute sets to their exclusive consumer.
--- @param consumer table? Exact consumer identity, or nil when unclaimed.
--- @return table<integer, table<string, boolean>>? changes Independent attribute-name sets.
--- @return string? reason Ownership or closed-world refusal.
function World:_takeDirtyChanges(consumer)
    if self._closed then return nil, "world_closed" end
    if self._dirtyConsumer ~= consumer then return nil, "invalid_dirty_consumer" end
    local changes = self._dirtyAttributes
    self._dirty = {}
    self._dirtyAttributes = {}
    return changes
end

--- Fences and disposes owned world resources, allowing failed cleanup to be retried.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function World:dispose()
    if self._disposing then return false, "world_in_use" end
    if self._dirtyConsumer then return false, "world_dirty_consumer_in_use" end
    if self._baselineSnapshot then return false, "world_baseline_snapshot_in_use" end
    self._disposing = true
    self._closed = true
    if self.entities then
        local called, disposed = pcall(self.entities.dispose, self.entities)
        if not called or not disposed then
            self._disposing = false
            return false, "world_disposal_failed"
        end
    end
    if self.operations then
        local called, disposed = pcall(self.operations.dispose, self.operations)
        if not called or not disposed then
            self._disposing = false
            return false, "world_disposal_failed"
        end
    end
    if self._reservation then
        local released = pcall(function() assert(self._reservation:release().ok) end)
        if not released then
            self._disposing = false
            return false, "world_disposal_failed"
        end
        self._reservation = nil
    end
    if self._schemaRetained then
        local released = pcall(Schema._releaseBinding, self.schema)
        if not released then
            self._disposing = false
            return false, "world_disposal_failed"
        end
        self._schemaRetained = false
    end
    self._systems = {}
    self._dirty = {}
    self._dirtyAttributes = {}
    self._dirtyChanges = {}
    self._disposing = false
    return true
end

return World
