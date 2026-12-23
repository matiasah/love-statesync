--- Exercises fragment retention across packet loss and acknowledged reassembly.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteWriter = require("statesync.codec.ByteWriter")
local ByteReader = require("statesync.codec.ByteReader")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local ReliableBlock = require("statesync.connection.ReliableBlock")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")
local PacketReferences = require("statesync.connection.PacketReferences")
local FragmentHeader = require("statesync.connection.FragmentHeader")

--- Registers explicit fragment primitive composition tests.
--- @return nil
describe("Fragment primitive composition", function()
    --- A lost fragment is retried and the parent retires only after complete reassembly.
    --- @return nil
    it("reassembles reordered fragments after a packet loss", function()
        local budget = Budget:new({ limits = Limits:new({ items = 256, bytes = 64 }) })
        local sender = ReliableBlock:new({ budget = budget, payload = "abcdefg", fragmentBytes = 3,
            maximumFragments = 3, maximumRetries = 2, now = 0, deadline = 10 })
        local receiver = FragmentReceiver:new({ budget = budget, totalBytes = 7, fragmentBytes = 3,
            maximumFragments = 3, now = 0, deadline = 10 })
        local references = PacketReferences:new({ budget = budget, capacity = 2,
            referencesPerPacket = 1, maximumSequence = 10 })
        local writer = ByteWriter:new({ budget = budget, capacity = 8 })
        local reader = ByteReader:new({ budget = budget, maximumBytes = 8 })
        local header = FragmentHeader:new({ budget = budget, blockBits = 8, blockMaximum = 255,
            indexBits = 2, indexMaximum = 3, countBits = 3, countMaximum = 5 })
        local network = MemoryNetwork:new()
        local client, server = MemoryTransport:new({ network = network }), MemoryTransport:new({ network = network })
        local clientAddress = assert(client:bind("client", 10001).value)
        local serverAddress = assert(server:bind("server", 10002).value)

        --- Submits one pre-admitted fragment and resolves its packet outcome.
        --- @param sequence integer Non-reused packet sequence and monotonic test time.
        --- @param index integer Zero-based fragment index.
        --- @param deliver boolean Whether this packet reaches the receiver.
        --- @param final boolean Whether this packet completes the receiver.
        --- @return nil
        local function send(sequence, index, deliver, final)
            local payload, offset, length = sender:prepare(index, sequence, 1)
            assert.is_not_nil(payload)
            assert.is_true(writer:reset())
            assert.is_true(header:write(writer, 9, index, 3))
            assert.is_true(writer:writeBytesSlice(payload, offset, length))
            local datagram = writer:finish()
            assert.is_true(references:begin(sequence))
            assert.is_true(references:add(1, 4, index))
            assert.is_true(client:send(datagram, serverAddress).ok)
            assert.is_true(references:commit(sequence))
            assert.is_true(sender:commit(index))
            local received, source = server:receive()
            assert.equals(clientAddress.key, source.key)
            if deliver then
                assert.is_true(reader:reset(received))
                assert.same({ true, 9, index, 3 }, { header:read(reader) })
                local fragment = reader:readBytes(length)
                assert.is_true(reader:finish().ok)
                assert.is_true(receiver:beginPacket())
                assert.same({ true, "new" }, { receiver:stage(index, fragment) })
                if final then
                    assert.same({ false, "fragment_output_not_ready" }, { receiver:commitPacket() })
                    assert.is_true(receiver:prepareCompletion())
                end
                assert.is_true(receiver:commitPacket())
            end
            local outcome = deliver and "acked" or "lost"
            assert.is_true(references:resolve(sequence, outcome))
            local actual, packet, owner, message, fragmentIndex = references:poll()
            assert.same({ outcome, sequence, 1, 4, index }, { actual, packet, owner, message, fragmentIndex })
            if deliver then
                local accepted, status = sender:acknowledge(fragmentIndex)
                assert.is_true(accepted)
                if final then assert.equals("complete", status) else assert.is_nil(status) end
            end
        end

        send(0, 2, true, false)
        send(1, 0, false, false)
        send(2, 1, true, false)
        assert.same({ 1, 3, 0 }, { sender:getStatus() })
        send(3, 0, true, true)
        assert.same({ 0, 3, 1 }, { sender:getStatus() })
        local payload, lease = receiver:take()
        assert.equals("abcdefg", payload)
        assert.is_true(lease:release().ok)
        assert.is_true(sender:dispose())
        assert.is_true(receiver:dispose())
        assert.is_true(references:dispose())
        header:dispose()
        writer:dispose()
        reader:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
        assert.is_true(client:close().ok)
        assert.is_true(server:close().ok)
        assert.is_true(network:dispose().ok)
    end)
end)
