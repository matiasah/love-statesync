--- Declares explicit full-range native integer fields without loading FFI until construction.

local Class = require("statesync.core.Class")
local WireType = require("statesync.codec.WireType")

--- @class SyncNativeIntegerType:SyncWireType
--- @field private _signed boolean Whether the exact int64_t rather than uint64_t scalar is required.
--- @field private _native table Explicitly selected native validation class, not an owned workspace.
--- @field private _signature string Canonical version/kind and fixed eight-byte domain descriptor.
--- @field private _fieldMeta table Shared class-method lookup for private value state.
local NativeIntegerType = Class.define("SyncNativeIntegerType", WireType)
NativeIntegerType._fieldMeta = { __index = NativeIntegerType }

--- Rejects mutation without maintaining a global owner registry.
--- @param _self SyncNativeIntegerType Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function NativeIntegerType.__newindex(_self, _key, _value)
    error("native_integer_type_is_immutable", 2)
end

--- Selects native scalar validation only when the game explicitly declares this representation.
--- @param _self SyncNativeIntegerType Class receiver, ignored by the leaf value factory.
--- @param signed boolean? Whether to require int64_t; defaults to unsigned uint64_t.
--- @return SyncNativeIntegerType wireType Immutable independent full-range native domain.
function NativeIntegerType.new(_self, signed)
    if signed == nil then signed = false end
    assert(type(signed) == "boolean", "invalid_integer_mode")
    local native = require("statesync.codec.backend.NativeInteger64")
    local state = setmetatable({
        _signed = signed, _native = native,
        _signature = string.char(1, signed and 18 or 17, 8, 0, 0, 0, 0, 0, 0, 0),
    }, NativeIntegerType._fieldMeta)
    return WireType.validateRole(setmetatable({}, {
        __index = state, __newindex = NativeIntegerType.__newindex, __metatable = NativeIntegerType,
    }))
end

--- Validates the exact declared native scalar type without converting through a Lua number.
--- @param value any Candidate native scalar.
--- @return boolean valid Whether it has the required signedness and scalar type.
--- @return string? reason invalid_integer64 after a domain failure.
function NativeIntegerType:validate(value)
    return self._native.validate(value, self._signed)
end

--- Measures an admitted native field without materializing words or values.
--- @param value any Candidate native scalar.
--- @param _offset integer? Ignored for a byte-aligned leaf; defaults to zero.
--- @return integer? bits Fixed 64 bits, absent on domain failure.
--- @return string? reason invalid_integer64 after a domain failure.
function NativeIntegerType:measure(value, _offset)
    if not self:validate(value) then return nil, "invalid_integer64" end
    return 64
end

--- Reads an independent managed scalar snapshot only from an explicitly native-mode owner.
--- @param reader SyncByteReader Bounded input owner.
--- @return ffi.cdata*? value Owned int64_t/uint64_t scalar snapshot, absent on failure.
function NativeIntegerType:read(reader)
    if reader:getInteger64Mode() ~= "cdata" then return reader:reject() end
    if self._signed then return reader:readSigned64() end
    return reader:readUnsigned64()
end

--- Delegates whole-field type/capacity admission to the selected native output owner.
--- @param writer SyncByteWriter Explicitly native-mode bounded output owner.
--- @param value any Candidate exact native scalar.
--- @return boolean accepted Whether the complete value was written.
--- @return string? reason First sticky writer failure.
function NativeIntegerType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    if writer:getInteger64Mode() ~= "cdata" then return writer:reject() end
    if self._signed then return writer:writeSigned64(value) end
    return writer:writeUnsigned64(value)
end

--- Enforces the same native-mode and slice checks without allocating a scalar snapshot.
--- @param reader SyncByteReader Bounded input owner.
--- @return true? skipped True on success, absent on failure.
function NativeIntegerType:skip(reader)
    if reader:getInteger64Mode() ~= "cdata" then return reader:reject() end
    if self._signed then return reader:skipSigned64() end
    return reader:skipUnsigned64()
end

--- Reads the exact aligned field width.
--- @param _self SyncNativeIntegerType Stateless receiver, ignored.
--- @param _offset integer? Ignored for a byte-aligned leaf; defaults to zero.
--- @return integer minimumBits Minimum intrinsic bits.
--- @return integer maximumBits Maximum intrinsic bits.
function NativeIntegerType.getBitBounds(_self, _offset)
    return 64, 64
end

--- Requires a byte boundary before the fixed eight-byte value.
--- @param _self SyncNativeIntegerType Stateless receiver, ignored.
--- @return true aligned Preceding byte barrier required.
function NativeIntegerType.isByteAligned(_self)
    return true
end

--- Preserves the host representation constraint even when composed under an absent optional.
--- @param _self SyncNativeIntegerType Stateless receiver, ignored.
--- @return "cdata" mode Explicit full-native owner requirement.
function NativeIntegerType.getInteger64Requirement(_self)
    return "cdata"
end

--- Reads metadata distinct from the narrower numeric64 semantic domain.
--- @return string signature Version one, kind 17/18, uint32 width eight and unused maximum zero.
function NativeIntegerType:getSignature()
    return self._signature
end

return NativeIntegerType
