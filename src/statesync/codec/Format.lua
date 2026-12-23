--- Copies bounded qualified field declarations into immutable signatures and exact size plans.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local maximumFields = Limits.bootstrap():get("formatFields")
local maximumSignatureBytes = Limits.bootstrap():get("formatSignatureBytes")
local maximumFormatBits = Limits.bootstrap():get("formatBits")

--- @class SyncFormat
--- @field private _names table<integer, string> Read-only copied field names.
--- @field private _types table<integer, SyncWireType> Read-only copied immutable type references.
--- @field private _measures table<integer, fun(self:SyncWireType,value:any,offset:integer):integer?,string?> Bound measurements.
--- @field private _alignments table<integer, boolean> Captured immutable field byte-barrier requirements.
--- @field private _count integer Ordered field count.
--- @field private _minimumBytes integer Whole-format minimum, including alignment and final padding.
--- @field private _maximumBytes integer Whole-format maximum, including alignment and final padding.
--- @field private _signature string Canonical versioned type sequence, excluding diagnostic field names.
--- @field private _integer64Requirement "number"|"cdata"|nil Required representation for any typed64 field.
--- @field private _maximumDecodedItems integer Maximum logical decoded containers/value slots across all fields.
--- @field private _fieldMeta table Shared class-method lookup for private value state.
local Format = Class.define("SyncFormat")
Format._fieldMeta = { __index = Format }

--- Rejects mutation of a format or its owned name/type indexes.
--- @param _self any Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Format.__newindex(_self, _key, _value)
    error("format_is_immutable", 2)
end

--- Protects an owned bounded index without retaining a global registry.
--- @param values table Owned copied values.
--- @return table proxy Read-only lookup.
function Format._readonly(values)
    return setmetatable({}, { __index = values, __newindex = Format.__newindex, __metatable = false })
end

--- Adds intrinsic bits with overflow admission and any required preceding byte alignment.
--- @param bits integer Current cumulative bits.
--- @param amount integer Finite nonnegative intrinsic bits.
--- @param aligned boolean Whether the field requires a byte boundary.
--- @return integer totalBits Admitted cumulative bits.
function Format._appendBits(bits, amount, aligned)
    if aligned then bits = math.ceil(bits / 8) * 8 end
    assert(amount <= maximumFormatBits - bits, "format_bit_limit")
    return bits + amount
end

--- Copies an exact bounded array of named qualified fields; empty formats are valid.
--- @param _self SyncFormat Class receiver, ignored by the leaf value factory.
--- @param fields table<integer, table> Exact two-item name/type tuples, at most 64.
--- @return SyncFormat format Immutable field order and size/signature plan.
function Format.new(_self, fields)
    assert(type(fields) == "table" and getmetatable(fields) == nil, "invalid_format_fields")
    local count = 0
    for key in next, fields do
        count = count + 1
        assert(count <= maximumFields, "format_field_limit")
        assert(type(key) == "number" and key >= 1 and key % 1 == 0
            and key <= maximumFields, "invalid_format_field_index")
    end
    local names, types, declared, parts = {}, {}, {}, { string.char(1, count) }
    local measures, alignments = {}, {}
    local minimumBits, maximumBits, signatureBytes, integer64Requirement, decodedItems = 0, 0, 2, nil, 0
    for index = 1, count do
        local field = rawget(fields, index)
        assert(type(field) == "table" and getmetatable(field) == nil, "invalid_format_field")
        for key in next, field do assert(key == 1 or key == 2, "invalid_format_field") end
        local name, wireType = rawget(field, 1), rawget(field, 2)
        assert(type(name) == "string" and #name <= 64
            and name:match("^[A-Za-z_][A-Za-z0-9_]*$"), "invalid_format_field_name")
        assert(not declared[name], "duplicate_format_field")
        assert(WireType.isQualified(wireType), "unqualified_format_type")
        decodedItems = decodedItems + wireType:getMaximumDecodedItems()
        assert(decodedItems <= Limits.bootstrap():get("codecDecodedItems"), "codec_decoded_item_limit")
        declared[name], names[index], types[index] = true, name, wireType
        local requirement = wireType:getInteger64Requirement()
        assert(not requirement or not integer64Requirement or requirement == integer64Requirement,
            "mixed_integer64_requirements")
        if requirement then integer64Requirement = requirement end
        local aligned = wireType:isByteAligned()
        measures[index], alignments[index] = wireType.measure, aligned
        minimumBits = Format._appendBits(minimumBits, 0, aligned)
        maximumBits = Format._appendBits(maximumBits, 0, aligned)
        local minimum = wireType:getBitBounds(minimumBits % 8)
        local _, maximum = wireType:getBitBounds(maximumBits % 8)
        minimumBits = Format._appendBits(minimumBits, minimum, false)
        maximumBits = Format._appendBits(maximumBits, maximum, false)
        local signature = wireType:getSignature()
        signatureBytes = signatureBytes + 2 + #signature
        assert(signatureBytes <= maximumSignatureBytes, "format_signature_limit")
        parts[#parts + 1] = assert(UnsignedLE.encode(#signature, 2))
        parts[#parts + 1] = signature
    end
    local state = setmetatable({
        _names = Format._readonly(names), _types = Format._readonly(types), _count = count,
        _measures = Format._readonly(measures), _alignments = Format._readonly(alignments),
        _minimumBytes = math.ceil(minimumBits / 8), _maximumBytes = math.ceil(maximumBits / 8),
        _signature = table.concat(parts),
        _integer64Requirement = integer64Requirement,
        _maximumDecodedItems = decodedItems,
    }, Format._fieldMeta)
    return setmetatable({}, { __index = state, __newindex = Format.__newindex, __metatable = Format })
end

--- Reads the exact copied positional field count.
--- @return integer count Declared fields.
function Format:getFieldCount()
    return self._count
end

--- Reads a copied field without exposing either internal index.
--- @param index integer One-based declared field index.
--- @return string name Diagnostic/schema field name.
--- @return SyncWireType wireType Immutable qualified definition.
function Format:getField(index)
    assert(type(index) == "number" and index >= 1 and index <= self._count
        and index % 1 == 0, "invalid_format_field_index")
    return self._names[index], self._types[index]
end

--- Reads whole-format byte bounds, including byte barriers and final zero padding.
--- @return integer minimumBytes Minimum possible encoded bytes.
--- @return integer maximumBytes Maximum possible encoded bytes.
function Format:getSizeBounds()
    return self._minimumBytes, self._maximumBytes
end

--- Reads canonical layout metadata; its version byte is not part of any message payload.
--- @return string signature Version, field count and length-delimited type signatures.
function Format:getSignature()
    return self._signature
end

--- Reads the captured representation constraint before any message field is processed.
--- @return "number"|"cdata"|nil mode Frozen requirement when a declared field needs that domain.
function Format:getInteger64Requirement()
    return self._integer64Requirement
end

--- Reads a whole-instance logical decoded bound for the decoding feature's separate admission.
--- @return integer items Maximum containers/value slots, excluding positional return storage.
function Format:getMaximumDecodedItems()
    return self._maximumDecodedItems
end

--- Validates positional values and measures exact bytes without allocating an argument array.
--- @param ... any Exact positional field values, including false and explicit nil.
--- @return integer? bytes Encoded bytes, absent on failure; zero is valid.
--- @return integer? fieldIndex Invalid one-based field, or zero for arity mismatch.
--- @return string? reason Stable failure code.
function Format:measureValues(...)
    if select("#", ...) ~= self._count then return nil, 0, "invalid_value_count" end
    local bits = 0
    for index = 1, self._count do
        local wireType = self._types[index]
        bits = Format._appendBits(bits, 0, self._alignments[index])
        local amount, reason = self._measures[index](wireType, (select(index, ...)), bits % 8)
        if amount == nil then return nil, index, reason end
        bits = Format._appendBits(bits, amount, false)
    end
    return math.ceil(bits / 8)
end

return Format
