--- Encodes canonical standalone 32-bit LEB128 and zigzag integers without input slicing.

local Class = require("statesync.core.Class")

--- @class SyncVarint
local Varint = Class.define("SyncVarint")

--- Encodes an unsigned 32-bit integer into one final immutable string.
--- @param value any Candidate unsigned 32-bit integer.
--- @return string? bytes Canonical LEB128 bytes.
--- @return string? reason Stable failure code on failure.
function Varint.encodeUnsigned(value)
    if type(value) ~= "number" or value < 0 or value > 4294967295 or value % 1 ~= 0 then
        return nil, "invalid_varuint"
    end
    local first = value % 128
    if value < 128 then return string.char(first) end
    value = math.floor(value / 128)
    local second = value % 128
    if value < 128 then return string.char(first + 128, second) end
    value = math.floor(value / 128)
    local third = value % 128
    if value < 128 then return string.char(first + 128, second + 128, third) end
    value = math.floor(value / 128)
    local fourth = value % 128
    if value < 128 then return string.char(first + 128, second + 128, third + 128, fourth) end
    return string.char(first + 128, second + 128, third + 128, fourth + 128, math.floor(value / 128))
end

--- Decodes at most five bytes, rejecting overflow and redundant high zero groups.
--- @param bytes any Candidate byte string.
--- @param offset integer One-based byte position.
--- @return integer? value Exact unsigned 32-bit integer.
--- @return integer? nextOffset First unread byte, absent on failure.
--- @return string? reason Stable failure code on failure.
function Varint.decodeUnsigned(bytes, offset)
    if type(bytes) ~= "string" then return nil, nil, "invalid_bytes" end
    if type(offset) ~= "number" or offset < 1 or offset > #bytes + 1 or offset % 1 ~= 0 then
        return nil, nil, "invalid_offset"
    end
    local value, multiplier = 0, 1
    for index = 0, 4 do
        local position = offset + index
        if position > #bytes then return nil, nil, "truncated_input" end
        local byte = bytes:byte(position)
        if index == 4 and byte > 15 then return nil, nil, "invalid_varuint" end
        value = value + byte % 128 * multiplier
        if byte < 128 then
            if index > 0 and byte == 0 then return nil, nil, "noncanonical_varuint" end
            return value, position + 1
        end
        multiplier = multiplier * 128
    end
    return nil, nil, "invalid_varuint"
end

--- Encodes a signed 32-bit integer through the canonical zigzag mapping.
--- @param value any Candidate signed 32-bit integer.
--- @return string? bytes Canonical zigzag LEB128 bytes.
--- @return string? reason Stable failure code on failure.
function Varint.encodeSigned(value)
    if type(value) ~= "number" or value < -2147483648 or value > 2147483647 or value % 1 ~= 0 then
        return nil, "invalid_varint"
    end
    if value < 0 then return Varint.encodeUnsigned(-value * 2 - 1) end
    return Varint.encodeUnsigned(value * 2)
end

--- Decodes a signed value only after canonical unsigned validation.
--- @param bytes any Candidate byte string.
--- @param offset integer One-based byte position.
--- @return integer? value Exact signed 32-bit integer.
--- @return integer? nextOffset First unread byte, absent on failure.
--- @return string? reason Stable failure code on failure.
function Varint.decodeSigned(bytes, offset)
    local value, nextOffset, reason = Varint.decodeUnsigned(bytes, offset)
    if not value then return nil, nil, reason end
    if value % 2 == 1 then return -(value + 1) / 2, nextOffset end
    return value / 2, nextOffset
end

--- Skips one value with the same canonicality and slice checks as decoding.
--- @param bytes any Candidate byte string.
--- @param offset integer One-based byte position.
--- @return integer? nextOffset First unread byte, absent on failure.
--- @return string? reason Stable failure code on failure.
function Varint.skip(bytes, offset)
    local value, nextOffset, reason = Varint.decodeUnsigned(bytes, offset)
    if not value then return nil, reason end
    return nextOffset
end

return Varint
