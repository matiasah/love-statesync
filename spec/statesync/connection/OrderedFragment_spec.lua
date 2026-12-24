--- Exercises transactional ordered claims and reassembled parent delivery.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local RingBuffer = require("statesync.core.RingBuffer")
local AckWindow = require("statesync.connection.AckWindow")
local FragmentRegistry = require("statesync.connection.FragmentRegistry")
local OrderedWindow = require("statesync.connection.OrderedWindow")
local PacketAdmission = require("statesync.connection.PacketAdmission")

--- Registers focused ordered fragmentation integration tests.
--- @return nil
describe("ordered fragmented parent admission", function()
    local budget, registry, window, acks, admission, output, release

    --- Creates bounded owners used by each packet transaction.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 512, bytes = 16 }) })
        registry = FragmentRegistry:new({ budget = budget, capacity = 2, maximumBytes = 8,
            maximumFragmentBytes = 4, maximumFragments = 4, maximumBlockId = 15 })
        window = OrderedWindow:new({ budget = budget, capacity = 3, maximumBytes = 6, maximumSequence = 255,
            maximumFragmentParentBytes = 4 })
        acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 2 })
        output = RingBuffer:new({ budget = budget, capacity = 1, maximumBytes = 0 })
        release = Reservation.release
    end)

    --- Reordered later traffic cannot use capacity needed before the first fragment is seen.
    --- @return nil
    it("preserves capacity for an unseen fragmented parent at an earlier gap", function()
        assert.is_true(admission:begin(0))
        assert.same({ false, "invalid_ordered_payload" }, { admission:stage(window, 0, "12345") })
        assert.is_true(admission:abort())
        assert.is_true(admission:begin(0))
        assert.same({ false, "ordered_bytes_full" }, { admission:stage(window, 1, "xyz") })
        assert.is_true(admission:abort())
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stage(window, 1, "xy"))
        assert.is_true(admission:commit())
        assert.is_true(admission:begin(1))
        assert.is_true(admission:stageFragmentParent(window, 0, 9, 4))
        assert.is_true(admission:commit())
        assert.equals(4, window:getFragmentReservedBytes())
    end)

    --- Releases all borrowed and owned objects after each case.
    --- @return nil
    after_each(function()
        Reservation.release = release
        admission:dispose()
        assert.is_true(window:fail())
        assert.is_true(window:dispose())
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

    --- Opens one ordered fragment block with two fixed-offset slices.
    --- @return SyncFragmentReceiver receiver Registry-owned receiver.
    local function open()
        return assert(registry:open({ block = 9, parentType = 16, mode = "ordered", stream = 0,
            id = 0, totalBytes = 4, fragmentBytes = 2, fragmentCount = 2, now = 0, deadline = 10 }))
    end

    --- A fragmented parent occupies one ID and does not permit later payloads to steal its capacity.
    --- @return nil
    it("delivers a completed parent before later messages while accounting only received bytes", function()
        local receiver = open()
        assert.is_true(admission:begin(0))
        assert.same({ true, "new" }, { admission:stageFragmentParent(window, 0, 9, 4) })
        assert.equals(4, window:getFragmentReservedBytes())
        assert.equals(0, budget:getUsage("bytes"))
        assert.is_true(admission:stage(receiver, 0, "ab"))
        assert.is_true(admission:commit())
        assert.equals(2, budget:getUsage("bytes"))
        assert.is_true(admission:begin(1))
        assert.same({ true, "duplicate" }, { admission:stageFragmentParent(window, 0, 9, 4) })
        assert.is_true(admission:stage(window, 1, "z"))
        assert.same({ false, "ordered_bytes_full" }, { admission:stage(window, 2, "xy") })
        assert.is_true(admission:abort())
        assert.is_true(admission:begin(1))
        assert.is_true(admission:stage(window, 1, "z"))
        assert.is_true(admission:commit())
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { window:pop() })
        assert.is_true(admission:begin(2))
        assert.is_true(admission:stageFragmentParent(window, 0, 9, 4))
        assert.is_true(admission:stage(receiver, 1, "cd"))
        assert.is_true(admission:prepareFragment(receiver, output))
        assert.equals("abcd", receiver:peekCompletion())
        assert.is_true(admission:commit())
        assert.equals(receiver, output:pop())
        assert.is_true(window:fulfillFragment(0, 9, receiver))
        assert.same({ true, "duplicate" }, { window:fulfillFragment(0, 9, receiver) })
        local id, payload, lease, reason, block = window:pop()
        assert.equals(0, id)
        assert.equals("abcd", payload)
        assert.is_nil(reason)
        assert.equals(9, block)
        assert.is_true(registry:complete(block))
        assert.is_true(lease:release().ok)
        assert.equals(0, window:getFragmentReservedBytes())
        id, payload, lease = window:pop()
        assert.equals(1, id)
        assert.equals("z", payload)
        assert.is_true(lease:release().ok)
    end)

    --- Competing encodings must not claim the same unconsumed ordered position.
    --- @return nil
    it("rejects conflicting identities and rolls back logical reservations with the packet", function()
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stageFragmentParent(window, 0, 9, 4))
        assert.same({ false, "conflicting_ordered_message" }, { admission:stage(window, 0, "abcd") })
        assert.is_true(admission:abort())
        assert.equals(0, window:getFragmentReservedBytes())
        assert.equals(0, budget:getUsage("bytes"))
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stage(window, 0, "abcd"))
        assert.is_true(admission:commit())
        assert.is_true(admission:begin(1))
        assert.same({ false, "conflicting_ordered_message" }, { admission:stageFragmentParent(window, 0, 9, 4) })
        assert.is_true(admission:abort())
    end)

    --- A failed fragment cleanup leaves the ordered slot and its receiver available for retry.
    --- @return nil
    it("retains a completed position across a failed transfer cleanup", function()
        local receiver = open()
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stageFragmentParent(window, 0, 9, 4))
        assert.is_true(admission:stage(receiver, 0, "ab"))
        assert.is_true(admission:stage(receiver, 1, "cd"))
        assert.is_true(admission:prepareFragment(receiver, output))
        assert.is_true(admission:commit())
        assert.equals(receiver, output:pop())
        assert.is_true(window:fulfillFragment(0, 9, receiver))
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ nil, nil, nil, "fragment_cleanup_failed" }, { window:pop() })
        Reservation.release = release
        assert.equals(4, window:getFragmentReservedBytes())
        local id, payload, lease, _, block = window:pop()
        assert.equals(0, id)
        assert.equals("abcd", payload)
        assert.equals(9, block)
        assert.is_true(registry:complete(block))
        assert.is_true(lease:release().ok)
    end)

    --- A completed block with the same length cannot impersonate another parent.
    --- @return nil
    it("rejects a completed receiver belonging to another fragment identity", function()
        local other = assert(registry:open({ block = 8, parentType = 16, mode = "ordered", stream = 0,
            id = 1, totalBytes = 4, fragmentBytes = 2, fragmentCount = 2, now = 0, deadline = 10 }))
        assert.is_true(admission:begin(0))
        assert.is_true(admission:stageFragmentParent(window, 0, 9, 4))
        assert.is_true(admission:commit())
        assert.is_true(other:beginPacket())
        assert.is_true(other:stage(0, "ab"))
        assert.is_true(other:stage(1, "cd"))
        assert.is_true(other:prepareCompletion())
        assert.is_true(other:commitPacket())
        assert.same({ false, "invalid_ordered_fragment_receiver" }, { window:fulfillFragment(0, 9, other) })
    end)
end)
