--- Encodes and decodes bounded byte-aligned unsigned integers through 48 bits.

local Class = require("statesync.core.Class")

--- @class SyncUnsignedLE
local UnsignedLE = Class.define("SyncUnsignedLE")

--- Checks a byte width before arithmetic or string access.
--- @param width any Candidate byte width.
--- @return boolean valid Whether it is an integer from one to six.
function UnsignedLE._validWidth(width)
    return type(width) == "number" and width >= 1 and width <= 6 and width % 1 == 0
end

--- Encodes a standalone integer; the returned immutable string is an allocation boundary.
--- @param value any Candidate unsigned integer.
--- @param width integer Output bytes, from one to six.
--- @return string? bytes Little-endian bytes on success.
--- @return string? reason Stable failure code on failure.
function UnsignedLE.encode(value, width)
    if not UnsignedLE._validWidth(width) then return nil, "invalid_width" end
    if type(value) ~= "number" or value < 0 or value >= 256 ^ width or value % 1 ~= 0 then
        return nil, "invalid_unsigned_integer"
    end
    local first = value % 256
    if width == 1 then return string.char(first) end
    value = math.floor(value / 256)
    local second = value % 256
    if width == 2 then return string.char(first, second) end
    value = math.floor(value / 256)
    local third = value % 256
    if width == 3 then return string.char(first, second, third) end
    value = math.floor(value / 256)
    local fourth = value % 256
    if width == 4 then return string.char(first, second, third, fourth) end
    value = math.floor(value / 256)
    local fifth = value % 256
    if width == 5 then return string.char(first, second, third, fourth, fifth) end
    return string.char(first, second, third, fourth, fifth, math.floor(value / 256))
end

--- Reads one integer without slicing the input or mutating a cursor on failure.
--- @param bytes any Candidate byte string.
--- @param offset integer One-based byte position.
--- @param width integer Input bytes, from one to six.
--- @return integer? value Decoded integer on success.
--- @return integer? nextOffset First unread byte on success.
--- @return string? reason Stable failure code on failure.
function UnsignedLE.decode(bytes, offset, width)
    if not UnsignedLE._validWidth(width) then return nil, nil, "invalid_width" end
    if type(bytes) ~= "string" then return nil, nil, "invalid_bytes" end
    if type(offset) ~= "number" or offset < 1 or offset > #bytes + 1 or offset % 1 ~= 0 then
        return nil, nil, "invalid_offset"
    end
    if width > #bytes - offset + 1 then return nil, nil, "truncated_input" end
    local value, multiplier = 0, 1
    for index = offset, offset + width - 1 do
        value = value + bytes:byte(index) * multiplier
        multiplier = multiplier * 256
    end
    return value, offset + width
end

return UnsignedLE
