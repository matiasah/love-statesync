--- Defines a bounded schema-owned component and its ordered typed attributes.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local Format = require("statesync.codec.Format")
local Identifier = require("statesync.schema.Identifier")
local Operation = require("statesync.schema.Operation")

--- @class SyncComponent
--- @field private _schema SyncSchema Owning declaration registry.
--- @field private _reservation SyncReservation? Owned declaration-slot admission.
--- @field private _name string? Semantic name until owner retirement.
--- @field private _names table<integer, string|false>? Attribute names in declaration order.
--- @field private _types table<integer, SyncWireType|false>? Qualified attribute types.
--- @field private _audiences table<integer, string|false>? Attribute audience policies.
--- @field private _sends table<integer, string|false>? Attribute send policies.
--- @field private _count integer Number of declared attributes.
--- @field private _format SyncFormat? Borrowed immutable positional format after freeze.
--- @field private _operations table<integer, SyncOperation>? Direct operation declarations.
--- @field private _operationCount integer Number of direct operations.
--- @diagnostic disable-next-line: assign-type-mismatch
local Component = Class.define("SyncComponent")

--- Creates a component after schema validation and budget admission.
--- @param schema SyncSchema Owning declaration registry.
--- @param name string Validated semantic identifier.
--- @return SyncComponent component New schema-owned component.
function Component._create(schema, name)
    return setmetatable({ _schema = schema, _name = name, _count = 0, _operationCount = 0 }, Component)
end

--- Initializes fixed attribute slots after their capacity is admitted.
--- @return nil
function Component:_initialize()
    self._names, self._types, self._audiences, self._sends, self._operations = {}, {}, {}, {}, {}
    for index = 1, self._schema._maximumFields do
        self._names[index], self._types[index] = false, false
        self._audiences[index], self._sends[index] = false, false
    end
end

--- Declares a unique operation owned by this component.
--- @param name string Nonempty bounded UTF-8 operation name.
--- @return SyncOperation operation New owner-local declaration.
function Component:operation(name)
    return Operation._declare(self, name)
end

--- Reads the number of directly declared operations.
--- @return integer? count Direct operations, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function Component:getOperationCount()
    if self._schema._closed then return nil, "schema_closed" end
    return self._operationCount
end

--- Reads a direct operation by declaration position.
--- @param index any One-based direct operation position.
--- @return SyncOperation? operation Declared operation, absent on failure.
--- @return string? reason Closed or invalid position.
function Component:getOperation(index)
    if self._schema._closed then return nil, "schema_closed" end
    if type(index) ~= "number" or index < 1 or index > self._operationCount or index % 1 ~= 0 then
        return nil, "invalid_operation_index"
    end
    return self._operations[index]
end

--- Appends one typed attribute and captures its audience and send policy.
--- @param name string Nonempty bounded UTF-8 attribute name.
--- @param wireType SyncWireType Qualified immutable wire declaration.
--- @param options table? Audience and send policies; defaults to all and onChange.
--- @return SyncComponent component This declaration for chaining.
function Component:attribute(name, wireType, options)
    return Component._appendAttribute(self, name, wireType, options,
        "duplicate_component_attribute", "component_attribute_capacity")
end

--- Appends a validated attribute to a schema-owned declaration.
--- @param owner SyncComponent|SyncEntityClass Declaration receiving the attribute.
--- @param name string Nonempty bounded UTF-8 attribute name.
--- @param wireType SyncWireType Qualified immutable wire declaration.
--- @param options table? Audience and send policies; defaults to all and onChange.
--- @param duplicateReason string Stable duplicate-attribute error.
--- @param capacityReason string Stable attribute-capacity error.
--- @return SyncComponent|SyncEntityClass declaration This declaration for chaining.
function Component._appendAttribute(owner, name, wireType, options, duplicateReason, capacityReason)
    local self = owner
    local schema = self._schema
    assert(not schema._closed, "schema_closed")
    assert(not schema._busy, "schema_in_use")
    assert(not schema._frozen, "schema_frozen")
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    assert(WireType.isQualified(wireType), "unqualified_schema_attribute_type")
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_attribute_options")
    for key in next, options do
        assert(key == "audience" or key == "send", "unsupported_attribute_option")
    end
    local audience, send = options.audience, options.send
    if audience == nil then audience = "all" end
    if send == nil then send = "onChange" end
    assert(audience == "all" or audience == "owner" or audience == "others" or audience == "server",
        "invalid_attribute_audience")
    assert(send == "onChange" or send == "initial", "invalid_attribute_send")
    for index = 1, self._count do assert(self._names[index] ~= name, duplicateReason) end
    assert(self._count < schema._maximumFields, capacityReason)
    local index = self._count + 1
    local addedBytes = #name + #wireType:getSignature() + 2 + #("f" .. index)
    assert(addedBytes <= schema._maximumBytes - schema._usedBytes, "schema_declaration_bytes_full")
    self._names[index], self._types[index] = name, wireType
    self._audiences[index], self._sends[index] = audience, send
    self._count, schema._usedBytes = index, schema._usedBytes + addedBytes
    return self
end

--- Reads the exact component name while its schema remains live.
--- @return string? name Declared name, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function Component:getName()
    if self._schema._closed then return nil, "schema_closed" end
    return self._name
end

--- Reads the current ordered attribute count.
--- @return integer? count Declared attributes, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function Component:getAttributeCount()
    if self._schema._closed then return nil, "schema_closed" end
    return self._count
end

--- Reads one attribute without exposing mutable declaration storage.
--- @param index any One-based attribute position.
--- @return string? name Semantic name, absent on failure.
--- @return SyncWireType|string wireType Qualified type or stable failure reason.
--- @return string? audience Declared visibility audience.
--- @return string? send Declared send policy.
function Component:getAttribute(index)
    if self._schema._closed then return nil, "schema_closed" end
    if type(index) ~= "number" or index < 1 or index > self._count or index % 1 ~= 0 then
        return nil, "invalid_component_attribute_index"
    end
    return self._names[index], self._types[index], self._audiences[index], self._sends[index]
end

--- Builds a tentative immutable format without publishing it.
--- @return SyncFormat format Positional attribute format.
function Component:_prepareFormat()
    local fields = {}
    for index = 1, self._count do fields[index] = { "f" .. index, self._types[index] } end
    return Format:new(fields)
end

--- Borrows the immutable positional format after whole-schema freeze.
--- @return SyncFormat? format Borrowed format, valid while the schema remains live.
--- @return string? reason schema_not_frozen or schema_closed.
function Component:getFormat()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._format
end

--- Retires component storage and its admission after the parent fences access.
--- @return nil
function Component:_retire()
    if self._operations then
        for index = 1, self._operationCount do self._operations[index]:_retire() end
        self._operations = nil
    end
    self._name, self._names, self._types, self._audiences, self._sends, self._format =
        nil, nil, nil, nil, nil, nil
    if self._reservation then
        assert(self._reservation:release().ok, "component_reservation_release_failed")
        self._reservation = nil
    end
    self._count = 0
end

return Component
