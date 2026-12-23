--- Verifies finite IEEE golden bytes, subnormals, rounding and canonical skip parity.

local Ieee754 = require("statesync.codec.Ieee754")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local Varint = require("statesync.codec.Varint")

--- Registers portable floating-point scalar scenarios.
--- @return nil
describe("Ieee754", function()
    --- Checks binary32 wire anatomy independently of round trips.
    --- @return nil
    it("matches binary32 golden vectors including extrema and subnormals", function()
        local vectors = {
            { 0, "\0\0\0\0" }, { 1, "\0\0\128\63" }, { -1, "\0\0\128\191" },
            { 1.5, "\0\0\192\63" }, { math.ldexp(1, -149), "\1\0\0\0" },
            { math.ldexp(8388607, -149), "\255\255\127\0" },
            { math.ldexp(1, -126), "\0\0\128\0" },
            { math.ldexp(16777215, 104), "\255\255\127\127" },
        }
        for _, vector in ipairs(vectors) do
            assert.equals(vector[2], Ieee754.encode32(vector[1]))
            local value, offset = Ieee754.decode32("x" .. vector[2] .. "y", 2)
            assert.equals(vector[1], value)
            assert.equals(6, offset)
            assert.equals(offset, Ieee754.skip32("x" .. vector[2] .. "y", 2))
        end
    end)

    --- Checks binary64 word order and the full exact significand without uint64 coercion.
    --- @return nil
    it("matches binary64 golden vectors including normal and subnormal boundaries", function()
        local vectors = {
            { 0, "\0\0\0\0\0\0\0\0" }, { 1, "\0\0\0\0\0\0\240\63" },
            { -1, "\0\0\0\0\0\0\240\191" }, { 1.5, "\0\0\0\0\0\0\248\63" },
            { math.ldexp(1, -1074), "\1\0\0\0\0\0\0\0" },
            { math.ldexp(4503599627370495, -1074), "\255\255\255\255\255\255\15\0" },
            { math.ldexp(1, -1022), "\0\0\0\0\0\0\16\0" },
            { math.ldexp(9007199254740991, 971), "\255\255\255\255\255\255\239\127" },
        }
        for _, vector in ipairs(vectors) do
            assert.equals(vector[2], Ieee754.encode64(vector[1]))
            local value, offset = Ieee754.decode64("x" .. vector[2] .. "y", 2)
            assert.equals(vector[1], value)
            assert.equals(10, offset)
            assert.equals(offset, Ieee754.skip64("x" .. vector[2] .. "y", 2))
        end
    end)

    --- Distinguishes round-to-nearest-even from the quantized type's separate tie rule.
    --- @return nil
    it("rounds binary32 ties toward even and canonicalizes underflowed negative zero", function()
        assert.equals(16777216, Ieee754.decode32(Ieee754.encode32(16777217), 1))
        assert.equals(16777220, Ieee754.decode32(Ieee754.encode32(16777219), 1))
        assert.equals(-16777216, Ieee754.decode32(Ieee754.encode32(-16777217), 1))
        assert.equals("\0\0\0\0", Ieee754.encode32(-math.ldexp(1, -150)))
        assert.equals("\2\0\0\0", Ieee754.encode32(math.ldexp(3, -150)))
        assert.equals("\0\0\128\0", Ieee754.encode32(math.ldexp(16777215, -150)))
        local bytes, reason = Ieee754.encode32(math.ldexp(1, 128))
        assert.is_nil(bytes)
        assert.equals("float32_overflow", reason)
        assert.equals("\0\0\0\0", Ieee754.encode32(-1 / math.huge))
        assert.equals("\0\0\0\0\0\0\0\0", Ieee754.encode64(-1 / math.huge))
    end)

    --- Rejects alternate zero and nonfinite codewords, including during skip.
    --- @return nil
    it("rejects nonfinite and negative-zero wire values with failed cursor semantics", function()
        local bad32 = { "\0\0\0\128", "\0\0\128\127", "\1\0\128\127", "\0\0\128\255" }
        local bad64 = {
            "\0\0\0\0\0\0\0\128", "\0\0\0\0\0\0\240\127",
            "\1\0\0\0\0\0\240\127", "\0\0\0\0\0\0\240\255",
            "\1\0\0\0\0\0\249\255", "\0\0\0\0\0\0\248\255",
        }
        for index, bytes in ipairs(bad32) do
            local value, offset, reason = Ieee754.decode32(bytes, 1)
            assert.is_nil(value)
            assert.is_nil(offset)
            assert.equals(index == 1 and "negative_zero" or "non_finite_float", reason)
            local skipped, skipReason = Ieee754.skip32(bytes, 1)
            assert.is_nil(skipped)
            assert.equals(reason, skipReason)
        end
        for index, bytes in ipairs(bad64) do
            local value, offset, reason = Ieee754.decode64(bytes, 1)
            assert.is_nil(value)
            assert.is_nil(offset)
            assert.equals(index == 1 and "negative_zero" or "non_finite_float", reason)
            local skipped, skipReason = Ieee754.skip64(bytes, 1)
            assert.is_nil(skipped)
            assert.equals(reason, skipReason)
        end
    end)

    --- Mutates exact wire words and checks canonicality for every accepted codeword.
    --- @return nil
    it("preserves accepted bytes for 2000 deterministic binary32 and binary64 words", function()
        local seed = 5381
        for _ = 1, 2000 do
            seed = (1664525 * seed + 1013904223) % 4294967296
            local low = UnsignedLE.encode(seed, 4)
            local single = Ieee754.decode32(low, 1)
            if single then assert.equals(low, Ieee754.encode32(single)) end
            seed = (1664525 * seed + 1013904223) % 4294967296
            local bytes = low .. UnsignedLE.encode(seed, 4)
            local double = Ieee754.decode64(bytes, 1)
            if double then assert.equals(bytes, Ieee754.encode64(double)) end
        end
    end)

    --- Refuses bad arguments and every truncated prefix without input slicing.
    --- @return nil
    it("rejects invalid writes and truncated reads explicitly", function()
        for _, value in ipairs({ math.huge, -math.huge, 0 / 0, "1", false, {} }) do
            local bytes, reason = Ieee754.encode32(value)
            assert.is_nil(bytes)
            assert.equals("invalid_float", reason)
            local double, doubleReason = Ieee754.encode64(value)
            assert.is_nil(double)
            assert.equals("invalid_float", doubleReason)
        end
        for length = 0, 7 do
            local value, offset, reason = Ieee754.decode64(string.rep("\1", length), 1)
            assert.is_nil(value)
            assert.is_nil(offset)
            assert.equals("truncated_input", reason)
        end
        for length = 0, 3 do
            local value, offset, reason = Ieee754.decode32(string.rep("\1", length), 1)
            assert.is_nil(value)
            assert.is_nil(offset)
            assert.equals("truncated_input", reason)
        end
        local value, offset, reason = Ieee754.decode64({}, 1)
        assert.is_nil(value)
        assert.is_nil(offset)
        assert.equals("invalid_bytes", reason)
    end)

    --- Measures only cached scalar decoding; standalone encode strings remain explicit.
    --- @return nil
    it("keeps 10000 warmed scalar decode cycles below 4 KiB of Lua-heap growth", function()
        local singleBytes, doubleBytes, variableBytes = "\0\0\192\63", "\0\0\0\0\0\0\248\63", "\172\2"
        --- Exercises positional decode results without creating bytes or containers.
        --- @param count integer Fixed number of repeated decode cycles.
        --- @return nil
        local function decode(count)
            for _ = 1, count do
                local single, singleEnd = Ieee754.decode32(singleBytes, 1)
                local double, doubleEnd = Ieee754.decode64(doubleBytes, 1)
                local variable, variableEnd = Varint.decodeUnsigned(variableBytes, 1)
                if single ~= 1.5 or singleEnd ~= 5 or double ~= 1.5 or doubleEnd ~= 9
                    or variable ~= 300 or variableEnd ~= 3 then error("scalar_decode_mismatch") end
            end
        end
        assert.is_true(pcall(decode, 2000))
        collectgarbage("collect")
        collectgarbage("stop")
        local before = collectgarbage("count")
        local ok = pcall(decode, 10000)
        local growth = collectgarbage("count") - before
        collectgarbage("restart")
        assert.is_true(ok)
        assert.is_true(growth <= 4, "warmed scalar decoding exceeded 4 KiB Lua heap")
        print(("Scalar decode probe: 10000 cycles; %.3f KiB Lua-heap growth; limit 4 KiB"):format(growth))
    end)
end)
