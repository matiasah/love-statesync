--- Validates bounded UTF-8 strings and slices without copying or platform dependencies.

local Class = require("statesync.core.Class")

--- @class SyncUtf8
local Utf8 = Class.define("SyncUtf8")

--- Tests a possible continuation byte, including truncated input.
--- @param byte number? Byte value or nil past the end.
--- @return boolean valid Whether it is a UTF-8 continuation.
function Utf8._continuation(byte)
    return byte ~= nil and byte >= 0x80 and byte <= 0xBF
end

--- Validates a complete Unicode scalar string under a finite byte limit.
--- @param value any Candidate string; other types fail without conversion.
--- @param maximumBytes integer Maximum bytes, between zero and 2147483647.
--- @return boolean valid Whether the string is valid and within its bound.
--- @return string? reason Stable failure code, absent on success.
function Utf8.validate(value, maximumBytes)
    return Utf8.validateSlice(value, 1, type(value) == "string" and #value or 0, maximumBytes)
end

--- Validates only the declared slice, never borrowing continuation bytes from its neighbors.
--- @param value any Candidate string; other types fail without conversion.
--- @param offset integer One-based slice start; an empty end slice is permitted.
--- @param length integer Nonnegative bytes contained wholly in the string.
--- @param maximumBytes integer Maximum slice bytes, between zero and 2147483647.
--- @return boolean valid Whether the complete slice is canonical Unicode scalar encoding.
--- @return string? reason Stable type, slice, size or encoding failure.
function Utf8.validateSlice(value, offset, length, maximumBytes)
    assert(type(maximumBytes) == "number" and maximumBytes >= 0
        and maximumBytes <= 2147483647 and maximumBytes % 1 == 0,
        "maximum UTF-8 bytes must be a finite nonnegative integer")
    if type(value) ~= "string" then
        return false, "invalid_string_type"
    end
    if type(offset) ~= "number" or offset < 1 or offset > #value + 1 or offset % 1 ~= 0 then
        return false, "invalid_offset"
    end
    if type(length) ~= "number" or length < 0 or length > #value - offset + 1 or length % 1 ~= 0 then
        return false, "invalid_byte_length"
    end
    if length > maximumBytes then
        return false, "string_too_long"
    end
    local index, last = offset, offset + length - 1
    while index <= last do
        local first, second, third, fourth = value:byte(index, math.min(index + 3, last))
        if first <= 0x7F then
            index = index + 1
        elseif first >= 0xC2 and first <= 0xDF then
            if not Utf8._continuation(second) then return false, "invalid_utf8" end
            index = index + 2
        elseif first >= 0xE0 and first <= 0xEF then
            if not Utf8._continuation(second) or not Utf8._continuation(third)
                or (first == 0xE0 and second < 0xA0)
                or (first == 0xED and second >= 0xA0) then
                return false, "invalid_utf8"
            end
            index = index + 3
        elseif first >= 0xF0 and first <= 0xF4 then
            if not Utf8._continuation(second) or not Utf8._continuation(third)
                or not Utf8._continuation(fourth)
                or (first == 0xF0 and second < 0x90)
                or (first == 0xF4 and second >= 0x90) then
                return false, "invalid_utf8"
            end
            index = index + 4
        else
            return false, "invalid_utf8"
        end
    end
    return true
end

return Utf8
