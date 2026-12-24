--- Exercises fragment framing and shared sender and receiver identity together.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local RingBuffer = require("statesync.core.RingBuffer")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local AckWindow = require("statesync.connection.AckWindow")
local FragmentHeader = require("statesync.connection.FragmentHeader")
local MessageHeader = require("statesync.connection.MessageHeader")
local FragmentEnvelope = require("statesync.connection.FragmentEnvelope")
local FragmentRegistry = require("statesync.connection.FragmentRegistry")
local ReliableBlock = require("statesync.connection.ReliableBlock")
local ReliableSender = require("statesync.connection.ReliableSender")
local OrderedWindow = require("statesync.connection.OrderedWindow")
local PacketAdmission = require("statesync.connection.PacketAdmission")

--- Registers a bounded component-composition case.
--- @return nil
describe("fragment framing and ordered admission", function()
    --- Reordered fragments retain one parent identity from send to ordered delivery.
    --- @return nil
    it("reassembles a reordered parent and acknowledges only admitted packet work", function()
        local budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 4096 }) })
        local reader = Reader:new({ budget = budget, maximumBytes = 128 })
        local writer = Writer:new({ budget = budget, capacity = 128 })
        local fragments = FragmentHeader:new({ budget = budget, blockBits = 8, blockMaximum = 255,
            indexBits = 4, indexMaximum = 15, countBits = 4, countMaximum = 15 })
        local messages = MessageHeader:new({ budget = budget, typeBits = 8, typeMaximum = 255,
            streamBits = 5, streamMaximum = 31, sequencedBits = 8, sequencedMaximum = 255,
            reliableBits = 8, reliableMaximum = 255, orderedBits = 8, orderedMaximum = 255 })
        local envelope = FragmentEnvelope:new({ budget = budget, fragments = fragments, messages = messages,
            maximumBytes = 16, maximumFragments = 8, maximumFragmentBytes = 8 })
        local sender = ReliableSender:new({ budget = budget, capacity = 3, maximumBytes = 8,
            maximumSequence = 255, maximumRetries = 2 })
        local block = ReliableBlock:new({ budget = budget, payload = "abcd", fragmentBytes = 2,
            maximumFragments = 8, maximumRetries = 2, now = 0, deadline = 10 })
        local parentId = assert(sender:enqueueBlock(block, 0))
        local registry = FragmentRegistry:new({ budget = budget, capacity = 2, maximumBytes = 8,
            maximumFragmentBytes = 8, maximumFragments = 8, maximumBlockId = 255 })
        local window = OrderedWindow:new({ budget = budget, capacity = 3, maximumBytes = 8,
            maximumSequence = 255, maximumFragmentParentBytes = 4 })
        local acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 2 })
        local output = RingBuffer:new({ budget = budget, capacity = 1, maximumBytes = 0 })
        local receiver
        for sequence, fragment in ipairs({ 1, 0 }) do
            local bytes = assert(block:prepare(fragment, 0, 1))
            assert.is_true(writer:reset())
            assert.is_true(envelope:write(writer, 9, fragment, 16, "ordered", 1, parentId, bytes, 2))
            local encoded = writer:finish()
            assert.is_true(block:commit(fragment))
            assert.is_true(reader:reset(encoded))
            assert.same({ true, 16 }, { envelope:begin(reader) })
            local valid, blockId, index, count, parentType, stream, id, total, size, offset, length =
                envelope:finish("ordered")
            assert.is_true(valid)
            assert.is_true(reader:finish().ok)
            local resolved = assert(registry:open({ block = blockId, parentType = parentType, mode = "ordered",
                stream = stream, id = id, totalBytes = total, fragmentBytes = size,
                fragmentCount = count, now = 0, deadline = 10 }))
            if receiver then assert.equals(receiver, resolved) else receiver = resolved end
            assert.is_true(admission:begin(sequence - 1))
            assert.is_true(admission:stageFragmentParent(window, id, blockId, total))
            assert.is_true(admission:stage(receiver, index, encoded:sub(offset, offset + length - 1)))
            if sequence == 2 then
                assert.is_true(admission:prepareFragment(receiver, output))
                assert.equals("abcd", receiver:peekCompletion())
            end
            assert.is_true(admission:commit())
            assert.is_true(block:acknowledge(fragment))
        end
        assert.equals(receiver, output:pop())
        local blockId, parentType, mode, stream, id = registry:getIdentity(receiver)
        assert.same({ 9, 16, "ordered", 1, parentId }, { blockId, parentType, mode, stream, id })
        assert.is_true(window:fulfillFragment(id, blockId, receiver))
        local deliveredId, payload, lease, _, deliveredBlock = window:pop()
        assert.equals(parentId, deliveredId)
        assert.equals("abcd", payload)
        assert.equals(blockId, deliveredBlock)
        assert.is_true(registry:complete(blockId))
        assert.is_true(lease:release().ok)
        assert.is_true(sender:completeBlock(parentId))
        admission:dispose()
        assert.is_true(window:dispose())
        assert.is_true(registry:retireBefore(blockId + 1))
        registry:dispose()
        assert.is_true(output:dispose().ok)
        acks:dispose()
        assert.is_true(sender:dispose())
        envelope:dispose()
        messages:dispose()
        fragments:dispose()
        writer:dispose()
        reader:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)
end)
