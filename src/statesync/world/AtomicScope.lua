--- Stages one bounded world mutation transaction until commit or rollback.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")
local ValueCopy = require("statesync.core.ValueCopy")

--- @class SyncAtomicScope
--- @field private _world SyncWorld Owning world.
--- @field private _before table<integer, table<string, any>> Saved entity state.
--- @field private _writes table<integer, table<string, any>> Valid staged writes.
--- @field private _hooks table<integer, table> Deferred post-commit hooks.
--- @field private _closed boolean Whether the scope has closed.
--- @field private _committed boolean Whether staged writes committed.
--- @field private _nil table Sentinel for explicit nullable values.
--- @diagnostic disable-next-line: assign-type-mismatch
local AtomicScope = Class.define("SyncAtomicScope")
AtomicScope._nil = {}

--- Constructs an open mutation scope.
--- @param _self SyncAtomicScope Unused receiver.
--- @param world SyncWorld Owning world.
--- @return SyncAtomicScope scope Open scope.
function AtomicScope.new(_self, world)
    assert(type(world) == "table", "invalid_atomic_world")
    return setmetatable({
        _world = world,
        _before = {},
        _writes = {},
        _hooks = {},
        _closed = false,
        _committed = false,
    }, AtomicScope)
end

--- Stages one validated entity attribute write.
--- @param entity SyncEntity Live entity.
--- @param name string Attribute name.
--- @param value any New value.
--- @return boolean staged Whether the write staged.
--- @return string? reason Stable validation reason.
function AtomicScope:set(entity, name, value)
    if self._closed then return false, "atomic_scope_closed" end
    if not entity or not entity:isAlive() then return false, "entity_gone" end
    local resolved = entity.class._resolved
    if not resolved then return false, "entity_class_not_frozen" end
    local found = false
    for index = 1, resolved.count do
        if resolved.names[index] == name then
            found = true
            local measured = resolved.types[index]:measure(value, 0)
            if not measured then return false, "invalid_entity_attribute" end
            break
        end
    end
    if not found then return false, "unknown_entity_attribute" end
    self._before[entity.id] = self._before[entity.id] or {}
    if self._before[entity.id][name] == nil then
        local previous = entity._values[name]
        self._before[entity.id][name] = previous == nil and AtomicScope._nil or previous
    end
    self._writes[entity.id] = self._writes[entity.id] or {}
    self._writes[entity.id][name] = value == nil and AtomicScope._nil or value
    return true
end

--- Stages a post-commit callback.
--- @param callback function Callback invoked after commit.
--- @return boolean staged Whether the hook staged.
--- @return string? reason Closed reason.
function AtomicScope:onCommit(callback)
    if self._closed then return false, "atomic_scope_closed" end
    if type(callback) ~= "function" then return false, "invalid_atomic_hook" end
    self._hooks[#self._hooks + 1] = callback
    return true
end

--- Commits staged writes and invokes hooks.
--- @return SyncResult result Commit result.
function AtomicScope:commit()
    if self._closed then return Result.failure("atomic_scope_closed") end
    self._closed = true
    for entityId, values in next, self._writes do
        local entity = self._world.entities:get(entityId)
        if not entity then
            self:_rollback()
            return Result.failure("entity_gone")
        end
        for name, value in next, values do
            if value == AtomicScope._nil then value = nil end
            local accepted, reason = entity:set(name, value)
            if not accepted then
                self:_rollback()
                return Result.failure(reason)
            end
        end
    end
    self._committed = true
    for index = 1, #self._hooks do
        pcall(self._hooks[index], self._world)
    end
    return Result.success(true)
end

--- Aborts staged writes and restores no live state.
--- @return SyncResult result Abort result.
function AtomicScope:abort()
    if self._closed then return Result.failure("atomic_scope_closed") end
    self:_rollback()
    self._closed = true
    return Result.success(true)
end

--- Restores previously captured values only for writes that stage live state.
--- @return nil
function AtomicScope:_rollback()
    for entityId, values in next, self._before do
        local entity = self._world.entities:get(entityId)
        if entity then
            self._world:_beforeSnapshotMutation(entity)
            for name, value in next, values do
                if value == AtomicScope._nil then value = nil end
                entity._values[name] = entity._valuesOwned and ValueCopy.copy(value) or value
            end
        end
    end
end

return AtomicScope
