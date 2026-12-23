--- Encodes bounded recursively qualified arrays with explicit nullable counts and logical expansion limits.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local UnsignedLE = require("statesync.codec.UnsignedLE")

--- @class SyncArrayType:SyncWireType
--- @field private _inner SyncWireType Immutable exact qualified child.
--- @field private _maximum integer Mandatory inclusive element-count ceiling.
--- @field private _maximumBits integer Maximum intrinsic bits including canonical count and internal barriers.
--- @field private _signature string Canonical version/kind/maximum/child descriptor.
--- @field private _integer64Requirement "number"|"cdata"|nil Captured recursive typed64 constraint.
--- @field protected _nestingDepth integer Captured recursive composite height.
--- @field protected _maximumDecodedItems integer Container plus maximum child logical value slots.
--- @field private _read fun(self:SyncWireType, reader:SyncByteReader):any Cold-captured child read.
--- @field private _write fun(self:SyncWireType, writer:SyncByteWriter, value:any):boolean,string? Cold-captured child write.
--- @field private _skip fun(self:SyncWireType, reader:SyncByteReader):true? Cold-captured child validating skip.
--- @field private _measure fun(self:SyncWireType, value:any, offset:integer):integer?,string? Cold-captured child measurement.
--- @field private _aligned boolean Whether each child starts at a byte boundary.
--- @field private _fieldMeta table Shared class-method lookup for private immutable state.
local ArrayType = Class.define("SyncArrayType", WireType)
ArrayType._fieldMeta = { __index = ArrayType }

--- Rejects mutation of an immutable array declaration.
--- @param _self SyncArrayType Target value, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function ArrayType.__newindex(_self, _key, _value)
    error("array_type_is_immutable", 2)
end

--- Measures a previously admitted nonnegative count's canonical uint32 varint prefix.
--- @param count integer Finite zero-based count, at most 65535.
--- @return integer bits Complete byte-aligned count bits.
function ArrayType._countBits(count)
    local bits = 8
    while count >= 128 do count, bits = math.floor(count / 128), bits + 8 end
    return bits
end

--- Calculates the exact maximum layout by skipping repeated bit-offset cycles.
--- @param inner SyncWireType Qualified immutable element type.
--- @param maximum integer Validated maximum element count.
--- @param aligned boolean Whether each element begins at a byte boundary.
--- @return integer bits Maximum intrinsic array bits including the count prefix.
function ArrayType._maximumBits(inner, maximum, aligned)
    local limit = Limits.bootstrap():get("formatBits")
    local bits, index, seenIndexes, seenBits = ArrayType._countBits(maximum), 0, {}, {}
    while index < maximum do
        local state = bits % 8 + 1
        local previous = seenIndexes[state]
        if previous ~= nil then
            local cycleLength, cycleBits = index - previous, bits - seenBits[state]
            local cycles = math.floor((maximum - index) / cycleLength)
            if cycles > 0 then
                assert(cycleBits == 0 or cycles <= math.floor((limit - bits) / cycleBits), "format_bit_limit")
                bits, index = bits + cycleBits * cycles, index + cycleLength * cycles
            end
        end
        if index < maximum then
            seenIndexes[state], seenBits[state] = index, bits
            if aligned then bits = math.ceil(bits / 8) * 8 end
            local _, amount = inner:getBitBounds(bits % 8)
            assert(amount <= limit - bits, "format_bit_limit")
            bits, index = bits + amount, index + 1
        end
    end
    return bits
end

--- Captures a finite recursive array declaration without per-element metadata.
--- @param _self SyncArrayType Class receiver, ignored by the immutable value factory.
--- @param inner SyncWireType Exact qualified immutable element declaration.
--- @param maximum integer Mandatory inclusive maximum, zero through 65535.
--- @return SyncArrayType wireType Independent bounded array declaration.
function ArrayType.new(_self, inner, maximum)
    local limits = Limits.bootstrap()
    assert(WireType.isQualified(inner), "unqualified_array_type")
    assert(type(maximum) == "number" and maximum >= 0 and maximum <= limits:get("codecArrayItems")
        and maximum % 1 == 0, "invalid_array_maximum")
    local depth = inner:getNestingDepth() + 1
    assert(depth <= limits:get("codecTypeDepth"), "codec_type_depth_limit")
    local decodedItems = 1 + maximum * inner:getMaximumDecodedItems()
    assert(decodedItems <= limits:get("codecDecodedItems"), "codec_decoded_item_limit")
    local childSignature = inner:getSignature()
    assert(#childSignature + 8 <= limits:get("typeSignatureBytes"), "array_signature_limit")
    local aligned = inner:isByteAligned()
    local bits = ArrayType._maximumBits(inner, maximum, aligned)
    local state = setmetatable({
        _inner = inner, _maximum = maximum, _maximumBits = bits,
        _nestingDepth = depth, _maximumDecodedItems = decodedItems,
        _integer64Requirement = inner:getInteger64Requirement(), _aligned = aligned,
        _read = inner.read, _write = inner.write, _skip = inner.skip, _measure = inner.measure,
        _signature = string.char(1, 20) .. assert(UnsignedLE.encode(maximum, 4))
            .. assert(UnsignedLE.encode(#childSignature, 2)) .. childSignature,
    }, ArrayType._fieldMeta)
    return WireType._qualify(setmetatable({}, {
        __index = state, __newindex = ArrayType.__newindex, __metatable = ArrayType,
    }))
end

--- Validates exact plain-table shape before traversing child values.
--- @param value any Dense indexed table, or explicit n count permitting qualified nil children.
--- @return integer? count Captured element count, absent on failure.
--- @return string? reason Stable array shape/count refusal.
function ArrayType:_count(value)
    if type(value) ~= "table" or getmetatable(value) ~= nil then return nil, "invalid_array_value" end
    local explicit = rawget(value, "n")
    if explicit ~= nil and (type(explicit) ~= "number" or explicit < 0
        or explicit > self._maximum or explicit % 1 ~= 0) then return nil, "invalid_array_count" end
    local count, last = 0, 0
    for key in next, value do
        if key ~= "n" then
            count = count + 1
            if count > self._maximum or type(key) ~= "number" or key < 1
                or key % 1 ~= 0 or key > (explicit or self._maximum) then
                return nil, "invalid_array_index"
            end
            last = math.max(last, key)
        end
    end
    if explicit ~= nil then return explicit end
    if last ~= count then return nil, "sparse_array_value" end
    return count
end

--- Validates shape/count/children and measures internal alignment without creating an argument array.
--- @param value any Dense or explicit-n candidate value.
--- @param _offset integer? Ignored because arrays start at a byte boundary; defaults to zero.
--- @return integer? bits Exact intrinsic bits, absent on failure.
--- @return string? reason Array or child domain refusal.
function ArrayType:measure(value, _offset)
    local count, reason = self:_count(value)
    if count == nil then return nil, reason end
    local bits = ArrayType._countBits(count)
    for index = 1, count do
        if self._aligned then bits = math.ceil(bits / 8) * 8 end
        local amount
        amount, reason = self._measure(self._inner, rawget(value, index), bits % 8)
        if amount == nil then return nil, reason end
        bits = bits + amount
    end
    return bits
end

--- Applies the same complete recursive domain check without output progress.
--- @param value any Candidate plain array value.
--- @return boolean valid Whether it is encodable.
--- @return string? reason Shape/count/child refusal.
function ArrayType:validate(value)
    local bits, reason = self:measure(value)
    if bits == nil then return false, reason end
    return true
end

--- Preflights all values and preceding padding before count or element output.
--- @param writer SyncByteWriter Selected bounded output owner.
--- @param value any Candidate dense or explicit-n array.
--- @return boolean accepted Whether the complete array was written.
--- @return string? reason First sticky writer refusal.
function ArrayType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    if self._integer64Requirement and writer:getInteger64Mode() ~= self._integer64Requirement then
        return writer:reject()
    end
    local bits = self:measure(value)
    if bits == nil then return writer:reject() end
    local padding = (8 - writer:getBitOffset()) % 8
    if not writer:checkBitCapacity(padding + bits) then return false, writer:getError() end
    local count = self:_count(value)
    if not writer:writeVaruint(count) then return false, writer:getError() end
    for index = 1, count do
        if not self._write(self._inner, writer, rawget(value, index)) then return false, writer:getError() end
    end
    return true
end

--- Reads or validates one array, restoring its complete scalar cursor after any late failure.
--- @param reader SyncByteReader Bounded input owner.
--- @param decode boolean Whether to allocate a caller-owned table; false validates without materialization.
--- @return table|true? value Explicit-n table, true for skip, or absent on failure.
function ArrayType:_walk(reader, decode)
    if not reader:ok() then return end
    if self._integer64Requirement and reader:getInteger64Mode() ~= self._integer64Requirement then
        return reader:reject()
    end
    local position, bitsValue, remainingBits = reader:_saveCursor()
    local count = reader:readVaruint()
    if count == nil then return end
    if count > self._maximum then
        reader:reject()
        reader:_restoreFailedCursor(position, bitsValue, remainingBits)
        return
    end
    local values
    if decode then values = { n = count } end
    for index = 1, count do
        if decode then values[index] = self._read(self._inner, reader)
        else self._skip(self._inner, reader) end
        if not reader:ok() then
            reader:_restoreFailedCursor(position, bitsValue, remainingBits)
            return
        end
    end
    if decode then return values end
    return true
end

--- Decodes a complete caller-owned explicit-n table, retaining nil/false distinctions.
--- @param reader SyncByteReader Bounded input owner.
--- @return table? value Complete array with n count, absent on sticky failure.
function ArrayType:read(reader)
    return self:_walk(reader, true)
end

--- Validates identical prefixes/children without allocating decoded tables or scalar snapshots.
--- @param reader SyncByteReader Bounded input owner.
--- @return true? skipped True on success, absent on sticky failure.
function ArrayType:skip(reader)
    return self:_walk(reader, false)
end

--- Reads intrinsic empty/maximum bounds excluding outer byte padding and terminal padding.
--- @param _offset integer? Ignored because arrays require a byte boundary; defaults to zero.
--- @return integer minimumBits One empty count byte.
--- @return integer maximumBits Largest admitted intrinsic sequence.
function ArrayType:getBitBounds(_offset)
    return 8, self._maximumBits
end

--- Starts the count prefix on a byte boundary without forcing terminal array padding.
--- @param _self SyncArrayType Stateless receiver, ignored.
--- @return true aligned Arrays begin at a byte boundary.
function ArrayType.isByteAligned(_self)
    return true
end

--- Reads recursive representation even when a particular encoded array is empty.
--- @return "number"|"cdata"|nil mode Captured typed64 requirement.
function ArrayType:getInteger64Requirement()
    return self._integer64Requirement
end

--- Reads bounded recursive semantic metadata without adding descriptor bytes to payloads.
--- @return string signature Version one, kind 20, uint32 maximum and uint16-length-delimited child.
function ArrayType:getSignature()
    return self._signature
end

return ArrayType
