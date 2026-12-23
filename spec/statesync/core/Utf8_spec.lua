--- Verifies UTF-8 scalar boundaries, truncation and admission limits.

local Utf8 = require("statesync.core.Utf8")

--- Registers bounded text validation scenarios.
--- @return nil
describe("Utf8", function()
    --- Accepts every encoding-width boundary and embedded ASCII controls.
    --- @return nil
    it("accepts canonical scalar boundaries at the exact byte limit", function()
        local values = {
            "", "\0\127", "\194\128", "\223\191", "\224\160\128",
            "\237\159\191", "\238\128\128", "\239\191\191",
            "\240\144\128\128", "\244\143\191\191",
        }
        for _, value in ipairs(values) do
            assert.is_true(Utf8.validate(value, #value))
        end
    end)

    --- Rejects overlong, surrogate, out-of-range and truncated sequences.
    --- @return nil
    it("rejects malformed bytes without throwing", function()
        local values = {
            "\128", "\192\128", "\193\191", "\224\159\191",
            "\237\160\128", "\240\143\191\191", "\244\144\128\128",
            "\245\128\128\128", "\255", "\194", "\226\130", "\240\144\128",
        }
        for _, value in ipairs(values) do
            local valid, reason = Utf8.validate(value, #value)
            assert.is_false(valid)
            assert.equals("invalid_utf8", reason)
        end
    end)

    --- Refuses oversized/non-string input before traversal or conversion.
    --- @return nil
    it("reports size and type failures explicitly", function()
        local valid, reason = Utf8.validate("ab", 1)
        assert.is_false(valid)
        assert.equals("string_too_long", reason)
        valid, reason = Utf8.validate({}, 1)
        assert.is_false(valid)
        assert.equals("invalid_string_type", reason)
    end)

    --- Does not inspect invalid neighbors or borrow a missing scalar continuation from them.
    --- @return nil
    it("validates exact slices without accepting continuations outside their boundaries", function()
        for _, value in ipairs({ "", "\0\127", "\194\128", "\226\130\172", "\244\143\191\191" }) do
            assert.is_true(Utf8.validateSlice("\255" .. value .. "\255", 2, #value, #value))
            for length = 1, #value - 1 do
                if value:byte(1) >= 128 then
                    local valid, reason = Utf8.validateSlice(value, 1, length, #value)
                    assert.is_false(valid)
                    assert.equals("invalid_utf8", reason)
                end
            end
        end
        assert.is_true(Utf8.validateSlice("a", 2, 0, 0))
        local valid, reason = Utf8.validateSlice("\194\128", 2, 1, 1)
        assert.is_false(valid)
        assert.equals("invalid_utf8", reason)
    end)

    --- Rejects malformed slice coordinates and counts before byte inspection.
    --- @return nil
    it("reports invalid slice declarations and slice-local byte limits", function()
        for _, offset in ipairs({ 0, 4, 1.5, math.huge, 0 / 0, "1", false, {} }) do
            local valid, reason = Utf8.validateSlice("ab", offset, 0, 2)
            assert.is_false(valid)
            assert.equals("invalid_offset", reason)
        end
        for _, length in ipairs({ -1, 3, 0.5, math.huge, 0 / 0, "1", false, {} }) do
            local valid, reason = Utf8.validateSlice("ab", 1, length, 2)
            assert.is_false(valid)
            assert.equals("invalid_byte_length", reason)
        end
        local valid, reason = Utf8.validateSlice("ab", 1, 2, 1)
        assert.is_false(valid)
        assert.equals("string_too_long", reason)
        valid, reason = Utf8.validateSlice({}, 1, 0, 1)
        assert.is_false(valid)
        assert.equals("invalid_string_type", reason)
    end)

    --- Exercises deterministic mutated bytes under varying input lengths.
    --- @return nil
    it("keeps arbitrary bounded byte strings inside the failure contract", function()
        local state = 173
        for sample = 1, 512 do
            local value = ""
            for _ = 1, sample % 17 do
                state = (state * 1664525 + 1013904223) % 4294967296
                value = value .. string.char(state % 256)
            end
            local valid, reason = Utf8.validate(value, 16)
            assert.equals("boolean", type(valid))
            if valid then
                assert.is_nil(reason)
            else
                assert.equals("invalid_utf8", reason)
            end
        end
    end)
end)
