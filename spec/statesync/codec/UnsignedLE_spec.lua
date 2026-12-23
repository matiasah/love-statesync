--- Verifies canonical integer bytes, exact bounds and failed-read cursor semantics.

local UnsignedLE = require("statesync.codec.UnsignedLE")

--- Registers byte-aligned unsigned integer scenarios.
--- @return nil
describe("UnsignedLE", function()
    --- Checks independent asymmetric golden bytes, not just self-round trips.
    --- @return nil
    it("matches the little-endian uint32 bootstrap and 48-bit golden vectors", function()
        assert.equals("\4\3\2\1", UnsignedLE.encode(16909060, 4))
        assert.equals("\6\5\4\3\2\1", UnsignedLE.encode(1108152157446, 6))
        local value, nextOffset = UnsignedLE.decode("x\6\5\4\3\2\1y", 2, 6)
        assert.equals(1108152157446, value)
        assert.equals(8, nextOffset)
    end)

    --- Exercises exact unsigned limits and rejects overflow for every supported width.
    --- @return nil
    it("preserves exact extrema without wrapping or truncating", function()
        for width = 1, 6 do
            local maximum = 256 ^ width - 1
            assert.equals(string.rep("\255", width), UnsignedLE.encode(maximum, width))
            assert.equals(string.rep("\0", width), UnsignedLE.encode(0, width))
            assert.equals(maximum, UnsignedLE.decode(string.rep("\255", width), 1, width))
            local bytes, reason = UnsignedLE.encode(maximum + 1, width)
            assert.is_nil(bytes)
            assert.equals("invalid_unsigned_integer", reason)
        end
    end)

    --- Rejects malformed numeric arguments instead of coercing or masking them.
    --- @return nil
    it("rejects fractional, nonfinite and wrongly typed values", function()
        for _, value in ipairs({ -1, 1.5, math.huge, -math.huge, 0 / 0, "1", false, {} }) do
            local bytes, reason = UnsignedLE.encode(value, 6)
            assert.is_nil(bytes)
            assert.equals("invalid_unsigned_integer", reason)
        end
        for _, width in ipairs({ 0, 7, 1.5, math.huge, 0 / 0, "1" }) do
            local bytes, reason = UnsignedLE.encode(0, width)
            assert.is_nil(bytes)
            assert.equals("invalid_width", reason)
        end
    end)

    --- Ensures truncated input cannot produce a partial value or consumed cursor.
    --- @return nil
    it("fails every truncated prefix explicitly without advancing", function()
        for length = 0, 5 do
            local value, nextOffset, reason = UnsignedLE.decode(string.rep("\1", length), 1, 6)
            assert.is_nil(value)
            assert.is_nil(nextOffset)
            assert.equals("truncated_input", reason)
        end
        for _, offset in ipairs({ 0, -1, 1.5, math.huge, 0 / 0, "1" }) do
            local value, nextOffset, reason = UnsignedLE.decode("a", offset, 1)
            assert.is_nil(value)
            assert.is_nil(nextOffset)
            assert.equals("invalid_offset", reason)
        end
    end)
end)
