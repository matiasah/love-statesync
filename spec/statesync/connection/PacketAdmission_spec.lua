--- Exercises atomic reliable admission across multiple owners in one datagram.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local RingBuffer = require("statesync.core.RingBuffer")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local Envelope = require("statesync.connection.RoutingEnvelope")
local AckWindow = require("statesync.connection.AckWindow")
local PacketHeader = require("statesync.connection.PacketHeader")
local MessageHeader = require("statesync.connection.MessageHeader")
local ReliableReceiver = require("statesync.connection.ReliableReceiver")
local OrderedWindow = require("statesync.connection.OrderedWindow")
local SequencedWindow = require("statesync.connection.SequencedWindow")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")
local PacketAdmission = require("statesync.connection.PacketAdmission")

--- Registers an in-memory packet admission integration case.
--- @return nil
describe("Coalesced packet admission", function()
    --- A final fragment cannot publish another reliable frame or its packet ACK early.
    --- @return nil
    it("atomically admits fragments with other reliable frames", function()
        local budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 32 }) })
        local acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 2 })
        local fragments = FragmentReceiver:new({ budget = budget, totalBytes = 4, fragmentBytes = 2,
            maximumFragments = 2, now = 0, deadline = 10 })
        local reliable = ReliableReceiver:new({ budget = budget, capacity = 1, maximumBytes = 1,
            maximumSequence = 255 })
        local output = RingBuffer:new({ budget = budget, capacity = 1, maximumBytes = 4 })

        assert.same({ true, "new" }, { admission:begin(0) })
        assert.same({ true, "new" }, { admission:stage(fragments, 0, "ab") })
        assert.is_true(admission:commit())
        assert.same({ true, 0 }, { acks:getAck() })

        assert.same({ true, "new" }, { admission:begin(1) })
        assert.same({ true, "new" }, { admission:stage(fragments, 1, "cd") })
        assert.same({ true, "new" }, { admission:stage(reliable, 0, "x") })
        assert.is_false(admission:stage(reliable, 1, "y"))
        assert.is_true(admission:abort())
        assert.same({ 1, 2, 2, 0, false }, { fragments:getStatus() })
        assert.same({ true, 0 }, { acks:getAck() })

        assert.same({ true, "new" }, { admission:begin(1) })
        assert.same({ true, "new" }, { admission:stage(reliable, 0, "x") })
        assert.same({ true, "new" }, { admission:stage(fragments, 1, "cd") })
        assert.same({ false, "fragment_output_not_ready" }, { admission:commit() })
        assert.same({ true, 0 }, { acks:getAck() })
        assert.same({ nil, nil, nil, "reliable_receiver_in_use" }, { reliable:pop() })
        assert.is_true(output:push(false, 0).ok)
        assert.is_true(fragments:prepareCompletion())
        assert.is_true(admission:commit())
        assert.same({ true, 1 }, { acks:getAck() })
        local payload, lease = fragments:take()
        assert.equals("abcd", payload)
        assert.is_false(output:pop())
        assert.is_true(output:push(payload, #payload).ok)
        assert.equals("abcd", output:pop())
        assert.is_true(lease:release().ok)
        local id
        id, payload, lease = reliable:pop()
        assert.equals(0, id)
        assert.equals("x", payload)
        assert.is_true(lease:release().ok)

        admission:dispose()
        assert.is_true(fragments:dispose())
        assert.is_true(reliable:dispose())
        assert.is_true(output:dispose().ok)
        acks:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- A full ordered queue must not expose or acknowledge a staged reliable message.
    --- @return nil
    it("rolls back all reliable obligations before retrying the same packet", function()
        local budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
        local network = MemoryNetwork:new()
        local client = MemoryTransport:new({ network = network })
        local server = MemoryTransport:new({ network = network })
        local clientAddress = assert(client:bind("client", 23001).value)
        local serverAddress = assert(server:bind("server", 23002).value)
        local writer = Writer:new({ budget = budget, capacity = 128 })
        local reader = Reader:new({ budget = budget, maximumBytes = 128 })
        local senderAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local receiverAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = receiverAcks, maximumOwners = 2 })
        local header = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        local messages = MessageHeader:new({
            budget = budget, typeBits = 5, typeMaximum = 31, streamBits = 5, streamMaximum = 31,
            sequencedBits = 8, sequencedMaximum = 255, reliableBits = 8, reliableMaximum = 255,
            orderedBits = 8, orderedMaximum = 255,
        })
        local reliable = ReliableReceiver:new({ budget = budget, capacity = 2,
            maximumBytes = 2, maximumSequence = 255 })
        local ordered = OrderedWindow:new({ budget = budget, capacity = 2,
            maximumBytes = 1, maximumSequence = 255 })

        assert.is_true(ordered:beginPacket())
        assert.same({ true, "new" }, { ordered:stage(0, "x") })
        assert.is_true(ordered:commitPacket())

        assert.is_true(Envelope.writeConnected(writer, "test"))
        assert.is_true(header:write(writer, 1, 0, 0, senderAcks))
        assert.is_true(messages:write(writer, "reliable", 16, nil, 0))
        assert.is_true(writer:writeUnsigned(97, 1))
        assert.is_true(messages:write(writer, "ordered", 17, 1, 1))
        assert.is_true(writer:writeUnsigned(98, 1))
        local datagram = writer:finish()

        --- Parses and stages both frames before recording the packet acknowledgement.
        --- @return boolean admitted Whether both reliable obligations were retained.
        --- @return string? reason Admission refusal when the ordered queue is full.
        local function receive()
            local bytes, source = server:receive()
            assert.equals(clientAddress.key, source.key)
            local kind, _, _, offset = Envelope.inspect(bytes)
            assert.equals("connected", kind)
            assert.is_true(reader:reset(bytes, offset))
            local ok, _, _, sequence = header:read(reader)
            assert.is_true(ok)
            assert.same({ true, "new" }, { admission:begin(sequence) })
            assert.same({ true, 16 }, { messages:readType(reader) })
            local reliableOk, _, reliableId = messages:readDelivery(reader, "reliable")
            assert.is_true(reliableOk)
            local reliablePayload = string.char(reader:readUnsigned(1))
            assert.same({ true, 17 }, { messages:readType(reader) })
            local orderedOk, stream, orderedId = messages:readDelivery(reader, "ordered")
            assert.is_true(orderedOk)
            assert.equals(1, stream)
            local orderedPayload = string.char(reader:readUnsigned(1))
            assert.is_true(reader:finish().ok)

            assert.same({ true, "new" }, { admission:stage(reliable, reliableId, reliablePayload) })
            local admitted, reason = admission:stage(ordered, orderedId, orderedPayload)
            if not admitted then
                assert.is_true(admission:abort())
                return false, reason
            end
            assert.is_true(admission:commit())
            return true
        end

        assert.is_true(client:send(datagram, serverAddress).ok)
        assert.same({ false, "ordered_bytes_full" }, { receive() })
        assert.same({ false, 0 }, { receiverAcks:getAck() })
        assert.same({ nil, nil, nil, "reliable_message_pending" }, { reliable:pop() })
        local id, payload, lease = ordered:pop()
        assert.equals(0, id)
        assert.equals("x", payload)
        assert.is_true(lease:release().ok)

        assert.is_true(client:send(datagram, serverAddress).ok)
        assert.is_true(receive())
        assert.same({ true, 0 }, { receiverAcks:getAck() })
        id, payload, lease = reliable:pop()
        assert.equals(0, id)
        assert.equals("a", payload)
        assert.is_true(lease:release().ok)
        id, payload, lease = ordered:pop()
        assert.equals(1, id)
        assert.equals("b", payload)
        assert.is_true(lease:release().ok)

        admission:dispose()
        assert.is_true(reliable:dispose())
        assert.is_true(ordered:dispose())
        messages:dispose()
        header:dispose()
        receiverAcks:dispose()
        senderAcks:dispose()
        reader:dispose()
        writer:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
        assert.is_true(client:close().ok)
        assert.is_true(server:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- Owner limits fence a packet without acknowledging or publishing its first frame.
    --- @return nil
    it("bounds participants and recognizes committed packet duplicates", function()
        local budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 16 }) })
        local acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 1 })
        local reliable = ReliableReceiver:new({ budget = budget, capacity = 2,
            maximumBytes = 2, maximumSequence = 255 })
        local ordered = OrderedWindow:new({ budget = budget, capacity = 2,
            maximumBytes = 2, maximumSequence = 255 })

        assert.same({ true, "new" }, { admission:begin(3) })
        assert.same({ true, "new" }, { admission:stage(reliable, 0, "a") })
        assert.same({ false, "packet_admission_owners_full" }, { admission:stage(ordered, 0, "b") })
        assert.same({ false, "packet_admission_rejected" }, { admission:commit() })
        assert.same({ false, 0 }, { acks:getAck() })
        assert.is_true(admission:abort())

        assert.same({ true, "new" }, { admission:begin(3) })
        assert.same({ true, "new" }, { admission:stage(reliable, 0, "a") })
        assert.same({ true, "duplicate" }, { admission:stage(reliable, 0, "a") })
        assert.is_true(admission:commit())
        assert.same({ true, "duplicate" }, { admission:begin(3) })
        assert.same({ false, "packet_admission_not_started" }, { admission:abort() })
        local id, payload, lease = reliable:pop()
        assert.equals(0, id)
        assert.equals("a", payload)
        assert.is_true(lease:release().ok)
        admission:dispose()
        assert.is_true(reliable:dispose())
        assert.is_true(ordered:dispose())
        acks:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- A failed payload release keeps both packet and participant fenced for retry.
    --- @return nil
    it("retries rollback without acknowledging the packet", function()
        local budget = Budget:new({ limits = Limits:new({ items = 64, bytes = 8 }) })
        local acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 1 })
        local reliable = ReliableReceiver:new({ budget = budget, capacity = 1,
            maximumBytes = 1, maximumSequence = 255 })
        assert.same({ true, "new" }, { admission:begin(0) })
        assert.same({ true, "new" }, { admission:stage(reliable, 0, "a") })
        local release = Reservation.release
        Reservation.release = function() error("injected_release_failure") end
        local aborted, reason = admission:abort()
        Reservation.release = release
        assert.is_false(aborted)
        assert.equals("packet_admission_rollback_failed", reason)
        assert.same({ false, "packet_admission_in_use" }, { admission:commit() })
        assert.same({ false, 0 }, { acks:getAck() })
        assert.is_true(admission:abort())
        admission:dispose()
        assert.is_true(reliable:dispose())
        acks:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Violating the exclusive borrow permanently fences the coordinator.
    --- @return nil
    it("fences changed acknowledgement and receiver owners", function()
        local budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 8 }) })
        local acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local reliable = ReliableReceiver:new({ budget = budget, capacity = 1,
            maximumBytes = 1, maximumSequence = 255 })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 1 })
        assert.same({ true, "new" }, { admission:begin(0) })
        assert.same({ true, "new" }, { admission:stage(reliable, 0, "a") })
        assert.same({ true, "new" }, { acks:record(0) })
        assert.same({ false, "packet_admission_window_changed" }, { admission:commit() })
        assert.is_true(admission:abort())
        assert.same({ false, "packet_admission_closed" }, { admission:begin(1) })
        admission:dispose()

        admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 1 })
        assert.same({ true, "new" }, { admission:begin(1) })
        assert.same({ true, "new" }, { admission:stage(reliable, 0, "a") })
        assert.is_true(reliable:abortPacket())
        assert.same({ false, "packet_admission_owner_changed" }, { admission:commit() })
        assert.is_true(admission:abort())
        assert.same({ false, "packet_admission_closed" }, { admission:begin(1) })
        admission:dispose()
        assert.is_true(reliable:dispose())
        acks:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Sequence progress is transactional alongside reliable obligations.
    --- @return nil
    it("rolls back and commits sequenced stream progress with reliable messages", function()
        local budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 8 }) })
        local acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 2 })
        local reliable = ReliableReceiver:new({ budget = budget, capacity = 1,
            maximumBytes = 1, maximumSequence = 255 })
        local sequenced = SequencedWindow:new({ budget = budget, maximumSequence = 255 })
        assert.same({ true, "new" }, { admission:begin(0) })
        assert.same({ true, "new" }, { admission:stage(sequenced, 5, nil) })
        assert.same({ false, "invalid_reliable_payload" }, { admission:stage(reliable, 0, "too long") })
        assert.is_true(admission:abort())
        assert.is_nil(sequenced:getHighest())
        assert.same({ false, 0 }, { acks:getAck() })

        assert.same({ true, "new" }, { admission:begin(0) })
        assert.same({ true, "new" }, { admission:stage(sequenced, 5, nil) })
        assert.same({ true, "new" }, { admission:stage(reliable, 0, "a") })
        assert.is_true(admission:commit())
        assert.equals(5, sequenced:getHighest())
        local _, _, lease = reliable:pop()
        assert.is_true(lease:release().ok)
        assert.same({ true, "new" }, { admission:begin(1) })
        assert.same({ true, "stale" }, { admission:stage(sequenced, 4, nil) })
        assert.is_true(admission:commit())
        assert.equals(5, sequenced:getHighest())
        admission:dispose()
        assert.is_true(sequenced:dispose())
        assert.is_true(reliable:dispose())
        acks:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)
end)
