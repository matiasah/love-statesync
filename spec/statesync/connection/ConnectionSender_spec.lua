--- Exercises established packet submission through a bounded memory transport.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Writer = require("statesync.codec.ByteWriter")
local Reader = require("statesync.codec.ByteReader")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local UdpTransport = require("statesync.transport.UdpTransport")
local Envelope = require("statesync.connection.RoutingEnvelope")
local AckWindow = require("statesync.connection.AckWindow")
local PacketHeader = require("statesync.connection.PacketHeader")
local PacketTracker = require("statesync.connection.PacketTracker")
local PacketReferences = require("statesync.connection.PacketReferences")
local PacketSigner = require("statesync.connection.PacketSigner")
local ConnectionSender = require("statesync.connection.ConnectionSender")
local Congestion = require("statesync.connection.Congestion")
local PacketAdmission = require("statesync.connection.PacketAdmission")
local PacketReceiver = require("statesync.connection.PacketReceiver")
local ConnectionReceiver = require("statesync.connection.ConnectionReceiver")
local PacketVerifier = require("statesync.connection.PacketVerifier")
local MessageHeader = require("statesync.connection.MessageHeader")
local RingBuffer = require("statesync.core.RingBuffer")
local Schema = require("statesync.schema.Schema")
local MessageBinding = require("statesync.schema.MessageBinding")
local T = require("statesync.codec.WireTypes")
local Result = require("statesync.core.Result")

--- @class TestPacketSigner:SyncPacketSigner
--- @field fail boolean Whether signing raises an injected failure.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestSigner = Class.define("TestPacketSigner", PacketSigner)

--- Constructs a non-cryptographic signer used only in tests.
--- @return TestPacketSigner signer Fixture signer.
function TestSigner:new()
    local owner = PacketSigner.new(self)
    owner.fail = false
    return owner
end

--- Supplies the fixture's tag length.
--- @param _self TestPacketSigner Fixture signer.
--- @return integer bytes Fixed fixture tag length.
function TestSigner.getTagBytes(_self)
    return 4
end

--- Emits a constant tag; this fixture provides no cryptographic protection.
--- @param _datagram string Borrowed fixture bytes.
--- @return string tag Constant test tag.
function TestSigner:sign(_datagram)
    if self.fail then error("injected_signer_failure") end
    return "TAG!"
end

--- @class TestPacketSendVerifier:SyncPacketVerifier
--- @field expected string? Exact datagram accepted by this test fixture.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestVerifier = Class.define("TestPacketSendVerifier", PacketVerifier)

--- Constructs a non-cryptographic verifier used only in tests.
--- @return TestPacketSendVerifier verifier Fixture verifier.
function TestVerifier:new()
    return PacketVerifier.new(self)
end

--- Supplies the fixture's tag length.
--- @param _self TestPacketSendVerifier Fixture verifier.
--- @return integer bytes Fixed fixture tag length.
function TestVerifier.getTagBytes(_self)
    return 4
end

--- Accepts only the fixture's expected bytes without cryptographic protection.
--- @param datagram string Borrowed fixture bytes.
--- @return boolean valid Whether the fixture matches.
function TestVerifier:verify(datagram)
    return datagram == self.expected
end

--- Registers established send integration cases.
--- @return nil
describe("ConnectionSender", function()
    local budget, network, client, server, clientAddress, serverAddress, writer, reader, header, acks, peerAcks
    local tracker, references, congestion, signer, sender, originalCancel, udpOwners

    --- Creates a selected profile and bounded in-memory transport pair.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 8192 }) })
        network = MemoryNetwork:new({ maximumQueuedDatagrams = 1 })
        client, server = MemoryTransport:new({ network = network }), MemoryTransport:new({ network = network })
        clientAddress = assert(client:bind("client", 24001).value)
        serverAddress = assert(server:bind("server", 24002).value)
        writer = Writer:new({ budget = budget, capacity = 128 })
        reader = Reader:new({ budget = budget, maximumBytes = 128 })
        header = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        peerAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        tracker = PacketTracker:new({ budget = budget, capacity = 4, maximumSequence = 255 })
        references = PacketReferences:new({ budget = budget, capacity = 4,
            referencesPerPacket = 2, maximumSequence = 255 })
        congestion = Congestion:new({ budget = budget, minimumRate = 100, maximumRate = 1000, initialRate = 500,
            recoveryStep = 100, burst = 128, feedbackInterval = 1, now = 0 })
        signer = TestSigner:new()
        udpOwners = {}
        originalCancel = PacketTracker.cancel
        sender = ConnectionSender:new({
            budget = budget, signer = signer, transport = client, peer = serverAddress, token = "test",
            writer = writer, header = header, acknowledgements = acks, tracker = tracker,
            references = references, congestion = congestion, dataKind = 1, maximumDatagramBytes = 128,
        })
    end)

    --- Retires all fixture owners without discarding outstanding packet state.
    --- @return nil
    after_each(function()
        PacketTracker.cancel = originalCancel
        sender:dispose()
        sender:dispose()
        for _, transport in ipairs(udpOwners) do assert.is_true(transport:close().ok) end
        signer:dispose()
        for sequence = 0, 3 do
            local marked = tracker:markLost(sequence)
            if marked then assert.is_true(references:resolve(sequence, "lost")) end
        end
        while tracker:poll() do end
        while references:poll() do end
        assert.is_true(tracker:dispose())
        assert.is_true(references:dispose())
        assert.is_true(congestion:dispose())
        peerAcks:dispose()
        acks:dispose()
        header:dispose()
        reader:dispose()
        writer:dispose()
        assert.is_true(client:close().ok)
        assert.is_true(server:close().ok)
        assert.is_true(network:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Packet outcomes and references remain retained until the peer ACK is applied.
    --- @return nil
    it("transmits a framed packet and resolves its references from an acknowledgement", function()
        assert.same({ true, 0 }, { sender:send("\16\1", { { owner = 3, message = 7 } }, 0) })
        local datagram, address = server:receive()
        assert.equals(clientAddress.key, address.key)
        local kind, offset, length, payload = Envelope.inspect(datagram)
        assert.equals("connected", kind)
        assert.equals("test", datagram:sub(offset, offset + length - 1))
        assert.equals("TAG!", datagram:sub(-4))
        assert.is_true(reader:reset(datagram, payload, #datagram - payload + 1 - 4))
        local ok, packetKind, _, sequence = header:read(reader)
        assert.is_true(ok)
        assert.equals(1, packetKind)
        assert.equals(0, sequence)
        assert.equals("\16\1", reader:readBytes(2))
        assert.is_true(peerAcks:record(sequence))
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, 1, 0, 0, peerAcks))
        assert.is_true(reader:reset(writer:finish()))
        assert.is_true(header:read(reader))
        assert.equals(1, tracker:acknowledge(header))
        local outcome, acknowledged = tracker:poll()
        assert.equals("acked", outcome)
        assert.is_true(references:resolve(acknowledged, outcome))
        assert.same({ "acked", 0, 3, 7 }, { references:poll() })
    end)

    --- A full transport queue cancels local reservations and never reuses a signed sequence.
    --- @return nil
    it("refunds credit on definite backpressure and skips the retired sequence", function()
        assert.is_true(client:send("occupied", serverAddress).ok)
        local before = congestion:get()
        assert.same({ false, "queue_full" }, { sender:send("x", {}, 0) })
        assert.equals(before, congestion:get())
        assert.same({ 0, 4 }, { tracker:getCounts() })
        assert.same({ 0, 4 }, { references:getCounts() })
        assert.equals("occupied", server:receive())
        assert.same({ true, 1 }, { sender:send("x", {}, 0) })
        assert.equals("x", server:receive():sub(-5, -5))
    end)

    --- Provider errors cancel pre-send state and fence subsequent use.
    --- @return nil
    it("fails closed when the signer fails before submission", function()
        signer.fail = true
        assert.same({ false, "packet_signer_failed" }, { sender:send("x", {}, 0) })
        assert.same({ false, "connection_sender_closed" }, { sender:send("x", {}, 0) })
        assert.same({ 0, 4 }, { tracker:getCounts() })
        assert.same({ 0, 4 }, { references:getCounts() })
        assert.is_nil(server:receive())
        assert.has_error(function() signer:dispose() end, "packet_signer_in_use")
    end)

    --- An indeterminate transport failure retains the sent packet and its references.
    --- @return nil
    it("fences an uncertain submission without refunding or dropping its outcome", function()
        local original = MemoryTransport.send
        MemoryTransport.send = function() return Result.failure("socket_send_failed") end
        local accepted, reason, sequence = sender:send("x", { { owner = 1, message = 0 } }, 0)
        MemoryTransport.send = original
        assert.is_false(accepted)
        assert.equals("connection_send_uncertain", reason)
        assert.equals(0, sequence)
        assert.same({ 1, 4 }, { tracker:getCounts() })
        assert.same({ 1, 4 }, { references:getCounts() })
        assert.is_true(congestion:get() < 128)
        assert.same({ false, "connection_sender_closed" }, { sender:send("x", {}, 0) })
    end)

    --- Pending cleanup remains reachable if a borrowed owner cannot cancel immediately.
    --- @return nil
    it("retries failed pre-submission cleanup without reusing its packet number", function()
        PacketTracker.cancel = function() error("injected_cancel_failure") end
        assert.same({ false, "connection_sender_cleanup_failed", 0 }, { sender:send(string.rep("x", 128), {}, 0) })
        PacketTracker.cancel = originalCancel
        assert.has_error(function() sender:dispose() end, "connection_sender_in_use")
        assert.is_true(sender:recover())
        assert.same({ 0, 4 }, { tracker:getCounts() })
        assert.same({ 0, 4 }, { references:getCounts() })
        assert.same({ false, "connection_sender_closed" }, { sender:send("x", {}, 0) })
    end)

    --- The same datagram passes through actual sender, memory transport and receiver owners.
    --- @return nil
    it("delivers a compiled unfragmented frame through the established receive path", function()
        local schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1, maximumBytes = 128 })
        schema:message("Example", "unreliable"):field("value", T.bool)
        assert.is_true(schema:freeze())
        local binding = MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 4, maximumReliableBytes = 4 })
        assert.same({ "ready", 1 }, { binding:step(1) })
        local codec = assert(binding:get(16))
        local message = MessageHeader:new({
            budget = budget, typeBits = 5, typeMaximum = 31, streamBits = 5, streamMaximum = 31,
            sequencedBits = 8, sequencedMaximum = 255, reliableBits = 8, reliableMaximum = 255,
            orderedBits = 8, orderedMaximum = 255,
        })
        local admission = PacketAdmission:new({ budget = budget, acknowledgements = peerAcks, maximumOwners = 1 })
        local output = RingBuffer:new({ budget = budget, capacity = 1, maximumBytes = 16 })
        local packets = PacketReceiver:new({ budget = budget, header = message, admission = admission,
            output = output, maximumFrames = 1, maximumFrameBytes = 8,
            bindings = { { typeId = 16, mode = "unreliable", codec = codec } } })
        local incomingTracker = PacketTracker:new({ budget = budget, capacity = 1, maximumSequence = 255 })
        local verifier = TestVerifier:new()
        local receiver = ConnectionReceiver:new({ budget = budget, verifier = verifier, peer = clientAddress,
            token = "test", reader = reader, header = header, packets = packets, tracker = incomingTracker,
            dataKind = 1, maximumDatagramBytes = 128 })
        assert.is_true(writer:reset())
        assert.is_true(message:write(writer, "unreliable", 16, nil, nil))
        assert.is_true(codec:write(writer, true))
        local body = writer:finish()
        assert.same({ true, 0 }, { sender:send(body, {}, 0) })
        local datagram, source = server:receive()
        verifier.expected = datagram
        assert.same({ true, "new", 0 }, { receiver:receive(datagram, source) })
        assert.equals("\16\1", output:pop())
        receiver:dispose()
        verifier:dispose()
        assert.is_true(incomingTracker:dispose())
        packets:dispose()
        admission:dispose()
        assert.is_true(output:dispose().ok)
        message:dispose()
        binding:dispose()
        schema:dispose()
    end)

    --- A selected established sender submits its datagram through a real UDP socket.
    --- @return nil
    it("submits a signed datagram over IPv4 loopback", function()
        local available, socket = pcall(require, "socket")
        if not available then pending("LuaSocket is unavailable"); return end
        sender:dispose()
        local from, to = UdpTransport:new(), UdpTransport:new()
        udpOwners = { from, to }
        local source = assert(from:bind("127.0.0.1", 0).value)
        local destination = assert(to:bind("127.0.0.1", 0).value)
        sender = ConnectionSender:new({
            budget = budget, signer = signer, transport = from, peer = destination, token = "test",
            writer = writer, header = header, acknowledgements = acks, tracker = tracker,
            references = references, congestion = congestion, dataKind = 1, maximumDatagramBytes = 128,
        })
        assert.same({ true, 0 }, { sender:send("\16\1", {}, 0) })
        local readable = socket.select({ to._socket }, nil, 1)
        assert.is_truthy(readable and readable[1], "udp_loopback_timeout")
        local datagram, address = to:receive()
        assert.equals(source.key, address.key)
        assert.equals("TAG!", datagram:sub(-4))
        local kind, _, _, offset = Envelope.inspect(datagram)
        assert.equals("connected", kind)
        assert.is_true(reader:reset(datagram, offset, #datagram - offset + 1 - 4))
        assert.is_true(header:read(reader))
        assert.equals("\16\1", reader:readBytes(2))
    end)
end)
