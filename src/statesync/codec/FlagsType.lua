--- Encodes immutable named flag declarations as exact packed numeric masks without value tables.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local PrimitiveType = require("statesync.codec.PrimitiveType")
local EnumType = require("statesync.codec.EnumType")
local maximumNames = Limits.bootstrap():get("flagNames")

--- @class SyncFlagsType:SyncWireType
--- @field private _names SyncEnumType Copied immutable names; its enum value encoding is not used.
--- @field private _packed SyncPrimitiveType Qualified packed numeric-mask validation and measurement.
--- @field private _count integer One through 48 names and wire bits.
--- @field private _signature string Canonical version/kind/count and length-prefixed UTF-8 names.
--- @field private _fieldMeta table Shared class-method lookup for private value state.
local FlagsType = Class.define("SyncFlagsType", WireType)
FlagsType._fieldMeta = { __index = FlagsType }

--- Rejects mutation without retaining a global owner registry.
--- @param _self SyncFlagsType Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function FlagsType.__newindex(_self, _key, _value)
    error("flags_type_is_immutable", 2)
end

--- Reuses qualified dense UTF-8 name capture and exact packed numeric domains.
--- @param _self SyncFlagsType Class receiver, ignored by the leaf value factory.
--- @param names string[] One through 48 distinct nonempty canonical UTF-8 names, at most 64 bytes each.
--- @return SyncFlagsType wireType Immutable independent named mask.
function FlagsType.new(_self, names)
    local captured = EnumType:new(names)
    local count = captured:getValueCount()
    assert(count <= maximumNames, "flag_name_limit")
    local state = setmetatable({
        _names = captured, _count = count,
        _packed = PrimitiveType:new({ kind = "bits", width = count }),
        _signature = string.char(1, 16, count) .. captured:getSignature():sub(5),
    }, FlagsType._fieldMeta)
    return WireType.validateRole(setmetatable({}, {
        __index = state, __newindex = FlagsType.__newindex, __metatable = FlagsType,
    }))
end

--- Checks the exact nonnegative numeric mask without accepting flag-name tables or coercion.
--- @param value any Candidate numeric mask.
--- @return boolean valid Whether every bit belongs to a declared name.
--- @return string? reason Packed unsigned domain failure.
function FlagsType:validate(value)
    return self._packed:validate(value)
end

--- Measures an admitted mask without materializing a table or encoded string.
--- @param value any Candidate numeric mask.
--- @param _offset integer? Ignored for packed leaf masks; defaults to zero.
--- @return integer? bits Fixed packed width, absent on domain failure.
--- @return string? reason Packed unsigned domain failure.
function FlagsType:measure(value, _offset)
    return self._packed:measure(value)
end

--- Reads the known packed width directly through whole-field cursor/cache preflight.
--- @param reader SyncByteReader Bounded input owner.
--- @return number? value Numeric mask, absent on failure.
function FlagsType:read(reader)
    if not reader:ok() then return end
    return reader:readBits(self._count)
end

--- Writes all declared flag bits without numeric narrowing or intermediate value tables.
--- @param writer SyncByteWriter Selected bounded output owner.
--- @param value any Candidate numeric mask.
--- @return boolean accepted Whether the complete mask was written.
--- @return string? reason First sticky writer failure.
function FlagsType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    return writer:writeBits(value, self._count)
end

--- Skips the complete mask without allocating a decoded value container.
--- @param reader SyncByteReader Bounded input owner.
--- @return true? skipped True on success, absent on failure.
function FlagsType:skip(reader)
    if not reader:ok() then return end
    reader:readBits(self._count)
    if reader:ok() then return true end
end

--- Reads the exact packed width, excluding any surrounding terminal padding.
--- @param _offset integer? Ignored for packed leaf masks; defaults to zero.
--- @return integer minimumBits Minimum intrinsic bits.
--- @return integer maximumBits Maximum intrinsic bits.
function FlagsType:getBitBounds(_offset)
    return self._count, self._count
end

--- Keeps flag masks packed with adjacent bit fields.
--- @param _self SyncFlagsType Stateless receiver, ignored.
--- @return false aligned No preceding byte barrier.
function FlagsType.isByteAligned(_self)
    return false
end

--- Keeps packed masks independent of the selected eight-byte integer representation.
--- @param _self SyncFlagsType Stateless receiver, ignored.
--- @return nil mode No integer64 representation constraint.
function FlagsType.getInteger64Requirement(_self)
    return nil
end

--- Reads canonical metadata including semantic names and bit order.
--- @return string signature Version one, kind 16, uint8 count and byte-length-prefixed names.
function FlagsType:getSignature()
    return self._signature
end

--- Reads the captured finite flag count.
--- @return integer count One through 48 names and wire bits.
function FlagsType:getNameCount()
    return self._count
end

--- Reads one immutable name in low-bit-first declaration order.
--- @param index integer One-based declared bit position.
--- @return string name Captured name.
function FlagsType:getName(index)
    return self._names:getValue(index)
end

--- Resolves one declared name to its exact single-bit numeric mask without 32-bit operations.
--- @param name string Exact case-sensitive declared name.
--- @return integer mask Power of two identifying the flag.
function FlagsType:getMask(name)
    for index = 1, self._count do
        if self._names:getValue(index) == name then return 2 ^ (index - 1) end
    end
    error("unknown_flag_name", 2)
end

return FlagsType
