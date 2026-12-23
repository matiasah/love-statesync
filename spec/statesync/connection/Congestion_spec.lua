--- Verifies bounded send credit, transactional admission and explicit congestion feedback.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Congestion = require("statesync.connection.Congestion")

--- Registers deterministic controller cases without clocks or networking.
--- @return nil
describe("Congestion", function()
    local budget, controller, release

    --- Creates explicit rate, burst and observation limits.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 1 }) })
        release = Reservation.release
        controller = Congestion:new({ budget = budget, minimumRate = 10, maximumRate = 100,
            initialRate = 40, recoveryStep = 5, burst = 100, feedbackInterval = 1, now = 0 })
    end)

    --- Retires the controller before its borrowed budget.
    --- @return nil
    after_each(function()
        Reservation.release = release
        assert.is_true(controller:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Missing acknowledgement samples cannot be mistaken for clean delivery.
    --- @return nil
    it("requires a sample to recover and caps repeated clean feedback", function()
        assert.is_true(controller:feedback(0, true))
        assert.same({ 100, 20 }, { controller:get() })
        assert.is_true(controller:feedback(1, false))
        assert.same({ 100, 20 }, { controller:get() })
        for time = 2, 30 do assert.is_true(controller:feedback(time, false, 0.1)) end
        assert.same({ 100, 100 }, { controller:get() })
    end)

    --- A reservation cannot be reused, and definite failure alone refunds credit.
    --- @return nil
    it("reserves, commits and cancels complete datagram costs", function()
        assert.is_true(controller:begin(60))
        assert.same({ false, "congestion_send_pending" }, { controller:begin(1) })
        assert.same({ false, "congestion_send_pending" }, { controller:update(1) })
        assert.same({ false, "congestion_send_pending" }, { controller:dispose() })
        assert.is_true(controller:cancel())
        assert.same({ 100, 40 }, { controller:get() })
        assert.is_true(controller:begin(60))
        assert.is_true(controller:commit())
        assert.same({ false, "congestion_rate_limited" }, { controller:begin(41) })
        assert.is_true(controller:update(0.5))
        assert.same({ 60, 40 }, { controller:get() })
        assert.is_true(controller:begin(60))
        assert.is_true(controller:commit())
        assert.is_true(controller:update(100))
        assert.same({ 100, 40 }, { controller:get() })
    end)

    --- Explicit feedback backs off on loss or increased RTT and recovers in bounded steps.
    --- @return nil
    it("adapts once per interval and refills at the previous rate", function()
        assert.is_true(controller:begin(100))
        assert.is_true(controller:commit())
        assert.is_true(controller:feedback(1, false, 0.1))
        assert.same({ 40, 45 }, { controller:get() })
        assert.same({ false, "congestion_feedback_too_soon" }, { controller:feedback(1.5, true, 0.2) })
        assert.same({ 40, 45 }, { controller:get() })
        assert.is_true(controller:feedback(2, false, 0.16))
        assert.same({ 85, 22.5 }, { controller:get() })
        assert.is_true(controller:feedback(3, true))
        assert.same({ 100, 11.25 }, { controller:get() })
        assert.is_true(controller:feedback(4, true))
        assert.same({ 100, 10 }, { controller:get() })
        assert.is_true(controller:feedback(5, false, 0.1))
        assert.same({ 100, 15 }, { controller:get() })
    end)

    --- Failed observations and invalid sizes do not change the rate or cached credit.
    --- @return nil
    it("rejects malformed or regressing input without changing state", function()
        for _, bytes in ipairs({ 0, -1, 101, 0.5, math.huge, "1" }) do
            assert.same({ false, "invalid_congestion_bytes" }, { controller:begin(bytes) })
        end
        for _, now in ipairs({ -1, math.huge, 0 / 0, "0" }) do
            assert.same({ false, "invalid_congestion_time" }, { controller:update(now) })
        end
        assert.same({ false, "invalid_congestion_feedback" }, { controller:feedback(0, "false", 1) })
        assert.same({ false, "invalid_congestion_feedback" }, { controller:feedback(0, false, -1) })
        assert.same({ 100, 40 }, { controller:get() })
        assert.is_true(controller:update(2))
        assert.same({ false, "invalid_congestion_time" }, { controller:update(1) })
        assert.same({ false, "invalid_congestion_feedback" }, { controller:feedback(1, true) })
        assert.is_true(controller:dispose())
        assert.same({ nil, "congestion_closed" }, { controller:get() })
    end)

    --- A failed release fences further use and keeps the admission for an explicit retry.
    --- @return nil
    it("retains accounting when disposal must be retried", function()
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "congestion_disposal_failed" }, { controller:dispose() })
        assert.same({ nil, "congestion_closed" }, { controller:get() })
        assert.equals(1, budget:getActiveReservations())
        Reservation.release = release
        assert.is_true(controller:dispose())
    end)
end)
