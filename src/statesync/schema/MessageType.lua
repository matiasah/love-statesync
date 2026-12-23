--- Defines one schema-owned message declaration and its ordered semantic fields.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local Identifier = require("statesync.schema.Identifier")

--- @class SyncMessageType
--- @field private _schema SyncSchema Owning declaration registry.
--- @field private _name string? Validated semantic message name until retirement.
--- @field private _mode SyncDeliveryMode Declared delivery property.
--- @field private _stream string? Named stream or reserved entity-pool selector.
--- @field private _names table<integer, string|false>? Ordered semantic field names until retirement.
--- @field private _types table<integer, SyncWireType|false>? Ordered qualified wire types until retirement.
--- @field private _count integer Number of declared fields.
--- @field private _format SyncFormat? Borrowed immutable format after schema freeze.
--- @diagnostic disable-next-line: assign-type-mismatch
local MessageType = Class.define("SyncMessageType")

--- Creates one schema-owned definition after parent validation and capacity admission.
--- @param schema SyncSchema Owning live registry.
--- @param name string Validated semantic name.
--- @param mode SyncDeliveryMode Validated delivery property.
--- @param stream string? Validated stream selector.
--- @return SyncMessageType definition New declaration.
function MessageType._create(schema, name, mode, stream)
    local owner = setmetatable({
        _schema = schema, _name = name, _mode = mode, _stream = stream,
        _names = {}, _types = {}, _count = 0,
    }, MessageType)
    for index = 1, schema._maximumFields do owner._names[index], owner._types[index] = false, false end
    return owner
end

--- Appends one unique semantic field before schema freeze.
--- @param name string Nonempty bounded UTF-8 identifier.
--- @param wireType SyncWireType Qualified immutable wire declaration.
--- @return SyncMessageType definition This definition for declaration chaining.
function MessageType:field(name, wireType)
    local schema = self._schema
    assert(not schema._closed, "schema_closed")
    assert(not schema._busy, "schema_in_use")
    assert(not schema._frozen, "schema_frozen")
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    assert(WireType.isQualified(wireType), "unqualified_schema_field_type")
    for index = 1, self._count do assert(self._names[index] ~= name, "duplicate_message_field") end
    assert(self._count < schema._maximumFields, "message_field_capacity")
    local index = self._count + 1
    local addedBytes = #name + #wireType:getSignature() + 2 + #("f" .. index)
    assert(addedBytes <= schema._maximumBytes - schema._usedBytes, "schema_declaration_bytes_full")
    self._names[index], self._types[index], self._count = name, wireType, index
    schema._usedBytes = schema._usedBytes + addedBytes
    return self
end

--- Reads the exact semantic name while the owner remains live.
--- @return string? name Declared name, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function MessageType:getName()
    if self._schema._closed then return nil, "schema_closed" end
    return self._name
end

--- Reads the frozen-or-mutable delivery declaration without allocating.
--- @return SyncDeliveryMode? mode Declared mode, absent after retirement begins.
--- @return string? stream Named selector, nil when this delivery mode has no stream.
--- @return string? reason schema_closed after retirement begins.
function MessageType:getDelivery()
    if self._schema._closed then return nil, nil, "schema_closed" end
    return self._mode, self._stream
end

--- Reads the current ordered field count.
--- @return integer? count Declared field count, absent after retirement begins.
--- @return string? reason schema_closed after retirement begins.
function MessageType:getFieldCount()
    if self._schema._closed then return nil, "schema_closed" end
    return self._count
end

--- Reads one semantic field and its immutable type without exposing the internal arrays.
--- @param index any One-based field position.
--- @return string? name Semantic UTF-8 field name, absent on failure.
--- @return SyncWireType|string wireType Qualified type or stable failure reason.
function MessageType:getField(index)
    if self._schema._closed then return nil, "schema_closed" end
    if type(index) ~= "number" or index < 1 or index > self._count or index % 1 ~= 0 then
        return nil, "invalid_message_field_index"
    end
    return self._names[index], self._types[index]
end

--- Borrows the immutable positional format after successful whole-schema freeze.
--- @return SyncFormat? format Borrowed format, valid while the schema remains live.
--- @return string? reason schema_not_frozen or schema_closed.
function MessageType:getFormat()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._format
end

--- Drops schema-owned declarations after their parent has fenced further use.
--- @return nil
function MessageType:_retire()
    self._name, self._stream, self._names, self._types, self._format = nil, nil, nil, nil, nil
    self._count = 0
end

return MessageType
