--- Defines schema-owned entity archetypes and resolves component attributes at freeze.

local Class = require("statesync.core.Class")
local Format = require("statesync.codec.Format")
local Component = require("statesync.schema.Component")
local Operation = require("statesync.schema.Operation")

--- @class SyncEntityResolvedAttributes
--- @field names string[] Ordered semantic attribute names.
--- @field types SyncWireType[] Ordered qualified wire types.
--- @field audiences string[] Ordered audience policies.
--- @field sends string[] Ordered send policies.
--- @field defaults table<integer, string|false> Ordered encoded defaults, or false when omitted.
--- @field count integer Number of resolved attributes.
--- @field bytes integer Logical bytes reserved for the positional format.
--- @field format SyncFormat Immutable positional format.
--- @field clientCount integer Number of attributes visible to at least one client audience.
--- @field clientFormat SyncFormat Positional format excluding server-only attributes.
--- @field operations SyncOperation[] Ordered resolved operation declarations.
--- @field operationCount integer Number of resolved operations.

--- @class SyncEntityClass
--- @field private _schema SyncSchema Owning declaration registry.
--- @field private _reservation SyncReservation? Owned fixed declaration slots.
--- @field private _name string? Semantic name until owner retirement.
--- @field private _index integer Stable schema-local declaration position.
--- @field private _base SyncEntityClass? Earlier same-schema base declaration.
--- @field private _names table<integer, string|false>? Direct attribute names.
--- @field private _types table<integer, SyncWireType|false>? Direct qualified types.
--- @field private _audiences table<integer, string|false>? Direct audience policies.
--- @field private _sends table<integer, string|false>? Direct send policies.
--- @field private _defaults table<integer, string|false>? Direct encoded defaults.
--- @field private _count integer Number of directly declared attributes.
--- @field private _components table<integer, SyncComponent|false>? Direct component declarations.
--- @field private _componentCount integer Number of directly composed components.
--- @field private _componentLimit integer Maximum directly composed components.
--- @field private _resolved SyncEntityResolvedAttributes? Published resolved attributes after freeze.
--- @field private _operations table<integer, SyncOperation>? Direct operation declarations.
--- @field private _operationCount integer Number of direct operations.
--- @field private _behaviours table<integer, table>? Direct behaviour attachments.
--- @field private _behaviourCount integer Number of direct behaviour attachments.
--- @field private _reserved table<string, boolean> Entity members reserved by the runtime contract.
--- @diagnostic disable-next-line: assign-type-mismatch
local EntityClass = Class.define("SyncEntityClass")
EntityClass._reserved = { id = true, class = true, world = true, owner = true, transform = true }

--- Creates a schema-owned declaration before initializing admitted fixed slots.
--- @param schema SyncSchema Owning registry.
--- @param name string Validated semantic name.
--- @param index integer Stable schema-local declaration position.
--- @param base SyncEntityClass? Earlier same-schema base.
--- @return SyncEntityClass entityClass Uninitialized declaration.
function EntityClass._create(schema, name, index, base)
    return setmetatable({
        _schema = schema, _name = name, _index = index, _base = base, _count = 0,
        _componentCount = 0, _componentLimit = math.min(schema._maximumComponents, 64), _operationCount = 0,
        _behaviourCount = 0,
    }, EntityClass)
end

--- Initializes admitted direct-attribute and component-reference slots.
--- @return nil
function EntityClass:_initialize()
    Component._initialize(self)
    self._components = {}
    for index = 1, self._componentLimit do self._components[index] = false end
    self._behaviours = {}
end

--- Appends one direct typed attribute before schema freeze.
--- @param name string Nonempty bounded UTF-8 attribute name.
--- @param wireType SyncWireType Qualified immutable wire declaration.
--- @param options table? Optional default, audience and send policies; defaults to type zero, all and onChange.
--- @return SyncEntityClass entityClass This declaration for chaining.
function EntityClass:attribute(name, wireType, options)
    Component._appendAttribute(self, name, wireType, options,
        "duplicate_entity_attribute", "entity_attribute_capacity")
    return self
end

--- Declares a unique operation directly on this entity.
--- @param name string Nonempty bounded UTF-8 operation name.
--- @return SyncOperation operation New owner-local declaration.
function EntityClass:operation(name)
    return Operation._declare(self, name)
end

--- Reads the number of directly declared operations.
--- @return integer? count Direct operations, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function EntityClass:getOperationCount()
    return Component.getOperationCount(self)
end

--- Reads a direct operation by declaration position.
--- @param index any One-based direct operation position.
--- @return SyncOperation? operation Declared operation, absent on failure.
--- @return string? reason Closed or invalid position.
function EntityClass:getOperation(index)
    return Component.getOperation(self, index)
end

--- Appends a bounded list of same-schema components without partial insertion.
--- @param ... SyncComponent Same-schema component declarations.
--- @return SyncEntityClass entityClass This declaration for chaining.
function EntityClass:with(...)
    local schema = self._schema
    assert(not schema._closed, "schema_closed")
    assert(not schema._busy, "schema_in_use")
    assert(not schema._frozen, "schema_frozen")
    local count = select("#", ...)
    assert(count >= 1 and count <= self._componentLimit - self._componentCount,
        "entity_component_capacity")
    local pending = {}
    for index = 1, count do
        local component = select(index, ...)
        assert(getmetatable(component) == Component and component._schema == schema,
            "invalid_entity_component")
        for existing = 1, self._componentCount do
            assert(self._components[existing] ~= component, "duplicate_entity_component")
        end
        for prior = 1, index - 1 do assert(pending[prior] ~= component, "duplicate_entity_component") end
        pending[index] = component
    end
    for index = 1, count do self._components[self._componentCount + index] = pending[index] end
    self._componentCount = self._componentCount + count
    return self
end

--- Declares one named, immutable authority or presentation behaviour attachment.
--- @param name string Bounded attachment name.
--- @param behaviourClass table Behaviour subclass.
--- @param options table? Role, config, enabledBy and observes.
--- @return SyncEntityClass entityClass This declaration for chaining.
function EntityClass:behaviour(name, behaviourClass, options)
    local schema = self._schema
    assert(not schema._closed and not schema._busy and not schema._frozen,
        schema._frozen and "schema_frozen" or "schema_closed")
    assert(type(name) == "string" and name:match("^[A-Za-z_][A-Za-z0-9_]*$")
        and #name <= 64, "invalid_behaviour_name")
    assert(type(behaviourClass) == "table" and getmetatable(behaviourClass) ~= nil,
        "invalid_behaviour_class")
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_behaviour_options")
    local role = options.role
    assert(role == "authority" or role == "presentation", "invalid_behaviour_role")
    local config = options.config or {}
    assert(type(config) == "table" and getmetatable(config) == nil,
        "invalid_behaviour_config")
    local observes = options.observes or {}
    assert(type(observes) == "table" and getmetatable(observes) == nil,
        "invalid_behaviour_observes")
    local seen = {}
    for index = 1, #observes do
        assert(type(observes[index]) == "string" and not seen[observes[index]],
            "invalid_behaviour_observes")
        seen[observes[index]] = true
    end
    assert(self._behaviourCount < 64, "behaviour_capacity")
    for index = 1, self._behaviourCount do
        assert(self._behaviours[index].name ~= name, "duplicate_behaviour")
    end
    self._behaviourCount = self._behaviourCount + 1
    self._behaviours[self._behaviourCount] = {
        name = name,
        class = behaviourClass,
        role = role,
        config = config,
        enabledBy = options.enabledBy,
        observes = observes,
    }
    return self
end

--- Explicitly replaces an inherited behaviour attachment before freeze.
--- @param name string Existing inherited attachment name.
--- @param behaviourClass table Replacement Behaviour subclass.
--- @param options table Complete replacement options.
--- @return SyncEntityClass entityClass This declaration for chaining.
function EntityClass:replaceBehaviour(name, behaviourClass, options)
    assert(self._base ~= nil, "behaviour_replace_requires_inheritance")
    local found = false
    for index = 1, self._behaviourCount do
        if self._behaviours[index].name == name then found = true; break end
    end
    assert(not found, "behaviour_replace_not_inherited")
    for index = 1, self._base._behaviourCount do
        if self._base._behaviours[index].name == name then found = true; break end
    end
    assert(found, "unknown_behaviour")
    self:behaviour(name, behaviourClass, options)
    return self
end

--- Interns a derived entity declaration with this declaration as its base.
--- @param name string Nonempty bounded UTF-8 derived entity name.
--- @return SyncEntityClass entityClass Shared same-schema derived declaration.
function EntityClass:extend(name)
    return self._schema:entityClass(name, self)
end

--- Reads the exact semantic name while the owner remains live.
--- @return string? name Entity name, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function EntityClass:getName()
    if self._schema._closed then return nil, "schema_closed" end
    return self._name
end

--- Reads the same-schema base without exposing mutable declaration storage.
--- @return SyncEntityClass? base Declared base, or nil for a root.
--- @return string? reason schema_closed after retirement begins.
function EntityClass:getBase()
    if self._schema._closed then return nil, "schema_closed" end
    return self._base
end

--- Reads the number of directly declared attributes.
--- @return integer? count Direct attribute count, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function EntityClass:getAttributeCount()
    return Component.getAttributeCount(self)
end

--- Reads one directly declared attribute without exposing mutable indexes.
--- @param index any One-based direct attribute position.
--- @return string? name Semantic name, absent on failure.
--- @return SyncWireType|string wireType Qualified type or stable failure reason.
--- @return string? audience Declared visibility audience.
--- @return string? send Declared send policy.
--- @return string? defaultBytes Canonical explicit default, or nil when omitted.
function EntityClass:getAttribute(index)
    if self._schema._closed then return nil, "schema_closed" end
    if type(index) ~= "number" or index < 1 or index > self._count or index % 1 ~= 0 then
        return nil, "invalid_entity_attribute_index"
    end
    return self._names[index], self._types[index], self._audiences[index], self._sends[index],
        self._defaults[index] or nil
end

--- Adds one attribute to tentative resolved storage and charges its format bytes.
--- @param resolved SyncEntityResolvedAttributes Tentative resolved attribute storage.
--- @param seen table<string, boolean> Tentative duplicate-name index.
--- @param name string Semantic attribute name.
--- @param wireType SyncWireType Qualified attribute type.
--- @param audience string Captured audience.
--- @param send string Captured send policy.
--- @param defaultBytes string|false Encoded explicit default or false when omitted.
--- @param remaining integer Remaining schema declaration-byte allowance.
--- @return integer bytes Updated accumulated format-byte charge.
function EntityClass:_appendResolved(resolved, seen, name, wireType, audience, send, defaultBytes, remaining)
    assert(not EntityClass._reserved[name], "reserved_entity_member")
    assert(not seen[name], "duplicate_resolved_entity_attribute")
    assert(resolved.count < self._schema._maximumFields, "resolved_entity_attribute_capacity")
    local index = resolved.count + 1
    local addedBytes = #wireType:getSignature() + 2 + #("f" .. index)
    assert(addedBytes <= remaining - resolved.bytes, "schema_declaration_bytes_full")
    resolved.bytes = resolved.bytes + addedBytes
    resolved.count, seen[name] = index, true
    resolved.names[index], resolved.types[index] = name, wireType
    resolved.audiences[index], resolved.sends[index] = audience, send
    resolved.defaults[index] = defaultBytes
    return resolved.bytes
end

--- Resolves inherited, component and direct attributes without publishing state.
--- @param prepared table<integer, SyncEntityResolvedAttributes> Earlier tentative class resolutions.
--- @param remaining integer Remaining schema declaration-byte allowance.
--- @return SyncEntityResolvedAttributes resolved Complete tentative class resolution.
function EntityClass:_prepare(prepared, remaining)
    assert(remaining >= 2, "schema_declaration_bytes_full")
    local resolved = { names = {}, types = {}, audiences = {}, sends = {}, defaults = {}, count = 0, bytes = 2,
        operations = {}, operationCount = 0, behaviours = {}, behaviourCount = 0 }
    local seen, seenOperations = {}, {}
    if self._base then
        local base = assert(prepared[self._base._index], "entity_base_invariant")
        for index = 1, base.behaviourCount do
            resolved.behaviours[index] = base.behaviours[index]
        end
        resolved.behaviourCount = base.behaviourCount
        for index = 1, base.count do
            self:_appendResolved(resolved, seen, base.names[index], base.types[index],
                base.audiences[index], base.sends[index], base.defaults[index], remaining)
        end
        for index = 1, base.operationCount do self:_appendOperation(resolved, seenOperations, base.operations[index]) end
    end
    for componentIndex = 1, self._componentCount do
        local component = self._components[componentIndex]
        for index = 1, component._count do
            self:_appendResolved(resolved, seen, component._names[index], component._types[index],
                component._audiences[index], component._sends[index], component._defaults[index], remaining)
        end
        for index = 1, component._operationCount do
            self:_appendOperation(resolved, seenOperations, component._operations[index])
        end
    end
    for index = 1, self._count do
        self:_appendResolved(resolved, seen, self._names[index], self._types[index],
            self._audiences[index], self._sends[index], self._defaults[index], remaining)
    end
    for index = 1, self._operationCount do
        self:_appendOperation(resolved, seenOperations, self._operations[index])
    end
    for index = 1, self._behaviourCount do
        local attachment = self._behaviours[index]
        local replaced = false
        for existing = 1, resolved.behaviourCount do
            if resolved.behaviours[existing].name == attachment.name then
                resolved.behaviours[existing] = attachment
                replaced = true
                break
            end
        end
        if not replaced then
            resolved.behaviourCount = resolved.behaviourCount + 1
            resolved.behaviours[resolved.behaviourCount] = attachment
        end
    end
    for name in next, seenOperations do
        assert(not seen[name], "entity_attribute_operation_collision")
    end
    local fields, clientFields = {}, {}
    for index = 1, resolved.count do
        fields[index] = { "f" .. index, resolved.types[index] }
        if resolved.audiences[index] ~= "server" then
            local clientIndex = #clientFields + 1
            clientFields[clientIndex] = { "f" .. clientIndex, resolved.types[index] }
        end
    end
    resolved.format = Format:new(fields)
    resolved.clientCount = #clientFields
    if resolved.clientCount == resolved.count then
        resolved.clientFormat = resolved.format
    else
        local clientBytes = 2
        for index = 1, resolved.clientCount do
            clientBytes = clientBytes + #clientFields[index][2]:getSignature() + 2 + #("f" .. index)
        end
        assert(clientBytes <= remaining - resolved.bytes, "schema_declaration_bytes_full")
        resolved.bytes = resolved.bytes + clientBytes
        resolved.clientFormat = Format:new(clientFields)
    end
    return resolved
end

--- Adds one inherited or direct operation to a tentative class resolution.
--- @param resolved SyncEntityResolvedAttributes Tentative resolved storage.
--- @param seen table<string, boolean> Tentative operation-name index.
--- @param operation SyncOperation Borrowed operation declaration.
--- @return nil
function EntityClass:_appendOperation(resolved, seen, operation)
    assert(not EntityClass._reserved[operation._name], "reserved_entity_member")
    assert(not seen[operation._name], "duplicate_resolved_entity_operation")
    assert(resolved.operationCount < self._schema._maximumOperations, "resolved_entity_operation_capacity")
    resolved.operationCount = resolved.operationCount + 1
    seen[operation._name] = true
    resolved.operations[resolved.operationCount] = operation
end

--- Reads the frozen number of resolved inherited, component and direct operations.
--- @return integer? count Resolved operation count, absent on failure.
--- @return string? reason schema_closed or schema_not_frozen.
function EntityClass:getResolvedOperationCount()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._resolved.operationCount
end

--- Reads one frozen resolved operation without exposing its backing array.
--- @param index any One-based resolved operation position.
--- @return SyncOperation? operation Borrowed declaration, absent on failure.
--- @return string? reason Closed, not frozen or invalid index.
function EntityClass:getResolvedOperation(index)
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    if type(index) ~= "number" or index < 1 or index > self._resolved.operationCount or index % 1 ~= 0 then
        return nil, "invalid_resolved_entity_operation_index"
    end
    return self._resolved.operations[index]
end

--- Reads the frozen number of resolved inherited, component and direct attributes.
--- @return integer? count Resolved attribute count, absent on failure.
--- @return string? reason schema_closed or schema_not_frozen.
function EntityClass:getResolvedAttributeCount()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._resolved.count
end

--- Reads a frozen resolved attribute without exposing its backing arrays.
--- @param index any One-based resolved attribute position.
--- @return string? name Semantic name, absent on failure.
--- @return SyncWireType|string wireType Qualified type or stable failure reason.
--- @return string? audience Captured visibility audience.
--- @return string? send Captured send policy.
--- @return string? defaultBytes Canonical explicit default, or nil when omitted.
function EntityClass:getResolvedAttribute(index)
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    local resolved = self._resolved
    if type(index) ~= "number" or index < 1 or index > resolved.count or index % 1 ~= 0 then
        return nil, "invalid_resolved_entity_attribute_index"
    end
    return resolved.names[index], resolved.types[index], resolved.audiences[index], resolved.sends[index],
        resolved.defaults[index] or nil
end

--- Reads the frozen number of attributes potentially visible to clients.
--- @return integer? count Visible attribute count, absent on failure.
--- @return string? reason schema_closed or schema_not_frozen.
function EntityClass:getClientAttributeCount()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._resolved.clientCount
end

--- Reads one visible attribute in the client projection's declaration order.
--- @param index any One-based visible attribute position.
--- @return string? name Semantic name, absent on failure.
--- @return SyncWireType|string wireType Qualified type or stable failure reason.
--- @return string? audience Captured visibility audience.
--- @return string? send Captured send policy.
--- @return string? defaultBytes Canonical explicit default, or nil when omitted.
function EntityClass:getClientAttribute(index)
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    local resolved = self._resolved
    if type(index) ~= "number" or index < 1 or index > resolved.clientCount or index % 1 ~= 0 then
        return nil, "invalid_client_entity_attribute_index"
    end
    local visible = 0
    for source = 1, resolved.count do
        if resolved.audiences[source] ~= "server" then
            visible = visible + 1
            if visible == index then
                return resolved.names[source], resolved.types[source], resolved.audiences[source],
                    resolved.sends[source], resolved.defaults[source] or nil
            end
        end
    end
    error("client_entity_projection_invariant")
end

--- Borrows the client-visible positional format after whole-schema freeze.
--- This projection does not authorize delivery to an individual client.
--- @return SyncFormat? format Borrowed format, valid while the schema remains live.
--- @return string? reason schema_not_frozen or schema_closed.
function EntityClass:getClientFormat()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._resolved.clientFormat
end

--- Borrows the immutable resolved positional format after whole-schema freeze.
--- @return SyncFormat? format Borrowed format, valid while the schema remains live.
--- @return string? reason schema_not_frozen or schema_closed.
function EntityClass:getFormat()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._resolved.format
end

--- Retires owned indexes and admission after the parent fences access.
--- @return nil
function EntityClass:_retire()
    self._components, self._resolved, self._base = nil, nil, nil
    Component._retire(self)
end

return EntityClass
