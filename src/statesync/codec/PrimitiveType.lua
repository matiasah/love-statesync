--- Provides immutable bounded primitive field definitions and concrete codec dispatch.

local Class = require("statesync.core.Class")
local WireType = require("statesync.codec.WireType")
local Limits = require("statesync.core.Limits")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local Integer64 = require("statesync.codec.Integer64")
local Ieee754 = require("statesync.codec.Ieee754")
local Utf8 = require("statesync.core.Utf8")

--- @class SyncPrimitiveType:SyncWireType
--- @field private _kind string Frozen primitive kind.
--- @field private _width integer Fixed/prefix bytes, or intrinsic bits for packed unsigned fields.
--- @field private _maximum integer Variable content byte ceiling; zero for other kinds.
--- @field private _minimumBits integer Minimum intrinsic field bits.
--- @field private _maximumBits integer Maximum intrinsic field bits.
--- @field private _signature string Canonical versioned ten-byte primitive descriptor.
--- @field private _fieldMeta table Shared class-method lookup for private value state.
--- @field private _codes table<string, integer> Fixed version-one descriptor kind identifiers.
local PrimitiveType = Class.define("SyncPrimitiveType", WireType)
PrimitiveType._fieldMeta = { __index = PrimitiveType }
PrimitiveType._codes = {
    bool = 1, unsigned = 2, signed = 3, varuint = 4, varint = 5, float32 = 6,
    float64 = 7, string = 8, blob = 9, bytes = 10, uint64 = 11, int64 = 12, bits = 13,
}

--- Rejects mutation without maintaining a global instance registry.
--- @param _self SyncPrimitiveType Target immutable value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function PrimitiveType.__newindex(_self, _key, _value)
    error("primitive_type_is_immutable", 2)
end

--- Copies a finite primitive definition; these immutable values own no runtime resources.
--- @param _self SyncPrimitiveType Class receiver, ignored by the leaf value factory.
--- @param options table Kind, optional/required width by kind, and optional string/blob maximum.
--- @return SyncPrimitiveType wireType Immutable independent definition.
function PrimitiveType.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_primitive_options")
    for key in next, options do
        assert(key == "kind" or key == "width" or key == "maximum", "invalid_primitive_option")
    end
    local kind = options.kind
    local code = type(kind) == "string" and PrimitiveType._codes[kind]
    assert(code, "invalid_primitive_kind")
    local width, maximum = options.width, options.maximum
    local minimumBits, maximumBits
    if kind == "unsigned" or kind == "signed" then
        assert(width == 1 or width == 2 or width == 4, "invalid_primitive_width")
    elseif kind == "bits" then
        assert(type(width) == "number" and width >= 0 and width <= 48
            and width % 1 == 0, "invalid_primitive_width")
    elseif kind == "string" or kind == "blob" then
        assert(width == 1 or width == 2 or width == 4, "invalid_primitive_width")
        local ceiling = Limits.bootstrap():get(kind == "string" and "codecStringBytes" or "codecBlobBytes")
        if maximum == nil then maximum = math.min(256 ^ width - 1, ceiling) end
        assert(type(maximum) == "number" and maximum >= 0 and maximum <= ceiling
            and maximum < 256 ^ width and maximum % 1 == 0, "invalid_primitive_maximum")
    elseif kind == "bytes" then
        assert(type(width) == "number" and width >= 0 and width <= Limits.bootstrap():get("codecBufferBytes")
            and width % 1 == 0, "invalid_primitive_width")
    else
        local expected = 0
        if kind == "float32" then expected = 4
        elseif kind == "float64" or kind == "uint64" or kind == "int64" then expected = 8 end
        assert(width == nil or width == expected, "invalid_primitive_width")
        width = expected
    end
    if kind ~= "string" and kind ~= "blob" then
        assert(maximum == nil, "invalid_primitive_maximum")
        maximum = 0
    end
    if kind == "bool" then minimumBits, maximumBits = 1, 1
    elseif kind == "bits" then minimumBits, maximumBits = width, width
    elseif kind == "varuint" or kind == "varint" then minimumBits, maximumBits = 8, 40
    else minimumBits, maximumBits = width * 8, (width + maximum) * 8 end
    local state = setmetatable({
        _kind = kind, _width = width, _maximum = maximum,
        _minimumBits = minimumBits, _maximumBits = maximumBits,
        _signature = string.char(1, code) .. assert(UnsignedLE.encode(width, 4))
            .. assert(UnsignedLE.encode(maximum, 4)),
    }, PrimitiveType._fieldMeta)
    local value = setmetatable({}, {
        __index = state, __newindex = PrimitiveType.__newindex, __metatable = PrimitiveType,
    })
    return WireType.validateRole(value)
end

--- Reads intrinsic bit bounds without rounding away packed-field information.
--- @param _offset integer? Ignored for leaf fields without internal alignment; defaults to zero.
--- @return integer minimumBits Minimum intrinsic bits.
--- @return integer maximumBits Maximum intrinsic bits.
function PrimitiveType:getBitBounds(_offset)
    return self._minimumBits, self._maximumBits
end

--- Declares whether a plan must insert zero padding before this field.
--- @return boolean aligned False for packed booleans and unsigned bit fields.
function PrimitiveType:isByteAligned()
    return self._kind ~= "bool" and self._kind ~= "bits"
end

--- Returns immutable descriptor bytes; this is not a schema hash or negotiated manifest.
--- @return string signature Version, kind, uint32 width and uint32 content maximum.
function PrimitiveType:getSignature()
    return self._signature
end

--- Declares any required host representation without importing native support.
--- @return "number"? mode Numeric-only for the current 64-bit declarations; otherwise unconstrained.
function PrimitiveType:getInteger64Requirement()
    if self._kind == "uint64" or self._kind == "int64" then return "number" end
end

--- Validates a value without allocating encoded strings or mutating an I/O owner.
--- @param value any Candidate field value.
--- @return boolean valid Whether the value is encodable in this primitive domain.
--- @return string? reason Stable validation failure.
function PrimitiveType:validate(value)
    local kind = self._kind
    if kind == "bool" then
        if type(value) ~= "boolean" then return false, "invalid_boolean" end
    elseif kind == "unsigned" or kind == "signed" or kind == "varuint" or kind == "varint" or kind == "bits" then
        local signed = kind == "signed" or kind == "varint"
        local bits = (kind == "varuint" or kind == "varint") and 32 or self._width * 8
        if kind == "bits" then bits = self._width end
        local minimum, maximum = 0, 2 ^ bits - 1
        if signed then minimum, maximum = -(2 ^ (bits - 1)), 2 ^ (bits - 1) - 1 end
        if type(value) ~= "number" or value < minimum or value > maximum or value % 1 ~= 0 then
            return false, signed and "invalid_signed_integer" or "invalid_unsigned_integer"
        end
    elseif kind == "uint64" or kind == "int64" then
        local low, _, reason = Integer64.split(value, kind == "int64")
        if low == nil then return false, reason end
    elseif kind == "float32" or kind == "float64" then
        if not Ieee754._finite(value) then return false, "invalid_float" end
        if kind == "float32" then
            local exponent = Ieee754._parts(value, 23, 127)
            if exponent >= 255 then return false, "float32_overflow" end
        end
    elseif kind == "string" then return Utf8.validate(value, self._maximum)
    elseif kind == "bytes" or kind == "blob" then
        if type(value) ~= "string" then return false, "invalid_bytes" end
        if kind == "bytes" and #value ~= self._width then return false, "invalid_byte_length" end
        if kind == "blob" and #value > self._maximum then return false, "blob_too_long" end
    else error("primitive_kind_invariant", 2) end
    return true
end

--- Measures a validated primitive without allocating field strings or modifying a byte owner.
--- @param value any Candidate field value.
--- @param _offset integer? Ignored for leaf fields without internal alignment; defaults to zero.
--- @return integer? bits Exact intrinsic bits, excluding preceding alignment.
--- @return string? reason Stable validation failure.
function PrimitiveType:measure(value, _offset)
    local valid, reason = self:validate(value)
    if not valid then return nil, reason end
    local kind = self._kind
    if kind == "string" or kind == "blob" then return (self._width + #value) * 8 end
    if kind == "varuint" or kind == "varint" then
        if kind == "varint" then
            if value >= 0 then value = value * 2 else value = -value * 2 - 1 end
        end
        local bits = 8
        while value >= 128 do value, bits = math.floor(value / 128), bits + 8 end
        return bits
    end
    return self._maximumBits
end

--- Decodes one primitive, preserving false values and refusing numeric/native mode mismatch.
--- @param reader SyncByteReader Bounded input owner.
--- @return any value Decoded value, absent on sticky failure.
function PrimitiveType:read(reader)
    if not reader:ok() then return end
    local kind = self._kind
    if kind == "bool" then return reader:readBool()
    elseif kind == "bits" then return reader:readBits(self._width)
    elseif kind == "unsigned" then return reader:readUnsigned(self._width)
    elseif kind == "signed" then return reader:readSigned(self._width)
    elseif kind == "varuint" then return reader:readVaruint()
    elseif kind == "varint" then return reader:readVarint()
    elseif kind == "float32" then return reader:readFloat32()
    elseif kind == "float64" then return reader:readFloat64()
    elseif kind == "string" then return reader:readString(self._width, self._maximum)
    elseif kind == "blob" then return reader:readBlob(self._width, self._maximum)
    elseif kind == "bytes" then return reader:readBytes(self._width)
    elseif kind == "uint64" or kind == "int64" then
        if reader:getInteger64Mode() ~= "number" then return reader:reject() end
        if kind == "uint64" then return reader:readUnsigned64() end
        return reader:readSigned64()
    end
    error("primitive_kind_invariant", 2)
end

--- Delegates whole-field validation once; exact raw lengths and mode mismatches reject semantically.
--- @param writer SyncByteWriter Fixed output owner.
--- @param value any Candidate field value.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky writer failure.
function PrimitiveType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    local kind = self._kind
    if kind == "bool" then return writer:writeBool(value)
    elseif kind == "bits" then return writer:writeBits(value, self._width)
    elseif kind == "unsigned" then return writer:writeUnsigned(value, self._width)
    elseif kind == "signed" then return writer:writeSigned(value, self._width)
    elseif kind == "varuint" then return writer:writeVaruint(value)
    elseif kind == "varint" then return writer:writeVarint(value)
    elseif kind == "float32" then return writer:writeFloat32(value)
    elseif kind == "float64" then return writer:writeFloat64(value)
    elseif kind == "string" then return writer:writeString(value, self._width, self._maximum)
    elseif kind == "blob" then return writer:writeBlob(value, self._width, self._maximum)
    elseif kind == "bytes" then
        if not self:validate(value) then return writer:reject() end
        return writer:writeBytes(value)
    elseif kind == "uint64" or kind == "int64" then
        if writer:getInteger64Mode() ~= "number" then return writer:reject() end
        if kind == "uint64" then return writer:writeUnsigned64(value) end
        return writer:writeSigned64(value)
    end
    error("primitive_kind_invariant", 2)
end

--- Skips with read-equivalent validation while avoiding materialized binary/text/native values.
--- @param reader SyncByteReader Bounded input owner.
--- @return true? skipped True on success, absent after failure.
function PrimitiveType:skip(reader)
    if not reader:ok() then return end
    local kind = self._kind
    if kind == "string" then return reader:skipString(self._width, self._maximum)
    elseif kind == "blob" then return reader:skipBlob(self._width, self._maximum)
    elseif kind == "bytes" then return reader:skipBytes(self._width)
    elseif kind == "uint64" or kind == "int64" then
        if reader:getInteger64Mode() ~= "number" then return reader:reject() end
        if kind == "uint64" then return reader:skipUnsigned64() end
        return reader:skipSigned64()
    end
    self:read(reader)
    if reader:ok() then return true end
end

return PrimitiveType
