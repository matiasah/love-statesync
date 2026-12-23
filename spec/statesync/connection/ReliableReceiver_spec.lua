--- Exercises atomic reliable-unordered staging, deduplication and delivery.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local LoggerFactory = require("statesync.core.LoggerFactory")
local ReliableReceiver = require("statesync.connection.ReliableReceiver")

--- Registers bounded reliable-unordered receiver tests.
--- @return nil
describe("ReliableReceiver", function()
    local budget, receiver, release, derive

    --- Creates an empty four-ID receiver.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 64, bytes = 8 }) })
        release, derive = Reservation.release, LoggerFactory.derive
        receiver = ReliableReceiver:new({ budget = budget, capacity = 4, maximumBytes = 6, maximumSequence = 15 })
    end)

    --- Fails remaining traffic and releases all test-owned accounting.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive = release, derive
        receiver:fail()
        assert.is_true(receiver:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Transfers and releases one message to an admitted test consumer.
    --- @param expected integer Expected message ID.
    --- @param bytes string Expected complete payload.
    --- @return nil
    local function consume(expected, bytes)
        local id, payload, lease = receiver:pop()
        assert.equals(expected, id)
        assert.equals(bytes, payload)
        assert.is_true(lease:release().ok)
    end

    --- Reliable-unordered delivery does not wait for missing lower IDs.
    --- @return nil
    it("delivers ahead of gaps while suppressing later duplicates", function()
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "new" }, { receiver:stage(2, "c") })
        assert.same({ nil, nil, nil, "reliable_receiver_in_use" }, { receiver:pop() })
        assert.is_true(receiver:commitPacket())
        consume(2, "c")
        assert.same({ 0, 0, 0, 0 }, { receiver:getStatus() })
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "duplicate" }, { receiver:stage(2, "d") })
        assert.same({ true, "new" }, { receiver:stage(0, "a") })
        assert.is_true(receiver:commitPacket())
        consume(0, "a")
        assert.same({ 1, 0, 0, 0 }, { receiver:getStatus() })
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "new" }, { receiver:stage(1, "b") })
        assert.is_true(receiver:commitPacket())
        consume(1, "b")
        assert.same({ 3, 0, 0, 0 }, { receiver:getStatus() })
    end)

    --- Capacity failures reject an entire packet without changing deduplication state.
    --- @return nil
    it("rolls back invalid or over-capacity packets", function()
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "new" }, { receiver:stage(0, "1234") })
        assert.same({ true, "duplicate" }, { receiver:stage(0, "1234") })
        assert.same({ false, "conflicting_reliable_message" }, { receiver:stage(0, "x") })
        assert.same({ false, "reliable_packet_rejected" }, { receiver:commitPacket() })
        assert.is_true(receiver:abortPacket())
        assert.same({ 0, 0, 0, 0 }, { receiver:getStatus() })
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(1, "1234"))
        assert.same({ false, "reliable_bytes_full" }, { receiver:stage(2, "567") })
        assert.is_true(receiver:abortPacket())
        assert.is_true(receiver:beginPacket())
        assert.same({ false, "reliable_window_full" }, { receiver:stage(4, "") })
        assert.is_true(receiver:abortPacket())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- An acknowledged message remains queued even if the deduplication floor advances.
    --- @return nil
    it("bounds delivery storage independently of the deduplication horizon", function()
        assert.is_true(receiver:beginPacket())
        for id = 0, 3 do assert.same({ true, "new" }, { receiver:stage(id, "") }) end
        assert.is_true(receiver:commitPacket())
        assert.same({ 4, 4, 0, 0 }, { receiver:getStatus() })
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "duplicate" }, { receiver:stage(2, "") })
        assert.same({ false, "reliable_delivery_full" }, { receiver:stage(4, "") })
        assert.is_true(receiver:abortPacket())
        consume(0, "")
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "new" }, { receiver:stage(4, "") })
        assert.is_true(receiver:commitPacket())
        for id = 1, 4 do consume(id, "") end
    end)

    --- Repeated circular reuse preserves exactly-once acceptance through profile exhaustion.
    --- @return nil
    it("reuses its ring across reordered batches without wrapping IDs", function()
        for base = 0, 12, 4 do
            for offset = 3, 0, -1 do
                assert.is_true(receiver:beginPacket())
                assert.same({ true, "new" }, { receiver:stage(base + offset, "x") })
                assert.is_true(receiver:commitPacket())
                consume(base + offset, "x")
            end
        end
        assert.same({ 16, 0, 0, 0 }, { receiver:getStatus() })
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "duplicate" }, { receiver:stage(15, "x") })
        assert.same({ false, "invalid_reliable_sequence" }, { receiver:stage(16, "x") })
        assert.is_true(receiver:abortPacket())
    end)

    --- Older IDs outside the fixed replay horizon cannot be admitted as new frames.
    --- @return nil
    it("bounds the accepted-message replay horizon", function()
        for id = 0, 5 do
            assert.is_true(receiver:beginPacket())
            assert.is_true(receiver:stage(id, "x"))
            assert.is_true(receiver:commitPacket())
            consume(id, "x")
        end
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "duplicate" }, { receiver:stage(2, "x") })
        assert.same({ false, "reliable_sequence_stale" }, { receiver:stage(1, "x") })
        assert.same({ false, "reliable_packet_rejected" }, { receiver:commitPacket() })
        assert.is_true(receiver:abortPacket())
    end)

    --- Transferred reservations remain charged to the admitted consumer.
    --- @return nil
    it("transfers rather than releases delivered payload ownership", function()
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(0, "abc"))
        assert.is_true(receiver:commitPacket())
        local id, payload, lease = receiver:pop()
        assert.equals(0, id)
        assert.equals("abc", payload)
        assert.equals(3, budget:getUsage("bytes"))
        assert.is_true(receiver:dispose())
        assert.is_true(lease:release().ok)
    end)

    --- Failed rollback and terminal cleanup retain reservations and fence use.
    --- @return nil
    it("retries rollback and terminal release failures without losing ownership", function()
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(1, "a"))
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_rollback_failed" }, { receiver:abortPacket() })
        assert.same({ false, "reliable_receiver_in_use" }, { receiver:commitPacket() })
        Reservation.release = release
        assert.is_true(receiver:abortPacket())
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(1, "a"))
        assert.is_true(receiver:commitPacket())
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_cleanup_failed" }, { receiver:fail() })
        assert.same({ nil, "reliable_receiver_closed" }, { receiver:getStatus() })
        assert.equals(1, budget:getUsage("bytes"))
        Reservation.release = release
        assert.is_true(receiver:fail())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- Constructor cleanup failures retain the fenced owner for retry.
    --- @return nil
    it("preserves failed constructor retirement for explicit retry", function()
        assert.is_true(receiver:dispose())
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(ReliableReceiver.new, ReliableReceiver, {
            budget = budget, capacity = 1, maximumBytes = 1, maximumSequence = 1,
        })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        receiver = partial
        assert.same({ nil, "reliable_receiver_closed" }, { receiver:getStatus() })
        assert.is_true(receiver:dispose())
    end)
end)
