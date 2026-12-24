--- Owns bounded schema declarations and freezes their formats atomically.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Format = require("statesync.codec.Format")
local WireType = require("statesync.codec.WireType")
local Identifier = require("statesync.schema.Identifier")
local MessageType = require("statesync.schema.MessageType")
local Component = require("statesync.schema.Component")
local EntityClass = require("statesync.schema.EntityClass")
local Service = require("statesync.schema.Service")
local EventType = require("statesync.schema.EventType")
local StreamMap = require("statesync.schema.StreamMap")

--- @class SyncSchemaOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field maximumMessages integer? Maximum message definitions, 1 through 256; defaults to 32.
--- @field maximumFields integer? Maximum fields or attributes per declaration, 0 through 64; defaults to 16.
--- @field maximumComponents integer? Maximum component definitions, 0 through 256; defaults to 32.
--- @field maximumEntityClasses integer? Maximum entity definitions, 0 through 256; defaults to 32.
--- @field maximumServices integer? Maximum service definitions, 0 through 256; defaults to 32.
--- @field maximumEvents integer? Maximum event definitions, 0 through 256; defaults to 32.
--- @field maximumTypes integer? Maximum named type definitions, 0 through 256; defaults to 32.
--- @field maximumOperations integer? Maximum operations per owner and resolved entity, 0 through 64; defaults to 16.
--- @field maximumBytes integer? Logical declaration/format byte capacity, at most 262144; defaults to 65536.
--- @field poolSize integer? Entity ordering-stream pool slots; defaults to zero.
--- @field maxStreams integer? Total stream count including control; defaults to 4096.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncSchema
--- @field protected logger SyncLogger? Owned diagnostic handle until cleanup.
--- @field private _budget SyncBudget Borrowed accounting scope for the frozen stream map.
--- @field private _reservation SyncReservation? Owned fixed declaration and format admission.
--- @field private _pendingWriter SyncByteWriter? Fenced default-encoding writer awaiting cleanup.
--- @field private _messages table<integer, SyncMessageType|false>? Insertion-order definition slots.
--- @field private _components table<integer, SyncComponent>? Insertion-order component definitions.
--- @field private _entities table<integer, SyncEntityClass>? Insertion-order entity definitions.
--- @field private _services table<integer, SyncService>? Insertion-order service definitions.
--- @field private _events table<integer, SyncEventType>? Insertion-order event definitions.
--- @field private _types table<integer, table>? Insertion-order named type records.
--- @field private _declaredStreams table<integer, table>? Explicit named stream records.
--- @field private _maximumMessages integer Maximum number of message declarations.
--- @field private _maximumFields integer Maximum field or attribute count per definition.
--- @field private _maximumComponents integer Maximum number of component declarations.
--- @field private _maximumEntityClasses integer Maximum number of entity declarations.
--- @field private _maximumServices integer Maximum number of service declarations.
--- @field private _maximumEvents integer Maximum number of event declarations.
--- @field private _maximumTypes integer Maximum number of named type declarations.
--- @field private _maximumOperations integer Maximum direct or resolved operations per declaration.
--- @field private _maximumBytes integer Reserved logical declaration/format bytes.
--- @field private _usedBytes integer Logical name and format bytes currently declared.
--- @field private _poolSize integer Number of entity-pool stream slots.
--- @field private _maxStreams integer Maximum streams including the control stream.
--- @field private _count integer Number of committed message declarations.
--- @field private _componentCount integer Number of retained component declarations.
--- @field private _entityCount integer Number of retained entity declarations.
--- @field private _serviceCount integer Number of retained service declarations.
--- @field private _eventCount integer Number of retained event declarations.
--- @field private _typeCount integer Number of retained named type declarations.
--- @field private _declaredStreamCount integer Number of explicitly declared stream names.
--- @field private _bindingCount integer Number of live per-owner message bindings.
--- @field private _streamMap SyncStreamMap? Owned frozen named-stream mapping.
--- @field private _frozen boolean Whether all declarations have been frozen.
--- @field private _closed boolean Whether schema use has been fenced.
--- @field private _busy boolean Whether freeze or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local Schema = Class.define("SyncSchema")

--- Checks a bounded whole number without coercion.
--- @param value any Candidate number.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether it is a finite integer within the bounds.
function Schema._inRange(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Initializes fixed message slots and derives the owned diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function Schema:_initialize(parent)
    for index = 1, self._maximumMessages do self._messages[index] = false end
    self.logger = LoggerFactory.derive(parent, "Schema")
end

--- Creates an independent declaration registry with fixed lifetime capacity.
--- Failed constructor rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncSchemaOptions Borrowed budget and optional limits.
--- @return SyncSchema schema Open independent declaration registry.
function Schema:new(options)
    assert(self == Schema, "invalid_schema_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_schema_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumMessages" or key == "maximumFields"
            or key == "maximumComponents" or key == "maximumEntityClasses" or key == "maximumServices"
            or key == "maximumEvents" or key == "maximumTypes"
            or key == "maximumOperations"
            or key == "maximumBytes" or key == "poolSize"
            or key == "maxStreams" or key == "logger",
            "invalid_schema_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_schema_budget")
    local budgetLimits = budget:getLimits()
    assert(budgetLimits:has("items") and budgetLimits:has("bytes"), "schema_budget_requires_items_and_bytes")
    local maximumMessages = options.maximumMessages
    local maximumFields = options.maximumFields
    local maximumComponents = options.maximumComponents
    local maximumEntityClasses = options.maximumEntityClasses
    local maximumServices = options.maximumServices
    local maximumEvents = options.maximumEvents
    local maximumTypes = options.maximumTypes
    local maximumOperations = options.maximumOperations
    local maximumBytes = options.maximumBytes
    local poolSize, maxStreams = options.poolSize, options.maxStreams
    if maximumMessages == nil then maximumMessages = 32 end
    if maximumFields == nil then maximumFields = 16 end
    if maximumComponents == nil then maximumComponents = 32 end
    if maximumEntityClasses == nil then maximumEntityClasses = 32 end
    if maximumServices == nil then maximumServices = 32 end
    if maximumEvents == nil then maximumEvents = 32 end
    if maximumTypes == nil then maximumTypes = 32 end
    if maximumOperations == nil then maximumOperations = 16 end
    if maximumBytes == nil then maximumBytes = 65536 end
    if poolSize == nil then poolSize = 0 end
    if maxStreams == nil then maxStreams = 4096 end
    assert(Schema._inRange(maximumMessages, 1, Limits.bootstrap():get("schemaMessages")),
        "invalid_schema_message_capacity")
    assert(Schema._inRange(maximumFields, 0, Limits.bootstrap():get("formatFields")),
        "invalid_schema_field_capacity")
    assert(Schema._inRange(maximumComponents, 0, Limits.bootstrap():get("schemaMessages")),
        "invalid_schema_component_capacity")
    assert(Schema._inRange(maximumEntityClasses, 0, Limits.bootstrap():get("schemaMessages")),
        "invalid_schema_entity_capacity")
    assert(Schema._inRange(maximumServices, 0, Limits.bootstrap():get("schemaMessages")),
        "invalid_schema_service_capacity")
    assert(Schema._inRange(maximumEvents, 0, Limits.bootstrap():get("schemaMessages")),
        "invalid_schema_event_capacity")
    assert(Schema._inRange(maximumTypes, 0, Limits.bootstrap():get("codecNamedTypes")),
        "invalid_schema_type_capacity")
    assert(Schema._inRange(maximumOperations, 0, Limits.bootstrap():get("formatFields")),
        "invalid_schema_operation_capacity")
    assert(Schema._inRange(maximumBytes, 0, Limits.bootstrap():get("schemaDeclarationBytes")),
        "invalid_schema_byte_capacity")
    assert(Schema._inRange(maxStreams, 1, 16777216), "invalid_stream_capacity")
    assert(Schema._inRange(poolSize, 0, maxStreams - 1), "invalid_stream_pool_size")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _messages = {}, _components = {}, _entities = {}, _services = {}, _events = {}, _types = {},
        _declaredStreams = {},
        _maximumMessages = maximumMessages,
        _maximumFields = maximumFields, _maximumComponents = maximumComponents,
        _maximumEntityClasses = maximumEntityClasses, _maximumServices = maximumServices,
        _maximumEvents = maximumEvents, _maximumTypes = maximumTypes,
        _maximumOperations = maximumOperations,
        _maximumBytes = maximumBytes, _usedBytes = 0, _poolSize = poolSize, _maxStreams = maxStreams,
        _count = 0, _componentCount = 0, _entityCount = 0, _serviceCount = 0, _eventCount = 0,
        _typeCount = 0, _declaredStreamCount = 0, _bindingCount = 0,
        _frozen = false, _closed = false, _busy = false,
    }, Schema)
    local admitted = Budget.reserve(budget, {
        items = 1 + maximumMessages * (7 + 8 * maximumFields), bytes = maximumBytes,
    })
    assert(admitted.ok, "schema_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(Schema._initialize, owner, parent)
    if not initialized then
        if not pcall(Schema.dispose, owner) then error(owner, 0) end
        error("schema_initialization_failed", 2)
    end
    return owner
end

--- Finds one schema-local definition by exact semantic name.
--- @param name string Validated semantic name.
--- @return SyncMessageType? definition Existing definition, absent when unknown.
function Schema:_find(name)
    for index = 1, self._count do
        local definition = self._messages[index]
        if definition._name == name then return definition end
    end
end

--- Interns a message definition or retrieves the existing compatible definition.
--- @param name string Nonempty bounded UTF-8 message name.
--- @param mode SyncDeliveryMode Declared delivery property.
--- @param stream string? Named stream or entity selector for sequenced/ordered; otherwise nil.
--- @return SyncMessageType definition Shared schema-local declaration.
function Schema:message(name, mode, stream)
    assert(not self._closed, "schema_closed")
    assert(not self._busy, "schema_in_use")
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    assert(mode == "unreliable" or mode == "sequenced" or mode == "reliable" or mode == "ordered",
        "invalid_message_delivery")
    local hasStream = mode == "sequenced" or mode == "ordered"
    assert((hasStream and (stream == "entity" or StreamMap._validName(stream)))
        or (not hasStream and stream == nil), "invalid_message_stream")
    local existing = self:_find(name)
    if existing then
        assert(existing._mode == mode and existing._stream == stream, "message_configuration_mismatch")
        return existing
    end
    assert(not self._frozen, "schema_frozen")
    assert(self._count < self._maximumMessages, "schema_message_capacity")
    local addedBytes = #name + (stream and #stream or 0) + 2
    assert(addedBytes <= self._maximumBytes - self._usedBytes, "schema_declaration_bytes_full")
    local definition = MessageType._create(self, name, mode, stream)
    self._count = self._count + 1
    self._messages[self._count] = definition
    self._usedBytes = self._usedBytes + addedBytes
    return definition
end

--- Resolves one definition by name without creating declarations.
--- @param name any Candidate semantic name.
--- @return SyncMessageType? definition Existing declaration, absent on failure.
--- @return string? reason Closed, invalid identifier or missing name.
function Schema:getMessage(name)
    if self._closed then return nil, "schema_closed" end
    if not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    local definition = self:_find(name)
    if not definition then return nil, "message_not_found" end
    return definition
end

--- Reads one declaration in its stable schema-local declaration order.
--- @param index any One-based declaration position, not a wire message ID.
--- @return SyncMessageType? definition Existing definition, absent on failure.
--- @return string? reason Closed or invalid position.
function Schema:getMessageAt(index)
    if self._closed then return nil, "schema_closed" end
    if not Schema._inRange(index, 1, self._count) then return nil, "invalid_message_index" end
    return self._messages[index]
end

--- Interns a bounded component declaration within this schema.
--- @param name string Nonempty bounded UTF-8 component name.
--- @return SyncComponent component Shared schema-local declaration.
function Schema:component(name)
    assert(not self._closed, "schema_closed")
    assert(not self._busy, "schema_in_use")
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    for index = 1, self._componentCount do
        local component = self._components[index]
        if component._name == name then return component end
    end
    assert(not self._frozen, "schema_frozen")
    assert(self._componentCount < self._maximumComponents, "schema_component_capacity")
    local addedBytes = #name + 1
    assert(addedBytes <= self._maximumBytes - self._usedBytes, "schema_declaration_bytes_full")
    local component = Component._create(self, name)
    local admitted = Budget.reserve(self._budget, { items = 4 + 5 * self._maximumFields })
    assert(admitted.ok, "component_capacity_unavailable")
    component._reservation = admitted.value
    self._componentCount = self._componentCount + 1
    self._components[self._componentCount] = component
    if not pcall(Component._initialize, component) then
        if not pcall(Component._retire, component) then self._closed = true; error(self, 0) end
        self._components[self._componentCount] = nil
        self._componentCount = self._componentCount - 1
        error("component_initialization_failed", 2)
    end
    self._usedBytes = self._usedBytes + addedBytes
    return component
end

--- Resolves one component by semantic name without creating declarations.
--- @param name any Candidate semantic name.
--- @return SyncComponent? component Existing declaration, absent on failure.
--- @return string? reason Closed, invalid identifier or missing name.
function Schema:getComponent(name)
    if self._closed then return nil, "schema_closed" end
    if not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    for index = 1, self._componentCount do
        if self._components[index]._name == name then return self._components[index] end
    end
    return nil, "component_not_found"
end

--- Reads one component in stable schema-local declaration order.
--- @param index any One-based declaration position.
--- @return SyncComponent? component Existing declaration, absent on failure.
--- @return string? reason Closed or invalid position.
function Schema:getComponentAt(index)
    if self._closed then return nil, "schema_closed" end
    if not Schema._inRange(index, 1, self._componentCount) then return nil, "invalid_component_index" end
    return self._components[index]
end

--- Reads the number of schema-local component declarations.
--- @return integer? count Number of components, absent after retirement begins.
--- @return string? reason schema_closed after retirement begins.
function Schema:getComponentCount()
    if self._closed then return nil, "schema_closed" end
    return self._componentCount
end

--- Interns a bounded entity declaration with an optional earlier same-schema base.
--- @param name string Nonempty bounded UTF-8 entity name.
--- @param base SyncEntityClass? Earlier same-schema base; defaults to a root declaration.
--- @return SyncEntityClass entityClass Shared schema-local declaration.
function Schema:entityClass(name, base)
    assert(not self._closed, "schema_closed")
    assert(not self._busy, "schema_in_use")
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    assert(base == nil or (getmetatable(base) == EntityClass and base._schema == self),
        "invalid_entity_base")
    for index = 1, self._entityCount do
        local entityClass = self._entities[index]
        if entityClass._name == name then
            assert(entityClass._base == base, "entity_base_mismatch")
            return entityClass
        end
    end
    assert(not self._frozen, "schema_frozen")
    assert(self._entityCount < self._maximumEntityClasses, "schema_entity_capacity")
    local addedBytes = #name + 1
    assert(addedBytes <= self._maximumBytes - self._usedBytes, "schema_declaration_bytes_full")
    local entityClass = EntityClass._create(self, name, self._entityCount + 1, base)
    local admitted = Budget.reserve(self._budget, {
        items = 3 + 20 * self._maximumFields + entityClass._componentLimit + self._maximumOperations,
    })
    assert(admitted.ok, "entity_capacity_unavailable")
    entityClass._reservation = admitted.value
    self._entityCount = self._entityCount + 1
    self._entities[self._entityCount] = entityClass
    if not pcall(EntityClass._initialize, entityClass) then
        if not pcall(EntityClass._retire, entityClass) then self._closed = true; error(self, 0) end
        self._entities[self._entityCount] = nil
        self._entityCount = self._entityCount - 1
        error("entity_initialization_failed", 2)
    end
    self._usedBytes = self._usedBytes + addedBytes
    return entityClass
end

--- Resolves an entity declaration by name without creating it.
--- @param name any Candidate semantic name.
--- @return SyncEntityClass? entityClass Existing declaration, absent on failure.
--- @return string? reason Closed, invalid identifier or missing name.
function Schema:getEntityClass(name)
    if self._closed then return nil, "schema_closed" end
    if not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    for index = 1, self._entityCount do
        if self._entities[index]._name == name then return self._entities[index] end
    end
    return nil, "entity_class_not_found"
end

--- Reads an entity declaration in stable schema-local order.
--- @param index any One-based declaration position.
--- @return SyncEntityClass? entityClass Existing declaration, absent on failure.
--- @return string? reason Closed or invalid position.
function Schema:getEntityClassAt(index)
    if self._closed then return nil, "schema_closed" end
    if not Schema._inRange(index, 1, self._entityCount) then return nil, "invalid_entity_class_index" end
    return self._entities[index]
end

--- Reads the number of schema-local entity declarations.
--- @return integer? count Number of entities, absent after retirement begins.
--- @return string? reason schema_closed after retirement begins.
function Schema:getEntityClassCount()
    if self._closed then return nil, "schema_closed" end
    return self._entityCount
end

--- Interns a bounded service declaration within this schema.
--- @param name string Nonempty bounded UTF-8 service name.
--- @return SyncService service Shared schema-local declaration.
function Schema:service(name)
    assert(not self._closed, "schema_closed")
    assert(not self._busy, "schema_in_use")
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    for index = 1, self._serviceCount do
        local service = self._services[index]
        if service._name == name then return service end
    end
    assert(not self._frozen, "schema_frozen")
    assert(self._serviceCount < self._maximumServices, "schema_service_capacity")
    local addedBytes = #name + 1
    assert(addedBytes <= self._maximumBytes - self._usedBytes, "schema_declaration_bytes_full")
    local service = Service._create(self, name)
    local admitted = Budget.reserve(self._budget, { items = 2 })
    assert(admitted.ok, "service_capacity_unavailable")
    service._reservation = admitted.value
    self._serviceCount = self._serviceCount + 1
    self._services[self._serviceCount] = service
    if not pcall(Service._initialize, service) then
        if not pcall(Service._retire, service) then self._closed = true; error(self, 0) end
        self._services[self._serviceCount] = nil
        self._serviceCount = self._serviceCount - 1
        error("service_initialization_failed", 2)
    end
    self._usedBytes = self._usedBytes + addedBytes
    return service
end

--- Resolves one service by name without creating declarations.
--- @param name any Candidate semantic name.
--- @return SyncService? service Existing declaration, absent on failure.
--- @return string? reason Closed, invalid identifier or missing name.
function Schema:getService(name)
    if self._closed then return nil, "schema_closed" end
    if not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    for index = 1, self._serviceCount do
        if self._services[index]._name == name then return self._services[index] end
    end
    return nil, "service_not_found"
end

--- Reads one service in stable schema-local declaration order.
--- @param index any One-based declaration position.
--- @return SyncService? service Existing declaration, absent on failure.
--- @return string? reason Closed or invalid position.
function Schema:getServiceAt(index)
    if self._closed then return nil, "schema_closed" end
    if not Schema._inRange(index, 1, self._serviceCount) then return nil, "invalid_service_index" end
    return self._services[index]
end

--- Reads the number of schema-local service declarations.
--- @return integer? count Number of services, absent after retirement begins.
--- @return string? reason schema_closed after retirement begins.
function Schema:getServiceCount()
    if self._closed then return nil, "schema_closed" end
    return self._serviceCount
end

--- Interns a bounded typed event declaration within this schema.
--- @param name string Nonempty bounded UTF-8 event name.
--- @return SyncEventType event Shared schema-local declaration.
function Schema:event(name)
    assert(not self._closed, "schema_closed")
    assert(not self._busy, "schema_in_use")
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    for index = 1, self._eventCount do
        local event = self._events[index]
        if event._name == name then return event end
    end
    assert(not self._frozen, "schema_frozen")
    assert(self._eventCount < self._maximumEvents, "schema_event_capacity")
    local addedBytes = #name + 1
    assert(addedBytes <= self._maximumBytes - self._usedBytes, "schema_declaration_bytes_full")
    local event = EventType._create(self, name)
    local admitted = Budget.reserve(self._budget, { items = 2 + 5 * self._maximumFields })
    assert(admitted.ok, "event_capacity_unavailable")
    event._reservation = admitted.value
    self._eventCount = self._eventCount + 1
    self._events[self._eventCount] = event
    if not pcall(EventType._initialize, event) then
        if not pcall(EventType._retire, event) then self._closed = true; error(self, 0) end
        self._events[self._eventCount] = nil
        self._eventCount = self._eventCount - 1
        error("event_initialization_failed", 2)
    end
    self._usedBytes = self._usedBytes + addedBytes
    return event
end

--- Resolves one event by name without creating declarations.
--- @param name any Candidate semantic name.
--- @return SyncEventType? event Existing declaration, absent on failure.
--- @return string? reason Closed, invalid identifier or missing name.
function Schema:getEvent(name)
    if self._closed then return nil, "schema_closed" end
    if not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    for index = 1, self._eventCount do
        if self._events[index]._name == name then return self._events[index] end
    end
    return nil, "event_not_found"
end

--- Reads one event in stable schema-local declaration order.
--- @param index any One-based declaration position.
--- @return SyncEventType? event Existing declaration, absent on failure.
--- @return string? reason Closed or invalid position.
function Schema:getEventAt(index)
    if self._closed then return nil, "schema_closed" end
    if not Schema._inRange(index, 1, self._eventCount) then return nil, "invalid_event_index" end
    return self._events[index]
end

--- Reads the number of schema-local event declarations.
--- @return integer? count Number of events, absent after retirement begins.
--- @return string? reason schema_closed after retirement begins.
function Schema:getEventCount()
    if self._closed then return nil, "schema_closed" end
    return self._eventCount
end

--- Counts explicit messages and, when selected, service-operation and event payloads.
--- @param includeServiceEvents boolean Whether generated payload declarations are included.
--- @return integer count Number of selected payload definitions.
function Schema:_bindingCountFor(includeServiceEvents)
    local count = self._count
    if includeServiceEvents then
        count = count + self._eventCount
        for index = 1, self._serviceCount do count = count + self._services[index]._operationCount end
    end
    return count
end

--- Resolves one frozen explicit or generated payload definition in stable binding order.
--- @param index integer One-based selected payload position.
--- @param includeServiceEvents boolean Whether generated payload declarations are included.
--- @return "message"|"service_operation"|"event" origin Declaration kind.
--- @return SyncMessageType|SyncOperation|SyncEventType definition Frozen declaration.
--- @return string? owner Semantic service name for a service operation.
--- @return SyncDeliveryMode mode Frozen delivery mode.
--- @return string? stream Named selector, entity selector or nil.
--- @return SyncFormat format Borrowed positional payload format.
function Schema:_bindingDefinitionAt(index, includeServiceEvents)
    if index <= self._count then
        local definition = assert(self:getMessageAt(index))
        local mode, stream = definition:getDelivery()
        return "message", definition, nil, mode, stream, assert(definition:getFormat())
    end
    assert(includeServiceEvents, "generated_message_index_invariant")
    index = index - self._count
    for serviceIndex = 1, self._serviceCount do
        local service = self._services[serviceIndex]
        if index <= service._operationCount then
            local operation = service._operations[index]
            local _, _, _, mode, stream = operation:getPolicy()
            return "service_operation", operation, service:getName(), mode, stream, assert(operation:getFormat())
        end
        index = index - service._operationCount
    end
    local event = assert(self._events[index], "generated_message_index_invariant")
    local _, mode, stream = event:getPolicy()
    return "event", event, nil, mode, stream, assert(event:getFormat())
end

--- Interns a qualified named wire type within this schema.
--- @param name string ASCII type identifier of at most 64 bytes.
--- @param inner SyncWireType Qualified immutable underlying wire type.
--- @return SyncNamedWireType named Immutable schema-local named type.
function Schema:namedType(name, inner)
    assert(not self._closed, "schema_closed")
    assert(not self._busy, "schema_in_use")
    assert(type(name) == "string" and #name <= 64
        and name:match("^[A-Za-z_][A-Za-z0-9_]*$"), "invalid_named_type_name")
    assert(WireType.isQualified(inner), "unqualified_named_type")
    local signature = inner:getSignature()
    for index = 1, self._typeCount do
        local entry = self._types[index]
        if entry.name == name then
            assert(entry.innerSignature == signature, "named_type_configuration_mismatch")
            return entry.named
        end
    end
    assert(not self._frozen, "schema_frozen")
    assert(self._typeCount < self._maximumTypes, "schema_type_capacity")
    local addedBytes = #name + 6 + #name + #signature
    assert(addedBytes <= self._maximumBytes - self._usedBytes, "schema_declaration_bytes_full")
    local admitted = Budget.reserve(self._budget, { items = 4 })
    assert(admitted.ok, "named_type_capacity_unavailable")
    local entry = { name = name, innerSignature = signature, reservation = admitted.value }
    self._typeCount = self._typeCount + 1
    self._types[self._typeCount] = entry
    local created, named = pcall(WireType.named, name, inner)
    if not created then
        if not pcall(Schema._retireType, entry) then self._closed = true; error(self, 0) end
        self._types[self._typeCount] = nil
        self._typeCount = self._typeCount - 1
        error(named, 0)
    end
    entry.named = named
    self._usedBytes = self._usedBytes + addedBytes
    return named
end

--- Releases one retained named type record and its reservation.
--- @param entry table Owned named type record.
--- @return nil
function Schema._retireType(entry)
    entry.name, entry.innerSignature, entry.named = nil, nil, nil
    if entry.reservation then
        assert(entry.reservation:release().ok, "named_type_reservation_release_failed")
        entry.reservation = nil
    end
end

--- Resolves one named type by its exact ASCII name.
--- @param name any Candidate name.
--- @return SyncNamedWireType? named Existing named type, absent on failure.
--- @return string? reason Closed, invalid name or unknown type.
function Schema:getNamedType(name)
    if self._closed then return nil, "schema_closed" end
    if type(name) ~= "string" or #name > 64 or not name:match("^[A-Za-z_][A-Za-z0-9_]*$") then
        return nil, "invalid_named_type_name"
    end
    for index = 1, self._typeCount do
        local entry = self._types[index]
        if entry.name == name then return entry.named end
    end
    return nil, "named_type_not_found"
end

--- Reads one named type in stable schema-local declaration order.
--- @param index any One-based declaration position.
--- @return SyncNamedWireType? named Existing named type, absent on failure.
--- @return string? reason Closed or invalid position.
function Schema:getNamedTypeAt(index)
    if self._closed then return nil, "schema_closed" end
    if not Schema._inRange(index, 1, self._typeCount) then return nil, "invalid_named_type_index" end
    return self._types[index].named
end

--- Reads the number of schema-local named type declarations.
--- @return integer? count Number of named types, absent after retirement begins.
--- @return string? reason schema_closed after retirement begins.
function Schema:getNamedTypeCount()
    if self._closed then return nil, "schema_closed" end
    return self._typeCount
end

--- Interns an explicit named ordering stream for the frozen schema.
--- @param name string Nonreserved bounded UTF-8 stream name.
--- @return string name The exact stream selector for use in declarations.
function Schema:stream(name)
    assert(not self._closed, "schema_closed")
    assert(not self._busy, "schema_in_use")
    assert(StreamMap._validName(name), "invalid_stream_name")
    for index = 1, self._declaredStreamCount do
        if self._declaredStreams[index].name == name then return name end
    end
    assert(not self._frozen, "schema_frozen")
    assert(self._declaredStreamCount < Limits.bootstrap():get("schemaNamedStreams")
        and self._declaredStreamCount < self._maxStreams - self._poolSize - 1, "schema_stream_capacity")
    local bytes = #name + 1
    assert(bytes <= self._maximumBytes - self._usedBytes, "schema_declaration_bytes_full")
    local admitted = Budget.reserve(self._budget, { items = 2 })
    assert(admitted.ok, "schema_stream_capacity_unavailable")
    self._declaredStreamCount = self._declaredStreamCount + 1
    self._declaredStreams[self._declaredStreamCount] = { name = name, reservation = admitted.value }
    self._usedBytes = self._usedBytes + bytes
    return name
end

--- Prepares direct operation formats and collects their canonical stream names.
--- @param owner SyncComponent|SyncEntityClass|SyncService Declaration containing direct operations.
--- @param formats table<SyncOperation, SyncFormat> Tentative operation format map.
--- @param names string[] Tentative unique named streams.
--- @param seen table<string, boolean> Tentative stream-name index.
--- @return boolean usesEntity Whether an operation uses the entity-pool selector.
function Schema._prepareOperations(owner, formats, names, seen)
    local usesEntity = false
    for index = 1, owner._operationCount do
        local operation = owner._operations[index]
        local format, stream = operation:_prepare()
        formats[operation] = format
        if stream == "entity" then
            usesEntity = true
        elseif stream and not seen[stream] then
            seen[stream], names[#names + 1] = true, stream
        end
    end
    return usesEntity
end

--- Builds tentative formats and the canonical stream map without mutating declarations.
--- @return SyncFormat[] formats Tentative immutable positional formats in declaration order.
--- @return SyncStreamMap streams Owned canonical stream map.
--- @return SyncComponentFormats[] componentFormats Tentative component formats in declaration order.
--- @return SyncEntityResolvedAttributes[] entityAttributes Tentative resolved entity attributes.
--- @return integer formatBytes Aggregate additional component and entity format bytes.
--- @return table<SyncOperation, SyncFormat> operationFormats Tentative direct operation formats.
--- @return SyncFormat[] eventFormats Tentative typed event payload formats.
function Schema:_prepareFreeze()
    local formats, names, seen, usesEntity = {}, {}, {}, false
    local componentFormats, operationFormats, eventFormats = {}, {}, {}
    local entityAttributes, formatBytes = {}, 0
    for index = 1, self._declaredStreamCount do
        local name = self._declaredStreams[index].name
        seen[name], names[#names + 1] = true, name
    end
    for index = 1, self._componentCount do
        local component = self._components[index]
        local projection = component:_prepareFormats(self._maximumBytes - self._usedBytes - formatBytes)
        componentFormats[index], formatBytes = projection, formatBytes + projection.bytes
        if Schema._prepareOperations(component, operationFormats, names, seen) then usesEntity = true end
    end
    for index = 1, self._serviceCount do
        if Schema._prepareOperations(self._services[index], operationFormats, names, seen) then usesEntity = true end
    end
    for index = 1, self._eventCount do
        local format, stream = self._events[index]:_prepare()
        eventFormats[index] = format
        if stream and not seen[stream] then seen[stream], names[#names + 1] = true, stream end
    end
    for index = 1, self._entityCount do
        local entityClass = self._entities[index]
        if Schema._prepareOperations(entityClass, operationFormats, names, seen) then usesEntity = true end
        local resolved = entityClass:_prepare(entityAttributes, self._maximumBytes - self._usedBytes - formatBytes)
        entityAttributes[index], formatBytes = resolved, formatBytes + resolved.bytes
    end
    for index = 1, self._count do
        local definition = self._messages[index]
        local fields = {}
        for field = 1, definition._count do fields[field] = { "f" .. field, definition._types[field] } end
        formats[index] = Format:new(fields)
        local stream = definition._stream
        if stream == "entity" then
            usesEntity = true
        elseif stream and not seen[stream] then
            seen[stream] = true
            names[#names + 1] = stream
        end
    end
    assert(not usesEntity or self._poolSize > 0, "schema_entity_pool_required")
    local streams = StreamMap:new({
        budget = self._budget, names = names, poolSize = self._poolSize,
        maxStreams = self._maxStreams, logger = self.logger,
    })
    return formats, streams, componentFormats, entityAttributes, formatBytes, operationFormats, eventFormats
end

--- Validates and freezes all message declarations atomically.
--- @return boolean frozen Whether the schema is frozen, including a repeated call.
function Schema:freeze()
    assert(not self._closed, "schema_closed")
    assert(not self._busy, "schema_in_use")
    if self._frozen then return true end
    self._busy = true
    local prepared, formats, streams, componentFormats, entityAttributes, formatBytes, operationFormats, eventFormats =
        pcall(Schema._prepareFreeze, self)
    self._busy = false
    if not prepared then error(formats, 0) end
    self._streamMap = streams
    for index = 1, self._count do self._messages[index]._format = formats[index] end
    for index = 1, self._componentCount do
        local component, projection = self._components[index], componentFormats[index]
        component._format, component._clientFormat, component._clientCount =
            projection.format, projection.clientFormat, projection.clientCount
    end
    for index = 1, self._entityCount do self._entities[index]._resolved = entityAttributes[index] end
    for operation, format in next, operationFormats do operation._format = format end
    for index = 1, self._eventCount do self._events[index]._format = eventFormats[index] end
    self._usedBytes = self._usedBytes + formatBytes
    self._frozen = true
    return true
end

--- Resolves a frozen named stream without exposing the owned stream-map handle.
--- @param name any Candidate named stream.
--- @return integer? id Canonical stream ID, absent on failure.
--- @return string? reason Closed, not frozen or stream-map refusal.
function Schema:getStreamId(name)
    if self._closed then return nil, "schema_closed" end
    if not self._frozen then return nil, "schema_not_frozen" end
    return self._streamMap:getId(name)
end

--- Resolves an entity-pool slot after freeze without allocating per-slot objects.
--- @param index any Zero-based entity-pool slot.
--- @return integer? id Canonical entity-pool stream ID, absent on failure.
--- @return string? reason Closed, not frozen or stream-map refusal.
function Schema:getEntityStreamId(index)
    if self._closed then return nil, "schema_closed" end
    if not self._frozen then return nil, "schema_not_frozen" end
    return self._streamMap:getPoolId(index)
end

--- Reads finite declaration usage and freeze state without advancing work.
--- @return integer? count Message declaration count, absent after retirement begins.
--- @return integer|string bytes Admitted logical bytes or schema_closed.
--- @return boolean? frozen Whether the complete schema has been frozen.
function Schema:getStatus()
    if self._closed then return nil, "schema_closed" end
    return self._count, self._usedBytes, self._frozen
end

--- Retains the frozen definition owner for a dependent per-owner binding.
--- @return nil
function Schema:_acquireBinding()
    assert(not self._closed and self._frozen, "schema_not_available")
    assert(not self._busy, "schema_in_use")
    assert(self._bindingCount < Limits.bootstrap():get("budgetReservations"), "schema_binding_capacity")
    self._bindingCount = self._bindingCount + 1
end

--- Releases one previously acquired binding dependency without retiring this schema.
--- @return nil
function Schema:_releaseBinding()
    assert(self._bindingCount > 0, "schema_binding_invariant")
    self._bindingCount = self._bindingCount - 1
end

--- Retires the owned stream map, declarations, diagnostics and capacity in retryable stages.
--- @return nil
function Schema:_retire()
    if self._pendingWriter then self._pendingWriter:dispose(); self._pendingWriter = nil end
    if self._streamMap then self._streamMap:dispose(); self._streamMap = nil end
    if self._events then
        for index = 1, self._eventCount do self._events[index]:_retire() end
        self._events = nil
    end
    if self._services then
        for index = 1, self._serviceCount do self._services[index]:_retire() end
        self._services = nil
    end
    if self._entities then
        for index = 1, self._entityCount do self._entities[index]:_retire() end
        self._entities = nil
    end
    if self._components then
        for index = 1, self._componentCount do self._components[index]:_retire() end
        self._components = nil
    end
    if self._types then
        for index = 1, self._typeCount do Schema._retireType(self._types[index]) end
        self._types = nil
    end
    if self._declaredStreams then
        for index = 1, self._declaredStreamCount do
            local entry = self._declaredStreams[index]
            entry.name = nil
            if entry.reservation then
                assert(entry.reservation:release().ok, "schema_stream_reservation_release_failed")
                entry.reservation = nil
            end
        end
        self._declaredStreams = nil
    end
    if self._messages then
        for index = 1, self._count do self._messages[index]:_retire() end
        self._messages = nil
    end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "schema_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences declarations and retires only owned resources; cleanup failure can be retried.
--- @return nil
function Schema:dispose()
    if self._busy then error("schema_in_use", 2) end
    if self._bindingCount > 0 then error("schema_binding_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._busy = true, true
    local retired = pcall(Schema._retire, self)
    self._busy = false
    if not retired then error("schema_disposal_failed", 2) end
end

return Schema
