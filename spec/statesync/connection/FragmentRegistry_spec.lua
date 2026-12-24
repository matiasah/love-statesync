--- Exercises aggregate fragmented-parent identity and lifecycle admission.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local RingBuffer = require("statesync.core.RingBuffer")
local AckWindow = require("statesync.connection.AckWindow")
local PacketAdmission = require("statesync.connection.PacketAdmission")
local FragmentRegistry = require("statesync.connection.FragmentRegistry")

--- Registers bounded registry cases.
--- @return nil
describe("FragmentRegistry", function()
    local budget, registry, release

    --- Creates a small registry and retains the original reservation method.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 256, bytes = 16 }) })
        release = Reservation.release
        registry = FragmentRegistry:new({ budget = budget, capacity = 2, maximumBytes = 8,
            maximumFragmentBytes = 4, maximumFragments = 4, maximumBlockId = 15 })
    end)

    --- Retires all registry-owned state and the borrowed budget.
    --- @return nil
    after_each(function()
        Reservation.release = release
        local done, state
        repeat
            done, state = registry:fail(2)
            assert.is_true(done)
        until state == "done"
        registry:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Produces a validated test description with two fixed-offset fragments.
    --- @param block integer Block ID.
    --- @param id integer Parent reliable ID.
    --- @return SyncFragmentDescription description Plain candidate description.
    local function description(block, id)
        return { block = block, parentType = 16, mode = "reliable", id = id,
            totalBytes = 4, fragmentBytes = 2, fragmentCount = 2, now = 0, deadline = 10 }
    end

    --- Block descriptions and parent identity are stable across fragments.
    --- @return nil
    it("bounds block identities and rejects inconsistent descriptions", function()
        local first, status = registry:open(description(0, 0))
        assert.equals("new", status)
        assert.equals(first, registry:open(description(0, 0)))
        local changed = description(0, 0)
        changed.parentType = 17
        assert.same({ nil, "conflicting_fragment_block" }, { registry:open(changed) })
        assert.same({ nil, "conflicting_fragment_parent" }, { registry:open(description(1, 0)) })
        assert.is_truthy(registry:open(description(1, 1)))
        assert.same({ nil, "fragment_registry_full" }, { registry:open(description(2, 2)) })
        assert.is_true(first:beginPacket())
        assert.is_true(first:stage(0, "ab"))
        assert.is_true(first:commitPacket())
        assert.same({ false, "fragment_block_in_use" }, { registry:discardEmpty(0) })
        assert.same({ false, "fragment_block_in_use" }, { registry:retireBefore(1) })
        assert.is_true(registry:discardEmpty(1))
        assert.is_truthy(registry:open(description(2, 2)))
    end)

    --- Completed identities remain reserved until the caller advances a replay-safe floor.
    --- @return nil
    it("retains completed tombstones and retires them atomically", function()
        local first = assert(registry:open(description(0, 0)))
        assert.is_true(first:beginPacket())
        assert.is_true(first:stage(0, "ab"))
        assert.is_true(first:stage(1, "cd"))
        assert.is_true(first:prepareCompletion())
        assert.is_true(first:commitPacket())
        assert.same({ false, "fragment_parent_not_transferred" }, { registry:complete(0) })
        local payload, lease = first:take()
        assert.equals("abcd", payload)
        assert.same({ nil, "fragment_parent_pending_retirement" }, { registry:open(description(0, 0)) })
        assert.same({ false, "fragment_block_in_use" }, { registry:discardEmpty(0) })
        assert.is_true(registry:complete(0))
        assert.same({ nil, "fragment_parent_completed" }, { registry:open(description(0, 0)) })
        assert.is_truthy(registry:open(description(1, 1)))
        assert.same({ false, "fragment_block_in_use" }, { registry:retireBefore(2) })
        assert.same({ nil, "fragment_parent_completed" }, { registry:open(description(0, 0)) })
        assert.is_true(registry:retireBefore(1))
        assert.same({ nil, "fragment_block_stale" }, { registry:open(description(0, 0)) })
        assert.is_true(lease:release().ok)
    end)

    --- Rotating cleanup retries the same slot without discarding the retained identity.
    --- @return nil
    it("retries bounded cleanup of transferred fragment receivers", function()
        local first = assert(registry:open(description(0, 0)))
        assert.is_true(first:beginPacket())
        assert.is_true(first:stage(0, "ab"))
        assert.is_true(first:stage(1, "cd"))
        assert.is_true(first:prepareCompletion())
        assert.is_true(first:commitPacket())
        local _, lease = first:take()
        local target = first._reservation
        Reservation.release = function(value)
            if value == target then error("injected_release_failure") end
            return release(value)
        end
        local progressed, reason = registry:completeTaken(1)
        Reservation.release = release
        assert.same({ false, "fragment_receiver_disposal_failed" }, { progressed, reason })
        assert.same({ true, 1 }, { registry:completeTaken(1) })
        assert.same({ nil, "fragment_parent_completed" }, { registry:open(description(0, 0)) })
        assert.is_true(lease:release().ok)
    end)

    --- Packet transactions and completion delivery retain one parent identity throughout.
    --- @return nil
    it("coordinates tracked fragments with packet admission and completion delivery", function()
        local acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 1 })
        local output = RingBuffer:new({ budget = budget, capacity = 1, maximumBytes = 0 })
        local block = assert(registry:open(description(0, 0)))
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stage(block, 0, "ab"))
        assert.is_true(admission:commit())
        local same, status = registry:open(description(0, 0))
        assert.equals(block, same)
        assert.equals("existing", status)
        assert.is_true(admission:begin(1))
        assert.is_true(admission:stage(same, 1, "cd"))
        assert.is_true(admission:prepareFragment(same, output))
        assert.equals("abcd", same:peekCompletion())
        assert.is_true(admission:commit())
        assert.equals(block, output:pop())
        assert.same({ 0, 16, "reliable", nil, 0 }, { registry:getIdentity(block) })
        local payload, lease = block:take()
        assert.equals("abcd", payload)
        assert.is_true(registry:complete(0))
        assert.same({ nil, nil, nil, nil, nil, "fragment_receiver_not_found" }, { registry:getIdentity(block) })
        assert.same({ nil, "fragment_parent_completed" }, { registry:open(description(0, 0)) })
        assert.is_true(lease:release().ok)
        admission:dispose()
        assert.is_true(output:dispose().ok)
        acks:dispose()
    end)

    --- An aborted first packet can release a newly allocated but still empty block.
    --- @return nil
    it("discards empty blocks after rollback without discarding acknowledged data", function()
        local block = assert(registry:open(description(3, 3)))
        assert.is_true(block:beginPacket())
        assert.is_true(block:stage(0, "ab"))
        assert.same({ false, "fragment_block_in_use" }, { registry:discardEmpty(3) })
        assert.is_true(block:abortPacket())
        assert.is_true(registry:discardEmpty(3))
        assert.is_truthy(registry:open(description(3, 4)))
    end)

    --- Invalid geometry, mode and identity are rejected before reserving a block.
    --- @return nil
    it("rejects malformed or out-of-profile descriptions", function()
        local invalid = description(0, 0)
        invalid.fragmentCount = 1
        assert.same({ nil, "invalid_fragment_description" }, { registry:open(invalid) })
        invalid = description(0, 0)
        invalid.mode, invalid.stream = "ordered", nil
        assert.same({ nil, "invalid_fragment_description" }, { registry:open(invalid) })
        invalid.stream = 2
        assert.is_truthy(registry:open(invalid))
        invalid = description(1, 1)
        invalid.block = 16
        assert.same({ nil, "invalid_fragment_description" }, { registry:open(invalid) })
        invalid = description(1, 1)
        invalid.totalBytes = 0 / 0
        assert.same({ nil, "invalid_fragment_description" }, { registry:open(invalid) })
    end)

    --- Payload accounting applies across distinct blocks, not just each receiver.
    --- @return nil
    it("backpressures aggregate fragment bytes through the borrowed budget", function()
        assert.is_true(registry:fail(2))
        registry:dispose()
        assert.is_true(budget:dispose().ok)
        budget = Budget:new({ limits = Limits:new({ items = 256, bytes = 3 }) })
        registry = FragmentRegistry:new({ budget = budget, capacity = 2, maximumBytes = 8,
            maximumFragmentBytes = 4, maximumFragments = 4, maximumBlockId = 15 })
        local first = assert(registry:open(description(0, 0)))
        local second = assert(registry:open(description(1, 1)))
        assert.is_true(first:beginPacket())
        assert.is_true(first:stage(0, "ab"))
        assert.is_true(first:commitPacket())
        assert.is_true(second:beginPacket())
        assert.same({ false, "fragment_payload_capacity" }, { second:stage(0, "cd") })
        assert.is_true(second:abortPacket())
        assert.equals(2, budget:getUsage("bytes"))
    end)

    --- Timeout scans rotate across bounded slots and never discard acknowledged bytes.
    --- @return nil
    it("incrementally checks deadlines and fences expired blocks", function()
        local first = assert(registry:open(description(0, 0)))
        local secondDescription = description(1, 1)
        secondDescription.deadline = 2
        local second = assert(registry:open(secondDescription))
        assert.is_true(first:beginPacket())
        assert.same({ false, "fragment_receiver_in_use" }, { registry:checkTimeouts(1, 1) })
        assert.is_true(first:abortPacket())
        assert.is_true(second:beginPacket())
        assert.is_true(second:stage(0, "ab"))
        assert.is_true(second:commitPacket())
        assert.same({ true, 1 }, { registry:checkTimeouts(2, 1) })
        assert.same({ false, "delivery_timeout" }, { registry:checkTimeouts(2, 1) })
        assert.equals(2, budget:getUsage("bytes"))
        assert.same({ nil, "fragment_registry_closed" }, { registry:open(description(2, 2)) })
    end)

    --- Cleanup failures fence admission and keep ownership for retry.
    --- @return nil
    it("retries bounded terminal cleanup after a failed reservation release", function()
        local receiver = assert(registry:open(description(0, 0)))
        assert.is_true(receiver:beginPacket())
        assert.is_true(receiver:stage(0, "ab"))
        assert.is_true(receiver:commitPacket())
        Reservation.release = function() error("injected_release_failure") end
        local ok, reason = registry:fail(1)
        Reservation.release = release
        assert.is_false(ok)
        assert.equals("fragment_cleanup_failed", reason)
        assert.same({ nil, "fragment_registry_closed" }, { registry:open(description(1, 1)) })
        assert.same({ true, "done" }, { registry:fail(1) })
    end)

    --- An empty block's failed retirement remains owned and can be retried.
    --- @return nil
    it("retries disposal of an empty block after a cleanup failure", function()
        assert.is_truthy(registry:open(description(0, 0)))
        Reservation.release = function() error("injected_release_failure") end
        local ok, reason = registry:discardEmpty(0)
        Reservation.release = release
        assert.is_false(ok)
        assert.equals("fragment_receiver_disposal_failed", reason)
        assert.is_true(registry:discardEmpty(0))
    end)

    --- A partially constructed child remains owned when its rollback also fails.
    --- @return nil
    it("retains a failed child constructor for explicit cleanup", function()
        local derive = LoggerFactory.derive
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local receiver, reason = registry:open(description(0, 0))
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_nil(receiver)
        assert.equals("fragment_receiver_unavailable", reason)
        assert.same({ nil, "fragment_registry_closed" }, { registry:open(description(1, 1)) })
        assert.same({ true, "done" }, { registry:fail(1) })
    end)
end)
