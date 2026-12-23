--- Exercises transactional unreliable-sequenced stream filtering.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local SequencedWindow = require("statesync.connection.SequencedWindow")

--- Registers sequence-window lifecycle tests.
--- @return nil
describe("SequencedWindow", function()
    local budget, window, release, derive

    --- Creates an empty sequence window.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4 }) })
        release, derive = Reservation.release, LoggerFactory.derive
        window = SequencedWindow:new({ budget = budget, maximumSequence = 255 })
    end)

    --- Retires all test-owned accounting.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive = release, derive
        window:abortPacket()
        assert.is_true(window:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Out-of-order frames never regress the accepted sequence.
    --- @return nil
    it("filters stale IDs across and within committed packets", function()
        assert.is_nil(window:getHighest())
        assert.is_true(window:beginPacket())
        assert.same({ true, "new" }, { window:stage(10) })
        assert.same({ true, "stale" }, { window:stage(9) })
        assert.same({ true, "stale" }, { window:stage(10) })
        assert.same({ true, "new" }, { window:stage(12) })
        assert.is_nil(window:getHighest())
        assert.is_true(window:commitPacket())
        assert.equals(12, window:getHighest())
        assert.is_true(window:beginPacket())
        assert.same({ true, "stale" }, { window:stage(11) })
        assert.same({ true, "stale" }, { window:stage(12) })
        assert.same({ true, "new" }, { window:stage(255) })
        assert.is_true(window:commitPacket())
        assert.equals(255, window:getHighest())
    end)

    --- A later invalid frame cannot advance the accepted sequence.
    --- @return nil
    it("rolls back a rejected packet without advancing its stream", function()
        assert.is_true(window:beginPacket())
        assert.same({ true, "new" }, { window:stage(1) })
        assert.same({ false, "invalid_sequenced_sequence" }, { window:stage(256) })
        assert.same({ false, "sequenced_packet_rejected" }, { window:stage(2) })
        assert.same({ false, "sequenced_packet_rejected" }, { window:commitPacket() })
        assert.same({ false, "sequenced_window_in_use" }, { window:dispose() })
        assert.is_true(window:abortPacket())
        assert.is_nil(window:getHighest())
        assert.is_true(window:beginPacket())
        assert.same({ true, "new" }, { window:stage(1) })
        assert.is_true(window:commitPacket())
        assert.equals(1, window:getHighest())
    end)

    --- All numeric edge cases are rejected without advancing the committed ID.
    --- @return nil
    it("rejects malformed or out-of-profile sequences", function()
        for _, invalid in ipairs({ -1, 0.5, 256, math.huge, 0 / 0, "0", {} }) do
            assert.is_true(window:beginPacket())
            assert.same({ false, "invalid_sequenced_sequence" }, { window:stage(invalid) })
            assert.is_true(window:abortPacket())
        end
        assert.is_nil(window:getHighest())
    end)

    --- Initialization cleanup failures retain the fenced owner for retry.
    --- @return nil
    it("preserves failed constructor retirement for explicit retry", function()
        assert.is_true(window:dispose())
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(SequencedWindow.new, SequencedWindow, {
            budget = budget, maximumSequence = 1,
        })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        window = partial
        assert.same({ nil, "sequenced_window_closed" }, { window:getHighest() })
        assert.is_true(window:dispose())
    end)
end)
