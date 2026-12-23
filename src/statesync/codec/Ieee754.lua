--- Encodes finite canonical little-endian binary32/binary64 using portable Lua arithmetic.

local Class = require("statesync.core.Class")
local UnsignedLE = require("statesync.codec.UnsignedLE")

--- @class SyncIeee754
local Ieee754 = Class.define("SyncIeee754")

--- Checks the finite scalar boundary without coercion.
--- @param value any Candidate Lua number.
--- @return boolean valid Whether it is a finite number.
function Ieee754._finite(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

--- Rounds a nonnegative significand to nearest, breaking exact ties toward even.
--- @param value number Finite bounded nonnegative significand.
--- @return integer rounded Nearest even integer on ties.
function Ieee754._roundEven(value)
    local integral = math.floor(value)
    local fraction = value - integral
    if fraction > 0.5 or (fraction == 0.5 and integral % 2 == 1) then return integral + 1 end
    return integral
end

--- Extracts IEEE exponent/fraction fields without intermediate byte strings.
--- @param value number Finite input, including signed zero.
--- @param precision integer Fraction width, 23 or 52.
--- @param bias integer Exponent bias, 127 or 1023.
--- @return integer exponent Biased exponent, possibly overflow for binary32.
--- @return integer fraction Unsigned fraction field.
function Ieee754._parts(value, precision, bias)
    if value == 0 then return 0, 0 end
    local absolute = math.abs(value)
    local mantissa, power = math.frexp(absolute)
    local exponent = power - 1 + bias
    local fraction
    if exponent <= 0 then
        fraction = math.ldexp(absolute, bias + precision - 1)
        exponent = 0
    else
        fraction = (mantissa * 2 - 1) * 2 ^ precision
    end
    if precision == 23 then fraction = Ieee754._roundEven(fraction) end
    if fraction == 2 ^ precision then
        exponent, fraction = exponent + 1, 0
    end
    return exponent, fraction
end

--- Encodes one finite binary32 value, normalizing zero and rejecting rounded overflow.
--- @param value any Candidate finite Lua number.
--- @return string? bytes Canonical four-byte binary32 representation.
--- @return string? reason Stable failure code on failure.
function Ieee754.encode32(value)
    if not Ieee754._finite(value) then return nil, "invalid_float" end
    local exponent, fraction = Ieee754._parts(value, 23, 127)
    if exponent >= 255 then return nil, "float32_overflow" end
    local word = exponent * 8388608 + fraction
    if value < 0 and word ~= 0 then word = word + 2147483648 end
    return UnsignedLE.encode(word, 4)
end

--- Encodes two exact 32-bit words into one final little-endian immutable string.
--- @param low integer Unsigned low word.
--- @param high integer Unsigned high word.
--- @return string bytes Eight output bytes.
function Ieee754._joinWords(low, high)
    return string.char(
        low % 256, math.floor(low / 256) % 256, math.floor(low / 65536) % 256, math.floor(low / 16777216),
        high % 256, math.floor(high / 256) % 256, math.floor(high / 65536) % 256, math.floor(high / 16777216)
    )
end

--- Encodes a finite Lua double without narrowing its significand.
--- @param value any Candidate finite Lua number.
--- @return string? bytes Canonical eight-byte binary64 representation.
--- @return string? reason Stable failure code on failure.
function Ieee754.encode64(value)
    if not Ieee754._finite(value) then return nil, "invalid_float" end
    local exponent, fraction = Ieee754._parts(value, 52, 1023)
    local low = fraction % 4294967296
    local high = exponent * 1048576 + math.floor(fraction / 4294967296)
    if value < 0 and (exponent ~= 0 or fraction ~= 0) then high = high + 2147483648 end
    return Ieee754._joinWords(low, high)
end

--- Decodes a canonical finite binary32 without slicing input or accepting negative zero.
--- @param bytes any Candidate byte string.
--- @param offset integer One-based byte position.
--- @return number? value Finite decoded number.
--- @return integer? nextOffset First unread byte, absent on failure.
--- @return string? reason Stable failure code on failure.
function Ieee754.decode32(bytes, offset)
    local word, nextOffset, reason = UnsignedLE.decode(bytes, offset, 4)
    if not word then return nil, nil, reason end
    local negative = word >= 2147483648
    local exponent = math.floor(word / 8388608) % 256
    local fraction = word % 8388608
    if exponent == 255 then return nil, nil, "non_finite_float" end
    if exponent == 0 and fraction == 0 then
        if negative then return nil, nil, "negative_zero" end
        return 0, nextOffset
    end
    local value
    if exponent == 0 then value = math.ldexp(fraction, -149)
    else value = math.ldexp(8388608 + fraction, exponent - 150) end
    if negative then value = -value end
    return value, nextOffset
end

--- Decodes a canonical finite binary64 using separate exact words.
--- @param bytes any Candidate byte string.
--- @param offset integer One-based byte position.
--- @return number? value Finite decoded number.
--- @return integer? nextOffset First unread byte, absent on failure.
--- @return string? reason Stable failure code on failure.
function Ieee754.decode64(bytes, offset)
    local low, highOffset, lowReason = UnsignedLE.decode(bytes, offset, 4)
    if not low then return nil, nil, lowReason end
    local high, nextOffset, highReason = UnsignedLE.decode(bytes, highOffset, 4)
    if not high then return nil, nil, highReason end
    local negative = high >= 2147483648
    local exponent = math.floor(high / 1048576) % 2048
    local fraction = high % 1048576 * 4294967296 + low
    if exponent == 2047 then return nil, nil, "non_finite_float" end
    if exponent == 0 and fraction == 0 then
        if negative then return nil, nil, "negative_zero" end
        return 0, nextOffset
    end
    local value
    if exponent == 0 then value = math.ldexp(fraction, -1074)
    else value = math.ldexp(4503599627370496 + fraction, exponent - 1075) end
    if negative then value = -value end
    return value, nextOffset
end

--- Skips one binary32 using the same numeric and canonical checks as decoding.
--- @param bytes any Candidate byte string.
--- @param offset integer One-based byte position.
--- @return integer? nextOffset First unread byte, absent on failure.
--- @return string? reason Stable failure code on failure.
function Ieee754.skip32(bytes, offset)
    local value, nextOffset, reason = Ieee754.decode32(bytes, offset)
    if not value then return nil, reason end
    return nextOffset
end

--- Skips one binary64 using the same numeric and canonical checks as decoding.
--- @param bytes any Candidate byte string.
--- @param offset integer One-based byte position.
--- @return integer? nextOffset First unread byte, absent on failure.
--- @return string? reason Stable failure code on failure.
function Ieee754.skip64(bytes, offset)
    local value, nextOffset, reason = Ieee754.decode64(bytes, offset)
    if not value then return nil, reason end
    return nextOffset
end

return Ieee754
