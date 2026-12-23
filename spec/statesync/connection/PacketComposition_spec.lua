--- Exercises manual packet primitive composition over an isolated in-memory datagram network.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local Envelope = require("statesync.connection.RoutingEnvelope")
local AckWindow = require("statesync.connection.AckWindow")
local PacketHeader = require("statesync.connection.PacketHeader")
local PacketTracker = require("statesync.connection.PacketTracker")
local PacketReferences = require("statesync.connection.PacketReferences")
local RttEstimator = require("statesync.connection.RttEstimator")
local Congestion = require("statesync.connection.Congestion")
local OrderedWindow = require("statesync.connection.OrderedWindow")
local ReliableSender = require("statesync.connection.ReliableSender")
local ReliableReceiver = require("statesync.connection.ReliableReceiver")
local MessageHeader = require("statesync.connection.MessageHeader")
local Schema = require("statesync.schema.Schema")
local MessageBinding = require("statesync.schema.MessageBinding")
local T = require("statesync.codec.WireTypes")

--- Registers an explicit memory-only primitive composition test.
--- @return nil
describe("Packet primitive composition", function()
    --- A payload is acknowledged only after the receiving side validates it.
    --- @return nil
    it("accounts for one acknowledged datagram and its measured round trip", function()
        local network = MemoryNetwork:new()
        local client, server = MemoryTransport:new({ network = network }), MemoryTransport:new({ network = network })
        local clientAddress = assert(client:bind("client", 10001).value)
        local serverAddress = assert(server:bind("server", 10002).value)
        local budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 4096 }) })
        local writer = Writer:new({ budget = budget, capacity = 512 })
        local reader = Reader:new({ budget = budget, maximumBytes = 512 })
        local clientWindow = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local serverWindow = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local header = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        local tracker = PacketTracker:new({ budget = budget, capacity = 4, maximumSequence = 255 })
        local rtt = RttEstimator:new({ budget = budget, minimumTimeout = 0.01,
            maximumTimeout = 2, initialTimeout = 1 })
        local congestion = Congestion:new({ budget = budget, minimumRate = 10, maximumRate = 1000,
            initialRate = 100, recoveryStep = 10, burst = 512, feedbackInterval = 0.1, now = 0 })

        assert.is_true(Envelope.writeConnected(writer, "test"))
        assert.is_true(header:write(writer, 1, 0, 0, clientWindow))
        assert.is_true(writer:writeUnsigned(7, 1))
        local slot = assert(tracker:begin(0, 0.1))
        local datagram = writer:finish()
        assert.is_true(congestion:begin(#datagram))
        assert.is_true(client:send(datagram, serverAddress).ok)
        assert.is_true(congestion:commit())
        assert.is_true(tracker:commit(slot, 0))

        local received, source = server:receive()
        assert.equals(clientAddress.key, source.key)
        local kind, tokenOffset, tokenLength, payloadOffset = Envelope.inspect(received)
        assert.equals("connected", kind)
        assert.equals("test", received:sub(tokenOffset, tokenOffset + tokenLength - 1))
        assert.is_true(reader:reset(received, payloadOffset))
        local ok, packetKind, _, sequence = header:read(reader)
        assert.is_true(ok)
        assert.equals(1, packetKind)
        assert.equals(7, reader:readUnsigned(1))
        assert.is_true(reader:finish().ok)
        assert.same({ true, "new" }, { serverWindow:record(sequence) })

        assert.is_true(writer:reset())
        assert.is_true(Envelope.writeConnected(writer, "test"))
        assert.is_true(header:write(writer, 0, 0, 0, serverWindow))
        assert.is_true(server:send(writer:finish(), clientAddress).ok)
        received, source = client:receive()
        assert.equals(serverAddress.key, source.key)
        kind, tokenOffset, tokenLength, payloadOffset = Envelope.inspect(received)
        assert.equals("connected", kind)
        assert.equals("test", received:sub(tokenOffset, tokenOffset + tokenLength - 1))
        assert.is_true(reader:reset(received, payloadOffset))
        assert.is_true(header:read(reader))
        assert.is_true(reader:finish().ok)
        assert.equals(1, tracker:acknowledge(header))
        local outcome, acknowledged, sentAt = tracker:poll()
        assert.equals("acked", outcome)
        assert.equals(0, acknowledged)
        assert.is_true(rtt:observe(sentAt, 0.25, 0.03))
        local estimate, variation, timeout = rtt:get()
        assert.near(0.12, estimate, 1e-12)
        assert.near(0.06, variation, 1e-12)
        assert.near(0.36, timeout, 1e-12)
        assert.is_true(congestion:feedback(0.25, false, estimate))
        local available, rate = congestion:get()
        assert.equals(512, available)
        assert.equals(110, rate)

        assert.is_true(congestion:dispose())
        assert.is_true(rtt:dispose())
        assert.is_true(tracker:dispose())
        header:dispose()
        clientWindow:dispose()
        serverWindow:dispose()
        writer:dispose()
        reader:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
        assert.is_true(client:close().ok)
        assert.is_true(server:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- A manually driven retransmission closes a gap without redelivering a duplicate.
    --- @return nil
    it("retains out-of-order frames across packet loss and retransmission", function()
        local network = MemoryNetwork:new()
        local client, server = MemoryTransport:new({ network = network }), MemoryTransport:new({ network = network })
        local clientAddress = assert(client:bind("client", 10001).value)
        local serverAddress = assert(server:bind("server", 10002).value)
        local budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 4096 }) })
        local writer = Writer:new({ budget = budget, capacity = 512 })
        local reader = Reader:new({ budget = budget, maximumBytes = 512 })
        local clientAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local serverAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local header = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        local tracker = PacketTracker:new({ budget = budget, capacity = 4, maximumSequence = 255 })
        local ordered = OrderedWindow:new({ budget = budget, capacity = 4, maximumBytes = 4, maximumSequence = 255 })
        local references = PacketReferences:new({ budget = budget, capacity = 4,
            referencesPerPacket = 1, maximumSequence = 255 })
        local reliable = ReliableSender:new({ budget = budget, capacity = 4, maximumBytes = 4,
            maximumSequence = 255, maximumRetries = 2 })
        assert.equals(0, reliable:enqueue("a", 0, 10))
        assert.equals(1, reliable:enqueue("b", 0, 10))
        local schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1, maximumBytes = 128 })
        schema:message("Example", "ordered", "events"):field("value", T.uint8)
        assert.is_true(schema:freeze())
        local bindingOptions = {
            schema = schema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 4, maximumReliableBytes = 4,
        }
        local senderBinding = MessageBinding:new(bindingOptions)
        local receiverBinding = MessageBinding:new(bindingOptions)
        assert.same({ "ready", 1 }, { senderBinding:step(1) })
        assert.same({ "ready", 1 }, { receiverBinding:step(1) })
        local typeId = assert(senderBinding:getId("Example"))
        local senderBody, senderMode = senderBinding:get(typeId)
        local streamId = assert(senderBinding:getStreamId(typeId))
        local message = MessageHeader:new({
            budget = budget, typeBits = 5, typeMaximum = 31, streamBits = 5, streamMaximum = 31,
            sequencedBits = 8, sequencedMaximum = 255, reliableBits = 8, reliableMaximum = 255,
            orderedBits = 8, orderedMaximum = 255,
        })

        --- Sends one ordered frame after reserving its packet outcome.
        --- @param sequence integer Non-reused packet ID.
        --- @param id integer Ordered message ID.
        --- @param payload integer One-byte message body.
        --- @return string datagram Complete transmitted bytes for optional duplicate delivery.
        local function send(sequence, id, payload)
            assert.equals(string.char(payload), reliable:prepare(id, sequence, 1))
            assert.is_true(references:begin(sequence))
            assert.is_true(references:add(1, id))
            assert.is_true(writer:reset())
            assert.is_true(Envelope.writeConnected(writer, "test"))
            assert.is_true(header:write(writer, 1, 0, sequence, clientAcks))
            assert.is_true(message:write(writer, senderMode, typeId, streamId, id))
            assert.is_true(senderBody:write(writer, payload))
            local slot = assert(tracker:begin(sequence, sequence))
            local datagram = writer:finish()
            assert.is_true(client:send(datagram, serverAddress).ok)
            assert.is_true(tracker:commit(slot, sequence))
            assert.is_true(references:commit(sequence))
            assert.is_true(reliable:commit(id))
            return datagram
        end

        --- Validates and stages one received packet before recording its acknowledgement.
        --- @param expected string Expected frame admission result.
        --- @return nil
        local function receiveFrame(expected)
            local datagram, source = server:receive()
            assert.equals(clientAddress.key, source.key)
            local kind, tokenOffset, tokenLength, offset = Envelope.inspect(datagram)
            assert.equals("connected", kind)
            assert.equals("test", datagram:sub(tokenOffset, tokenOffset + tokenLength - 1))
            assert.is_true(reader:reset(datagram, offset))
            local ok, packetKind, _, sequence = header:read(reader)
            assert.is_true(ok)
            assert.equals(1, packetKind)
            local admitted, classification = serverAcks:classify(sequence)
            assert.is_true(admitted)
            if classification == "duplicate" then
                assert.equals("packet_duplicate", expected)
                return
            end
            local typeOk, receivedType = message:readType(reader)
            assert.is_true(typeOk)
            local receiverBody, receiverMode = receiverBinding:get(receivedType)
            assert.is_not_nil(receiverBody)
            local frameOk, stream, id = message:readDelivery(reader, receiverMode)
            assert.is_true(frameOk)
            assert.equals(receiverBinding:getStreamId(receivedType), stream)
            local payload = receiverBody:readExact(reader)
            assert.is_not_nil(payload)
            assert.is_true(ordered:beginPacket())
            assert.same({ true, expected }, { ordered:stage(id, string.char(payload)) })
            assert.is_true(ordered:commitPacket())
            assert.is_true(serverAcks:record(sequence))
        end

        --- Sends and applies the receiver's current packet acknowledgement.
        --- @param sequence integer Reverse-direction packet ID.
        --- @param count integer Expected number of newly resolved sender packets.
        --- @return nil
        local function acknowledge(sequence, count)
            assert.is_true(writer:reset())
            assert.is_true(Envelope.writeConnected(writer, "test"))
            assert.is_true(header:write(writer, 0, 0, sequence, serverAcks))
            assert.is_true(server:send(writer:finish(), clientAddress).ok)
            local datagram, source = client:receive()
            assert.equals(serverAddress.key, source.key)
            local kind, _, _, offset = Envelope.inspect(datagram)
            assert.equals("connected", kind)
            assert.is_true(reader:reset(datagram, offset))
            assert.is_true(header:read(reader))
            assert.is_true(reader:finish().ok)
            assert.equals(count, tracker:acknowledge(header))
        end

        local duplicated = send(0, 1, 98)
        send(1, 0, 97)
        receiveFrame("new")
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { ordered:pop() })
        assert.is_not_nil(server:receive())
        acknowledge(0, 1)
        local outcome, acknowledged = tracker:poll()
        assert.equals("acked", outcome)
        assert.equals(0, acknowledged)
        assert.is_true(references:resolve(acknowledged, outcome))
        local referenceOutcome, packet, owner, messageId = references:poll()
        assert.same({ "acked", 0, 1, 1 }, { referenceOutcome, packet, owner, messageId })
        assert.is_true(reliable:acknowledge(messageId))
        assert.is_true(tracker:markLost(1))
        outcome, acknowledged = tracker:poll()
        assert.equals("lost", outcome)
        assert.is_true(references:resolve(acknowledged, outcome))
        assert.same({ "lost", 1, 1, 0 }, { references:poll() })
        send(2, 0, 97)
        receiveFrame("new")
        for expected = 0, 1 do
            local id, payload, lease = ordered:pop()
            assert.equals(expected, id)
            assert.equals(string.char(97 + expected), payload)
            assert.is_true(lease:release().ok)
        end
        assert.is_true(client:send(duplicated, serverAddress).ok)
        receiveFrame("packet_duplicate")
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { ordered:pop() })
        acknowledge(1, 1)
        outcome, acknowledged = tracker:poll()
        assert.equals("acked", outcome)
        assert.equals(2, acknowledged)
        assert.is_true(references:resolve(acknowledged, outcome))
        referenceOutcome, packet, owner, messageId = references:poll()
        assert.same({ "acked", 2, 1, 0 }, { referenceOutcome, packet, owner, messageId })
        assert.is_true(reliable:acknowledge(messageId))
        assert.is_true(references:dispose())
        assert.is_true(reliable:dispose())
        assert.is_true(ordered:dispose())
        assert.is_true(tracker:dispose())
        senderBinding:dispose()
        receiverBinding:dispose()
        schema:dispose()
        message:dispose()
        header:dispose()
        clientAcks:dispose()
        serverAcks:dispose()
        writer:dispose()
        reader:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
        assert.is_true(client:close().ok)
        assert.is_true(server:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- Reliable-unordered frames are delivered ahead of a gap and acknowledged once.
    --- @return nil
    it("composes reliable-unordered delivery and duplicate suppression", function()
        local network = MemoryNetwork:new()
        local client, server = MemoryTransport:new({ network = network }), MemoryTransport:new({ network = network })
        local clientAddress = assert(client:bind("client", 10001).value)
        local serverAddress = assert(server:bind("server", 10002).value)
        local budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 4096 }) })
        local writer = Writer:new({ budget = budget, capacity = 256 })
        local reader = Reader:new({ budget = budget, maximumBytes = 256 })
        local clientAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local serverAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local header = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        local message = MessageHeader:new({
            budget = budget, typeBits = 5, typeMaximum = 31, streamBits = 5, streamMaximum = 31,
            sequencedBits = 8, sequencedMaximum = 255, reliableBits = 8, reliableMaximum = 255,
            orderedBits = 8, orderedMaximum = 255,
        })
        local tracker = PacketTracker:new({ budget = budget, capacity = 2, maximumSequence = 255 })
        local references = PacketReferences:new({ budget = budget, capacity = 2,
            referencesPerPacket = 1, maximumSequence = 255 })
        local sender = ReliableSender:new({ budget = budget, capacity = 2, maximumBytes = 2,
            maximumSequence = 255, maximumRetries = 1 })
        local receiver = ReliableReceiver:new({ budget = budget, capacity = 2,
            maximumBytes = 2, maximumSequence = 255 })
        assert.equals(0, sender:enqueue("a", 0, 10))
        assert.equals(1, sender:enqueue("b", 0, 10))

        --- Submits one pre-admitted unfragmented reliable packet.
        --- @param sequence integer Packet sequence.
        --- @param id integer Reliable message ID.
        --- @return string datagram Sent bytes for duplicate injection.
        local function send(sequence, id)
            local payload = assert(sender:prepare(id, sequence, 1))
            assert.is_true(references:begin(sequence))
            assert.is_true(references:add(1, id))
            assert.is_true(writer:reset())
            assert.is_true(Envelope.writeConnected(writer, "test"))
            assert.is_true(header:write(writer, 1, 0, sequence, clientAcks))
            assert.is_true(message:write(writer, "reliable", 16, nil, id))
            assert.is_true(writer:writeUnsigned(payload:byte(), 1))
            local slot = assert(tracker:begin(sequence, sequence))
            local datagram = writer:finish()
            assert.is_true(client:send(datagram, serverAddress).ok)
            assert.is_true(tracker:commit(slot, sequence))
            assert.is_true(references:commit(sequence))
            assert.is_true(sender:commit(id))
            return datagram
        end

        --- Validates and stages a complete reliable packet before acknowledging it.
        --- @param expected string Expected frame admission result.
        --- @return nil
        local function receive(expected)
            local datagram, source = server:receive()
            assert.equals(clientAddress.key, source.key)
            local kind, _, _, offset = Envelope.inspect(datagram)
            assert.equals("connected", kind)
            assert.is_true(reader:reset(datagram, offset))
            local ok, _, _, sequence = header:read(reader)
            assert.is_true(ok)
            local admitted, classification = serverAcks:classify(sequence)
            assert.is_true(admitted)
            if classification == "duplicate" then
                assert.equals("packet_duplicate", expected)
                return
            end
            assert.same({ true, 16 }, { message:readType(reader) })
            local deliveryOk, stream, id = message:readDelivery(reader, "reliable")
            assert.is_true(deliveryOk)
            assert.is_nil(stream)
            local payload = string.char(reader:readUnsigned(1))
            assert.is_true(reader:finish().ok)
            assert.is_true(receiver:beginPacket())
            assert.same({ true, expected }, { receiver:stage(id, payload) })
            assert.is_true(receiver:commitPacket())
            assert.is_true(serverAcks:record(sequence))
        end

        local duplicated = send(0, 1)
        send(1, 0)
        receive("new")
        local id, payload, lease = receiver:pop()
        assert.equals(1, id)
        assert.equals("b", payload)
        assert.is_true(lease:release().ok)
        receive("new")
        id, payload, lease = receiver:pop()
        assert.equals(0, id)
        assert.equals("a", payload)
        assert.is_true(lease:release().ok)
        assert.is_true(client:send(duplicated, serverAddress).ok)
        receive("packet_duplicate")
        assert.same({ nil, nil, nil, "reliable_message_pending" }, { receiver:pop() })

        assert.is_true(writer:reset())
        assert.is_true(Envelope.writeConnected(writer, "test"))
        assert.is_true(header:write(writer, 0, 0, 0, serverAcks))
        assert.is_true(server:send(writer:finish(), clientAddress).ok)
        local datagram, source = client:receive()
        assert.equals(serverAddress.key, source.key)
        local _, _, _, offset = Envelope.inspect(datagram)
        assert.is_true(reader:reset(datagram, offset))
        assert.is_true(header:read(reader))
        assert.is_true(reader:finish().ok)
        assert.equals(2, tracker:acknowledge(header))
        for _ = 1, 2 do
            local outcome, sequence = tracker:poll()
            assert.equals("acked", outcome)
            assert.is_true(references:resolve(sequence, outcome))
            local referenceOutcome, _, owner, messageId = references:poll()
            assert.equals("acked", referenceOutcome)
            assert.equals(1, owner)
            assert.is_true(sender:acknowledge(messageId))
        end
        assert.is_true(receiver:dispose())
        assert.is_true(sender:dispose())
        assert.is_true(references:dispose())
        assert.is_true(tracker:dispose())
        message:dispose()
        header:dispose()
        clientAcks:dispose()
        serverAcks:dispose()
        writer:dispose()
        reader:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
        assert.is_true(client:close().ok)
        assert.is_true(server:close().ok)
        assert.is_true(network:dispose().ok)
    end)
end)
