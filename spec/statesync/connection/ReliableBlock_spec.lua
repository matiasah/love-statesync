--- Exercises fragment-level retry state and complete parent ownership.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local ReliableBlock = require("statesync.connection.ReliableBlock")
local PacketReferences = require("statesync.connection.PacketReferences")
local ByteWriter = require("statesync.codec.ByteWriter")

--- Registers bounded reliable block tests.
--- @return nil
describe("ReliableBlock", function()
    local budget, block, release, derive

    --- Creates a three-fragment retained parent.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 16 }) })
        release, derive = Reservation.release, LoggerFactory.derive
        block = ReliableBlock:new({ budget = budget, payload = "abcdefg", fragmentBytes = 3,
            maximumFragments = 3, maximumRetries = 2, now = 0, deadline = 10 })
    end)

    --- Retires all test-owned accounting.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive = release, derive
        block:fail()
        assert.is_true(block:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Partial acknowledgements never release the parent or acknowledge unsent fragments.
    --- @return nil
    it("retains the parent until all distinct fragments are acknowledged", function()
        assert.same({ 3, 3, 0 }, { block:getStatus() })
        assert.same({ false, "reliable_fragment_unsent" }, { block:acknowledge(0) })
        assert.same({ "abcdefg", 7, 1 }, { block:prepare(2, 0, 1) })
        assert.is_true(block:commit(2))
        assert.is_true(block:acknowledge(2))
        assert.same({ true, "duplicate" }, { block:acknowledge(2) })
        assert.same({ false, "reliable_block_in_use" }, { block:dispose() })
        assert.equals(7, budget:getUsage("bytes"))
        assert.same({ "abcdefg", 1, 3 }, { block:prepare(0, 0, 1) })
        assert.is_true(block:commit(0))
        assert.same({ "abcdefg", 4, 3 }, { block:prepare(1, 0, 1) })
        assert.is_true(block:commit(1))
        assert.is_true(block:acknowledge(0))
        assert.same({ true, "complete" }, { block:acknowledge(1) })
        assert.same({ 0, 3, 0 }, { block:getStatus() })
        assert.equals(7, budget:getUsage("bytes"))
        assert.is_true(block:dispose())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- Canceled sends do not spend retries, which are counted across the parent block.
    --- @return nil
    it("bounds retries across fragments and fails the parent on exhaustion", function()
        assert.is_not_nil(block:prepare(0, 0, 1))
        assert.is_true(block:cancel(0))
        assert.equals(0, block:getAttempts(0))
        assert.is_not_nil(block:prepare(0, 0, 1))
        assert.is_true(block:commit(0))
        assert.equals(1, block:getAttempts(0))
        assert.same({ nil, "reliable_retry_not_due" }, { block:prepare(0, 0.5, 1) })
        assert.is_not_nil(block:prepare(0, 1, 1))
        assert.is_true(block:commit(0))
        assert.equals(2, block:getAttempts(0))
        assert.is_not_nil(block:prepare(1, 1, 1))
        assert.is_true(block:commit(1))
        assert.is_not_nil(block:prepare(1, 2, 1))
        assert.is_true(block:commit(1))
        assert.same({ 3, 3, 2 }, { block:getStatus() })
        assert.same({ false, "delivery_timeout" }, { block:checkTimeout(2) })
        assert.same({ false, "reliable_block_closed" }, { block:acknowledge(0) })
        assert.equals(7, budget:getUsage("bytes"))
    end)

    --- Deadlines and malformed inputs are explicit even before initial transmission.
    --- @return nil
    it("enforces deadlines, fragment bounds and finite timeout values", function()
        assert.same({ nil, "invalid_fragment_index" }, { block:prepare(3, 0, 1) })
        assert.same({ nil, "invalid_reliable_timeout" }, { block:prepare(0, 0, 0) })
        assert.same({ false, "invalid_reliable_time" }, { block:checkTimeout(0 / 0) })
        assert.same({ false, "delivery_timeout" }, { block:checkTimeout(10) })
        assert.equals(7, budget:getUsage("bytes"))
    end)

    --- Packet outcomes identify fragment indices independently, including a retry after loss.
    --- @return nil
    it("consumes packet references without treating one fragment as the complete parent", function()
        local references = PacketReferences:new({ budget = budget, capacity = 2,
            referencesPerPacket = 1, maximumSequence = 10 })
        assert.is_not_nil(block:prepare(0, 0, 1))
        assert.is_true(references:begin(0))
        assert.is_true(references:add(1, 4, 0))
        assert.is_true(references:commit(0))
        assert.is_true(block:commit(0))
        assert.is_true(references:resolve(0, "lost"))
        assert.same({ "lost", 0, 1, 4, 0 }, { references:poll() })
        assert.is_not_nil(block:prepare(0, 1, 1))
        assert.is_true(references:begin(1))
        assert.is_true(references:add(1, 4, 0))
        assert.is_true(references:commit(1))
        assert.is_true(block:commit(0))
        assert.is_true(references:resolve(1, "acked"))
        local outcome, _, owner, message, fragment = references:poll()
        assert.equals("acked", outcome)
        assert.equals(1, owner)
        assert.equals(4, message)
        assert.equals(0, fragment)
        assert.is_true(block:acknowledge(fragment))
        assert.same({ 2, 3, 1 }, { block:getStatus() })
        assert.is_true(references:dispose())
    end)

    --- A prepared fragment can be copied to admitted packet storage without slicing its parent.
    --- @return nil
    it("writes the borrowed parent slice directly into a packet writer", function()
        local writer = ByteWriter:new({ budget = budget, capacity = 3 })
        local payload, offset, length = block:prepare(1, 0, 1)
        assert.is_true(writer:writeBytesSlice(payload, offset, length))
        assert.equals("def", writer:finish())
        assert.is_true(block:cancel(1))
        writer:dispose()
        assert.equals(7, budget:getUsage("bytes"))
    end)

    --- The largest documented block exposes the final exact fragment without truncation.
    --- @return nil
    it("supports the full 256-KiB and 1024-fragment profile", function()
        local scope = Budget:new({ limits = Limits:new({ items = 4096, bytes = 262144 }) })
        local large = ReliableBlock:new({ budget = scope, payload = string.rep("x", 262144),
            fragmentBytes = 256, maximumFragments = 1024, maximumRetries = 1, now = 0, deadline = 10 })
        assert.same({ 1024, 1024, 0 }, { large:getStatus() })
        local payload, offset, length = large:prepare(1023, 0, 1)
        assert.equals(262144, #payload)
        assert.equals(261889, offset)
        assert.equals(256, length)
        assert.is_true(large:cancel(1023))
        assert.is_true(large:fail())
        assert.is_true(large:dispose())
        assert.is_true(scope:dispose().ok)
    end)

    --- Release errors keep the complete parent fenced and charged for retry.
    --- @return nil
    it("retries cleanup without dropping accounting on release failure", function()
        assert.is_true(block:fail())
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_block_disposal_failed" }, { block:dispose() })
        assert.same({ nil, "reliable_block_closed" }, { block:getStatus() })
        assert.equals(7, budget:getUsage("bytes"))
        Reservation.release = release
        assert.is_true(block:dispose())
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- A failed constructor rollback returns a fenced owner for explicit retry.
    --- @return nil
    it("preserves failed constructor retirement for explicit retry", function()
        assert.is_true(block:fail())
        assert.is_true(block:dispose())
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(ReliableBlock.new, ReliableBlock, {
            budget = budget, payload = "a", fragmentBytes = 1, maximumFragments = 1,
            maximumRetries = 0, now = 0, deadline = 1,
        })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        block = partial
        assert.same({ nil, "reliable_block_closed" }, { block:getStatus() })
        assert.is_true(block:dispose())
    end)
end)
