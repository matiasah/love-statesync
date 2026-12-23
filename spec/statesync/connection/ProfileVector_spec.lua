--- Exercises atomic bounded selection of ordered numeric profile slots.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local ProfileVector = require("statesync.connection.ProfileVector")

--- Registers profile-vector cases without bootstrap traffic.
--- @return nil
describe("ProfileVector", function()
    local budget, vector, release, derive
    local left, right, requirements

    --- Creates a three-slot selector and two independent offers.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 32 }) })
        release, derive = Reservation.release, LoggerFactory.derive
        vector = ProfileVector:new({ budget = budget, slots = 3 })
        left = {
            { minimum = 1, maximum = 8, ceiling = 255 },
            { minimum = 5, maximum = 16, ceiling = 1000 },
            { minimum = 1, maximum = 48, ceiling = 2 ^ 48 - 1 },
        }
        right = {
            { minimum = 2, maximum = 8, ceiling = 255 },
            { minimum = 1, maximum = 12, ceiling = 500 },
            { minimum = 8, maximum = 48, ceiling = 2 ^ 48 - 1 },
        }
        requirements = { 17, 256, 2 ^ 32 }
    end)

    --- Restores injected providers and retires all test-owned accounting.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive = release, derive
        assert.is_true(vector:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Every selection publishes as one ordered vector without leaking input tables.
    --- @return nil
    it("publishes the whole vector and preserves exact slot maxima", function()
        assert.same({ nil, "profile_vector_not_ready" }, { vector:get(1) })
        assert.is_true(vector:select(left, right, requirements))
        assert.same({ 5, 31 }, { vector:get(1) })
        assert.same({ 9, 500 }, { vector:get(2) })
        assert.same({ 33, 2 ^ 33 - 1 }, { vector:get(3) })
        left[1].ceiling, requirements[1] = 0, 0
        assert.same({ 5, 31 }, { vector:get(1) })
        assert.same({ nil, "invalid_profile_vector_slot" }, { vector:get(4) })
    end)

    --- A late slot failure must not publish the earlier tentative results.
    --- @return nil
    it("preserves the prior vector when a later offer cannot satisfy its requirement", function()
        assert.is_true(vector:select(left, right, requirements))
        requirements[1], requirements[3] = 1, 2 ^ 48
        assert.same({ false, "invalid_profile_width_offer", 3 }, { vector:select(left, right, requirements) })
        assert.same({ 5, 31 }, { vector:get(1) })
        assert.same({ 33, 2 ^ 33 - 1 }, { vector:get(3) })
        requirements[3], right[3].ceiling = 2 ^ 32, 255
        assert.same({ false, "unsupported_wire_profile", 3 }, { vector:select(left, right, requirements) })
        assert.same({ 5, 31 }, { vector:get(1) })
        right[3].ceiling = 2 ^ 48 - 1
        requirements[3] = 2 ^ 32
        assert.is_true(vector:select(left, right, requirements))
        assert.same({ 2, 3 }, { vector:get(1) })
    end)

    --- Untrusted vectors and records cannot hide missing, extra or metamethod-backed keys.
    --- @return nil
    it("rejects malformed or noncanonical vectors and records", function()
        assert.same({ false, "invalid_profile_vector" }, { vector:select({ left[1], left[2] }, right, requirements) })
        requirements.extra = 1
        assert.same({ false, "invalid_profile_vector" }, { vector:select(left, right, requirements) })
        requirements.extra = nil
        left[2].extra = 1
        assert.same({ false, "invalid_profile_width_offer", 2 }, { vector:select(left, right, requirements) })
        left[2].extra = nil
        setmetatable(right[2], {})
        assert.same({ false, "invalid_profile_width_offer", 2 }, { vector:select(left, right, requirements) })
        assert.same({ nil, "profile_vector_not_ready" }, { vector:get(1) })
    end)

    --- Exact maximum slot counts remain finite and values above 32 bits remain distinct.
    --- @return nil
    it("selects all 32 allowed numeric slots", function()
        assert.is_true(vector:dispose())
        assert.is_true(budget:dispose().ok)
        budget = Budget:new({ limits = Limits:new({ items = 129 }) })
        vector = ProfileVector:new({ budget = budget, slots = 32 })
        left, right, requirements = {}, {}, {}
        for index = 1, 32 do
            left[index] = { minimum = 1, maximum = 48, ceiling = 2 ^ 48 - 1 }
            right[index] = { minimum = 1, maximum = 48, ceiling = 2 ^ 48 - 1 }
            requirements[index] = 2 ^ (index + 15)
        end
        assert.is_true(vector:select(left, right, requirements))
        assert.same({ 48, 2 ^ 48 - 1 }, { vector:get(32) })
    end)

    --- Failed release leaves the fixed storage admission fenced for explicit retry.
    --- @return nil
    it("retains accounting across cleanup failure", function()
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "profile_vector_disposal_failed" }, { vector:dispose() })
        assert.same({ nil, "profile_vector_closed" }, { vector:get(1) })
        assert.equals(1, budget:getActiveReservations())
        Reservation.release = release
        assert.is_true(vector:dispose())
    end)

    --- A failed constructor rollback returns its fenced owner rather than losing accounting.
    --- @return nil
    it("preserves constructor cleanup for explicit retry", function()
        assert.is_true(vector:dispose())
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(ProfileVector.new, ProfileVector, { budget = budget, slots = 1 })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        vector = partial
        assert.same({ nil, "profile_vector_closed" }, { vector:get(1) })
        assert.is_true(vector:dispose())
    end)
end)
