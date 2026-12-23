--- Verifies exact bounded selection of one negotiated numeric field width.

local ProfileWidth = require("statesync.connection.ProfileWidth")

--- Registers deterministic width-selection cases.
--- @return nil
describe("ProfileWidth", function()
    --- Required values, not counts, select the smallest common width.
    --- @return nil
    it("selects the smallest mutually supported width and caps its semantic maximum", function()
        assert.same({ 5, 31 }, { ProfileWidth.select(5, 24, 1000, 1, 12, 100, 0) })
        assert.same({ 8, 200 }, { ProfileWidth.select(1, 12, 200, 8, 24, 1000, 199) })
        assert.same({ 9, 300 }, { ProfileWidth.select(1, 12, 300, 1, 12, 500, 256) })
        assert.same({ 8, 255 }, { ProfileWidth.select(1, 8, 255, 1, 8, 255, 255) })
    end)

    --- Disjoint ranges and required values beyond either peer fail instead of truncating.
    --- @return nil
    it("rejects unsupported requirements and disjoint ranges", function()
        assert.same({ nil, "unsupported_wire_profile" }, { ProfileWidth.select(1, 4, 15, 5, 8, 255, 1) })
        assert.same({ nil, "unsupported_wire_profile" }, { ProfileWidth.select(1, 8, 100, 1, 8, 255, 101) })
        assert.same({ nil, "unsupported_wire_profile" }, { ProfileWidth.select(1, 8, 255, 1, 16, 65535, 256) })
    end)

    --- Values above 32 bits and the full exact 48-bit endpoint do not alias.
    --- @return nil
    it("handles high numeric boundaries without 32-bit bit operations", function()
        local high = 2 ^ 48 - 1
        assert.same({ 33, 2 ^ 33 - 1 }, { ProfileWidth.select(1, 48, high, 1, 48, high, 2 ^ 32) })
        assert.same({ 48, high }, { ProfileWidth.select(1, 48, high, 1, 48, high, high) })
    end)

    --- Every byte-sized required value yields the same smallest result in either peer order.
    --- @return nil
    it("selects symmetrically at every byte-sized boundary", function()
        for required = 0, 255 do
            local width, ceiling = ProfileWidth.select(1, 8, 255, 2, 10, 1023, required)
            local reverseWidth, reverseCeiling = ProfileWidth.select(2, 10, 1023, 1, 8, 255, required)
            assert.equals(width, reverseWidth)
            assert.equals(ceiling, reverseCeiling)
            assert.is_true(width >= 2 and required <= 2 ^ width - 1)
            if width > 2 then assert.is_true(required > 2 ^ (width - 1) - 1) end
        end
    end)

    --- Invalid offers cannot be interpreted as smaller valid profiles.
    --- @return nil
    it("rejects malformed, nonintegral and unrepresentable offers", function()
        for _, invalid in ipairs({ 0, 49, 1.5, math.huge, 0 / 0, "1" }) do
            assert.same({ nil, "invalid_profile_width_offer" },
                { ProfileWidth.select(invalid, 8, 1, 1, 8, 1, 0) })
        end
        assert.same({ nil, "invalid_profile_width_offer" }, { ProfileWidth.select(9, 8, 1, 1, 8, 1, 0) })
        assert.same({ nil, "invalid_profile_width_offer" }, { ProfileWidth.select(1, 8, 256, 1, 8, 1, 0) })
        assert.same({ nil, "invalid_profile_width_offer" }, { ProfileWidth.select(1, 8, 255, 1, 8, 255, -1) })
    end)
end)
