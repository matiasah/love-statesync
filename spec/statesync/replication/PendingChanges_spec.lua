--- Exercises per-view change tracking across packet loss and local send failures.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local PendingChanges = require("statesync.replication.PendingChanges")

--- Registers bounded packet bookkeeping cases.
--- @return nil
describe("PendingChanges", function()
    local budget, changes

    --- Creates an empty tracker.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 1024 }) })
        changes = PendingChanges:new({ budget = budget, attributes = 3, packets = 2 })
    end)

    --- Releases all owned resources.
    --- @return nil
    after_each(function()
        assert.is_true(changes:dispose())
        assert.is_true(budget:dispose().ok)
    end)

    --- Checks that loss requeues only attributes not superseded by a later packet.
    --- @return nil
    it("requeues current values after loss without reviving superseded sends", function()
        assert.is_true(changes:mark(1))
        assert.is_true(changes:mark(2))
        assert.is_true(changes:begin(10, { 1, 2 }))
        assert.is_true(changes:commit(10))
        assert.is_true(changes:mark(1))
        assert.is_true(changes:begin(11, { 1 }))
        assert.is_true(changes:commit(11))
        assert.is_true(changes:resolve(10, "lost"))
        assert.same({ 2 }, changes:pending())
        assert.is_true(changes:resolve(11, "lost"))
        assert.same({ 1, 2 }, changes:pending())
        assert.same({ false, "packet_not_tracked" }, { changes:resolve(11, "lost") })
    end)

    --- Ensures changes made after reservation survive commit or cancellation.
    --- @return nil
    it("does not lose changes during a send attempt", function()
        assert.is_true(changes:mark(1))
        assert.is_true(changes:begin(1, { 1 }))
        assert.is_true(changes:mark(1))
        assert.is_true(changes:commit(1))
        assert.same({ 1 }, changes:pending())
        assert.is_true(changes:begin(2, { 1 }))
        assert.is_true(changes:cancel(2))
        assert.same({ 1 }, changes:pending())
        assert.same({ false, "invalid_packet_sequence" }, { changes:begin(2, { 1 }) })
        assert.is_true(changes:resolve(1, "acked"))
        assert.same({ 1 }, changes:pending())
    end)

    --- Only a verified unissued candidate can be reused after a canceled reservation.
    --- @return nil
    it("reuses a verified unissued sequence without reviving an earlier sequence", function()
        assert.is_true(changes:mark(1))
        assert.is_true(changes:begin(3, { 1 }))
        assert.is_true(changes:commit(3))
        assert.is_true(changes:mark(1))
        assert.is_true(changes:begin(4, { 1 }))
        assert.is_true(changes:cancelUnissued(4))
        assert.same({ false, "invalid_packet_sequence" }, { changes:begin(3, { 1 }) })
        assert.is_true(changes:begin(4, { 1 }))
        assert.is_true(changes:cancel(4))
        assert.same({ false, "invalid_packet_sequence" }, { changes:begin(4, { 1 }) })
        assert.is_true(changes:resolve(3, "acked"))
        assert.same({ 1 }, changes:pending())
    end)

    --- A later acknowledged send makes an earlier loss obsolete.
    --- @return nil
    it("handles acknowledgement before an older packet loss", function()
        assert.is_true(changes:mark(1))
        assert.is_true(changes:begin(4, { 1 }))
        assert.is_true(changes:commit(4))
        assert.is_true(changes:mark(1))
        assert.is_true(changes:begin(5, { 1 }))
        assert.is_true(changes:commit(5))
        assert.is_true(changes:resolve(5, "acked"))
        assert.is_true(changes:resolve(4, "lost"))
        assert.same({}, changes:pending())
    end)

    --- Refuses malformed slots and full windows without consuming changes.
    --- @return nil
    it("enforces bounds and validates reservations atomically", function()
        assert.is_true(changes:mark(1))
        assert.same({ false, "invalid_attribute_slots" }, { changes:begin(1, { 1, 1 }) })
        assert.same({ false, "invalid_attribute_slots" }, { changes:begin(1, { [2] = 1 }) })
        assert.is_true(changes:begin(1, { 1 }))
        assert.is_true(changes:commit(1))
        assert.is_true(changes:mark(2))
        assert.is_true(changes:begin(2, { 2 }))
        assert.is_true(changes:commit(2))
        assert.is_true(changes:mark(3))
        assert.same({ false, "pending_changes_full" }, { changes:begin(3, { 3 }) })
        assert.same({ 3 }, changes:pending())
        assert.is_true(changes:resolve(1, "acked"))
        assert.is_true(changes:begin(3, { 3 }))
        assert.is_true(changes:commit(3))
        assert.is_true(changes:resolve(2, "acked"))
        assert.is_true(changes:resolve(3, "acked"))
    end)

    --- Packet reservations and outcomes must settle before the tracker can retire.
    --- @return nil
    it("refuses retirement while packet ownership is outstanding", function()
        assert.is_true(changes:mark(1))
        assert.is_true(changes:begin(1, { 1 }))
        assert.same({ false, "pending_changes_in_use" }, { changes:dispose() })
        assert.is_true(changes:commit(1))
        assert.same({ false, "pending_changes_in_use" }, { changes:dispose() })
        assert.is_true(changes:resolve(1, "lost"))
        assert.same({ 1 }, changes:pending())
    end)
end)
