--- Encodes bounded named maps with ordered semantic descriptors and recursive decoded-item planning.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local Format = require("statesync.codec.Format")
local UnsignedLE = require("statesync.codec.UnsignedLE")

--- @class SyncStructType:SyncWireType
--- @field private _format SyncFormat Immutable validated ordered field definitions.
--- @field private _declared table<string, boolean> Read-only field-name membership.
--- @field private _reads table<integer, fun(self:SyncWireType,reader:SyncByteReader):any> Cold-captured child reads.
--- @field private _writes table<integer, fun(self:SyncWireType,writer:SyncByteWriter,value:any):boolean,string?> Bound child writes.
--- @field private _skips table<integer, fun(self:SyncWireType,reader:SyncByteReader):true?> Cold-captured validating skips.
--- @field private _measures table<integer, fun(self:SyncWireType,value:any,offset:integer):integer?,string?> Cold-captured measurements.
--- @field private _minimumBits integer Minimum intrinsic bits without terminal padding.
--- @field private _maximumBits integer Maximum intrinsic bits without terminal padding.
--- @field private _signature string Canonical version/kind/ordered names and child descriptors.
--- @field protected _nestingDepth integer One plus maximum child composite height.
--- @field protected _maximumDecodedItems integer Map container plus maximum field value slots.
--- @field private _fieldMeta table Shared class-method lookup for private immutable state.
local StructType = Class.define("SyncStructType", WireType)
StructType._fieldMeta = { __index = StructType }

--- Rejects ordinary mutation without a global value registry.
--- @param _self SyncStructType Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function StructType.__newindex(_self, _key, _value)
    error("struct_type_is_immutable", 2)
end

--- Captures exact named fields and semantic names while reusing positional declaration qualification.
--- @param _self SyncStructType Class receiver, ignored by the immutable value factory.
--- @param fields table<integer, table> Exact ordered name/type tuples, zero through 64 fields.
--- @return SyncStructType wireType Immutable independent named-map declaration.
function StructType.new(_self, fields)
    local format, limits = Format:new(fields), Limits.bootstrap()
    local decodedItems = 1 + format:getMaximumDecodedItems()
    assert(decodedItems <= limits:get("codecDecodedItems"), "codec_decoded_item_limit")
    local count = format:getFieldCount()
    local declared, reads, writes, skips, measures = {}, {}, {}, {}, {}
    local parts = { string.char(1, 21, count) }
    local minimumBits, maximumBits, depth, signatureBytes = 0, 0, 1, 3
    for index = 1, count do
        local name, inner = format:getField(index)
        declared[name] = true
        reads[index], writes[index], skips[index], measures[index] = inner.read, inner.write, inner.skip, inner.measure
        depth = math.max(depth, 1 + inner:getNestingDepth())
        assert(depth <= limits:get("codecTypeDepth"), "codec_type_depth_limit")
        local aligned = inner:isByteAligned()
        minimumBits = Format._appendBits(minimumBits, 0, aligned)
        maximumBits = Format._appendBits(maximumBits, 0, aligned)
        local minimum = inner:getBitBounds(minimumBits % 8)
        local _, maximum = inner:getBitBounds(maximumBits % 8)
        minimumBits = Format._appendBits(minimumBits, minimum, false)
        maximumBits = Format._appendBits(maximumBits, maximum, false)
        local signature = inner:getSignature()
        signatureBytes = signatureBytes + 1 + #name + 2 + #signature
        assert(signatureBytes <= limits:get("typeSignatureBytes"), "struct_signature_limit")
        parts[#parts + 1] = string.char(#name) .. name .. assert(UnsignedLE.encode(#signature, 2)) .. signature
    end
    local state = setmetatable({
        _format = format, _declared = Format._readonly(declared),
        _reads = Format._readonly(reads), _writes = Format._readonly(writes),
        _skips = Format._readonly(skips), _measures = Format._readonly(measures),
        _minimumBits = minimumBits, _maximumBits = maximumBits, _nestingDepth = depth,
        _maximumDecodedItems = decodedItems, _signature = table.concat(parts),
    }, StructType._fieldMeta)
    return WireType.validateRole(setmetatable({}, {
        __index = state, __newindex = StructType.__newindex, __metatable = StructType,
    }))
end

--- Validates plain-map keys before measuring any child.
--- @param value any Candidate plain named map.
--- @return boolean valid Whether every present key is a declared name.
--- @return string? reason Stable map-shape refusal.
function StructType:_shape(value)
    if type(value) ~= "table" or getmetatable(value) ~= nil then return false, "invalid_struct_value" end
    for name in next, value do
        if type(name) ~= "string" or not self._declared[name] then return false, "unknown_struct_field" end
    end
    return true
end

--- Measures exact qualified fields without an argument array or terminal padding.
--- @param value any Candidate plain named map, including absent optional fields.
--- @param _offset integer? Ignored because structs start at a byte boundary; defaults to zero.
--- @return integer? bits Exact intrinsic bits, absent on failure.
--- @return string? reason Shape or field domain refusal.
function StructType:measure(value, _offset)
    local valid, reason = self:_shape(value)
    if not valid then return nil, reason end
    local bits = 0
    for index = 1, self._format:getFieldCount() do
        local name, inner = self._format:getField(index)
        bits = Format._appendBits(bits, 0, inner:isByteAligned())
        local amount
        amount, reason = self._measures[index](inner, rawget(value, name), bits % 8)
        if amount == nil then return nil, reason end
        bits = Format._appendBits(bits, amount, false)
    end
    return bits
end

--- Validates all named values without output or decoded containers.
--- @param value any Candidate map.
--- @return boolean valid Whether the complete value belongs to the domain.
--- @return string? reason Shape/child refusal.
function StructType:validate(value)
    local bits, reason = self:measure(value)
    if bits == nil then return false, reason end
    return true
end

--- Preflights all fields, representation and complete capacity before any alignment or output.
--- @param writer SyncByteWriter Selected bounded output owner.
--- @param value any Candidate plain named map.
--- @return boolean accepted Whether the complete struct was written.
--- @return string? reason First sticky writer refusal.
function StructType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    local mode = self:getInteger64Requirement()
    if mode and writer:getInteger64Mode() ~= mode then return writer:reject() end
    local bits = self:measure(value)
    if bits == nil then return writer:reject() end
    if not writer:checkBitCapacity((8 - writer:getBitOffset()) % 8 + bits) then
        return false, writer:getError()
    end
    if not writer:writeBytes("") then return false, writer:getError() end
    for index = 1, self._format:getFieldCount() do
        local name, inner = self._format:getField(index)
        if not self._writes[index](inner, writer, rawget(value, name)) then return false, writer:getError() end
    end
    return true
end

--- Reads or validates a complete map and restores the entire scalar cursor on late failure.
--- @param reader SyncByteReader Bounded input owner.
--- @param decode boolean Whether to allocate a caller-owned map.
--- @return table|true? value Complete map, true for skip, or absent on failure.
function StructType:_walk(reader, decode)
    if not reader:ok() then return end
    local mode = self:getInteger64Requirement()
    if mode and reader:getInteger64Mode() ~= mode then return reader:reject() end
    local position, bitsValue, remainingBits = reader:_saveCursor()
    if not reader:skipBytes(0) then return end
    local values
    if decode then values = {} end
    for index = 1, self._format:getFieldCount() do
        local name, inner = self._format:getField(index)
        if decode then values[name] = self._reads[index](inner, reader)
        else self._skips[index](inner, reader) end
        if not reader:ok() then
            reader:_restoreFailedCursor(position, bitsValue, remainingBits)
            return
        end
    end
    if decode then return values end
    return true
end

--- Decodes one caller-owned named map while preserving false and absent optional fields.
--- @param reader SyncByteReader Bounded input owner.
--- @return table? value Complete map, absent on sticky failure.
function StructType:read(reader)
    return self:_walk(reader, true)
end

--- Validates the identical map domain without allocating containers or scalar snapshots.
--- @param reader SyncByteReader Bounded input owner.
--- @return true? skipped True on success, absent on sticky failure.
function StructType:skip(reader)
    return self:_walk(reader, false)
end

--- Reads captured intrinsic bounds without terminal padding.
--- @param _offset integer? Ignored because structs require a byte boundary; defaults to zero.
--- @return integer minimumBits Minimum intrinsic sequence.
--- @return integer maximumBits Maximum intrinsic sequence.
function StructType:getBitBounds(_offset)
    return self._minimumBits, self._maximumBits
end

--- Requires a leading byte barrier even for an empty named map.
--- @param _self SyncStructType Stateless receiver, ignored.
--- @return true aligned Structs start at a byte boundary.
function StructType.isByteAligned(_self)
    return true
end

--- Reads the complete immutable recursive mode constraint, including absent children.
--- @return "number"|"cdata"|nil mode Captured typed64 requirement.
function StructType:getInteger64Requirement()
    return self._format:getInteger64Requirement()
end

--- Reads ordered semantic property names and complete child descriptors.
--- @return string signature Version one, kind 21 and ordered named declarations.
function StructType:getSignature()
    return self._signature
end

return StructType
