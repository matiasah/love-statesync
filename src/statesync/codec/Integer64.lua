--- Splits and joins numeric-mode 64-bit integers without reconstructing an inexact value.

local Class = require("statesync.core.Class")

--- @class SyncInteger64
--- @field private _maximumNumber integer Inclusive numeric-mode magnitude ceiling.
local Integer64 = Class.define("SyncInteger64")
Integer64._maximumNumber = 9007199254740992

--- Checks a complete unsigned 32-bit limb without conversion or wrapping.
--- @param value any Candidate limb.
--- @return boolean valid Whether it is an exact unsigned word.
function Integer64._word(value)
    return type(value) == "number" and value >= 0 and value <= 4294967295 and value % 1 == 0
end

--- Splits a bounded Lua integer into little-endian two's-complement words.
--- @param value any Candidate exact Lua integer within the numeric-mode range.
--- @param signed boolean? Whether negative values are allowed; defaults to false.
--- @return integer? low Least-significant unsigned word on success.
--- @return integer? high Most-significant unsigned word on success.
--- @return string? reason Stable type/mode/range failure, absent on success.
function Integer64.split(value, signed)
    if signed == nil then signed = false end
    if type(signed) ~= "boolean" then return nil, nil, "invalid_integer_mode" end
    if type(value) ~= "number" or value % 1 ~= 0 then return nil, nil, "invalid_integer64" end
    local maximum = Integer64._maximumNumber
    if value > maximum or value < (signed and -maximum or 0) then
        return nil, nil, "integer_out_of_range"
    end
    local magnitude = value < 0 and -value or value
    local low, high = magnitude % 4294967296, math.floor(magnitude / 4294967296)
    if value < 0 then
        high = 4294967295 - high
        if low == 0 then high = high + 1 else low = 4294967296 - low end
    end
    return low, high
end

--- Joins only words whose signed/unsigned magnitude is already proven within 2^53.
--- @param low any Candidate least-significant unsigned 32-bit word.
--- @param high any Candidate most-significant unsigned 32-bit word.
--- @param signed boolean? Whether the high sign bit denotes two's complement; defaults to false.
--- @return integer? value Exact numeric-mode integer, absent after failure.
--- @return string? reason Stable word/mode/range failure, absent on success.
function Integer64.join(low, high, signed)
    if signed == nil then signed = false end
    if type(signed) ~= "boolean" then return nil, "invalid_integer_mode" end
    if not Integer64._word(low) or not Integer64._word(high) then return nil, "invalid_integer_word" end
    local negative = signed and high >= 2147483648
    if negative then
        high = 4294967295 - high
        if low == 0 then high = high + 1 else low = 4294967296 - low end
    end
    if high > 2097152 or (high == 2097152 and low ~= 0) then return nil, "integer_out_of_range" end
    local value = high * 4294967296 + low
    if negative then return -value end
    return value
end

return Integer64
