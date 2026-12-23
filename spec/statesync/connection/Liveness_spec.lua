--- Exercises explicit receive-drain, idle, progress and keep-alive decisions.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Liveness = require("statesync.connection.Liveness")
local ReliableSender = require("statesync.connection.ReliableSender")

--- Registers deterministic liveness cases without reading a clock.
--- @return nil
describe("Liveness", function()
    local budget, liveness, release

    --- Creates bounded liveness state with one-second normal frame tolerance.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 1 }) })
        release = Reservation.release
        liveness = Liveness:new({ budget = budget, now = 0, idleTimeout = 2,
            progressTimeout = 5, keepAliveInterval = 0.5, stallThreshold = 1 })
    end)

    --- Retires the tracker and its borrowed budget.
    --- @return nil
    after_each(function()
        Reservation.release = release
        assert.is_true(liveness:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- A received packet is admitted before the ordinary idle deadline is judged.
    --- @return nil
    it("requires a drain barrier and checks idle only after received packets", function()
        assert.is_true(liveness:beginUpdate(1))
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:beginUpdate(2))
        assert.same({ false, "liveness_receive_not_drained" }, { liveness:finishUpdate(false) })
        assert.same({ false, "liveness_update_pending" }, { liveness:beginUpdate(2) })
        assert.is_true(liveness:recordPacket())
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:beginUpdate(3))
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:beginUpdate(4))
        assert.same({ false, "idle_timeout" }, { liveness:finishUpdate(true) })
        assert.same({ false, "liveness_timed_out" }, { liveness:beginUpdate(4) })
    end)

    --- Local stalls compensate idle time but never fabricate peer progress.
    --- @return nil
    it("compensates a ten-second stall without extending progress evidence", function()
        assert.is_true(liveness:beginUpdate(10))
        assert.is_true(liveness:recordPacket(100, false))
        assert.same({ false, "progress_timeout" }, { liveness:finishUpdate(true) })
    end)

    --- A longer progress deadline permits a ten-second local stall without an idle timeout.
    --- @return nil
    it("preserves ordinary idle liveness across a compensated ten-second stall", function()
        assert.is_true(liveness:dispose())
        liveness = Liveness:new({ budget = budget, now = 0, idleTimeout = 2,
            progressTimeout = 15, keepAliveInterval = 0.5, stallThreshold = 1 })
        assert.is_true(liveness:beginUpdate(10))
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:beginUpdate(11))
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:beginUpdate(12))
        assert.same({ false, "idle_timeout" }, { liveness:finishUpdate(true) })
    end)

    --- Reliable delivery deadlines share the compensated clock but not peer progress time.
    --- @return nil
    it("keeps reliable retry and delivery deadlines in compensated active time", function()
        assert.is_true(liveness:dispose())
        assert.is_true(budget:dispose().ok)
        budget = Budget:new({ limits = Limits:new({ items = 32, bytes = 4 }) })
        liveness = Liveness:new({ budget = budget, now = 0, idleTimeout = 20,
            progressTimeout = 20, keepAliveInterval = 1, stallThreshold = 1 })
        local sender = ReliableSender:new({ budget = budget, capacity = 1, maximumBytes = 4,
            maximumSequence = 1, maximumRetries = 1 })
        assert.equals(0, sender:enqueue("a", liveness:getActiveTime(), 2))
        assert.equals("a", sender:prepare(0, liveness:getActiveTime(), 1))
        assert.is_true(sender:commit(0))
        assert.is_true(liveness:beginUpdate(10))
        assert.same({ nil, "liveness_update_pending" }, { liveness:getActiveTime() })
        assert.is_true(liveness:finishUpdate(true))
        assert.equals(0, liveness:getActiveTime())
        assert.is_true(sender:checkTimeout(liveness:getActiveTime()))
        assert.same({ nil, "reliable_retry_not_due" }, { sender:prepare(0, liveness:getActiveTime(), 1) })
        assert.is_true(liveness:beginUpdate(11))
        assert.is_true(liveness:finishUpdate(true))
        assert.equals("a", sender:prepare(0, liveness:getActiveTime(), 1))
        assert.is_true(sender:commit(0))
        assert.is_true(liveness:beginUpdate(12))
        assert.is_true(liveness:finishUpdate(true))
        assert.same({ false, "delivery_timeout" }, { sender:checkTimeout(liveness:getActiveTime()) })
        assert.is_true(sender:fail())
        assert.is_true(sender:dispose())
    end)

    --- Validated fresh progress can advance the deadline but duplicate or stale data cannot.
    --- @return nil
    it("requires fresh advancing progress despite continued valid traffic", function()
        assert.is_true(liveness:beginUpdate(1))
        assert.is_true(liveness:recordPacket(10, true))
        assert.is_true(liveness:finishUpdate(true))
        for time = 2, 5 do
            assert.is_true(liveness:beginUpdate(time))
            assert.is_true(liveness:recordPacket(time == 2 and 11 or 10, time ~= 2))
            assert.is_true(liveness:finishUpdate(true))
        end
        assert.is_true(liveness:beginUpdate(6))
        assert.is_true(liveness:recordPacket(10, true))
        assert.same({ false, "progress_timeout" }, { liveness:finishUpdate(true) })
    end)

    --- Keep-alive silence is reset only by accepted sends, not merely by checking.
    --- @return nil
    it("reports keep-alive timing without sending or advancing time", function()
        assert.is_false(liveness:keepAliveDue())
        assert.is_true(liveness:beginUpdate(0.5))
        assert.is_true(liveness:keepAliveDue())
        assert.same({ false, "liveness_update_pending" }, { liveness:recordSent() })
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:recordSent())
        assert.is_false(liveness:keepAliveDue())
        assert.is_true(liveness:beginUpdate(1))
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:keepAliveDue())
    end)

    --- Invalid evidence must not reset either deadline or advance the observed clock.
    --- @return nil
    it("rejects malformed or regressing observations without resetting idle", function()
        for _, now in ipairs({ -1, math.huge, 0 / 0, "1" }) do
            assert.same({ false, "invalid_liveness_time" }, { liveness:beginUpdate(now) })
        end
        assert.is_true(liveness:beginUpdate(1))
        assert.same({ false, "invalid_liveness_progress" }, { liveness:recordPacket(nil, true) })
        assert.same({ false, "invalid_liveness_progress" }, { liveness:recordPacket(-1, false) })
        assert.same({ false, "invalid_liveness_progress" }, { liveness:recordPacket(1, "true") })
        assert.is_true(liveness:finishUpdate(true))
        assert.same({ false, "invalid_liveness_time" }, { liveness:beginUpdate(0) })
        assert.is_true(liveness:beginUpdate(2))
        assert.same({ false, "idle_timeout" }, { liveness:finishUpdate(true) })
    end)

    --- A failed reservation release leaves the tracker fenced and charged for retry.
    --- @return nil
    it("retains accounting across a cleanup failure", function()
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "liveness_disposal_failed" }, { liveness:dispose() })
        assert.same({ nil, "liveness_closed" }, { liveness:keepAliveDue() })
        assert.equals(1, budget:getActiveReservations())
        Reservation.release = release
        assert.is_true(liveness:dispose())
    end)
end)
