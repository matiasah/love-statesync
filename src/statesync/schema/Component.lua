--- Defines a bounded schema-owned component and its ordered typed attributes.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local ByteWriter = require("statesync.codec.ByteWriter")
local Format = require("statesync.codec.Format")
local Identifier = require("statesync.schema.Identifier")
local Operation = require("statesync.schema.Operation")

--- @class SyncComponentFormats
--- @field format SyncFormat Complete local positional format.
--- @field clientFormat SyncFormat Positional format excluding server-only attributes.
--- @field clientCount integer Number of attributes visible to at least one client audience.
--- @field bytes integer Additional declaration bytes charged for a distinct client format.

--- @class SyncComponent
--- @field private _schema SyncSchema Owning declaration registry.
--- @field private _reservation SyncReservation? Owned declaration-slot admission.
--- @field private _name string? Semantic name until owner retirement.
--- @field private _names table<integer, string|false>? Attribute names in declaration order.
--- @field private _types table<integer, SyncWireType|false>? Qualified attribute types.
--- @field private _audiences table<integer, string|false>? Attribute audience policies.
--- @field private _sends table<integer, string|false>? Attribute send policies.
--- @field private _defaults table<integer, string|false>? Encoded explicit defaults, or false when omitted.
--- @field private _count integer Number of declared attributes.
--- @field private _format SyncFormat? Borrowed immutable positional format after freeze.
--- @field private _clientFormat SyncFormat? Borrowed client-visible positional format after freeze.
--- @field private _clientCount integer? Number of client-visible attributes after freeze.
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
    self._names, self._types, self._audiences, self._sends, self._defaults, self._operations = {}, {}, {}, {}, {}, {}
    for index = 1, self._schema._maximumFields do
        self._names[index], self._types[index] = false, false
        self._audiences[index], self._sends[index] = false, false
        self._defaults[index] = false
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
--- @param options table? Optional default, audience and send policies; defaults to type zero, all and onChange.
--- @return SyncComponent component This declaration for chaining.
function Component:attribute(name, wireType, options)
    return Component._appendAttribute(self, name, wireType, options,
        "duplicate_component_attribute", "component_attribute_capacity")
end

--- Appends a validated attribute to a schema-owned declaration.
--- @param owner SyncComponent|SyncEntityClass|SyncEventType Declaration receiving the attribute.
--- @param name string Nonempty bounded UTF-8 attribute name.
--- @param wireType SyncWireType Qualified immutable wire declaration.
--- @param options table? Optional default, audience and send policies; defaults to type zero, all and onChange.
--- @param duplicateReason string Stable duplicate-attribute error.
--- @param capacityReason string Stable attribute-capacity error.
--- @return SyncComponent|SyncEntityClass|SyncEventType declaration This declaration for chaining.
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
        assert(key == "audience" or key == "send" or key == "default", "unsupported_attribute_option")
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
    local value = rawget(options, "default")
    local defaultBytes, defaultLength = false, 0
    if value ~= nil then
        local bits = wireType:measure(value, 0)
        assert(bits ~= nil, "invalid_attribute_default")
        defaultLength = math.ceil(bits / 8)
    end
    local addedBytes = #name + #wireType:getSignature() + 2 + #("f" .. index) + defaultLength
    assert(addedBytes <= schema._maximumBytes - schema._usedBytes, "schema_declaration_bytes_full")
    if value ~= nil then defaultBytes = Component._encodeDefault(schema, wireType, value, defaultLength) end
    self._names[index], self._types[index] = name, wireType
    self._audiences[index], self._sends[index] = audience, send
    self._defaults[index] = defaultBytes
    self._count, schema._usedBytes = index, schema._usedBytes + addedBytes
    return self
end

--- Encodes a validated default into immutable bytes using an admitted temporary writer.
--- @param schema SyncSchema Owning declaration registry.
--- @param wireType SyncWireType Qualified attribute type.
--- @param value any Validated local default value.
--- @param length integer Expected canonical encoded byte count.
--- @return string bytes Immutable canonical default bytes.
function Component._encodeDefault(schema, wireType, value, length)
    local writer = ByteWriter:new({ budget = schema._budget, capacity = math.max(1, length),
        integer64 = wireType:getInteger64Requirement(), logger = schema.logger })
    local called, bytes = pcall(Component._writeDefault, writer, wireType, value)
    if not pcall(ByteWriter.dispose, writer) then
        schema._pendingWriter, schema._closed = writer, true
        error(schema, 0)
    end
    assert(called and type(bytes) == "string" and #bytes == length, "attribute_default_encoding_failed")
    return bytes
end

--- Writes one validated default to an exclusively borrowed writer.
--- @param writer SyncByteWriter Fresh admitted writer.
--- @param wireType SyncWireType Qualified attribute type.
--- @param value any Validated local default.
--- @return string bytes Canonical encoded bytes including final zero padding.
function Component._writeDefault(writer, wireType, value)
    assert(wireType:write(writer, value), "attribute_default_write_failed")
    return assert(writer:finish())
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
--- @return string? defaultBytes Canonical explicit default, or nil when omitted.
function Component:getAttribute(index)
    if self._schema._closed then return nil, "schema_closed" end
    if type(index) ~= "number" or index < 1 or index > self._count or index % 1 ~= 0 then
        return nil, "invalid_component_attribute_index"
    end
    return self._names[index], self._types[index], self._audiences[index], self._sends[index],
        self._defaults[index] or nil
end

--- Builds a tentative immutable format without publishing it.
--- @return SyncFormat format Positional attribute format.
function Component:_prepareFormat()
    local fields = {}
    for index = 1, self._count do fields[index] = { "f" .. index, self._types[index] } end
    return Format:new(fields)
end

--- Builds tentative local and client-visible formats without publishing either.
--- @param remaining integer Remaining schema declaration-byte allowance.
--- @return SyncComponentFormats formats Complete tentative component format projection.
function Component:_prepareFormats(remaining)
    local format, clientFields = self:_prepareFormat(), {}
    for index = 1, self._count do
        if self._audiences[index] ~= "server" then
            local clientIndex = #clientFields + 1
            clientFields[clientIndex] = { "f" .. clientIndex, self._types[index] }
        end
    end
    local count = #clientFields
    if count == self._count then return { format = format, clientFormat = format, clientCount = count, bytes = 0 } end
    local bytes = 2
    for index = 1, count do
        bytes = bytes + #clientFields[index][2]:getSignature() + 2 + #("f" .. index)
    end
    assert(bytes <= remaining, "schema_declaration_bytes_full")
    return { format = format, clientFormat = Format:new(clientFields), clientCount = count, bytes = bytes }
end

--- Reads the frozen number of attributes potentially visible to clients.
--- @return integer? count Client-visible attribute count, absent on failure.
--- @return string? reason schema_not_frozen or schema_closed.
function Component:getClientAttributeCount()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._clientCount
end

--- Reads one visible attribute in declaration order without exposing storage.
--- @param index any One-based visible attribute position.
--- @return string? name Semantic name, absent on failure.
--- @return SyncWireType|string wireType Qualified type or stable failure reason.
--- @return string? audience Declared client visibility audience.
--- @return string? send Declared send policy.
--- @return string? defaultBytes Canonical explicit default, or nil when omitted.
function Component:getClientAttribute(index)
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    if type(index) ~= "number" or index < 1 or index > self._clientCount or index % 1 ~= 0 then
        return nil, "invalid_client_component_attribute_index"
    end
    local visible = 0
    for position = 1, self._count do
        if self._audiences[position] ~= "server" then
            visible = visible + 1
            if visible == index then return self:getAttribute(position) end
        end
    end
    error("client_component_projection_invariant")
end

--- Borrows the client-visible positional format after whole-schema freeze.
--- @return SyncFormat? format Borrowed format, valid while the schema remains live.
--- @return string? reason schema_not_frozen or schema_closed.
function Component:getClientFormat()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._clientFormat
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
    self._name, self._names, self._types, self._audiences, self._sends, self._defaults, self._format =
        nil, nil, nil, nil, nil, nil, nil
    self._clientFormat, self._clientCount = nil, nil
    if self._reservation then
        assert(self._reservation:release().ok, "component_reservation_release_failed")
        self._reservation = nil
    end
    self._count = 0
end

return Component
