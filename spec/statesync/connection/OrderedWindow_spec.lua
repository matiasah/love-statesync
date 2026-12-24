--- Exercises atomic ordered-message staging, retention, transfer and terminal cleanup.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local OrderedWindow = require("statesync.connection.OrderedWindow")

--- Registers bounded ordered receive window tests.
--- @return nil
describe("OrderedWindow", function()
    local budget, window, derive, release

    --- Creates an empty window with bounded payload accounting.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 64, bytes = 8 }) })
        derive, release = LoggerFactory.derive, Reservation.release
        window = OrderedWindow:new({ budget = budget, capacity = 4, maximumBytes = 6, maximumSequence = 255 })
    end)

    --- Fails remaining test-owned traffic and retires all owners.
    --- @return nil
    after_each(function()
        LoggerFactory.derive, Reservation.release = derive, release
        window:fail()
        assert.is_true(window:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Transfers and releases one message only after the consumer admits it.
    --- @param expected integer Expected ordered ID.
    --- @param bytes string Expected complete payload.
    --- @return nil
    local function consume(expected, bytes)
        local id, payload, lease = window:pop()
        assert.equals(expected, id)
        assert.equals(bytes, payload)
        assert.is_true(lease:isActive())
        assert.is_true(lease:release().ok)
    end

    --- Reordering never exposes staged payloads or skips a missing ordered ID.
    --- @return nil
    it("publishes complete packets and delivers reordered messages exactly once", function()
        assert.is_true(window:beginPacket())
        assert.same({ true, "new" }, { window:stage(1, "b") })
        assert.same({ nil, nil, nil, "ordered_window_in_use" }, { window:pop() })
        assert.is_true(window:commitPacket())
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { window:pop() })
        assert.is_true(window:beginPacket())
        assert.same({ true, "duplicate" }, { window:stage(1, "b") })
        assert.same({ false, "conflicting_ordered_message" }, { window:stage(1, "x") })
        assert.same({ false, "ordered_packet_rejected" }, { window:commitPacket() })
        assert.is_true(window:abortPacket())
        assert.is_true(window:beginPacket())
        assert.same({ true, "new" }, { window:stage(0, "a") })
        assert.is_true(window:commitPacket())
        consume(0, "a")
        consume(1, "b")
        assert.is_true(window:beginPacket())
        assert.same({ true, "duplicate" }, { window:stage(0, "a") })
        assert.same({ false, "ordered_window_full" }, { window:stage(6, "g") })
        assert.is_true(window:abortPacket())
        assert.is_true(window:beginPacket())
        assert.same({ true, "new" }, { window:stage(3, "d") })
        assert.same({ true, "new" }, { window:stage(2, "c") })
        assert.is_true(window:commitPacket())
        consume(2, "c")
        consume(3, "d")
        assert.same({ 4, 0, 0, 0 }, { window:getStatus() })
    end)

    --- A later invalid or unadmittable frame cannot publish earlier frames of the packet.
    --- @return nil
    it("rolls back a partially staged packet and preserves accounting", function()
        assert.is_true(window:beginPacket())
        assert.same({ true, "new" }, { window:stage(0, "1234") })
        assert.same({ true, "duplicate" }, { window:stage(0, "1234") })
        assert.same({ false, "ordered_bytes_full" }, { window:stage(1, "567") })
        assert.same({ false, "ordered_packet_rejected" }, { window:stage(2, "") })
        assert.same({ false, "ordered_packet_rejected" }, { window:commitPacket() })
        assert.same({ 0, 0, 4, 1 }, { window:getStatus() })
        assert.same({ false, "ordered_window_in_use" }, { window:dispose() })
        assert.is_true(window:abortPacket())
        assert.same({ 0, 0, 0, 0 }, { window:getStatus() })
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { window:pop() })
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- Transferred reservations continue accounting until their consumer releases them.
    --- @return nil
    it("transfers payload ownership rather than releasing it during delivery", function()
        assert.is_true(window:beginPacket())
        assert.is_true(window:stage(0, "abc"))
        assert.is_true(window:commitPacket())
        local id, payload, lease = window:pop()
        assert.equals(0, id)
        assert.equals("abc", payload)
        assert.equals(3, budget:getUsage("bytes"))
        assert.is_true(window:dispose())
        assert.equals(3, budget:getUsage("bytes"))
        assert.is_true(lease:release().ok)
    end)

    --- Repeated circular slot reuse preserves ordering through profile exhaustion.
    --- @return nil
    it("reuses its ring under reorder and never wraps the ordered sequence", function()
        for base = 0, 252, 4 do
            for offset = 3, 0, -1 do
                assert.is_true(window:beginPacket())
                assert.same({ true, "new" }, { window:stage(base + offset, "x") })
                assert.is_true(window:commitPacket())
                if offset > 0 then
                    assert.same({ nil, nil, nil, "ordered_message_pending" }, { window:pop() })
                end
            end
            for offset = 0, 3 do consume(base + offset, "x") end
        end
        assert.same({ nil, nil, nil, "ordered_sequence_exhausted" }, { window:pop() })
        assert.is_true(window:beginPacket())
        assert.same({ true, "duplicate" }, { window:stage(255, "x") })
        assert.same({ false, "invalid_ordered_sequence" }, { window:stage(256, "x") })
        assert.is_true(window:abortPacket())
    end)

    --- Recent retransmissions remain duplicates; identities beyond the replay horizon are rejected.
    --- @return nil
    it("bounds its delivered-message replay horizon", function()
        for id = 0, 5 do
            assert.is_true(window:beginPacket())
            assert.is_true(window:stage(id, "x"))
            assert.is_true(window:commitPacket())
            consume(id, "x")
        end
        assert.is_true(window:beginPacket())
        assert.same({ true, "duplicate" }, { window:stage(2, "x") })
        assert.same({ false, "ordered_sequence_stale" }, { window:stage(1, "x") })
        assert.same({ false, "ordered_packet_rejected" }, { window:commitPacket() })
        assert.is_true(window:abortPacket())
    end)

    --- A failed rollback remains fenced and retains ownership for explicit retry.
    --- @return nil
    it("retains staged payloads when rollback fails", function()
        assert.is_true(window:beginPacket())
        assert.is_true(window:stage(0, "a"))
        Reservation.release = function() return true end
        assert.same({ false, "ordered_rollback_failed" }, { window:abortPacket() })
        assert.same({ false, "ordered_window_in_use" }, { window:commitPacket() })
        assert.same({ false, "ordered_window_in_use" }, { window:stage(1, "b") })
        assert.equals(1, budget:getUsage("bytes"))
        Reservation.release = release
        assert.is_true(window:abortPacket())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- Missing or retired accounting scopes cannot create a usable receive window.
    --- @return nil
    it("requires a live items-and-bytes budget", function()
        local incomplete = Budget:new({ limits = Limits:new({ items = 64 }) })
        assert.has_error(function()
            OrderedWindow:new({ budget = incomplete, capacity = 1, maximumBytes = 1, maximumSequence = 1 })
        end, "ordered_window_budget_requires_items_and_bytes")
        assert.is_true(incomplete:dispose().ok)
        assert.has_error(function()
            OrderedWindow:new({ budget = incomplete, capacity = 1, maximumBytes = 1, maximumSequence = 1 })
        end, "invalid_ordered_window_budget")
    end)

    --- Fragment metadata is not charged to legacy unfragmented windows.
    --- @return nil
    it("preserves the original budget when fragmentation is disabled", function()
        local small = Budget:new({ limits = Limits:new({ items = 9, bytes = 1 }) })
        local legacy = OrderedWindow:new({ budget = small, capacity = 1, maximumBytes = 1, maximumSequence = 1 })
        assert.equals(8, small:getUsage("items"))
        assert.is_true(legacy:beginPacket())
        assert.is_true(legacy:stage(0, "x"))
        assert.is_true(legacy:commitPacket())
        local _, _, lease = legacy:pop()
        assert.is_true(lease:release().ok)
        assert.is_true(legacy:dispose())
        assert.is_true(small:dispose().ok)
    end)

    --- Terminal failure discards retained messages only after the owner has failed the connection.
    --- @return nil
    it("fences terminal failure and retries cleanup of gapped messages", function()
        assert.is_true(window:beginPacket())
        assert.is_true(window:stage(1, "b"))
        assert.is_true(window:commitPacket())
        assert.is_true(window:beginPacket())
        assert.is_true(window:stage(2, "c"))
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "ordered_cleanup_failed" }, { window:fail() })
        assert.same({ nil, "ordered_window_closed" }, { window:getStatus() })
        assert.same({ nil, nil, nil, "ordered_window_closed" }, { window:pop() })
        assert.equals(2, budget:getUsage("bytes"))
        Reservation.release = release
        assert.is_true(window:fail())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- Invalid domains and unavailable byte reservations do not consume ordered IDs.
    --- @return nil
    it("rejects invalid domains and budget exhaustion without partial admission", function()
        for _, invalid in ipairs({ -1, 0.5, 256, math.huge, 0 / 0, "0", {} }) do
            assert.is_true(window:beginPacket())
            assert.same({ false, "invalid_ordered_sequence" }, { window:stage(invalid, "") })
            assert.is_true(window:abortPacket())
        end
        assert.is_true(window:beginPacket())
        assert.same({ false, "invalid_ordered_payload" }, { window:stage(0, {}) })
        assert.is_true(window:abortPacket())
        assert.is_true(window:beginPacket())
        local external = assert(budget:reserve({ bytes = 8 }).value)
        assert.same({ false, "ordered_payload_capacity" }, { window:stage(0, "a") })
        assert.is_true(external:release().ok)
        assert.is_true(window:abortPacket())
        assert.is_true(window:beginPacket())
        assert.same({ true, "new" }, { window:stage(0, "") })
        assert.is_true(window:commitPacket())
        consume(0, "")
    end)

    --- Failed constructor cleanup keeps the fenced owner and reservation available for retry.
    --- @return nil
    it("preserves failed constructor retirement for explicit retry", function()
        assert.is_true(window:dispose())
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(OrderedWindow.new, OrderedWindow,
            { budget = budget, capacity = 1, maximumBytes = 1, maximumSequence = 1 })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        window = partial
        assert.same({ nil, "ordered_window_closed" }, { window:getStatus() })
        assert.is_true(window:dispose())
    end)
end)
