--- Exercises reliable-unordered fragmented identity and delivery admission.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local RingBuffer = require("statesync.core.RingBuffer")
local AckWindow = require("statesync.connection.AckWindow")
local FragmentRegistry = require("statesync.connection.FragmentRegistry")
local ReliableReceiver = require("statesync.connection.ReliableReceiver")
local PacketAdmission = require("statesync.connection.PacketAdmission")

--- Registers reliable fragmented-parent cases.
--- @return nil
describe("reliable fragmented parent admission", function()
    local budget, registry, receiver, acks, admission, output, release

    --- Creates bounded owners used by each case.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 512, bytes = 16 }) })
        registry = FragmentRegistry:new({ budget = budget, capacity = 2, maximumBytes = 8,
            maximumFragmentBytes = 4, maximumFragments = 4, maximumBlockId = 15 })
        receiver = ReliableReceiver:new({ budget = budget, capacity = 3, maximumBytes = 6, maximumSequence = 255,
            enableFragmentation = true })
        acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 2 })
        output = RingBuffer:new({ budget = budget, capacity = 1, maximumBytes = 0 })
        release = Reservation.release
    end)

    --- Completing a claim never needs an unreserved delivery slot, even when the queue is otherwise full.
    --- @return nil
    it("reserves the completion slot before acknowledging the first fragment", function()
        local block = assert(registry:open({ block = 9, parentType = 16, mode = "reliable",
            id = 2, totalBytes = 4, fragmentBytes = 2, fragmentCount = 2, now = 0, deadline = 10 }))
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stage(receiver, 0, "x"))
        assert.is_true(admission:stage(receiver, 1, "y"))
        assert.is_true(admission:commit())
        assert.is_true(admission:begin(1))
        assert.is_true(admission:stageFragmentParent(receiver, 2, 9, 4))
        assert.is_true(admission:stage(block, 0, "ab"))
        assert.is_true(admission:commit())
        assert.is_true(admission:begin(2))
        assert.same({ false, "reliable_delivery_full" }, { admission:stage(receiver, 3, "") })
        assert.is_true(admission:abort())
        assert.is_true(admission:begin(2))
        assert.is_true(admission:stage(block, 1, "cd"))
        assert.is_true(admission:prepareFragment(block, output))
        assert.is_true(admission:commit())
        assert.equals(block, output:pop())
        assert.is_true(receiver:fulfillFragment(2, 9, block))
        for expected = 0, 1 do
            local id, _, lease = receiver:pop()
            assert.equals(expected, id)
            assert.is_true(lease:release().ok)
        end
        local id, payload, lease, _, blockId = receiver:pop()
        assert.equals(2, id)
        assert.equals("abcd", payload)
        assert.is_true(registry:complete(blockId))
        assert.is_true(lease:release().ok)
    end)

    --- Releases all borrowed and owned objects.
    --- @return nil
    after_each(function()
        Reservation.release = release
        admission:dispose()
        assert.is_true(receiver:fail())
        assert.is_true(receiver:dispose())
        local done, state
        repeat
            done, state = registry:fail(2)
            assert.is_true(done)
        until state == "done"
        registry:dispose()
        assert.is_true(output:dispose().ok)
        acks:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Opens one reliable block with two fixed-offset slices.
    --- @return SyncFragmentReceiver block Registry-owned receiver.
    local function open()
        return assert(registry:open({ block = 9, parentType = 16, mode = "reliable",
            id = 0, totalBytes = 4, fragmentBytes = 2, fragmentCount = 2, now = 0, deadline = 10 }))
    end

    --- A later complete message can pass an incomplete fragmented parent.
    --- @return nil
    it("delivers later reliable messages without losing the fragmented identity", function()
        local block = open()
        assert.is_true(admission:begin(0))
        assert.same({ true, "new" }, { admission:stageFragmentParent(receiver, 0, 9, 4) })
        assert.equals(0, budget:getUsage("bytes"))
        assert.is_true(admission:stage(block, 0, "ab"))
        assert.is_true(admission:commit())
        assert.is_true(admission:begin(1))
        assert.is_true(admission:stage(receiver, 1, "z"))
        assert.is_true(admission:commit())
        local id, payload, lease = receiver:pop()
        assert.equals(1, id)
        assert.equals("z", payload)
        assert.is_true(lease:release().ok)
        assert.same({ 0, 0, 0, 0 }, { receiver:getStatus() })
        assert.is_true(admission:begin(2))
        assert.same({ true, "duplicate" }, { admission:stageFragmentParent(receiver, 0, 9, 4) })
        assert.is_true(admission:stage(block, 1, "cd"))
        assert.is_true(admission:prepareFragment(block, output))
        assert.equals("abcd", block:peekCompletion())
        assert.is_true(admission:commit())
        assert.equals(block, output:pop())
        assert.is_true(receiver:fulfillFragment(0, 9, block))
        local reason, blockId
        id, payload, lease, reason, blockId = receiver:pop()
        assert.equals(0, id)
        assert.equals("abcd", payload)
        assert.is_nil(reason)
        assert.equals(9, blockId)
        assert.is_true(registry:complete(blockId))
        assert.is_true(lease:release().ok)
        assert.equals(0, receiver:getFragmentReservedBytes())
        assert.same({ 2, 0, 0, 0 }, { receiver:getStatus() })
        assert.is_true(admission:begin(3))
        assert.same({ true, "duplicate" }, { admission:stage(receiver, 0, "abcd") })
        assert.is_true(admission:commit())
    end)

    --- Claims reserve delivery and byte capacity but roll back with a rejected packet.
    --- @return nil
    it("rejects competing identities and rolls back reserved capacity", function()
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stageFragmentParent(receiver, 0, 9, 4))
        assert.same({ false, "conflicting_reliable_message" }, { admission:stage(receiver, 0, "abcd") })
        assert.is_true(admission:abort())
        assert.equals(0, receiver:getFragmentReservedBytes())
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stageFragmentParent(receiver, 0, 9, 4))
        assert.is_true(admission:commit())
        assert.is_true(admission:begin(1))
        assert.same({ false, "conflicting_reliable_message" }, { admission:stageFragmentParent(receiver, 0, 8, 4) })
        assert.is_true(admission:abort())
        assert.is_true(admission:begin(1))
        assert.is_true(admission:stage(receiver, 1, "a"))
        assert.is_true(admission:stage(receiver, 2, "b"))
        assert.same({ false, "reliable_window_full" }, { admission:stage(receiver, 3, "") })
        assert.is_true(admission:abort())
        assert.equals(4, receiver:getFragmentReservedBytes())
    end)

    --- Retry a fragment transfer after cleanup refuses its first release.
    --- @return nil
    it("keeps a completed queued receiver when fragment cleanup fails", function()
        local block = open()
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stageFragmentParent(receiver, 0, 9, 4))
        assert.is_true(admission:stage(block, 0, "ab"))
        assert.is_true(admission:stage(block, 1, "cd"))
        assert.is_true(admission:prepareFragment(block, output))
        assert.is_true(admission:commit())
        assert.equals(block, output:pop())
        assert.is_true(receiver:fulfillFragment(0, 9, block))
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ nil, nil, nil, "fragment_cleanup_failed" }, { receiver:pop() })
        Reservation.release = release
        local id, payload, lease, _, blockId = receiver:pop()
        assert.equals(0, id)
        assert.equals("abcd", payload)
        assert.equals(9, blockId)
        assert.is_true(registry:complete(blockId))
        assert.is_true(lease:release().ok)
    end)

    --- Opting out leaves the pre-existing metadata budget and rejects fragment claims explicitly.
    --- @return nil
    it("preserves the unfragmented receiver's original budget", function()
        local small = Budget:new({ limits = Limits:new({ items = 10, bytes = 1 }) })
        local legacy = ReliableReceiver:new({ budget = small, capacity = 1, maximumBytes = 1, maximumSequence = 1 })
        assert.equals(9, small:getUsage("items"))
        assert.is_true(legacy:beginPacket())
        assert.same({ false, "reliable_fragmentation_disabled" }, { legacy:stageFragment(0, 0, 1) })
        assert.is_true(legacy:abortPacket())
        assert.is_true(legacy:beginPacket())
        assert.is_true(legacy:stage(0, "x"))
        assert.is_true(legacy:commitPacket())
        local _, _, lease = legacy:pop()
        assert.is_true(lease:release().ok)
        assert.is_true(legacy:dispose())
        assert.is_true(small:dispose().ok)
    end)

    --- A completed receiver must carry the identity assigned to the claimed parent.
    --- @return nil
    it("rejects a completed receiver belonging to another fragment identity", function()
        local other = assert(registry:open({ block = 8, parentType = 16, mode = "reliable",
            id = 1, totalBytes = 4, fragmentBytes = 2, fragmentCount = 2, now = 0, deadline = 10 }))
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stageFragmentParent(receiver, 0, 9, 4))
        assert.is_true(admission:commit())
        assert.is_true(other:beginPacket())
        assert.is_true(other:stage(0, "ab"))
        assert.is_true(other:stage(1, "cd"))
        assert.is_true(other:prepareCompletion())
        assert.is_true(other:commitPacket())
        assert.same({ false, "invalid_reliable_fragment_receiver" }, { receiver:fulfillFragment(0, 9, other) })
    end)
end)
