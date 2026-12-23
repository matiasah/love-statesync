--- Tests bounded receive-side acknowledgement tracking independently of a connection runtime.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local AckWindow = require("statesync.connection.AckWindow")

--- Registers receive-window admission and bitmap tests.
--- @return nil
describe("AckWindow", function()
    local budget, window

    --- Creates an owned acknowledgement window and its accounting parent.
    --- @param width integer? Bitmap bits; defaults to eight.
    --- @return nil
    local function create(width)
        budget = Budget:new({ limits = Limits:new({ items = 130 }) })
        window = AckWindow:new({ budget = budget, width = width or 8, maximum = 100000 })
    end

    --- Releases the window and checks its accounting.
    --- @return nil
    after_each(function()
        if window then window:dispose() end
        if budget then
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end
        window, budget = nil, nil
    end)

    --- A missing acknowledgement is distinct from acknowledgement of packet zero.
    --- @return nil
    it("represents the empty state, gaps, reordering and duplicates", function()
        create()
        local valid, ack = window:getAck()
        assert.is_false(valid)
        assert.equals(0, ack)
        assert.equals(0, window:getByte(0))
        assert.same({ true, "new" }, { window:record(0) })
        assert.same({ true, "new" }, { window:record(3) })
        assert.same({ true, "new" }, { window:record(1) })
        assert.same({ true, "duplicate" }, { window:record(1) })
        valid, ack = window:getAck()
        assert.is_true(valid)
        assert.equals(3, ack)
        assert.equals(6, window:getByte(0))
    end)

    --- Sequence admission can be checked before publishing staged packet contents.
    --- @return nil
    it("classifies new, duplicate and stale packets without changing acknowledgements", function()
        create()
        assert.same({ true, "new" }, { window:classify(5) })
        assert.same({ true, "new" }, { window:classify(5) })
        assert.same({ false, 0 }, { window:getAck() })
        assert.is_true(window:record(5))
        assert.same({ true, "duplicate" }, { window:classify(5) })
        assert.same({ true, "new" }, { window:classify(3) })
        assert.same({ true, 5 }, { window:getAck() })
        assert.equals(0, window:getByte(0))
        assert.is_true(window:record(14))
        assert.same({ false, "packet_out_of_window" }, { window:classify(5) })
        assert.same({ false, "invalid_packet_sequence" }, { window:classify(-1) })
    end)

    --- Evicted packets must not overwrite live slots or reappear after large jumps.
    --- @return nil
    it("rejects stale packets and clears old identities across ring reuse", function()
        create()
        assert.is_true(window:record(1))
        assert.is_true(window:record(9))
        assert.equals(128, window:getByte(0))
        assert.same({ false, "packet_out_of_window" }, { window:record(0) })
        assert.is_true(window:record(19))
        assert.equals(0, window:getByte(0))
        assert.same({ false, "packet_out_of_window" }, { window:record(9) })
        assert.equals(0, window:getByte(0))
    end)

    --- All profile bits, including a partial final byte, map to the specified packet distances.
    --- @return nil
    it("encodes up to 128 bits and zeros unused high bits", function()
        create(127)
        assert.is_true(window:record(0))
        assert.is_true(window:record(8))
        assert.is_true(window:record(126))
        assert.is_true(window:record(127))
        assert.equals(1, window:getByte(0))
        assert.equals(64, window:getByte(14))
        assert.equals(64, window:getByte(15))
        assert.same({ nil, "invalid_ack_byte_index" }, { window:getByte(16) })
    end)

    --- Sequence identities remain exact at the maximum supported 48-bit profile value.
    --- @return nil
    it("tracks the upper end of a non-wrapping 48-bit namespace", function()
        budget = Budget:new({ limits = Limits:new({ items = 130 }) })
        local maximum = 281474976710655
        window = AckWindow:new({ budget = budget, width = 128, maximum = maximum })
        assert.is_true(window:record(maximum - 128))
        assert.is_true(window:record(maximum))
        assert.same({ true, maximum }, { window:getAck() })
        assert.equals(128, window:getByte(15))
        assert.same({ false, "invalid_packet_sequence" }, { window:record(maximum + 1) })
        assert.same({ false, "packet_out_of_window" }, { window:record(maximum - 129) })
        assert.equals(128, window:getByte(15))
    end)

    --- Untrusted numeric values cannot change state or wrap a sequence namespace.
    --- @return nil
    it("rejects malformed or out-of-range values without mutating the window", function()
        create()
        assert.is_true(window:record(7))
        for _, invalid in ipairs({ -1, 0.5, 100001, math.huge, 0 / 0, "1", false, {} }) do
            assert.same({ false, "invalid_packet_sequence" }, { window:record(invalid) })
        end
        for _, invalid in ipairs({ -1, 0.5, 1, math.huge, 0 / 0, "0", false, {} }) do
            assert.same({ nil, "invalid_ack_byte_index" }, { window:getByte(invalid) })
        end
        assert.same({ true, 7 }, { window:getAck() })
        assert.equals(0, window:getByte(0))
        window:dispose()
        assert.same({ false, "ack_window_closed" }, { window:record(8) })
        assert.same({ nil, "ack_window_closed" }, { window:getAck() })
    end)

    --- A separate set-based oracle exercises wraparound, skips and reordering at several widths.
    --- @return nil
    it("matches admitted packet sets over repeated circular reuse", function()
        for _, width in ipairs({ 8, 31, 128 }) do
            create(width)
            local admitted, highest = {}, nil
            for step = 1, 400 do
                local sequence = math.max(0, step * 2 - (step * 37 % (width + 12)))
                local expected = not highest or sequence >= highest - width
                local accepted = window:record(sequence)
                assert.equals(expected, accepted)
                if expected then
                    admitted[sequence] = true
                    if not highest or sequence > highest then highest = sequence end
                end
                local valid, ack = window:getAck()
                assert.is_true(valid)
                assert.equals(highest, ack)
                for byte = 0, math.ceil(width / 8) - 1 do
                    local expectedByte = 0
                    for bit = 0, 7 do
                        local offset = byte * 8 + bit
                        if offset < width and admitted[highest - 1 - offset] then
                            expectedByte = expectedByte + 2 ^ bit
                        end
                    end
                    assert.equals(expectedByte, window:getByte(byte))
                end
            end
            window:dispose()
            assert.is_true(budget:dispose().ok)
            window, budget = nil, nil
        end
    end)

    --- Configuration and resource failures occur before publishing a window.
    --- @return nil
    it("bounds its profile and accounts for the complete fixed window", function()
        budget = Budget:new({ limits = Limits:new({ items = 10 }) })
        assert.has_error(function() AckWindow:new({ budget = budget, width = 9, maximum = 100 }) end,
            "ack_window_capacity_unavailable")
        for _, width in ipairs({ 0, 7, 129, 8.5, math.huge, 0 / 0, "8" }) do
            assert.has_error(function() AckWindow:new({ budget = budget, width = width, maximum = 100 }) end,
                "invalid_ack_window_width")
        end
        assert.equals(0, budget:getActiveReservations())
        window = AckWindow:new({ budget = budget, width = 8, maximum = 100 })
        assert.equals(10, budget:getUsage("items"))
    end)
end)
