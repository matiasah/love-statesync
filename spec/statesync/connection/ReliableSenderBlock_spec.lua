--- Exercises shared sender identities and fragmented-parent ownership.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local ReliableBlock = require("statesync.connection.ReliableBlock")
local ReliableSender = require("statesync.connection.ReliableSender")

--- Registers shared sender identity cases.
--- @return nil
describe("reliable sender fragment ownership", function()
    local budget, sender, release

    --- Creates a small bounded shared sender.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 16 }) })
        sender = ReliableSender:new({ budget = budget, capacity = 3, maximumBytes = 12,
            maximumSequence = 255, maximumRetries = 2 })
        release = Reservation.release
    end)

    --- Retires all sender-owned blocks and payloads.
    --- @return nil
    after_each(function()
        Reservation.release = release
        assert.is_true(sender:fail())
        assert.is_true(sender:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Creates one unsent two-fragment parent.
    --- @return SyncReliableBlock block Fresh caller-owned block.
    local function newBlock()
        return ReliableBlock:new({ budget = budget, payload = "abcd", fragmentBytes = 2,
            maximumFragments = 2, maximumRetries = 2, now = 0, deadline = 10 })
    end

    --- Sends and acknowledges an unfragmented message.
    --- @param id integer Retained message ID.
    --- @return nil
    local function acknowledgeMessage(id)
        assert.is_truthy(sender:prepare(id, 0, 1))
        assert.is_true(sender:commit(id))
        assert.is_true(sender:acknowledge(id))
    end

    --- Sends and acknowledges every fragment of a parent.
    --- @param block SyncReliableBlock Borrowed sender-owned block.
    --- @return nil
    local function acknowledgeBlock(block)
        for index = 0, 1 do
            assert.is_truthy(block:prepare(index, 0, 1))
            assert.is_true(block:commit(index))
            assert.is_true(block:acknowledge(index))
        end
    end

    --- Unfragmented and fragmented messages cannot issue the same ID or retire each other.
    --- @return nil
    it("shares the nonwrapping horizon and retires only fully acknowledged blocks", function()
        local block = newBlock()
        assert.equals(0, sender:enqueue("a", 0, 10))
        assert.equals(1, sender:enqueueBlock(block, 0))
        assert.equals(2, sender:enqueue("b", 0, 10))
        assert.same({ false, "reliable_block_in_use" }, { block:fail() })
        assert.same({ false, "reliable_block_in_use" }, { block:dispose() })
        assert.same({ nil, "reliable_message_is_fragmented" }, { sender:prepare(1, 0, 1) })
        assert.same({ false, "reliable_message_is_fragmented" }, { sender:acknowledge(1) })
        assert.same({ false, "reliable_block_incomplete" }, { sender:completeBlock(1) })
        acknowledgeMessage(0)
        acknowledgeMessage(2)
        assert.equals(3, sender:enqueue("c", 0, 10))
        assert.same({ nil, "reliable_window_full" }, { sender:enqueue("d", 0, 10) })
        acknowledgeBlock(block)
        assert.is_true(sender:completeBlock(1))
        assert.same({ true, "duplicate" }, { sender:completeBlock(1) })
        assert.equals(4, sender:enqueue("d", 0, 10))
        acknowledgeMessage(3)
        acknowledgeMessage(4)
        assert.same({ 5, 5, 0, 0 }, { sender:getStatus() })
    end)

    --- Failed block retirement fences further work and preserves the ID for a retry.
    --- @return nil
    it("retries completed-block cleanup without leaking its sender position", function()
        local block = newBlock()
        assert.equals(0, sender:enqueueBlock(block, 0))
        acknowledgeBlock(block)
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_block_disposal_failed" }, { sender:completeBlock(0) })
        Reservation.release = release
        assert.same({ nil, "reliable_sender_in_use" }, { sender:enqueue("x", 0, 10) })
        assert.is_true(sender:completeBlock(0))
        assert.same({ 1, 1, 0, 0 }, { sender:getStatus() })
    end)

    --- An incomplete owned block remains available for terminal failure cleanup.
    --- @return nil
    it("fences the sender when an owned block times out", function()
        local block = newBlock()
        assert.equals(0, sender:enqueueBlock(block, 0))
        assert.same({ false, "delivery_timeout" }, { sender:checkTimeout(10) })
        assert.same({ nil, "reliable_sender_closed" }, { sender:enqueue("x", 10, 11) })
    end)

    --- Terminal failure also completes a previously interrupted block retirement.
    --- @return nil
    it("retries failed completed-block retirement during terminal cleanup", function()
        local block = newBlock()
        assert.equals(0, sender:enqueueBlock(block, 0))
        acknowledgeBlock(block)
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_block_disposal_failed" }, { sender:completeBlock(0) })
        Reservation.release = release
        assert.is_true(sender:fail())
    end)

    --- Fragment ACKs retire the shared parent only after all distinct fragments arrive.
    --- @return nil
    it("applies fragment acknowledgements and retries the final retirement", function()
        local block = newBlock()
        assert.equals(0, sender:enqueueBlock(block, 0))
        for index = 0, 1 do
            assert.is_truthy(block:prepare(index, 0, 1))
            assert.is_true(block:commit(index))
        end
        assert.is_true(sender:acknowledgeFragment(0, 1))
        assert.same({ true, "duplicate" }, { sender:acknowledgeFragment(0, 1) })
        assert.same({ false, "invalid_fragment_index" }, { sender:acknowledgeFragment(0, 2) })
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_block_disposal_failed" }, { sender:acknowledgeFragment(0, 0) })
        Reservation.release = release
        assert.same({ true, "complete" }, { sender:acknowledgeFragment(0, 0) })
        assert.same({ true, "duplicate" }, { sender:acknowledgeFragment(0, 0) })
    end)
end)
