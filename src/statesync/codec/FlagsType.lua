--- Encodes immutable named flags from numeric masks or strict boolean maps.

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

--- Rejects mutation of an immutable flag declaration.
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
    return WireType._qualify(setmetatable({}, {
        __index = state, __newindex = FlagsType.__newindex, __metatable = FlagsType,
    }))
end

--- Converts a plain named-boolean map to its exact low-bit-first numeric mask.
--- @param value any Candidate map with declared names and boolean values.
--- @return integer? mask Numeric mask, absent on invalid shape/name/value.
--- @return string? reason Stable map-shape, name or value refusal.
function FlagsType:_tableMask(value)
    if type(value) ~= "table" or getmetatable(value) ~= nil then
        return nil, "invalid_flags_value"
    end
    local mask = 0
    for name, enabled in next, value do
        if type(name) ~= "string" then return nil, "unknown_flag_name" end
        if type(enabled) ~= "boolean" then return nil, "invalid_flag_value" end
        local found = false
        for index = 1, self._count do
            if self._names:getValue(index) == name then
                found = true
                if enabled then mask = mask + 2 ^ (index - 1) end
                break
            end
        end
        if not found then return nil, "unknown_flag_name" end
    end
    return mask
end

--- Checks exact numeric masks or plain named-boolean maps without coercion.
--- @param value any Candidate numeric mask or named-boolean map.
--- @return boolean valid Whether every bit or named map entry is declared.
--- @return string? reason Stable packed-mask or named-map failure.
function FlagsType:validate(value)
    if type(value) == "table" then
        local mask, reason = self:_tableMask(value)
        return mask ~= nil, reason
    end
    return self._packed:validate(value)
end

--- Measures an admitted numeric mask or named map without encoding output.
--- @param value any Candidate numeric mask or named-boolean map.
--- @param _offset integer? Ignored for packed leaf masks; defaults to zero.
--- @return integer? bits Fixed packed width, absent on domain failure.
--- @return string? reason Packed unsigned domain failure.
function FlagsType:measure(value, _offset)
    if type(value) == "table" then
        local mask, reason = self:_tableMask(value)
        if mask == nil then return nil, reason end
        return self._count
    end
    return self._packed:measure(value)
end

--- Reads the known packed width directly through whole-field cursor/cache preflight.
--- @param reader SyncByteReader Bounded input owner.
--- @return number? value Numeric mask, absent on failure.
function FlagsType:read(reader)
    if not reader:ok() then return end
    return reader:readBits(self._count)
end

--- Writes numeric masks or strict named maps without numeric narrowing.
--- @param writer SyncByteWriter Selected bounded output owner.
--- @param value any Candidate numeric mask or named-boolean map.
--- @return boolean accepted Whether the complete mask was written.
--- @return string? reason First sticky writer failure.
function FlagsType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    if type(value) == "table" then
        local mask = self:_tableMask(value)
        if mask == nil then return writer:reject() end
        return writer:writeBits(mask, self._count)
    end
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
