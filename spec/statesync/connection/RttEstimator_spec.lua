--- Verifies explicit round-trip sampling, smoothing and finite timeout bounds.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local RttEstimator = require("statesync.connection.RttEstimator")

--- Registers estimator cases without a real clock or networking.
--- @return nil
describe("RttEstimator", function()
    local budget, estimator

    --- Creates explicit finite timeout bounds and accounting.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 1 }) })
        estimator = RttEstimator:new({ budget = budget, minimumTimeout = 0.05,
            maximumTimeout = 2, initialTimeout = 1 })
    end)

    --- Retires the estimator and its borrowed accounting parent.
    --- @return nil
    after_each(function()
        assert.is_true(estimator:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Initial and subsequent values follow RFC 6298 smoothing in the specified order.
    --- @return nil
    it("smooths measured RTT and variation before calculating bounded timeout", function()
        local rtt, variance, timeout = estimator:get()
        assert.is_nil(rtt)
        assert.is_nil(variance)
        assert.equals(1, timeout)
        assert.is_true(estimator:observe(0, 0.1))
        rtt, variance, timeout = estimator:get()
        assert.near(0.1, rtt, 1e-12)
        assert.near(0.05, variance, 1e-12)
        assert.near(0.3, timeout, 1e-12)
        assert.is_true(estimator:observe(0.1, 0.26, 0.02))
        rtt, variance, timeout = estimator:get()
        assert.near(0.105, rtt, 1e-12)
        assert.near(0.0475, variance, 1e-12)
        assert.near(0.295, timeout, 1e-12)
    end)

    --- Zero and very large samples clamp RTO without inventing a clock observation.
    --- @return nil
    it("clamps the timeout but preserves the actual RTT estimate", function()
        assert.is_true(estimator:observe(0, 0))
        local rtt, variance, timeout = estimator:get()
        assert.equals(0, rtt)
        assert.equals(0, variance)
        assert.equals(0.05, timeout)
        assert.is_true(estimator:observe(0, 100))
        rtt, variance, timeout = estimator:get()
        assert.equals(12.5, rtt)
        assert.equals(25, variance)
        assert.equals(2, timeout)
    end)

    --- Retry delay doubles with accepted attempts and saturates at the configured ceiling.
    --- @return nil
    it("calculates bounded backoff from the current measured timeout", function()
        assert.equals(1, estimator:getBackoff(0))
        assert.equals(2, estimator:getBackoff(1))
        assert.equals(2, estimator:getBackoff(256))
        assert.is_true(estimator:observe(0, 0.1))
        assert.near(0.3, estimator:getBackoff(0), 1e-12)
        assert.near(0.6, estimator:getBackoff(1), 1e-12)
        assert.near(1.2, estimator:getBackoff(2), 1e-12)
        assert.equals(2, estimator:getBackoff(3))
        for _, invalid in ipairs({ -1, 257, 0.5, math.huge, 0 / 0, "1" }) do
            assert.same({ nil, "invalid_rtt_attempts" }, { estimator:getBackoff(invalid) })
        end
    end)

    --- Invalid or regressing observations never change the committed estimate.
    --- @return nil
    it("rejects malformed or inconsistent observations atomically", function()
        assert.is_true(estimator:observe(1, 2, 0.5))
        local expected = { estimator:get() }
        for _, sample in ipairs({
            { -1, 3, 0 }, { 1, math.huge, 0 }, { 1, 3, 0 / 0 },
            { 3, 2, 0 }, { 1, 1.5, 0 }, { 1, 3, 3 }, { "1", 3, 0 },
        }) do
            assert.same({ false, "invalid_rtt_sample" }, { estimator:observe(unpack(sample)) })
            assert.same(expected, { estimator:get() })
        end
        assert.is_true(estimator:dispose())
        assert.same({ false, "rtt_estimator_closed" }, { estimator:observe(1, 3) })
        assert.same({ nil, nil, nil, "rtt_estimator_closed" }, { estimator:get() })
    end)
end)
