--- Exercises authenticated established-packet receive ordering with a test-only verifier.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local RingBuffer = require("statesync.core.RingBuffer")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local MessageBinding = require("statesync.schema.MessageBinding")
local Address = require("statesync.transport.Address")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local Envelope = require("statesync.connection.RoutingEnvelope")
local AckWindow = require("statesync.connection.AckWindow")
local PacketHeader = require("statesync.connection.PacketHeader")
local MessageHeader = require("statesync.connection.MessageHeader")
local PacketTracker = require("statesync.connection.PacketTracker")
local PacketAdmission = require("statesync.connection.PacketAdmission")
local PacketReceiver = require("statesync.connection.PacketReceiver")
local PacketVerifier = require("statesync.connection.PacketVerifier")
local ConnectionReceiver = require("statesync.connection.ConnectionReceiver")

--- @class TestPacketVerifier:SyncPacketVerifier
--- @field expected string? Exact datagram accepted by this test fixture.
--- @field calls integer Number of verification calls.
--- @field fail boolean Whether to inject a provider exception.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestVerifier = Class.define("TestPacketVerifier", PacketVerifier)

--- Creates a test-only exact-byte verifier; this is not cryptographic protection.
--- @return TestPacketVerifier verifier Test fixture.
function TestVerifier:new()
    local owner = PacketVerifier.new(self)
    owner.calls, owner.fail = 0, false
    return owner
end

--- Supplies a test-only tag length.
--- @param _self TestPacketVerifier Test fixture.
--- @return integer bytes Fixed fixture tag bytes.
function TestVerifier.getTagBytes(_self)
    return 4
end

--- Matches one exact fixture datagram without providing cryptographic security.
--- @param datagram string Complete fixture datagram.
--- @return boolean valid Whether it matches the configured fixture.
function TestVerifier:verify(datagram)
    self.calls = self.calls + 1
    if self.fail then error("injected_verifier_failure") end
    return datagram == self.expected
end

--- Registers protected receive-ordering cases.
--- @return nil
describe("ConnectionReceiver", function()
    local budget, schema, binding, reader, writer, messageHeader, header, receiveAcks, peerAcks
    local tracker, admission, output, packets, verifier, connection, peer, releaseCodec
    local originalAbort, originalAcknowledge, derive, release, network, transports

    --- Creates one pre-established receive direction and one outstanding sent packet.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 8192 }) })
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1, maximumBytes = 128 })
        schema:message("Example", "unreliable"):field("value", T.bool)
        assert.is_true(schema:freeze())
        binding = MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 1, maximumReliableBytes = 1 })
        assert.same({ "ready", 1 }, { binding:step(1) })
        releaseCodec = assert(binding:get(16))
        reader = Reader:new({ budget = budget, maximumBytes = 128 })
        writer = Writer:new({ budget = budget, capacity = 128 })
        header = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        messageHeader = MessageHeader:new({
            budget = budget, typeBits = 5, typeMaximum = 31, streamBits = 5, streamMaximum = 31,
            sequencedBits = 8, sequencedMaximum = 255, reliableBits = 8, reliableMaximum = 255,
            orderedBits = 8, orderedMaximum = 255,
        })
        receiveAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        peerAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        tracker = PacketTracker:new({ budget = budget, capacity = 2, maximumSequence = 255 })
        local slot = assert(tracker:begin(0, 0))
        assert.is_true(tracker:commit(slot, 0))
        admission = PacketAdmission:new({ budget = budget, acknowledgements = receiveAcks, maximumOwners = 1 })
        output = RingBuffer:new({ budget = budget, capacity = 2, maximumBytes = 32 })
        packets = PacketReceiver:new({ budget = budget, header = messageHeader, admission = admission,
            output = output, maximumFrames = 2, maximumFrameBytes = 16, bindings = {
                { typeId = 16, mode = "unreliable", codec = releaseCodec },
            } })
        verifier = TestVerifier:new()
        transports = {}
        originalAbort = PacketAdmission.abort
        originalAcknowledge, derive, release = PacketTracker.acknowledge, LoggerFactory.derive, Reservation.release
        peer = Address:new("127.0.0.1", 25001)
        connection = ConnectionReceiver:new({
            budget = budget, verifier = verifier, peer = peer, token = "test", reader = reader, header = header,
            packets = packets, tracker = tracker, dataKind = 1, maximumDatagramBytes = 128,
        })
    end)

    --- Retires all fixture-owned capabilities.
    --- @return nil
    after_each(function()
        PacketAdmission.abort = originalAbort
        PacketTracker.acknowledge, LoggerFactory.derive, Reservation.release = originalAcknowledge, derive, release
        connection:dispose()
        connection:dispose()
        for _, transport in ipairs(transports) do assert.is_true(transport:close().ok) end
        if network then assert.is_true(network:dispose().ok); network = nil end
        verifier:dispose()
        packets:dispose()
        admission:dispose()
        while output:pop() do end
        assert.is_true(output:dispose().ok)
        if tracker:poll() == nil then assert.is_true(tracker:markLost(0)); assert.equals("lost", tracker:poll()) end
        assert.is_true(tracker:dispose())
        peerAcks:dispose()
        receiveAcks:dispose()
        messageHeader:dispose()
        header:dispose()
        writer:dispose()
        reader:dispose()
        binding:dispose()
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Encodes a connected packet with an explicitly test-only tag.
    --- @param flags integer Additional connected-header flags.
    --- @param body integer Encoded boolean body byte.
    --- @return string datagram Complete fixture datagram.
    local function datagram(flags, body)
        assert.is_true(writer:reset())
        assert.is_true(Envelope.writeConnected(writer, "test"))
        assert.is_true(header:write(writer, 1, flags, 0, peerAcks))
        assert.is_true(messageHeader:write(writer, "unreliable", 16, nil, nil))
        assert.is_true(writer:writeUnsigned(body, 1))
        assert.is_true(writer:writeBytes("TAG!"))
        return writer:finish()
    end

    --- Routing and verification must precede all packet and ACK state changes.
    --- @return nil
    it("verifies the complete datagram before admitting frames and applying peer ACKs", function()
        assert.is_true(peerAcks:record(0))
        local bytes = datagram(0, 1)
        verifier.expected = bytes
        assert.same({ false, "connection_peer_mismatch" },
            { connection:receive(bytes, Address:new("127.0.0.1", 25002)) })
        assert.same({ false, "connection_route_mismatch" }, { connection:receive("\29nope" .. bytes:sub(6), peer) })
        assert.equals(0, verifier.calls)
        assert.same({ false, "packet_authentication_failed" },
            { connection:receive(bytes:sub(1, #bytes - 1) .. "?", peer) })
        assert.same({ false, 0 }, { receiveAcks:getAck() })
        assert.same({ nil, nil, nil, "packet_outcome_empty" }, { tracker:poll() })
        assert.is_nil(output:pop())
        assert.same({ true, "new", 1 }, { connection:receive(bytes, peer) })
        assert.same({ true, 0 }, { receiveAcks:getAck() })
        assert.equals("\16\1", output:pop())
        assert.same({ true, "duplicate", 0 }, { connection:receive(bytes, peer) })
    end)

    --- Bad authenticated bodies and impossible ACKs must leave both owners unchanged.
    --- @return nil
    it("preflights the ACK and rejects a malformed body without publishing either", function()
        assert.is_true(peerAcks:record(0))
        local malformed = datagram(0, 2)
        verifier.expected = malformed
        assert.same({ false, "nonzero_padding" }, { connection:receive(malformed, peer) })
        assert.same({ false, 0 }, { receiveAcks:getAck() })
        assert.same({ nil, nil, nil, "packet_outcome_empty" }, { tracker:poll() })
        assert.is_nil(output:pop())
        local truncated = malformed:sub(1, 6) .. "TAG!"
        verifier.expected = truncated
        assert.same({ false, "truncated_input" }, { connection:receive(truncated, peer) })
        assert.same({ false, 0 }, { receiveAcks:getAck() })
        assert.is_true(peerAcks:record(1))
        local unsent = datagram(0, 1)
        verifier.expected = unsent
        assert.same({ false, "ack_unsent_packet" }, { connection:receive(unsent, peer) })
        assert.same({ false, 0 }, { receiveAcks:getAck() })
        assert.same({ nil, nil, nil, "packet_outcome_empty" }, { tracker:poll() })
        assert.is_nil(output:pop())
    end)

    --- Provider exceptions are terminal, and unsupported flags do not admit packets.
    --- @return nil
    it("fails closed on verifier errors and unsupported flags", function()
        local bytes = datagram(2, 1)
        verifier.expected = bytes
        assert.same({ false, "unsupported_connected_packet" }, { connection:receive(bytes, peer) })
        assert.same({ false, 0 }, { receiveAcks:getAck() })
        verifier.fail = true
        assert.same({ false, "packet_verifier_failed" }, { connection:receive(bytes, peer) })
        assert.same({ false, "connection_receiver_closed" }, { connection:receive(bytes, peer) })
        assert.same({ nil, nil, nil, "packet_outcome_empty" }, { tracker:poll() })
    end)

    --- Backpressure must not resolve the peer ACK until the packet can be admitted.
    --- @return nil
    it("retries after bounded output pressure without acknowledging the rejected packet", function()
        assert.is_true(peerAcks:record(0))
        local bytes = datagram(0, 1)
        verifier.expected = bytes
        assert.is_true(output:push("first", 5).ok)
        assert.is_true(output:push("second", 6).ok)
        assert.same({ false, "packet_output_full" }, { connection:receive(bytes, peer) })
        assert.same({ false, 0 }, { receiveAcks:getAck() })
        assert.same({ nil, nil, nil, "packet_outcome_empty" }, { tracker:poll() })
        assert.equals("first", output:pop())
        assert.same({ true, "new", 1 }, { connection:receive(bytes, peer) })
        assert.equals("second", output:pop())
        assert.equals("\16\1", output:pop())
    end)

    --- Failed rollback remains fenced until explicitly retried.
    --- @return nil
    it("retains a failed rollback for retry without releasing its verifier", function()
        local bytes = datagram(0, 2)
        verifier.expected = bytes
        PacketAdmission.abort = function() return false, "injected_abort_failure" end
        assert.same({ false, "packet_rollback_failed", "nonzero_padding" }, { connection:receive(bytes, peer) })
        PacketAdmission.abort = originalAbort
        assert.same({ false, "connection_receiver_in_use" }, { connection:receive(bytes, peer) })
        assert.has_error(function() connection:dispose() end, "connection_receiver_in_use")
        assert.has_error(function() verifier:dispose() end, "packet_verifier_in_use")
        assert.is_true(connection:abort())
        assert.same({ false, 0 }, { receiveAcks:getAck() })
        assert.same({ nil, nil, nil, "packet_outcome_empty" }, { tracker:poll() })
    end)

    --- A verifier is exclusively acquired by one receive direction.
    --- @return nil
    it("prevents a verifier from being shared or closed while borrowed", function()
        assert.has_error(function()
            ConnectionReceiver:new({
                budget = budget, verifier = verifier, peer = peer, token = "test", reader = reader,
                header = header, packets = packets, tracker = tracker, dataKind = 1, maximumDatagramBytes = 128,
            })
        end, "packet_verifier_in_use")
        assert.has_error(function() verifier:dispose() end, "packet_verifier_in_use")
    end)

    --- A transport-delivered datagram follows the same protected receive path.
    --- @return nil
    it("admits a verified datagram received from memory transport", function()
        connection:dispose()
        network = MemoryNetwork:new()
        local client, server = MemoryTransport:new({ network = network }), MemoryTransport:new({ network = network })
        transports = { client, server }
        local clientAddress = assert(client:bind("client", 24001).value)
        local serverAddress = assert(server:bind("server", 24002).value)
        connection = ConnectionReceiver:new({
            budget = budget, verifier = verifier, peer = clientAddress, token = "test", reader = reader,
            header = header, packets = packets, tracker = tracker, dataKind = 1, maximumDatagramBytes = 128,
        })
        assert.is_true(peerAcks:record(0))
        local bytes = datagram(0, 1)
        verifier.expected = bytes
        assert.is_true(client:send(bytes, serverAddress).ok)
        local received, source = server:receive()
        assert.same({ true, "new", 1 }, { connection:receive(received, source) })
        assert.equals("\16\1", output:pop())
    end)

    --- An impossible late ACK failure must permanently fence the receive path.
    --- @return nil
    it("fences the connection if ACK publication fails after body admission", function()
        local bytes = datagram(0, 1)
        verifier.expected = bytes
        PacketTracker.acknowledge = function() return nil, "injected_ack_failure" end
        assert.same({ false, "connection_receiver_ack_invariant" }, { connection:receive(bytes, peer) })
        PacketTracker.acknowledge = originalAcknowledge
        assert.same({ true, 0 }, { receiveAcks:getAck() })
        assert.equals("\16\1", output:pop())
        assert.same({ false, "connection_receiver_closed" }, { connection:receive(bytes, peer) })
    end)

    --- Constructor cleanup failures retain remaining accounting for explicit retirement.
    --- @return nil
    it("retains a failed constructor rollback for retry", function()
        connection:dispose()
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(ConnectionReceiver.new, ConnectionReceiver, {
            budget = budget, verifier = verifier, peer = peer, token = "test", reader = reader,
            header = header, packets = packets, tracker = tracker, dataKind = 1, maximumDatagramBytes = 128,
        })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        connection = partial
        assert.same({ false, "connection_receiver_closed" }, { connection:receive("", peer) })
        connection:dispose()
    end)
end)
