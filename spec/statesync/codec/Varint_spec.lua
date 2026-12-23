--- Checks exact 32-bit LEB128 vectors, canonical rejection and bounded skip parity.

local Varint = require("statesync.codec.Varint")

--- Registers canonical variable-width integer scenarios.
--- @return nil
describe("Varint", function()
    --- Checks independent boundary vectors for every LEB128 width.
    --- @return nil
    it("matches unsigned golden vectors and signed zigzag extrema", function()
        local vectors = {
            { 0, "\0" }, { 127, "\127" }, { 128, "\128\1" }, { 300, "\172\2" },
            { 16384, "\128\128\1" }, { 2097152, "\128\128\128\1" },
            { 268435456, "\128\128\128\128\1" }, { 4294967295, "\255\255\255\255\15" },
        }
        for _, vector in ipairs(vectors) do
            assert.equals(vector[2], Varint.encodeUnsigned(vector[1]))
            local value, offset = Varint.decodeUnsigned("x" .. vector[2] .. "y", 2)
            assert.equals(vector[1], value)
            assert.equals(#vector[2] + 2, offset)
            assert.equals(offset, Varint.skip("x" .. vector[2] .. "y", 2))
        end
        assert.equals("\1", Varint.encodeSigned(-1))
        assert.equals("\2", Varint.encodeSigned(1))
        assert.equals("\255\255\255\255\15", Varint.encodeSigned(-2147483648))
        assert.equals("\254\255\255\255\15", Varint.encodeSigned(2147483647))
        assert.equals(-2147483648, Varint.decodeSigned("\255\255\255\255\15", 1))
        assert.equals(2147483647, Varint.decodeSigned("\254\255\255\255\15", 1))
    end)

    --- Covers deterministic values without relying only on hand-selected examples.
    --- @return nil
    it("preserves 1000 deterministic signed and unsigned 32-bit values", function()
        local seed = 5381
        for _ = 1, 1000 do
            seed = (1664525 * seed + 1013904223) % 4294967296
            local bytes = Varint.encodeUnsigned(seed)
            assert.equals(seed, Varint.decodeUnsigned(bytes, 1))
            local signed = seed - 2147483648
            assert.equals(signed, Varint.decodeSigned(Varint.encodeSigned(signed), 1))
        end
    end)

    --- Rejects malformed codewords with identical decode and skip outcomes.
    --- @return nil
    it("rejects truncation, overlong values and overflowing fifth bytes without consuming a cursor", function()
        local vectors = {
            { "", "truncated_input" }, { "\128", "truncated_input" },
            { "\128\128\128\128", "truncated_input" },
            { "\128\0", "noncanonical_varuint" }, { "\255\0", "noncanonical_varuint" },
            { "\128\128\128\128\0", "noncanonical_varuint" },
            { "\255\255\255\255\16", "invalid_varuint" },
            { "\128\128\128\128\128\1", "invalid_varuint" },
        }
        for _, vector in ipairs(vectors) do
            local value, offset, reason = Varint.decodeUnsigned(vector[1], 1)
            assert.is_nil(value)
            assert.is_nil(offset)
            assert.equals(vector[2], reason)
            local skipped, skipReason = Varint.skip(vector[1], 1)
            assert.is_nil(skipped)
            assert.equals(reason, skipReason)
            local signed, signedOffset, signedReason = Varint.decodeSigned(vector[1], 1)
            assert.is_nil(signed)
            assert.is_nil(signedOffset)
            assert.equals(reason, signedReason)
        end
    end)

    --- Rejects bad Lua arguments rather than coercing or exposing conversion callbacks.
    --- @return nil
    it("rejects out-of-range numbers and malformed byte or offset arguments explicitly", function()
        for _, value in ipairs({ -1, 4294967296, 0.5, math.huge, 0 / 0, "1", false, {} }) do
            local bytes, reason = Varint.encodeUnsigned(value)
            assert.is_nil(bytes)
            assert.equals("invalid_varuint", reason)
        end
        for _, value in ipairs({ -2147483649, 2147483648, 0.5, math.huge, 0 / 0, "1", false, {} }) do
            local bytes, reason = Varint.encodeSigned(value)
            assert.is_nil(bytes)
            assert.equals("invalid_varint", reason)
        end
        local value, offset, reason = Varint.decodeUnsigned({}, 1)
        assert.is_nil(value)
        assert.is_nil(offset)
        assert.equals("invalid_bytes", reason)
        for _, invalid in ipairs({ 0, -1, 2, 0.5, math.huge, 0 / 0, "1" }) do
            local decoded, nextOffset, failure = Varint.decodeUnsigned("", invalid)
            assert.is_nil(decoded)
            assert.is_nil(nextOffset)
            assert.equals("invalid_offset", failure)
        end
    end)
end)
