--- Exercises bounded packet-to-message association ownership and outcome delivery.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local PacketReferences = require("statesync.connection.PacketReferences")

--- Registers packet-reference lifecycle tests.
--- @return nil
describe("PacketReferences", function()
    local budget, references, release, derive

    --- Creates two packet records with two message references each.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 64 }) })
        release, derive = Reservation.release, LoggerFactory.derive
        references = PacketReferences:new({ budget = budget, capacity = 2,
            referencesPerPacket = 2, maximumSequence = 5 })
    end)

    --- Releases all test-owned accounting.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive = release, derive
        assert.is_true(references:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Every captured reference survives until its own packet outcome is consumed.
    --- @return nil
    it("delivers all references for acknowledged and lost packets", function()
        assert.is_true(references:begin(0))
        assert.is_true(references:add(7, 10))
        assert.is_true(references:add(8, 10))
        assert.is_true(references:commit(0))
        assert.is_true(references:begin(1))
        assert.is_true(references:add(7, 10))
        assert.is_true(references:commit(1))
        assert.same({ false, "packet_references_full" }, { references:begin(2) })
        assert.is_true(references:resolve(0, "lost"))
        assert.is_true(references:resolve(1, "acked"))
        assert.same({ false, "packet_already_resolved" }, { references:resolve(0, "lost") })
        assert.same({ false, "packet_references_in_use" }, { references:dispose() })
        assert.same({ "lost", 0, 7, 10 }, { references:poll() })
        assert.same({ "acked", 1, 7, 10 }, { references:poll() })
        assert.same({ "lost", 0, 8, 10 }, { references:poll() })
        assert.same({ nil, nil, nil, nil, nil, "packet_references_empty" }, { references:poll() })
        assert.same({ 0, 2 }, { references:getCounts() })
    end)

    --- A fragmented parent retains distinct indices rather than an early whole-message acknowledgement.
    --- @return nil
    it("delivers fragment outcomes independently for the same parent", function()
        assert.is_true(references:begin(0))
        assert.is_true(references:add(7, 10, 0))
        assert.is_true(references:add(7, 10, 1))
        assert.is_true(references:commit(0))
        assert.is_true(references:resolve(0, "acked"))
        assert.same({ "acked", 0, 7, 10, 0 }, { references:poll() })
        assert.same({ "acked", 0, 7, 10, 1 }, { references:poll() })
        assert.is_true(references:begin(1))
        assert.is_true(references:add(7, 10, 0))
        assert.same({ false, "duplicate_packet_reference" }, { references:add(7, 10, 0) })
        assert.is_true(references:cancel(1))
    end)

    --- No later commit may hide an invalid or unretained association.
    --- @return nil
    it("rejects and requires cancellation after any failed association", function()
        assert.is_true(references:begin(0))
        assert.is_true(references:add(1, 1))
        assert.same({ false, "duplicate_packet_reference" }, { references:add(1, 1) })
        assert.same({ false, "packet_references_rejected" }, { references:add(1, 2) })
        assert.same({ false, "packet_references_rejected" }, { references:commit(0) })
        assert.is_true(references:cancel(0))
        assert.same({ false, "invalid_packet_sequence" }, { references:begin(0) })
        assert.is_true(references:begin(1))
        assert.is_true(references:add(1, 1))
        assert.is_true(references:add(1, 2))
        assert.same({ false, "packet_reference_limit" }, { references:add(1, 3) })
        assert.is_true(references:cancel(1))
        assert.is_true(references:begin(2))
        assert.same({ false, "invalid_packet_reference" }, { references:add(-1, 0) })
        assert.is_true(references:cancel(2))
    end)

    --- Empty sent packets release their record as soon as the packet outcome arrives.
    --- @return nil
    it("retires empty packets and fences outcome processing during a pending send", function()
        assert.is_true(references:begin(0))
        assert.is_true(references:commit(0))
        assert.is_true(references:begin(1))
        assert.same({ false, "packet_references_in_use" }, { references:resolve(0, "acked") })
        assert.same({ nil, nil, nil, nil, nil, "packet_references_in_use" }, { references:poll() })
        assert.is_true(references:cancel(1))
        assert.is_true(references:resolve(0, "acked"))
        assert.same({ false, "packet_not_tracked" }, { references:resolve(0, "acked") })
        assert.same({ 0, 2 }, { references:getCounts() })
        assert.is_true(references:begin(5))
        assert.is_true(references:cancel(5))
        assert.same({ false, "invalid_packet_sequence" }, { references:begin(6) })
    end)

    --- Fixed metadata is admitted before initialization and failed cleanup is retryable.
    --- @return nil
    it("preserves failed constructor retirement for explicit retry", function()
        assert.is_true(references:dispose())
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(PacketReferences.new, PacketReferences, {
            budget = budget, capacity = 1, referencesPerPacket = 1, maximumSequence = 1,
        })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        references = partial
        assert.same({ nil, "packet_references_closed" }, { references:getCounts() })
        assert.is_true(references:dispose())
    end)
end)
