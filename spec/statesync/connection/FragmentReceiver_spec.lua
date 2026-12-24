--- Exercises atomic fragment retention, complete-output admission and cleanup.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")

--- Registers bounded fragment-reassembly ownership tests.
--- @return nil
describe("FragmentReceiver", function()
    local budget, receiver, release, derive

    --- Creates an empty three-fragment receiver.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 16 }) })
        release, derive = Reservation.release, LoggerFactory.derive
        receiver = FragmentReceiver:new({ budget = budget, totalBytes = 7, fragmentBytes = 3,
            maximumFragments = 3, now = 0, deadline = 10 })
    end)

    --- Retires all test-owned resources.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive = release, derive
        receiver:fail()
        assert.is_true(receiver:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Out-of-order fragments form exact output only after final admission.
    --- @return nil
    it("retains out-of-order fragments and transfers the complete parent", function()
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "new" }, { receiver:stage(1, "def") })
        assert.same({ false, "fragment_block_incomplete" }, { receiver:prepareCompletion() })
        assert.is_true(receiver:commitPacket())
        assert.same({ nil, nil, "fragment_block_incomplete" }, { receiver:take() })
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "duplicate" }, { receiver:stage(1, "def") })
        assert.same({ true, "new" }, { receiver:stage(2, "g") })
        assert.same({ true, "new" }, { receiver:stage(0, "abc") })
        assert.same({ false, "fragment_output_not_ready" }, { receiver:commitPacket() })
        assert.same({ nil, "fragment_output_not_ready" }, { receiver:peekCompletion() })
        assert.is_true(receiver:prepareCompletion())
        assert.equals("abcdefg", receiver:peekCompletion())
        assert.equals(14, budget:getUsage("bytes"))
        assert.is_true(receiver:commitPacket())
        assert.same({ nil, "fragment_packet_not_started" }, { receiver:peekCompletion() })
        assert.same({ 3, 3, 7, 0, true }, { receiver:getStatus() })
        assert.is_true(receiver:beginPacket())
        assert.same({ true, "duplicate" }, { receiver:stage(2, "g") })
        assert.is_true(receiver:commitPacket())
        local payload, lease = receiver:take()
        assert.equals("abcdefg", payload)
        assert.equals(7, budget:getUsage("bytes"))
        assert.is_true(receiver:dispose())
        assert.equals(7, budget:getUsage("bytes"))
        assert.is_true(lease:release().ok)
    end)

    --- Aborting a final packet does not discard an earlier acknowledged fragment.
    --- @return nil
    it("rolls back assembled output while preserving previously admitted fragments", function()
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(0, "abc"))
        assert.is_true(receiver:commitPacket())
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(1, "def"))
        assert.is_true(receiver:stage(2, "g"))
        assert.is_true(receiver:prepareCompletion())
        assert.equals(14, budget:getUsage("bytes"))
        assert.is_true(receiver:abortPacket())
        assert.same({ nil, "fragment_packet_not_started" }, { receiver:peekCompletion() })
        assert.same({ 1, 3, 3, 0, false }, { receiver:getStatus() })
        assert.equals(3, budget:getUsage("bytes"))
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(1, "def"))
        assert.is_true(receiver:stage(2, "g"))
        assert.is_true(receiver:prepareCompletion())
        assert.is_true(receiver:commitPacket())
        local payload, lease = receiver:take()
        assert.equals("abcdefg", payload)
        assert.is_true(lease:release().ok)
    end)

    --- Framing a validated body retains the complete frame and its reservation.
    --- @return nil
    it("prefixes assembled output before committing the final packet", function()
        local scope = Budget:new({ limits = Limits:new({ items = 128, bytes = 32 }) })
        local block = FragmentReceiver:new({ budget = scope, totalBytes = 7, fragmentBytes = 3,
            maximumFragments = 3, now = 0, deadline = 10 })
        assert.is_true(block:beginPacket())
        assert.is_true(block:stage(0, "abc"))
        assert.is_true(block:stage(1, "def"))
        assert.is_true(block:stage(2, "g"))
        assert.is_true(block:prepareCompletion())
        assert.is_true(block:prefixCompletion("H:"))
        assert.equals("H:abcdefg", block:peekCompletion())
        assert.equals(16, scope:getUsage("bytes"))
        assert.same({ false, "fragment_output_not_ready" }, { block:prefixCompletion("H:") })
        assert.is_true(block:commitPacket())
        local payload, lease = block:take()
        assert.equals("H:abcdefg", payload)
        assert.equals(9, scope:getUsage("bytes"))
        assert.is_true(lease:release().ok)
        assert.is_true(block:dispose())
        assert.is_true(scope:dispose().ok)
    end)

    --- Failed replacement cleanup preserves both reservations for an explicit abort retry.
    --- @return nil
    it("retries cleanup when replacing assembled output fails", function()
        local scope = Budget:new({ limits = Limits:new({ items = 128, bytes = 32 }) })
        local block = FragmentReceiver:new({ budget = scope, totalBytes = 7, fragmentBytes = 3,
            maximumFragments = 3, now = 0, deadline = 10 })
        assert.is_true(block:beginPacket())
        assert.is_true(block:stage(0, "abc"))
        assert.is_true(block:stage(1, "def"))
        assert.is_true(block:stage(2, "g"))
        assert.is_true(block:prepareCompletion())
        local oldLease = block._outputReservation
        Reservation.release = function(lease)
            if lease == oldLease then error("injected_release_failure") end
            return release(lease)
        end
        assert.same({ false, "fragment_cleanup_failed" }, { block:prefixCompletion("H:") })
        assert.equals(23, scope:getUsage("bytes"))
        assert.same({ false, "fragment_rollback_failed" }, { block:abortPacket() })
        assert.equals(14, scope:getUsage("bytes"))
        Reservation.release = release
        assert.is_true(block:abortPacket())
        assert.equals(0, scope:getUsage("bytes"))
        assert.is_true(block:dispose())
        assert.is_true(scope:dispose().ok)
    end)

    --- Framing must reserve its complete replacement before it can commit.
    --- @return nil
    it("rejects a final packet when framed output capacity is unavailable", function()
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(0, "abc"))
        assert.is_true(receiver:stage(1, "def"))
        assert.is_true(receiver:stage(2, "g"))
        assert.is_true(receiver:prepareCompletion())
        assert.same({ false, "fragment_output_capacity" }, { receiver:prefixCompletion("H:") })
        assert.same({ false, "fragment_packet_rejected" }, { receiver:commitPacket() })
        assert.is_true(receiver:abortPacket())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- The final packet cannot commit until output capacity is separately reserved.
    --- @return nil
    it("backpressures completion without acknowledging a partial output", function()
        local external = assert(budget:reserve({ bytes = 3 }).value)
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(0, "abc"))
        assert.is_true(receiver:stage(1, "def"))
        assert.is_true(receiver:stage(2, "g"))
        assert.same({ false, "fragment_output_capacity" }, { receiver:prepareCompletion() })
        assert.same({ false, "fragment_output_not_ready" }, { receiver:commitPacket() })
        assert.is_true(external:release().ok)
        assert.is_true(receiver:prepareCompletion())
        assert.is_true(receiver:commitPacket())
        local payload, lease = receiver:take()
        assert.equals("abcdefg", payload)
        assert.is_true(lease:release().ok)
    end)

    --- Duplicate conflicts and geometry errors reject the complete packet.
    --- @return nil
    it("rejects conflicting and malformed fragments transactionally", function()
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(0, "abc"))
        assert.same({ false, "conflicting_fragment" }, { receiver:stage(0, "xyz") })
        assert.same({ false, "fragment_packet_rejected" }, { receiver:commitPacket() })
        assert.is_true(receiver:abortPacket())
        assert.is_true(receiver:beginPacket())
        assert.same({ false, "invalid_fragment_payload" }, { receiver:stage(2, "xy") })
        assert.is_true(receiver:abortPacket())
        assert.is_true(receiver:beginPacket())
        assert.same({ false, "invalid_fragment_index" }, { receiver:stage(3, "") })
        assert.is_true(receiver:abortPacket())
        assert.same({ 0, 3, 0, 0, false }, { receiver:getStatus() })
    end)

    --- Failed fragment cleanup retains complete output and accounting for retry.
    --- @return nil
    it("retries cleanup before transferring completed output", function()
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(0, "abc"))
        assert.is_true(receiver:stage(1, "def"))
        assert.is_true(receiver:stage(2, "g"))
        assert.is_true(receiver:prepareCompletion())
        assert.is_true(receiver:commitPacket())
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ nil, nil, "fragment_cleanup_failed" }, { receiver:take() })
        assert.same({ false, "fragment_receiver_in_use" }, { receiver:beginPacket() })
        assert.equals(14, budget:getUsage("bytes"))
        Reservation.release = release
        local payload, lease = receiver:take()
        assert.equals("abcdefg", payload)
        assert.is_true(lease:release().ok)
    end)

    --- Expiry fences retained fragments before any terminal cleanup.
    --- @return nil
    it("fails an incomplete block at its deadline without silently evicting bytes", function()
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(1, "def"))
        assert.is_true(receiver:commitPacket())
        assert.is_true(receiver:checkTimeout(9.9))
        assert.same({ false, "delivery_timeout" }, { receiver:checkTimeout(10) })
        assert.equals(3, budget:getUsage("bytes"))
        assert.same({ nil, "fragment_receiver_closed" }, { receiver:getStatus() })
        assert.is_true(receiver:fail())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- The documented maximum block and 1,024 fragments fit when the budget admits every lease.
    --- @return nil
    it("assembles the full 256-KiB block at the 1024-fragment limit", function()
        local scope = Budget:new({
            limits = Limits:new({ items = 8192, bytes = 524288 }), maximumReservations = 2048,
        })
        local large = FragmentReceiver:new({ budget = scope, totalBytes = 262144, fragmentBytes = 256,
            maximumFragments = 1024, now = 0, deadline = 10 })
        local fragment = string.rep("x", 256)
        assert.is_true(large:beginPacket())
        for index = 0, 1023 do assert.same({ true, "new" }, { large:stage(index, fragment) }) end
        assert.is_true(large:prepareCompletion())
        assert.equals(524288, scope:getUsage("bytes"))
        assert.is_true(large:commitPacket())
        local payload, lease = large:take()
        assert.equals(262144, #payload)
        assert.equals(string.rep("x", 262144), payload)
        assert.is_true(lease:release().ok)
        assert.is_true(large:dispose())
        assert.is_true(scope:dispose().ok)
    end)

    --- Constructor cleanup failures retain the fenced owner for retry.
    --- @return nil
    it("preserves failed constructor retirement for explicit retry", function()
        assert.is_true(receiver:dispose())
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(FragmentReceiver.new, FragmentReceiver, {
            budget = budget, totalBytes = 1, fragmentBytes = 1, maximumFragments = 1, now = 0, deadline = 1,
        })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        receiver = partial
        assert.same({ nil, "fragment_receiver_closed" }, { receiver:getStatus() })
        assert.is_true(receiver:dispose())
    end)
end)
