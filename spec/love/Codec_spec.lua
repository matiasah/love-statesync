--- Cross-checks portable float scalars against real LuaJIT FFI and LÖVE packing.

local ffi = require("ffi")
local Ieee754 = require("statesync.codec.Ieee754")
local UnsignedLE = require("statesync.codec.UnsignedLE")

--- Registers native reference checks separately from dependency-free scalar units.
--- @return nil
describe("Native IEEE reference encodings", function()
    --- Checks arbitrary bit patterns against native interpretation, not just self-round trips.
    --- @return nil
    it("matches FFI and LOVE for 2000 deterministic binary32/binary64 codewords", function()
        local native = ffi.new("union { float single; double doubleValue; unsigned char bytes[8]; }")
        local littleEndian = ffi.abi("le")
        local seed = 5381
        for _ = 1, 2000 do
            seed = (1664525 * seed + 1013904223) % 4294967296
            local lowWord = seed
            local singleBytes = UnsignedLE.encode(seed, 4)
            local single, _, singleReason = Ieee754.decode32(singleBytes, 1)
            if math.floor(seed / 8388608) % 256 == 255 then
                assert.is_nil(single)
                assert.equals("non_finite_float", singleReason)
            elseif seed == 2147483648 then
                assert.is_nil(single)
                assert.equals("negative_zero", singleReason)
            else
                ffi.copy(native.bytes, littleEndian and singleBytes or singleBytes:reverse(), 4)
                local expectedSingle = tonumber(native.single)
                assert.is_number(expectedSingle)
                assert.equals(expectedSingle, single)
                assert.equals(singleBytes, love.data.pack("string", "<f", single))
            end
            seed = (1664525 * seed + 1013904223) % 4294967296
            local doubleBytes = singleBytes .. UnsignedLE.encode(seed, 4)
            local double, _, doubleReason = Ieee754.decode64(doubleBytes, 1)
            if math.floor(seed / 1048576) % 2048 == 2047 then
                assert.is_nil(double)
                assert.equals("non_finite_float", doubleReason)
            elseif seed == 2147483648 and lowWord == 0 then
                assert.is_nil(double)
                assert.equals("negative_zero", doubleReason)
            else
                ffi.copy(native.bytes, littleEndian and doubleBytes or doubleBytes:reverse(), 8)
                local expectedDouble = tonumber(native.doubleValue)
                assert.is_number(expectedDouble)
                assert.equals(expectedDouble, double)
                assert.equals(doubleBytes, love.data.pack("string", "<d", double))
            end
        end
    end)

    --- Checks native rounding over changing exponents and signs, including overflow.
    --- @return nil
    it("matches native binary32 narrowing for 2000 finite Lua double inputs", function()
        local native = ffi.new("union { float single; unsigned char bytes[4]; }")
        local littleEndian = ffi.abi("le")
        local seed = 5381
        for index = 1, 2000 do
            seed = (1664525 * seed + 1013904223) % 4294967296
            local value = math.ldexp((seed - 2147483648) / 2147483648, index % 280 - 140)
            native.single = value
            local expected = tonumber(native.single)
            local encoded, reason = Ieee754.encode32(value)
            if math.abs(expected) == math.huge then
                assert.is_nil(encoded)
                assert.equals("float32_overflow", reason)
            elseif expected == 0 then
                assert.equals("\0\0\0\0", encoded)
            else
                local nativeBytes = ffi.string(native.bytes, 4)
                if not littleEndian then nativeBytes = nativeBytes:reverse() end
                assert.equals(nativeBytes, encoded)
                assert.equals(love.data.pack("string", "<f", value), encoded)
            end
        end
    end)
end)
