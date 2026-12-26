--- Represents one live entity instance inside an authoritative world.

local Class = require("statesync.core.Class")
local ValueCopy = require("statesync.core.ValueCopy")
local NoopTransform = require("statesync.core.NoopTransform")
local BehaviourContext = require("statesync.world.BehaviourContext")

--- @class SyncEntityOptions
--- @field id integer World-local entity identifier.
--- @field world SyncWorld Owning world.
--- @field entityClass SyncEntityClass Frozen schema declaration.
--- @field owner any? Optional authority owner.
--- @field values table<string, any> Initial resolved attribute values.

--- @class SyncEntity
--- @field readonly id integer World-local entity identifier.
--- @field readonly world SyncWorld Owning world.
--- @field readonly class SyncEntityClass Frozen entity declaration.
--- @field readonly owner any? Optional authority owner.
--- @field readonly transform SyncNoopTransform Shared no-op transform.
--- @field private _values table<string, any> Mutable authority attribute values.
--- @field private _valueReservation SyncReservation? Owned composite-value accounting.
--- @field private _valuesOwned boolean? Whether nested values have been detached from callers.
--- @field private _alive boolean Whether this handle is live.
--- @field private _behaviours table<string, table> Active local behaviour instances.
--- @diagnostic disable-next-line: assign-type-mismatch
local Entity = Class.define("SyncEntity")

--- Constructs one live entity handle.
--- @param _self SyncEntity Unused receiver.
--- @param options SyncEntityOptions Entity identity and initial state.
--- @return SyncEntity entity Live entity handle.
function Entity.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_entity_options")
    for key in next, options do
        assert(key == "id" or key == "world" or key == "entityClass" or key == "owner" or key == "values",
            "invalid_entity_option")
    end
    assert(type(options.id) == "number" and options.id >= 1 and options.id % 1 == 0,
        "invalid_entity_id")
    assert(type(options.entityClass) == "table", "invalid_entity_class")
    assert(type(options.values) == "table" and getmetatable(options.values) == nil,
        "invalid_entity_values")
    return setmetatable({
        id = options.id,
        world = options.world,
        class = options.entityClass,
        owner = options.owner,
        transform = NoopTransform:new(NoopTransform),
        _values = options.values,
        _alive = true,
        _behaviours = {},
    }, Entity)
end

--- Reads one resolved attribute value.
--- @param name string Semantic attribute name.
--- @return any? value Attribute value.
--- @return string? reason Unknown or dead attribute reason.
function Entity:get(name)
    if not self._alive then return nil, "entity_dead" end
    if type(name) ~= "string" then return nil, "unknown_entity_attribute" end
    if self._values[name] == nil then
        local resolved = self.class._resolved
        if not resolved then return nil, "entity_class_not_frozen" end
        for index = 1, resolved.count do
            if resolved.names[index] == name then return nil end
        end
        return nil, "unknown_entity_attribute"
    end
    if self._valuesOwned or self._valueReservation then return ValueCopy.copy(self._values[name]) end
    return self._values[name]
end

--- Sets one resolved attribute after bounded type validation.
--- @param name string Semantic attribute name.
--- @param value any New attribute value.
--- @return boolean accepted Whether the attribute changed.
--- @return string? reason Dead, unknown or invalid reason.
function Entity:set(name, value)
    if not self._alive then return false, "entity_dead" end
    if type(name) ~= "string" then return false, "unknown_entity_attribute" end
    local resolved = self.class._resolved
    if not resolved then return false, "entity_class_not_frozen" end
    for index = 1, resolved.count do
        if resolved.names[index] == name then
            local measured = resolved.types[index]:measure(value, 0)
            if not measured then return false, "invalid_entity_attribute" end
            local changed = self._values[name] ~= value
            if changed then self.world:_beforeSnapshotMutation(self) end
            self._values[name] = self._valueReservation and ValueCopy.copy(value) or value
            if changed then self.world:_markDirty(self, name) end
            return true
        end
    end
    return false, "unknown_entity_attribute"
end

--- Reports whether this handle still names a live entity.
--- @return boolean alive Live state.
function Entity:isAlive()
    return self._alive
end

--- Activates all declared authority behaviours using fresh local instances.
--- @param services table<string, table>? Borrowed behaviour services.
--- @param role "authority"|"presentation"? Activation role.
--- @param session table? Optional presentation session.
--- @return boolean activated Whether all eligible behaviours activated.
--- @return string? reason Stable activation failure.
function Entity:_activateBehaviours(services, role, session)
    if not self._alive then return false, "entity_gone" end
    local resolved = self.class._resolved
    if not resolved then return false, "entity_class_not_frozen" end
    role = role or "authority"
    for index = 1, resolved.behaviourCount do
        local attachment = resolved.behaviours[index]
        if attachment.role == role then
            local context = BehaviourContext:new({
                entity = self,
                world = self.world,
                name = attachment.name,
                role = role,
                cause = "spawn",
                services = services,
                session = session,
            })
            local called, instance = pcall(attachment.class.new, attachment.class, {
                context = context,
                config = attachment.config,
            })
            if not called or type(instance) ~= "table" then
                return false, "behaviour_failed"
            end
            local activated = instance:onActivate(context)
            if not activated or not activated.ok then
                return false, "behaviour_failed"
            end
            self._behaviours[attachment.name] = instance
        end
    end
    return true
end

--- Returns an already active local behaviour instance.
--- @param name string Attachment name.
--- @return table? behaviour Active behaviour instance.
--- @return string? reason Stable lookup reason.
function Entity:getBehaviour(name)
    if not self._alive then return nil, "entity_gone" end
    local resolved = self.class._resolved
    if not resolved then return nil, "behaviour_inactive" end
    local found = false
    for index = 1, resolved.behaviourCount do
        if resolved.behaviours[index].name == name then found = true; break end
    end
    if not found then return nil, "unknown_behaviour" end
    local instance = self._behaviours[name]
    if not instance or not instance:isActive() then return nil, "behaviour_inactive" end
    return instance
end

--- Deactivates and unbinds all local behaviour instances.
--- @param reason string Stable unbind reason.
--- @return nil
function Entity:_deactivateBehaviours(reason)
    for name, instance in next, self._behaviours do
        if instance.context then instance.context:_invalidate(reason) end
        if instance.onDeactivate then instance:onDeactivate(reason) end
        if instance.onUnbind then instance:onUnbind(reason) end
        self._behaviours[name] = nil
    end
end

--- Retires this handle after the store removes it.
--- @return nil
function Entity:_retire()
    self:_deactivateBehaviours("entity_gone")
    self._alive = false
    self._values = {}
end

return Entity
