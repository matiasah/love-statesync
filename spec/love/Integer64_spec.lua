--- Compares numeric-mode 64-bit words against actual native signed/unsigned integer storage.

local ffi = require("ffi")
local Integer64 = require("statesync.codec.Integer64")
local UnsignedLE = require("statesync.codec.UnsignedLE")

--- Registers independent native references, separate from portable unit round trips.
--- @return nil
describe("Native numeric integer64 reference", function()
    --- Covers varying 53-bit values/signs plus raw words beyond the numeric domain.
    --- @return nil
    it("matches native bytes and bounds for 2000 deterministic signed and unsigned pairs", function()
        local native = ffi.new("union { int64_t signedValue; uint64_t unsignedValue; unsigned char bytes[8]; }")
        local maximum = ffi.new("uint64_t", 9007199254740992)
        local signedMaximum = ffi.new("int64_t", 9007199254740992)
        local signedMinimum = ffi.new("int64_t", -9007199254740992)
        local littleEndian, seed = ffi.abi("le"), 5381
        for index = 1, 2000 do
            seed = (1664525 * seed + 1013904223) % 4294967296
            local low = seed
            seed = (1664525 * seed + 1013904223) % 4294967296
            local high = seed
            local bytes = UnsignedLE.encode(low, 4) .. UnsignedLE.encode(high, 4)
            ffi.copy(native.bytes, littleEndian and bytes or bytes:reverse(), 8)
            local value, reason = Integer64.join(low, high)
            if native.unsignedValue > maximum then
                assert.is_nil(value)
                assert.equals("integer_out_of_range", reason)
            else assert.equals(tonumber(native.unsignedValue), value) end
            value, reason = Integer64.join(low, high, true)
            if native.signedValue < signedMinimum or native.signedValue > signedMaximum then
                assert.is_nil(value)
                assert.equals("integer_out_of_range", reason)
            else assert.equals(tonumber(native.signedValue), value) end
            local bounded = high % 2097152 * 4294967296 + low
            if index % 2 == 0 then bounded = -bounded end
            native.signedValue = bounded
            local splitLow, splitHigh = Integer64.split(bounded, true)
            local encoded = UnsignedLE.encode(splitLow, 4) .. UnsignedLE.encode(splitHigh, 4)
            local expected = ffi.string(native.bytes, 8)
            if not littleEndian then expected = expected:reverse() end
            assert.equals(expected, encoded)
            assert.equals(bounded, Integer64.join(splitLow, splitHigh, true))
        end
    end)
end)
