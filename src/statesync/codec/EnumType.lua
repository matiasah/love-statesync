--- Provides immutable finite UTF-8 enums with canonical packed codes and precommit validation.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local Utf8 = require("statesync.core.Utf8")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local WireType = require("statesync.codec.WireType")
local maximumValues = Limits.bootstrap():get("enumValues")
local maximumNameBytes = Limits.bootstrap():get("enumNameBytes")
local maximumSignatureBytes = Limits.bootstrap():get("typeSignatureBytes")

--- @class SyncEnumType:SyncWireType
--- @field private _values table<integer, string> Read-only copied one-based value names.
--- @field private _indexes table<string, integer> Read-only zero-based wire indexes by name.
--- @field private _count integer Finite nonempty value count.
--- @field private _bits integer Smallest packed width for every declared code.
--- @field private _signature string Canonical version/kind/count and length-prefixed UTF-8 names.
--- @field private _fieldMeta table Shared class-method lookup for private value state.
local EnumType = Class.define("SyncEnumType", WireType)
EnumType._fieldMeta = { __index = EnumType }

--- Rejects mutation without retaining a global weak-key registry.
--- @param _self any Target value or index, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function EnumType.__newindex(_self, _key, _value)
    error("enum_type_is_immutable", 2)
end

--- Protects an owned bounded name/index lookup.
--- @param values table Copied private data.
--- @return table proxy Read-only lookup.
function EnumType._readonly(values)
    return setmetatable({}, { __index = values, __newindex = EnumType.__newindex, __metatable = false })
end

--- Copies a dense unique declaration, retaining no caller-mutable arrays or metadata.
--- @param _self SyncEnumType Class receiver, ignored by the leaf value factory.
--- @param names string[] One through 4096 distinct nonempty canonical UTF-8 names, at most 64 bytes each.
--- @return SyncEnumType wireType Immutable independent enum.
function EnumType.new(_self, names)
    assert(type(names) == "table" and getmetatable(names) == nil, "invalid_enum_values")
    local count = 0
    for key in next, names do
        count = count + 1
        assert(count <= maximumValues, "enum_value_limit")
        assert(type(key) == "number" and key >= 1 and key <= maximumValues
            and key % 1 == 0, "invalid_enum_index")
    end
    assert(count > 0, "empty_enum")
    local values, indexes, parts = {}, {}, { string.char(1, 14), assert(UnsignedLE.encode(count, 2)) }
    local signatureBytes = 4
    for index = 1, count do
        local name = rawget(names, index)
        assert(type(name) == "string" and #name > 0 and Utf8.validate(name, maximumNameBytes), "invalid_enum_name")
        assert(indexes[name] == nil, "duplicate_enum_value")
        signatureBytes = signatureBytes + 1 + #name
        assert(signatureBytes <= maximumSignatureBytes, "enum_signature_limit")
        values[index], indexes[name] = name, index - 1
        parts[#parts + 1], parts[#parts + 2] = string.char(#name), name
    end
    local bits, capacity = 0, 1
    while capacity < count do bits, capacity = bits + 1, capacity * 2 end
    local state = setmetatable({
        _values = EnumType._readonly(values), _indexes = EnumType._readonly(indexes),
        _count = count, _bits = bits, _signature = table.concat(parts),
    }, EnumType._fieldMeta)
    return WireType.validateRole(setmetatable({}, {
        __index = state, __newindex = EnumType.__newindex, __metatable = EnumType,
    }))
end

--- Checks exact membership without coercing, sanitizing or allocating strings.
--- @param value any Candidate name.
--- @return boolean valid Whether it is a declared name.
--- @return string? reason invalid_enum after any domain failure.
function EnumType:validate(value)
    if type(value) ~= "string" or self._indexes[value] == nil then return false, "invalid_enum" end
    return true
end

--- Measures an admitted enum value without materialization.
--- @param value any Candidate name.
--- @param _offset integer? Ignored for packed leaf codes; defaults to zero.
--- @return integer? bits Fixed packed width; zero is valid.
--- @return string? reason invalid_enum after any domain failure.
function EnumType:measure(value, _offset)
    if not self:validate(value) then return nil, "invalid_enum" end
    return self._bits
end

--- Reads and validates the whole code before committing any bit/cursor progress.
--- @param reader SyncByteReader Current bounded input owner.
--- @return string? value Declared immutable name, absent on failure.
function EnumType:read(reader)
    local code = reader:readBits(self._bits, self._count - 1)
    if code == nil then return end
    return self._values[code + 1]
end

--- Writes a declared code without accepting unknown names or mutating rejected storage.
--- @param writer SyncByteWriter Current bounded output owner.
--- @param value any Candidate name.
--- @return boolean accepted Whether the complete code was written.
--- @return string? reason First sticky writer failure.
function EnumType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    if not self:validate(value) then return writer:reject() end
    return writer:writeBits(self._indexes[value], self._bits)
end

--- Skips with the same spare-code, slice and precommit checks as a materializing read.
--- @param reader SyncByteReader Current bounded input owner.
--- @return true? skipped True on success, absent after a sticky failure.
function EnumType:skip(reader)
    if reader:readBits(self._bits, self._count - 1) == nil then return end
    return true
end

--- Reads the exact packed width, excluding any surrounding terminal padding.
--- @param _offset integer? Ignored for packed leaf codes; defaults to zero.
--- @return integer minimumBits Minimum intrinsic bits.
--- @return integer maximumBits Maximum intrinsic bits.
function EnumType:getBitBounds(_offset)
    return self._bits, self._bits
end

--- Keeps neighboring packed fields in the same byte.
--- @param _self SyncEnumType Stateless receiver, ignored.
--- @return false aligned No preceding byte barrier.
function EnumType.isByteAligned(_self)
    return false
end

--- Declares that enum codes do not depend on host integer64 representation.
--- @param _self SyncEnumType Stateless receiver, ignored.
--- @return nil mode No representation constraint.
function EnumType.getInteger64Requirement(_self)
    return nil
end

--- Reads layout metadata including semantic names and their declaration order.
--- @return string signature Version one, kind 14, uint16 count and byte-length-prefixed names.
function EnumType:getSignature()
    return self._signature
end

--- Reads the finite copied declaration count.
--- @return integer count Number of declared values.
function EnumType:getValueCount()
    return self._count
end

--- Reads one name without exposing either internal index.
--- @param index integer One-based declared value position.
--- @return string name Immutable declared name.
function EnumType:getValue(index)
    assert(type(index) == "number" and index >= 1 and index <= self._count
        and index % 1 == 0, "invalid_enum_index")
    return self._values[index]
end

return EnumType
