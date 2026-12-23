--- Proves local non-reuse, atomic range exhaustion and constant-size sequence ownership.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Sequence = require("statesync.core.Sequence")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Registers exact boundary and lifetime cases without creating a packet protocol.
--- @return nil
describe("Sequence", function()
    local budget, sequences

    --- Creates and tracks one finite local counter.
    --- @param first integer? Initial value; defaults to zero.
    --- @param maximum integer? Inclusive maximum; defaults to the full 48-bit namespace.
    --- @return SyncSequence sequence Open independently logged owner.
    local function create(first, maximum)
        local sequence = Sequence:new({ budget = budget, first = first, maximum = maximum })
        sequences[#sequences + 1] = sequence
        return sequence
    end

    --- Provides finite cold counter slots.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 2 }) })
        sequences = {}
    end)

    --- Reclaims only fixture-owned objects and verifies all slots were released.
    --- @return nil
    after_each(function()
        for _, sequence in ipairs(sequences) do sequence:dispose() end
        assert.is_true(budget:dispose().ok)
    end)

    --- Distinguishes counts from maximum zero-based identifiers and never partially issues ranges.
    --- @return nil
    it("allocates single/range values once and preserves the remaining tail on failed admission", function()
        local sequence = create(0, 4)
        assert.equals(5, sequence:getRemaining())
        assert.equals(0, sequence:peek())
        assert.equals(0, sequence:take())
        local first, last = sequence:takeRange(2)
        assert.equals(1, first)
        assert.equals(2, last)
        local reason
        first, last, reason = sequence:takeRange(3)
        assert.is_nil(first)
        assert.is_nil(last)
        assert.equals("sequence_range_unavailable", reason)
        assert.equals(3, sequence:peek())
        assert.equals(2, sequence:getRemaining())
        first, last = sequence:takeRange(2)
        assert.equals(3, first)
        assert.equals(4, last)
        assert.equals(0, sequence:getRemaining())
        local value
        value, reason = sequence:take()
        assert.is_nil(value)
        assert.equals("sequence_exhausted", reason)
        value, reason = sequence:peek()
        assert.is_nil(value)
        assert.equals("sequence_exhausted", reason)
    end)

    --- Includes the complete 2^48-value count without an inexact maximum-plus-one operation.
    --- @return nil
    it("handles full-domain and last-value boundaries without wrapping", function()
        local sequence = create()
        assert.equals(281474976710656, sequence:getRemaining())
        local first, last = sequence:takeRange(281474976710656)
        assert.equals(0, first)
        assert.equals(281474976710655, last)
        assert.equals(0, sequence:getRemaining())
        assert.is_nil(sequence:take())
        local tail = create(281474976710654, 281474976710655)
        assert.equals(281474976710654, tail:take())
        assert.equals(281474976710655, tail:take())
        assert.is_nil(tail:take())
    end)

    --- Rejected values do not format/coerce input or consume identifiers.
    --- @return nil
    it("rejects malformed ranges without changing state", function()
        local sequence = create(7, 9)
        for _, count in ipairs({ 0, -1, 0.5, 281474976710657, math.huge, 0 / 0, "1", false, {} }) do
            local first, last, reason = sequence:takeRange(count)
            assert.is_nil(first)
            assert.is_nil(last)
            assert.equals("invalid_sequence_count", reason)
            assert.equals(7, sequence:peek())
            assert.equals(3, sequence:getRemaining())
        end
    end)

    --- Demonstrates that retirement releases accounting but never reopens this namespace.
    --- @return nil
    it("reserves one cold slot and stays closed after explicit idempotent disposal", function()
        local sequence = create(0, 0)
        local other = create(0, 0)
        assert.is_not.equal(sequence.logger, other.logger)
        assert.equals(2, budget:getUsage("items"))
        --- Attempts one more owner than the finite counter-slot capacity permits.
        --- @return nil
        assert.has_error(function() create() end, "sequence_capacity_unavailable")
        sequence:dispose()
        sequence:dispose()
        assert.equals(1, budget:getUsage("items"))
        local value, reason = sequence:take()
        assert.is_nil(value)
        assert.equals("sequence_closed", reason)
        value, reason = sequence:getRemaining()
        assert.is_nil(value)
        assert.equals("sequence_closed", reason)
        value, reason = sequence:peek()
        assert.is_nil(value)
        assert.equals("sequence_closed", reason)
        assert.equals(0, other:take())
    end)

    --- Construction errors occur before counter-slot admission.
    --- @return nil
    it("rejects invalid starts and maxima without reserving state", function()
        for _, first in ipairs({ -1, 2, 0.5, math.huge, 0 / 0, "0", false, {} }) do
            --- Attempts an invalid initial value under a one-value upper boundary.
            --- @return nil
            assert.has_error(function() create(first, 1) end, "invalid_sequence_first")
            assert.equals(0, budget:getActiveReservations())
        end
        for _, maximum in ipairs({ -1, 281474976710656, 0.5, math.huge, 0 / 0, "1", false, {} }) do
            --- Attempts an invalid inclusive maximum before deriving a logger.
            --- @return nil
            assert.has_error(function() create(0, maximum) end, "invalid_sequence_maximum")
            assert.equals(0, budget:getActiveReservations())
        end
    end)

    --- Includes actual owner/range dispatch without allocating a token per identifier.
    --- @return nil
    it("keeps 10000 warmed range allocations below 4 KiB Lua heap", function()
        local sequence = create()
        --- Issues disjoint fixed-size ranges and checks their actual progression.
        --- @param count integer Fixed range-admission iterations.
        --- @return nil
        local function take(count)
            for _ = 1, count do
                local expected = sequence:peek()
                local first, last, reason = sequence:takeRange(3)
                if reason ~= nil or first ~= expected or last ~= first + 2 then error("sequence_range_mismatch") end
            end
        end
        local ok, growth = AllocationProbe.measure(take, 10000)
        assert.is_true(ok)
        assert.is_true(growth <= 4, ("sequence range allocation grew %.3f KiB; limit 4 KiB"):format(growth))
        assert.equals(120000, sequence:peek())
    end)
end)
