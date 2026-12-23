--- Verifies finite immutable profiles, independent overrides and declaration failures.

local Limits = require("statesync.core.Limits")

--- Registers limit-profile scenarios.
--- @return nil
describe("Limits", function()
    --- Checks copying, zero bounds and independent derived profiles.
    --- @return nil
    it("copies caller data and derives overrides without changing its parent", function()
        local values = { bytes = 100, items = 0 }
        local profile = Limits:new(values)
        values.bytes = 999
        assert.equals(100, profile:get("bytes"))
        assert.equals(0, profile:get("items"))
        local derived = profile:with({ bytes = 200 })
        assert.equals(200, derived:get("bytes"))
        assert.equals(100, profile:get("bytes"))
        local copy = profile:toTable()
        copy.bytes = 500
        assert.equals(100, profile:get("bytes"))
    end)

    --- Rejects both direct and nested mutation through ordinary Lua assignment.
    --- @return nil
    it("protects the envelope and nested bound index", function()
        local profile = Limits:new({ bytes = 1 })
        --- Attempts replacement of a private index.
        --- @return nil
        local function replace() profile._values = {} end
        --- Attempts mutation through a private lookup view.
        --- @return nil
        local function nested() profile._values.bytes = 2 end
        assert.has_error(replace)
        assert.has_error(nested)
    end)

    --- Makes invalid profiles and misspelled overrides explicit declaration failures.
    --- @return nil
    it("rejects nonfinite, fractional, overflowing and unknown limits", function()
        for _, value in ipairs({ -1, 0.5, math.huge, 0 / 0, 281474976710656, "1" }) do
            --- Attempts a profile with one invalid numeric bound.
            --- @return nil
            local function invalid() Limits:new({ bytes = value }) end
            assert.has_error(invalid)
        end
        local profile = Limits:new({ bytes = 0 })
        --- Attempts an undeclared override.
        --- @return nil
        local function unknown() profile:with({ byets = 1 }) end
        assert.has_error(unknown)
    end)

    --- Bootstrap profiles can grow without making resource requests unbounded.
    --- @return nil
    it("accepts eighty profile dimensions and rejects the eighty-first", function()
        local values = {}
        for index = 1, 80 do values["limit" .. index] = index end
        assert.equals(80, Limits:new(values):get("limit80"))
        values.limit81 = 81
        --- Attempts one dimension beyond the profile ceiling.
        --- @return nil
        local function tooMany() Limits:new(values) end
        assert.has_error(tooMany, "limit_profile_capacity")
    end)
end)
