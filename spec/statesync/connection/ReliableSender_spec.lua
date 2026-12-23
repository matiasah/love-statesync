--- Exercises reliable-message retention, retry timing and terminal failure.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local LoggerFactory = require("statesync.core.LoggerFactory")
local ReliableSender = require("statesync.connection.ReliableSender")
local RttEstimator = require("statesync.connection.RttEstimator")

--- Registers bounded reliable sender tests.
--- @return nil
describe("ReliableSender", function()
    local budget, sender, release, derive

    --- Creates an empty sender with a three-ID horizon.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 64, bytes = 12 }) })
        release, derive = Reservation.release, LoggerFactory.derive
        sender = ReliableSender:new({ budget = budget, capacity = 3, maximumBytes = 9,
            maximumSequence = 5, maximumRetries = 2 })
    end)

    --- Fails remaining messages and releases all test-owned accounting.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive = release, derive
        sender:fail()
        assert.is_true(sender:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Admitted IDs stay contiguous when later sends are acknowledged before a gap.
    --- @return nil
    it("bounds its ID horizon across out-of-order acknowledgement", function()
        assert.equals(0, sender:enqueue("a", 0, 100))
        assert.equals(1, sender:enqueue("b", 0, 100))
        assert.equals(2, sender:enqueue("c", 0, 100))
        assert.same({ false, "reliable_message_unsent" }, { sender:acknowledge(0) })
        assert.equals("b", sender:prepare(1, 0, 1))
        assert.is_true(sender:commit(1))
        assert.is_true(sender:acknowledge(1))
        assert.same({ true, "duplicate" }, { sender:acknowledge(1) })
        assert.same({ nil, "reliable_window_full" }, { sender:enqueue("d", 0, 100) })
        assert.equals("a", sender:prepare(0, 0, 1))
        assert.is_true(sender:commit(0))
        assert.is_true(sender:acknowledge(0))
        assert.same({ 2, 3, 1, 1 }, { sender:getStatus() })
        assert.equals(3, sender:enqueue("d", 0, 100))
        assert.equals("c", sender:prepare(2, 0, 1))
        assert.is_true(sender:commit(2))
        assert.is_true(sender:acknowledge(2))
        assert.equals("d", sender:prepare(3, 0, 1))
        assert.is_true(sender:commit(3))
        assert.is_true(sender:acknowledge(3))
        assert.equals(4, sender:enqueue("", 0, 100))
        assert.equals(5, sender:enqueue("", 0, 100))
        assert.same({ nil, "profile_capacity" }, { sender:enqueue("", 0, 100) })
    end)

    --- Rejected local sends do not spend retries, and accepted retries wait for their RTO.
    --- @return nil
    it("retains bytes across cancellation, retry and acknowledgement", function()
        assert.equals(0, sender:enqueue("abc", 1, 20))
        assert.equals("abc", sender:prepare(0, 1, 2))
        assert.same({ false, "reliable_sender_in_use" }, { sender:acknowledge(0) })
        assert.is_true(sender:cancel(0))
        assert.equals("abc", sender:prepare(0, 1, 2))
        assert.is_true(sender:commit(0))
        assert.same({ nil, "reliable_retry_not_due" }, { sender:prepare(0, 2.99, 2) })
        assert.equals("abc", sender:prepare(0, 3, 2))
        assert.is_true(sender:commit(0))
        assert.equals(3, budget:getUsage("bytes"))
        assert.is_true(sender:acknowledge(0))
        assert.equals(0, budget:getUsage("bytes"))
        assert.same({ 1, 1, 0, 0 }, { sender:getStatus() })
    end)

    --- The same retained message backs off after accepted sends, but not after cancellation.
    --- @return nil
    it("composes per-message attempts with capped retransmission backoff", function()
        local rtt = RttEstimator:new({ budget = budget, minimumTimeout = 0.1,
            maximumTimeout = 4, initialTimeout = 1 })
        assert.equals(0, sender:enqueue("a", 0, 20))
        assert.equals(0, sender:getAttempts(0))
        assert.equals("a", sender:prepare(0, 0, rtt:getBackoff(sender:getAttempts(0))))
        assert.is_true(sender:cancel(0))
        assert.equals(0, sender:getAttempts(0))
        assert.equals("a", sender:prepare(0, 0, rtt:getBackoff(sender:getAttempts(0))))
        assert.is_true(sender:commit(0))
        assert.equals(1, sender:getAttempts(0))
        assert.equals("a", sender:prepare(0, 1, rtt:getBackoff(sender:getAttempts(0))))
        assert.is_true(sender:commit(0))
        assert.same({ nil, "reliable_retry_not_due" }, { sender:prepare(0, 2, 1) })
        assert.equals("a", sender:prepare(0, 3, rtt:getBackoff(sender:getAttempts(0))))
        assert.is_true(sender:cancel(0))
        assert.is_true(sender:acknowledge(0))
        assert.same({ nil, "reliable_message_not_retained" }, { sender:getAttempts(0) })
        assert.is_true(rtt:dispose())
    end)

    --- Retry exhaustion and deadlines fence every retained message without discarding it.
    --- @return nil
    it("fails the whole sender when retry or deadline limits expire", function()
        assert.equals(0, sender:enqueue("a", 0, 50))
        assert.equals(1, sender:enqueue("b", 0, 50))
        for attempt = 0, 2 do
            assert.equals("a", sender:prepare(0, attempt, 1))
            assert.is_true(sender:commit(0))
        end
        assert.is_true(sender:checkTimeout(2.99))
        assert.same({ false, "delivery_timeout" }, { sender:checkTimeout(3) })
        assert.same({ false, "reliable_sender_closed" }, { sender:acknowledge(1) })
        assert.equals(2, budget:getUsage("bytes"))
        assert.is_true(sender:fail())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- An unsent message still has an absolute delivery deadline.
    --- @return nil
    it("enforces deadlines even without a transmission", function()
        assert.equals(0, sender:enqueue("x", 4, 5))
        assert.is_true(sender:checkTimeout(4.99))
        assert.same({ false, "delivery_timeout" }, { sender:checkTimeout(5) })
    end)

    --- Invalid input and unavailable payload accounting do not consume message IDs.
    --- @return nil
    it("does not consume IDs on validation or accounting failure", function()
        assert.same({ nil, "invalid_reliable_payload" }, { sender:enqueue({}, 0, 1) })
        assert.same({ nil, "invalid_reliable_deadline" }, { sender:enqueue("a", 0, 0) })
        local external = assert(budget:reserve({ bytes = 12 }).value)
        assert.same({ nil, "reliable_payload_capacity" }, { sender:enqueue("a", 0, 1) })
        assert.is_true(external:release().ok)
        assert.equals(0, sender:enqueue("a", 0, 1))
        assert.same({ nil, "invalid_reliable_timeout" }, { sender:prepare(0, 0, 0) })
        assert.same({ nil, "invalid_reliable_sequence" }, { sender:prepare(-1, 0, 1) })
        assert.same({ false, "invalid_reliable_time" }, { sender:checkTimeout(-1) })
        assert.same({ false, "invalid_reliable_time" }, { sender:checkTimeout(0 / 0) })
    end)

    --- Tiny timeouts must not round back to the current floating-point clock value.
    --- @return nil
    it("rejects a timeout that cannot advance the current clock", function()
        assert.equals(0, sender:enqueue("a", 100, 101))
        assert.same({ nil, "invalid_reliable_timeout" }, { sender:prepare(0, 100, 1e-30) })
    end)

    --- Reservation failures retain the acknowledged or failed payload for retry.
    --- @return nil
    it("retains ownership when acknowledgement or cleanup release fails", function()
        assert.equals(0, sender:enqueue("a", 0, 5))
        assert.equals("a", sender:prepare(0, 0, 1))
        assert.is_true(sender:commit(0))
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_release_failed" }, { sender:acknowledge(0) })
        assert.same({ 0, 1, 1, 1 }, { sender:getStatus() })
        assert.same({ false, "reliable_cleanup_failed" }, { sender:fail() })
        assert.same({ nil, "reliable_sender_closed" }, { sender:getStatus() })
        assert.equals(1, budget:getUsage("bytes"))
        Reservation.release = release
        assert.is_true(sender:fail())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- Constructor rollback returns a fenced owner when releasing its admission fails.
    --- @return nil
    it("preserves failed constructor cleanup for explicit retry", function()
        assert.is_true(sender:dispose())
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(ReliableSender.new, ReliableSender, {
            budget = budget, capacity = 1, maximumBytes = 1, maximumSequence = 1, maximumRetries = 0,
        })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        sender = partial
        assert.same({ nil, "reliable_sender_closed" }, { sender:getStatus() })
        assert.is_true(sender:dispose())
    end)
end)
