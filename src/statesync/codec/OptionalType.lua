--- Encodes explicit nullable qualified values with context-aware alignment and atomic admission.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local UnsignedLE = require("statesync.codec.UnsignedLE")

--- @class SyncOptionalType:SyncWireType
--- @field private _inner SyncWireType Immutable qualified non-optional child.
--- @field protected _nestingDepth integer Captured child depth plus one.
--- @field protected _maximumDecodedItems integer Captured maximum child containers/value slots.
--- @field private _signature string Canonical version/kind and length-delimited child descriptor.
--- @field private _integer64Requirement "number"|"cdata"|nil Captured host representation constraint.
--- @field private _fieldMeta table Shared class-method lookup for private value state.
local OptionalType = Class.define("SyncOptionalType", WireType)
OptionalType._fieldMeta = { __index = OptionalType }

--- Rejects mutation without maintaining a global owner registry.
--- @param _self SyncOptionalType Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function OptionalType.__newindex(_self, _key, _value)
    error("optional_type_is_immutable", 2)
end

--- Captures a qualified immutable child; nested optionals cannot distinguish present nil in Lua.
--- @param _self SyncOptionalType Class receiver, ignored by the immutable value factory.
--- @param inner SyncWireType Exact qualified non-optional library declaration.
--- @return SyncOptionalType wireType Immutable independent nullable declaration.
function OptionalType.new(_self, inner)
    local innerClass = getmetatable(inner)
    assert(innerClass ~= OptionalType, "redundant_optional_type")
    assert(WireType.isQualified(inner), "unqualified_optional_type")
    local depth = inner:getNestingDepth() + 1
    assert(depth <= Limits.bootstrap():get("codecTypeDepth"), "codec_type_depth_limit")
    local signature = inner:getSignature()
    assert(#signature + 4 <= Limits.bootstrap():get("typeSignatureBytes"), "optional_signature_limit")
    local state = setmetatable({
        _inner = inner, _integer64Requirement = inner:getInteger64Requirement(),
        _nestingDepth = depth, _maximumDecodedItems = inner:getMaximumDecodedItems(),
        _signature = string.char(1, 15) .. assert(UnsignedLE.encode(#signature, 2)) .. signature,
    }, OptionalType._fieldMeta)
    return WireType.validateRole(setmetatable({}, {
        __index = state, __newindex = OptionalType.__newindex, __metatable = OptionalType,
    }))
end

--- Calculates only internal padding after the presence marker at a validated starting offset.
--- @param offset integer? Low-bit offset, zero through seven; defaults to zero.
--- @return integer padding Zero for packed children; otherwise zero through seven.
function OptionalType:_padding(offset)
    if offset == nil then offset = 0 end
    assert(type(offset) == "number" and offset >= 0 and offset < 8
        and offset % 1 == 0, "invalid_type_bit_offset")
    if self._inner:isByteAligned() then return (7 - offset) % 8 end
    return 0
end

--- Validates explicit absence or the child's nonnil value domain.
--- @param value any Explicit nil or candidate child value.
--- @return boolean valid Whether it is encodable.
--- @return string? reason Child domain failure.
function OptionalType:validate(value)
    if value == nil then return true end
    return self._inner:validate(value)
end

--- Measures exact intrinsic bits including marker-dependent internal alignment.
--- @param value any Explicit nil or candidate child value.
--- @param offset integer? Starting low-bit offset; defaults to zero.
--- @return integer? bits Exact intrinsic bits; absent on domain failure.
--- @return string? reason Child domain failure.
function OptionalType:measure(value, offset)
    local padding = self:_padding(offset)
    if value == nil then return 1 end
    local bits, reason = self._inner:measure(value)
    if bits == nil then return nil, reason end
    return 1 + padding + bits
end

--- Reads a nullable field and restores its entire scalar cursor on child failure.
--- @param reader SyncByteReader Bounded input owner.
--- @return any value Decoded child or explicit nil; zero values on failure.
function OptionalType:read(reader)
    if not reader:ok() then return end
    if self._integer64Requirement and reader:getInteger64Mode() ~= self._integer64Requirement then
        return reader:reject()
    end
    local position, bitsValue, remainingBits = reader:_saveCursor()
    local present = reader:readBool()
    if present == nil then return end
    if not present then return nil end
    local value = self._inner:read(reader)
    if not reader:ok() then
        reader:_restoreFailedCursor(position, bitsValue, remainingBits)
        return
    end
    return value
end

--- Preflights marker, value, internal alignment and capacity before any output mutation.
--- @param writer SyncByteWriter Selected bounded output owner.
--- @param value any Explicit nil or candidate child value.
--- @return boolean accepted Whether the complete nullable field was written.
--- @return string? reason First sticky writer failure.
function OptionalType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    if self._integer64Requirement and writer:getInteger64Mode() ~= self._integer64Requirement then
        return writer:reject()
    end
    local bits = self:measure(value, writer:getBitOffset())
    if bits == nil then return writer:reject() end
    if not writer:checkBitCapacity(bits) then return false, writer:getError() end
    if not writer:writeBool(value ~= nil) then return false, writer:getError() end
    if value == nil then return true end
    return self._inner:write(writer, value)
end

--- Skips the same nullable domain without materializing child strings.
--- @param reader SyncByteReader Bounded input owner.
--- @return true? skipped True on success, absent on failure.
function OptionalType:skip(reader)
    if not reader:ok() then return end
    if self._integer64Requirement and reader:getInteger64Mode() ~= self._integer64Requirement then
        return reader:reject()
    end
    local position, bitsValue, remainingBits = reader:_saveCursor()
    local present = reader:readBool()
    if present == nil then return end
    if not present then return true end
    if self._inner:skip(reader) ~= true then
        reader:_restoreFailedCursor(position, bitsValue, remainingBits)
        return
    end
    return true
end

--- Reads exact absence/presence bounds at one starting low-bit offset.
--- @param offset integer? Starting low-bit offset; defaults to zero.
--- @return integer minimumBits One absent marker bit.
--- @return integer maximumBits Present marker, internal padding and child maximum.
function OptionalType:getBitBounds(offset)
    local padding = self:_padding(offset)
    local _, maximum = self._inner:getBitBounds()
    return 1, 1 + padding + maximum
end

--- Keeps presence markers packed with surrounding bit fields.
--- @param _self SyncOptionalType Stateless receiver, ignored.
--- @return false aligned No outer byte barrier.
function OptionalType.isByteAligned(_self)
    return false
end

--- Reads the captured constraint even when a particular encoded value is absent.
--- @return "number"|"cdata"|nil mode Captured numeric/native constraint for typed64 children.
function OptionalType:getInteger64Requirement()
    return self._integer64Requirement
end

--- Reads canonical nullable composition metadata without adding payload version bytes.
--- @return string signature Version one, kind 15 and uint16-length-delimited child descriptor.
function OptionalType:getSignature()
    return self._signature
end

return OptionalType
