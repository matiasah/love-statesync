--- Exercises message scheduling and acknowledgement over established transports.

local Class = require("statesync.core.Class")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local RingBuffer = require("statesync.core.RingBuffer")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Schema = require("statesync.schema.Schema")
local MessageBinding = require("statesync.schema.MessageBinding")
local T = require("statesync.codec.WireTypes")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local UdpTransport = require("statesync.transport.UdpTransport")
local AckWindow = require("statesync.connection.AckWindow")
local PacketHeader = require("statesync.connection.PacketHeader")
local MessageHeader = require("statesync.connection.MessageHeader")
local FragmentHeader = require("statesync.connection.FragmentHeader")
local FragmentEnvelope = require("statesync.connection.FragmentEnvelope")
local FragmentRegistry = require("statesync.connection.FragmentRegistry")
local RoutingEnvelope = require("statesync.connection.RoutingEnvelope")
local PacketTracker = require("statesync.connection.PacketTracker")
local PacketReferences = require("statesync.connection.PacketReferences")
local PacketAdmission = require("statesync.connection.PacketAdmission")
local PacketReceiver = require("statesync.connection.PacketReceiver")
local PacketVerifier = require("statesync.connection.PacketVerifier")
local PacketSigner = require("statesync.connection.PacketSigner")
local ConnectionReceiver = require("statesync.connection.ConnectionReceiver")
local ConnectionSender = require("statesync.connection.ConnectionSender")
local EstablishedConnection = require("statesync.connection.EstablishedConnection")
local EstablishedEndpoint = require("statesync.connection.EstablishedEndpoint")
local ReliableSender = require("statesync.connection.ReliableSender")
local ReliableBlock = require("statesync.connection.ReliableBlock")
local ReliableReceiver = require("statesync.connection.ReliableReceiver")
local OrderedWindow = require("statesync.connection.OrderedWindow")
local SequencedWindow = require("statesync.connection.SequencedWindow")
local RttEstimator = require("statesync.connection.RttEstimator")
local Congestion = require("statesync.connection.Congestion")
local PendingChanges = require("statesync.replication.PendingChanges")
local EntityViews = require("statesync.replication.EntityViews")
local ReplicationFanout = require("statesync.replication.ReplicationFanout")
local BaselineSnapshot = require("statesync.replication.BaselineSnapshot")
local BaselineCoordinator = require("statesync.replication.BaselineCoordinator")
local AttributeCodec = require("statesync.replication.AttributeCodec")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local BaselineRecord = require("statesync.replication.BaselineRecord")
local StateRecord = require("statesync.replication.StateRecord")
local ReplicationBaselineReceiver = require("statesync.adapter.ReplicationBaselineReceiver")
local ReplicationBaselineSender = require("statesync.adapter.ReplicationBaselineSender")
local BaselineCoordinatorSystem = require("statesync.adapter.BaselineCoordinatorSystem")
local EstablishedEndpointSystem = require("statesync.adapter.EstablishedEndpointSystem")
local ReplicationStateSender = require("statesync.adapter.ReplicationStateSender")
local ReplicationStateReceiver = require("statesync.adapter.ReplicationStateReceiver")
local Client = require("statesync.Client")
local Server = require("statesync.Server")
local World = require("statesync.world.World")

--- @class TestBaselineClock:SyncClock
--- @field time number Deterministic active seconds.
--- @field onRead fun()? Optional callback run during observation.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestBaselineClock = Class.define("TestBaselineClock", Clock)

--- Creates a deterministic clock for baseline transfer.
--- @return TestBaselineClock clock Fixture clock.
function TestBaselineClock:new()
    local clock = Clock.new(self, {})
    clock.time = 0
    return clock
end

--- Returns the current fixture time without advancing it.
--- @return number seconds Deterministic active seconds.
function TestBaselineClock:now()
    if self.onRead then self.onRead() end
    return self.time
end

--- @class TestReliableSigner:SyncPacketSigner
--- @diagnostic disable-next-line: assign-type-mismatch
local TestSigner = Class.define("TestReliableSigner", PacketSigner)

--- Creates a non-cryptographic test-only signer.
--- @return TestReliableSigner signer Fixture signer.
function TestSigner:new()
    return PacketSigner.new(self)
end

--- Supplies the fixture's tag length.
--- @param _self TestReliableSigner Fixture signer.
--- @return integer bytes Fixture tag length.
function TestSigner.getTagBytes(_self)
    return 4
end

--- Emits a constant tag; this fixture provides no cryptographic protection.
--- @param _self TestReliableSigner Fixture signer.
--- @param _datagram string Borrowed fixture bytes.
--- @return string tag Constant test tag.
function TestSigner.sign(_self, _datagram)
    return "TAG!"
end

--- @class TestReliableVerifier:SyncPacketVerifier
--- @diagnostic disable-next-line: assign-type-mismatch
local TestVerifier = Class.define("TestReliableVerifier", PacketVerifier)

--- Creates a non-cryptographic test-only verifier.
--- @return TestReliableVerifier verifier Fixture verifier.
function TestVerifier:new()
    return PacketVerifier.new(self)
end

--- Supplies the fixture's tag length.
--- @param _self TestReliableVerifier Fixture verifier.
--- @return integer bytes Fixture tag length.
function TestVerifier.getTagBytes(_self)
    return 4
end

--- Checks a constant fixture tag without providing cryptographic protection.
--- @param _self TestReliableVerifier Fixture verifier.
--- @param datagram string Complete fixture datagram.
--- @return boolean valid Whether the fixture tag is present.
function TestVerifier.verify(_self, datagram)
    return datagram:sub(-4) == "TAG!"
end

--- Registers integrated reliable message cases.
--- @return nil
describe("EstablishedConnection", function()
    local budget, schema, binding, orderedCodec, reliableCodec, unreliableCodec, sequencedCodec
    local fragmentSchema, fragmentBinding
    local network, leftTransport, rightTransport
    local left, right, fragmentSide, receiveSide, udpOwners, originalRelease, originalAbort

    --- Creates a fully bounded established side with two reliable ID spaces.
    --- @param transport SyncTransport Bound local endpoint.
    --- @param peer SyncAddress Remote endpoint.
    --- @param token string? Selected routing token; defaults to "test".
    --- @param fragmentEnabled boolean? Whether to enable fragment profiles; defaults to false.
    --- @param large boolean? Whether to use maximum-sized fragment bodies; defaults to false.
    --- @param cleanupReceive boolean? Whether terminal cleanup includes receive obligations; defaults to false.
    --- @param fragmentWindow integer? Optional outgoing block-ID progress window.
    --- @param progressEnabled boolean? Whether to enable fragment progress controls; defaults to false.
    --- @param observedCapacity integer? Retained application packet outcomes; defaults to zero.
    --- @return table side Test-owned complete receive/send composition.
    local function side(transport, peer, token, fragmentEnabled, large, cleanupReceive, fragmentWindow, progressEnabled,
        observedCapacity)
        token = token or "test"
        local value = {}
        local datagramBytes = large and 400 or 128
        local fragmentBytes = large and 256 or 32
        local fragmentLimit = large and 1024 or 8
        local bodyLimit = large and 262144 or 64
        value.reader = Reader:new({ budget = budget, maximumBytes = large and 262144 or 128 })
        value.writer = Writer:new({ budget = budget, capacity = datagramBytes })
        value.packetHeader = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        value.messageHeader = MessageHeader:new({
            budget = budget, typeBits = 5, typeMaximum = 31, streamBits = 5, streamMaximum = 31,
            sequencedBits = 8, sequencedMaximum = 255, reliableBits = 8, reliableMaximum = 255,
            orderedBits = 8, orderedMaximum = 255,
        })
        value.acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        value.tracker = PacketTracker:new({ budget = budget, capacity = 8, maximumSequence = 255 })
        value.references = PacketReferences:new({ budget = budget, capacity = 8,
            referencesPerPacket = 1, maximumSequence = 255 })
        value.congestion = Congestion:new({ budget = budget, minimumRate = 100, maximumRate = 10000,
            initialRate = 1000, recoveryStep = 100, burst = datagramBytes, feedbackInterval = 1, now = 0 })
        value.estimator = RttEstimator:new({ budget = budget, minimumTimeout = 1, maximumTimeout = 4,
            initialTimeout = 1 })
        value.orderedSend = ReliableSender:new({ budget = budget, capacity = 4, maximumBytes = 128,
            maximumSequence = 255, maximumRetries = 3 })
        value.reliableSend = ReliableSender:new({ budget = budget, capacity = 4, maximumBytes = 128,
            maximumSequence = 255, maximumRetries = 3 })
        value.orderedReceive = OrderedWindow:new({ budget = budget, capacity = 4, maximumBytes = 128,
            maximumSequence = 255, maximumFragmentParentBytes = fragmentEnabled and 64 or 0 })
        value.reliableReceive = ReliableReceiver:new({ budget = budget, capacity = 4, maximumBytes = 128,
            maximumSequence = 255, enableFragmentation = fragmentEnabled or false })
        value.sequencedReceive = SequencedWindow:new({ budget = budget, maximumSequence = 255 })
        value.admission = PacketAdmission:new({ budget = budget, acknowledgements = value.acks, maximumOwners = 3 })
        value.output = RingBuffer:new({ budget = budget, capacity = 2, maximumBytes = 32 })
        local fragments
        if fragmentEnabled then
            value.fragmentHeader = FragmentHeader:new({ budget = budget, blockBits = 8, blockMaximum = 255,
                indexBits = large and 10 or 4, indexMaximum = large and 1023 or 15,
                countBits = large and 11 or 4, countMaximum = large and 1024 or 15 })
            value.fragmentEnvelope = FragmentEnvelope:new({ budget = budget, fragments = value.fragmentHeader,
                messages = value.messageHeader, maximumBytes = bodyLimit, maximumFragments = fragmentLimit,
                maximumFragmentBytes = fragmentBytes })
            value.fragmentRegistry = FragmentRegistry:new({ budget = budget, capacity = 4, maximumBytes = bodyLimit,
                maximumFragmentBytes = fragmentBytes, maximumFragments = fragmentLimit, maximumBlockId = 255 })
            value.fragmentOutput = RingBuffer:new({ budget = budget, capacity = 2, maximumBytes = 0 })
            value.fragmentReader = Reader:new({ budget = budget, maximumBytes = bodyLimit })
            value.fragmentWriter = Writer:new({ budget = budget, capacity = 16 })
            fragments = { envelope = value.fragmentEnvelope, typeId = 0, registry = value.fragmentRegistry,
                output = value.fragmentOutput, reader = value.fragmentReader, writer = value.fragmentWriter, timeout = 10,
                progressType = progressEnabled and 1 or nil }
        end
        value.packets = PacketReceiver:new({ budget = budget, header = value.messageHeader,
            admission = value.admission, output = value.output, maximumFrames = 2, maximumFrameBytes = 16,
            fragments = fragments,
            bindings = {
                { typeId = 16, mode = "ordered", stream = 1, codec = orderedCodec, receiver = value.orderedReceive },
                { typeId = 17, mode = "reliable", codec = reliableCodec, receiver = value.reliableReceive },
                { typeId = 18, mode = "unreliable", codec = unreliableCodec },
                { typeId = 19, mode = "sequenced", stream = 2, codec = sequencedCodec,
                    receiver = value.sequencedReceive },
            } })
        value.signer, value.verifier = TestSigner:new(), TestVerifier:new()
        value.sender = ConnectionSender:new({ budget = budget, signer = value.signer, transport = transport,
            peer = peer, token = token, writer = value.writer, header = value.packetHeader,
            acknowledgements = value.acks, tracker = value.tracker, references = value.references,
            congestion = value.congestion, dataKind = 1, maximumDatagramBytes = datagramBytes })
        value.receiver = ConnectionReceiver:new({ budget = budget, verifier = value.verifier, peer = peer,
            token = token, reader = value.reader, header = value.packetHeader, packets = value.packets,
            tracker = value.tracker, dataKind = 1, maximumDatagramBytes = datagramBytes })
        value.connection = EstablishedConnection:new({
            budget = budget, sender = value.sender, receiver = value.receiver, reader = value.reader,
            writer = value.writer, header = value.messageHeader, estimator = value.estimator,
            cleanupReceive = cleanupReceive, fragmentWindow = fragmentWindow,
            maximumObservedPackets = observedCapacity,
            fragmentProgressType = progressEnabled and 1 or nil,
            fragmentEnvelope = value.fragmentEnvelope, fragmentType = fragmentEnabled and 0 or nil, bindings = {
                { typeId = 16, mode = "ordered", stream = 1, codec = orderedCodec,
                    sender = value.orderedSend, owner = 1 },
                { typeId = 17, mode = "reliable", codec = reliableCodec,
                    sender = value.reliableSend, owner = 2 },
                { typeId = 18, mode = "unreliable", codec = unreliableCodec },
                { typeId = 19, mode = "sequenced", stream = 2, codec = sequencedCodec },
            },
        })
        return value
    end

    --- Creates shared immutable codecs and two independently owned connection directions.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 16384, bytes = 2097152 }) })
        originalRelease = Reservation.release
        originalAbort = PacketAdmission.abort
        udpOwners, fragmentSide, receiveSide, fragmentSchema, fragmentBinding = {}, nil, nil, nil, nil
        schema = Schema:new({ budget = budget, maximumMessages = 4, maximumFields = 1, maximumBytes = 512 })
        schema:message("OrderedExample", "ordered", "events"):field("value", T.uint8)
        schema:message("ReliableExample", "reliable"):field("value", T.uint8)
        schema:message("UnreliableExample", "unreliable"):field("value", T.uint8)
        schema:message("SequencedExample", "sequenced", "latest"):field("value", T.uint8)
        assert.is_true(schema:freeze())
        binding = MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ "ready", 4 }, { binding:step(4) })
        orderedCodec, reliableCodec = assert(binding:get(16)), assert(binding:get(17))
        unreliableCodec, sequencedCodec = assert(binding:get(18)), assert(binding:get(19))
        network = MemoryNetwork:new()
        leftTransport, rightTransport = MemoryTransport:new({ network = network }), MemoryTransport:new({ network = network })
        local leftAddress = assert(leftTransport:bind("left", 24001).value)
        local rightAddress = assert(rightTransport:bind("right", 24002).value)
        left, right = side(leftTransport, rightAddress), side(rightTransport, leftAddress)
    end)

    --- Retires a side only after its packet and delivery obligations are drained.
    --- @param value table Test-owned side.
    --- @return nil
    local function disposeSide(value)
        value.connection:dispose()
        value.sender:dispose()
        value.receiver:dispose()
        value.signer:dispose()
        value.verifier:dispose()
        value.packets:dispose()
        value.admission:dispose()
        assert.is_true(value.output:dispose().ok)
        assert.is_true(value.orderedReceive:dispose())
        assert.is_true(value.reliableReceive:dispose())
        assert.is_true(value.sequencedReceive:dispose())
        assert.is_true(value.orderedSend:dispose())
        assert.is_true(value.reliableSend:dispose())
        assert.is_true(value.tracker:dispose())
        assert.is_true(value.references:dispose())
        assert.is_true(value.congestion:dispose())
        assert.is_true(value.estimator:dispose())
        value.acks:dispose()
        if value.fragmentRegistry then
            assert.is_true(value.fragmentRegistry:fail(4))
            value.fragmentRegistry:dispose()
            assert.is_true(value.fragmentOutput:dispose().ok)
            value.fragmentReader:dispose()
            value.fragmentWriter:dispose()
        end
        if value.fragmentEnvelope then value.fragmentEnvelope:dispose() end
        if value.fragmentHeader then value.fragmentHeader:dispose() end
        value.packetHeader:dispose()
        value.messageHeader:dispose()
        value.reader:dispose()
        value.writer:dispose()
    end

    --- Retires both sides, codecs, network and budget.
    --- @return nil
    after_each(function()
        Reservation.release = originalRelease
        PacketAdmission.abort = originalAbort
        disposeSide(left)
        disposeSide(right)
        if fragmentSide then disposeSide(fragmentSide) end
        if receiveSide then disposeSide(receiveSide) end
        if fragmentBinding then fragmentBinding:dispose() end
        if fragmentSchema then fragmentSchema:dispose() end
        for _, transport in ipairs(udpOwners) do assert.is_true(transport:close().ok) end
        assert.is_true(leftTransport:close().ok)
        assert.is_true(rightTransport:close().ok)
        assert.is_true(network:dispose().ok)
        binding:dispose()
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Delivers one datagram into a selected established receiver.
    --- @param transport SyncMemoryTransport Receiving transport.
    --- @param target table Receiver side.
    --- @return string bytes Received bytes for optional duplicate injection.
    local function deliver(transport, target)
        local datagram, address = transport:receive()
        assert.is_not_nil(datagram)
        assert.same({ true, "new", 0 }, { target.connection:receive(datagram, address) })
        return datagram
    end

    --- Real established send and verified receive share the frame delivery contract.
    --- @return nil
    it("delivers and acknowledges a fragmented parent across established peers", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true, nil, nil, 2)
        receiveSide = side(rightTransport, leftTransport:getLocalAddress(), nil, true)
        assert.same({ nil, "fragment_progress_disabled" }, { receiveSide.connection:getFragmentRetirementFloor() })
        local block = ReliableBlock:new({ budget = budget, payload = "\42", fragmentBytes = 1,
            maximumFragments = 2, maximumRetries = 3, now = 0, deadline = 10 })
        assert.equals(0, fragmentSide.connection:enqueueFragmented(16, block, 0))
        assert.is_true(fragmentSide.connection:update(0, 32))
        local datagram, address = rightTransport:receive()
        assert.same({ true, "new", 0 }, { receiveSide.connection:receive(datagram, address, 0.5) })
        assert.same({ true, 1 }, { receiveSide.connection:update(0.5, 1) })
        local id, payload, lease = receiveSide.orderedReceive:pop()
        assert.equals(0, id)
        assert.equals("\16\1\0\42", payload)
        assert.is_true(lease:release().ok)
        assert.same({ true, 1 }, { receiveSide.connection:update(0.5, 1) })
        local ack, peer = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, peer, 0.5))
        assert.is_true(fragmentSide.connection:update(0.5, 32))
        assert.equals(1, fragmentSide.connection:getFragmentRetirementFloor())
        assert.same({ 1, 1, 0, 0 }, { fragmentSide.orderedSend:getStatus() })
        for _ = 1, 3 do assert.is_true(receiveSide.connection:update(0.5, 32)) end
        assert.same({ nil, "fragment_parent_completed" }, { receiveSide.fragmentRegistry:open({
            block = 0, parentType = 16, mode = "ordered", stream = 1, id = 0,
            totalBytes = 1, fragmentBytes = 1, fragmentCount = 1, now = 0.5, deadline = 10.5,
        }) })
        assert.is_true(receiveSide.fragmentRegistry:retireBefore(fragmentSide.connection:getFragmentRetirementFloor()))
        assert.same({ nil, "fragment_block_stale" }, { receiveSide.fragmentRegistry:open({
            block = 0, parentType = 16, mode = "ordered", stream = 1, id = 0,
            totalBytes = 1, fragmentBytes = 1, fragmentCount = 1, now = 0.5, deadline = 10.5,
        }) })
        assert.is_true(receiveSide.connection:update(2, 32))
    end)

    --- Out-of-order completions and retryable block cleanup cannot advance the acknowledged floor prematurely.
    --- @return nil
    it("bounds and advances fragment progress across independent send owners", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true, nil, nil, 2)
        local first = ReliableBlock:new({ budget = budget, payload = "\1", fragmentBytes = 1,
            maximumFragments = 1, maximumRetries = 3, now = 0, deadline = 10 })
        local second = ReliableBlock:new({ budget = budget, payload = "\2", fragmentBytes = 1,
            maximumFragments = 1, maximumRetries = 3, now = 0, deadline = 10 })
        local third = ReliableBlock:new({ budget = budget, payload = "\3", fragmentBytes = 1,
            maximumFragments = 1, maximumRetries = 3, now = 0, deadline = 10 })
        assert.equals(0, fragmentSide.connection:getFragmentRetirementFloor())
        assert.equals(0, fragmentSide.connection:enqueueFragmented(16, first, 0))
        assert.equals(0, fragmentSide.connection:enqueueFragmented(17, second, 0))
        assert.same({ nil, "fragment_progress_window_full" }, { fragmentSide.connection:enqueueFragmented(16, third, 0) })
        for index, block in ipairs({ first, second }) do
            assert.is_truthy(block:prepare(0, 0, 1))
            assert.is_true(block:commit(0))
            assert.is_true(fragmentSide.references:begin(index))
            assert.is_true(fragmentSide.references:add(index, 0, 0))
            assert.is_true(fragmentSide.references:commit(index))
        end
        assert.is_true(fragmentSide.references:resolve(2, "acked"))
        assert.is_true(fragmentSide.connection:update(0, 2))
        assert.equals(0, fragmentSide.connection:getFragmentRetirementFloor())
        assert.is_true(fragmentSide.references:resolve(1, "acked"))
        assert.same({ true, 1 }, { fragmentSide.connection:update(0, 1) })
        local lease = first._reservation
        Reservation.release = function(value)
            if rawequal(value, lease) then error("injected_release_failure") end
            return originalRelease(value)
        end
        assert.same({ false, "reliable_block_disposal_failed" }, { fragmentSide.connection:update(0, 1) })
        assert.equals(0, fragmentSide.connection:getFragmentRetirementFloor())
        Reservation.release = originalRelease
        assert.same({ true, 1 }, { fragmentSide.connection:update(0, 1) })
        assert.equals(2, fragmentSide.connection:getFragmentRetirementFloor())
        assert.equals(1, fragmentSide.connection:enqueueFragmented(16, third, 0))
        assert.is_truthy(third:prepare(0, 0, 1))
        assert.is_true(third:commit(0))
        assert.is_true(fragmentSide.references:begin(3))
        assert.is_true(fragmentSide.references:add(1, 1, 0))
        assert.is_true(fragmentSide.references:commit(3))
        assert.is_true(fragmentSide.references:resolve(3, "acked"))
        assert.is_true(fragmentSide.connection:update(0, 2))
        assert.equals(3, fragmentSide.connection:getFragmentRetirementFloor())
    end)

    --- Lost progress and ACKs are retried while receiver cleanup waits for live completion output.
    --- @return nil
    it("reliably communicates fragment retirement and waits for live output", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true, nil, nil, 2, true)
        receiveSide = side(rightTransport, leftTransport:getLocalAddress(), nil, true, nil, nil, 2, true)
        local block = ReliableBlock:new({ budget = budget, payload = "\42", fragmentBytes = 1,
            maximumFragments = 1, maximumRetries = 3, now = 0, deadline = 10 })
        assert.equals(0, fragmentSide.connection:enqueueFragmented(16, block, 0))
        assert.is_true(fragmentSide.connection:update(0, 32))
        local datagram, address = rightTransport:receive()
        assert.same({ true, "new", 0 }, { receiveSide.connection:receive(datagram, address, 0) })
        assert.is_true(receiveSide.connection:sendKeepAlive(0.5))
        local ack, peer = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, peer, 0.5))
        assert.is_true(fragmentSide.connection:update(0.5, 32))
        assert.equals(1, fragmentSide.connection:getFragmentRetirementFloor())
        assert.is_not_nil(rightTransport:receive())
        assert.is_true(fragmentSide.connection:update(2, 32))
        local progress, progressPeer = rightTransport:receive()
        assert.is_not_nil(progress)
        assert.is_true(receiveSide.connection:receive(progress, progressPeer, 2))
        assert.is_true(receiveSide.connection:update(2, 1))
        assert.equals(0, receiveSide.fragmentRegistry._floor)
        local id, _, lease = receiveSide.orderedReceive:pop()
        assert.equals(0, id)
        assert.is_true(lease:release().ok)
        for _ = 1, 4 do assert.is_true(receiveSide.connection:update(2, 32)) end
        assert.equals(1, receiveSide.fragmentRegistry._floor)
        local progressAck = leftTransport:receive()
        assert.is_not_nil(progressAck)
        assert.is_true(fragmentSide.connection:update(7, 32))
        progress, progressPeer = rightTransport:receive()
        assert.is_not_nil(progress)
        assert.is_true(receiveSide.connection:receive(progress, progressPeer, 7))
        assert.is_true(receiveSide.connection:update(7, 32))
        local ackPeer
        progressAck, ackPeer = leftTransport:receive()
        assert.is_not_nil(progressAck)
        assert.is_true(fragmentSide.connection:receive(progressAck, ackPeer, 7))
        assert.is_true(fragmentSide.connection:update(7, 32))
        assert.equals(1, fragmentSide.connection._fragmentProgressConfirmed)
        assert.is_true(receiveSide.connection:update(12, 32))
        assert.equals(fragmentSide.tracker._capacity, fragmentSide.tracker._freeCount)
        assert.equals(receiveSide.tracker._capacity, receiveSide.tracker._freeCount)
    end)

    --- Established peers preserve ordered identity under loss, reordering and duplication.
    --- @return nil
    it("retries lost and duplicated reordered fragments exactly once across established peers", function()
        fragmentSchema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 2, maximumBytes = 256 })
        fragmentSchema:message("OrderedPair", "ordered", "events"):field("first", T.uint8):field("second", T.uint8)
        assert.is_true(fragmentSchema:freeze())
        fragmentBinding = MessageBinding:new({ schema = fragmentSchema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ "ready", 1 }, { fragmentBinding:step(1) })
        orderedCodec = assert(fragmentBinding:get(16))
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true)
        receiveSide = side(rightTransport, leftTransport:getLocalAddress(), nil, true)
        local block = ReliableBlock:new({ budget = budget, payload = "\42\43", fragmentBytes = 1,
            maximumFragments = 2, maximumRetries = 3, now = 0, deadline = 10 })
        assert.equals(0, fragmentSide.connection:enqueueFragmented(16, block, 0))
        assert.is_true(fragmentSide.connection:update(0, 32))
        assert.is_true(fragmentSide.connection:update(0, 32))
        local first, peer = rightTransport:receive()
        local second = assert(rightTransport:receive())
        assert.is_not_nil(first)
        assert.same({ true, "new", 0 }, { receiveSide.connection:receive(second, peer, 0.5) })
        assert.same({ true, "duplicate", 0 }, { receiveSide.connection:receive(second, peer, 0.5) })
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { receiveSide.orderedReceive:pop() })
        assert.is_true(receiveSide.connection:update(0.5, 32))
        local partialAck, partialPeer = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(partialAck, partialPeer, 0.5))
        assert.is_true(fragmentSide.connection:update(0.5, 32))
        assert.is_true(fragmentSide.connection:update(1.1, 32))
        local retry, retryPeer = rightTransport:receive()
        assert.is_not_nil(retry)
        assert.equals(2, block:getAttempts(0))
        assert.same({ true, "new", 1 }, { receiveSide.connection:receive(retry, retryPeer, 1.1) })
        assert.is_true(receiveSide.connection:update(1.1, 32))
        assert.is_true(receiveSide.connection:update(1.1, 32))
        local id, payload, lease = receiveSide.orderedReceive:pop()
        assert.equals(0, id)
        assert.equals("\16\1\0\42\43", payload)
        assert.is_true(lease:release().ok)
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { receiveSide.orderedReceive:pop() })
        local ack, address = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, address, 1.1))
        assert.is_true(fragmentSide.connection:update(1.1, 32))
        assert.same({ 1, 1, 0, 0 }, { fragmentSide.orderedSend:getStatus() })
        assert.is_true(fragmentSide.connection:update(4, 32))
        assert.is_true(receiveSide.connection:update(4, 32))
    end)

    --- Incremental timeout scans fence the connection without discarding acknowledged fragments.
    --- @return nil
    it("fails an established connection when an incomplete fragment block expires", function()
        receiveSide = side(rightTransport, leftTransport:getLocalAddress(), nil, true)
        local block = assert(receiveSide.fragmentRegistry:open({
            block = 0, parentType = 16, mode = "ordered", stream = 1, id = 0,
            totalBytes = 2, fragmentBytes = 1, fragmentCount = 2, now = 0, deadline = 10,
        }))
        assert.is_true(block:beginPacket())
        assert.is_true(block:stage(0, "\42"))
        assert.is_true(block:commitPacket())
        assert.is_true(receiveSide.connection:update(0, 32))
        for _ = 1, 3 do assert.is_true(receiveSide.connection:update(10, 32)) end
        assert.same({ false, "delivery_timeout" }, { receiveSide.connection:update(10, 32) })
        assert.equals(1, block._bytes)
    end)

    --- Opt-in terminal cleanup drains receive owners and fragment references before registry retirement.
    --- @return nil
    it("incrementally cleans admitted fragment receives on terminal failure", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true)
        receiveSide = side(rightTransport, leftTransport:getLocalAddress(), nil, true, false, true)
        local block = ReliableBlock:new({ budget = budget, payload = "\42", fragmentBytes = 1,
            maximumFragments = 2, maximumRetries = 3, now = 0, deadline = 10 })
        assert.equals(0, fragmentSide.connection:enqueueFragmented(16, block, 0))
        assert.is_true(fragmentSide.connection:update(0, 32))
        local packet, peer = rightTransport:receive()
        assert.is_true(receiveSide.connection:receive(packet, peer, 0.5))
        assert.is_not_nil(receiveSide.fragmentOutput:peek())
        local status
        for _ = 1, 32 do
            local progressed
            progressed, status = receiveSide.connection:fail(1)
            assert.is_true(progressed)
            if status == "done" then break end
        end
        assert.equals("done", status)
        assert.is_nil(receiveSide.fragmentOutput:peek())
        assert.equals(0, receiveSide.fragmentRegistry._count)
        assert.same({ nil, "ordered_window_closed" }, { receiveSide.orderedReceive:getStatus() })
        repeat
            local progressed
            progressed, status = fragmentSide.connection:fail(32)
            assert.is_true(progressed)
        until status == "done"
    end)

    --- Resolved packet references retire fragmented parents only after all ACKs.
    --- @return nil
    it("retries fragment acknowledgement retirement through packet associations", function()
        local block = ReliableBlock:new({ budget = budget, payload = "abcd", fragmentBytes = 2,
            maximumFragments = 2, maximumRetries = 3, now = 0, deadline = 10 })
        local id = assert(left.orderedSend:enqueueBlock(block, 0))
        for index = 0, 1 do
            assert.is_truthy(block:prepare(index, 0, 1))
            assert.is_true(block:commit(index))
            assert.is_true(left.references:begin(index))
            assert.is_true(left.references:add(1, id, index))
            assert.is_true(left.references:commit(index))
            assert.is_true(left.references:resolve(index, "acked"))
        end
        assert.same({ true, 1 }, { left.connection:update(0, 1) })
        assert.same({ true, 1 }, { left.connection:update(0, 1) })
        assert.same({ true, 1 }, { left.connection:update(0, 1) })
        local lease = block._reservation
        Reservation.release = function(value)
            if rawequal(value, lease) then error("injected_release_failure") end
            return originalRelease(value)
        end
        assert.same({ false, "reliable_block_disposal_failed" }, { left.connection:update(0, 1) })
        Reservation.release = originalRelease
        assert.same({ true, 1 }, { left.connection:update(0, 1) })
        assert.same({ 1, 1, 0, 0 }, { left.orderedSend:getStatus() })
    end)

    --- A selected fragment profile emits a versioned frame and retires it on a carrying-packet ACK.
    --- @return nil
    it("schedules a fragmented parent through the established sender", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true)
        local block = ReliableBlock:new({ budget = budget, payload = "\42", fragmentBytes = 1,
            maximumFragments = 2, maximumRetries = 3, now = 0, deadline = 10 })
        assert.equals(0, fragmentSide.connection:enqueueFragmented(16, block, 0))
        assert.same({ true, 1 }, { fragmentSide.connection:update(0, 1) })
        local datagram = assert(rightTransport:receive())
        local _, _, _, offset = RoutingEnvelope.inspect(datagram)
        assert.is_true(fragmentSide.reader:reset(datagram, offset, #datagram - offset + 1 - 4))
        local parsed, _, _, sequence = fragmentSide.packetHeader:read(fragmentSide.reader)
        assert.is_true(parsed)
        assert.same({ true, 0 }, { fragmentSide.messageHeader:readType(fragmentSide.reader) })
        assert.same({ true, 16 }, { fragmentSide.fragmentEnvelope:begin(fragmentSide.reader) })
        local ok, blockId, index, count, parentType, stream, id, total, size, dataOffset, length =
            fragmentSide.fragmentEnvelope:finish("ordered")
        assert.is_true(ok)
        assert.same({ 0, 0, 1, 16, 1, 0, 1, 1 }, { blockId, index, count, parentType, stream, id, total, size })
        assert.equals("\42", datagram:sub(dataOffset, dataOffset + length - 1))
        assert.is_true(fragmentSide.reader:finish().ok)
        assert.is_true(right.acks:record(sequence))
        assert.is_true(right.connection:sendKeepAlive(0))
        local ack, address = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, address))
        assert.is_true(fragmentSide.connection:update(0, 32))
        assert.same({ 1, 1, 0, 0 }, { fragmentSide.orderedSend:getStatus() })
        assert.is_true(right.connection:update(2, 32))
    end)

    --- A lost fragment packet is retried under the parent's existing identity.
    --- @return nil
    it("retransmits an unacknowledged fragment and retires it on a later packet ACK", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true)
        local block = ReliableBlock:new({ budget = budget, payload = "\42", fragmentBytes = 1,
            maximumFragments = 2, maximumRetries = 3, now = 0, deadline = 10 })
        assert.equals(0, fragmentSide.connection:enqueueFragmented(16, block, 0))
        assert.is_true(fragmentSide.connection:update(0, 32))
        assert.is_not_nil(rightTransport:receive())
        assert.is_true(fragmentSide.connection:update(1, 32))
        local datagram = assert(rightTransport:receive())
        assert.equals(2, block:getAttempts(0))
        local _, _, _, offset = RoutingEnvelope.inspect(datagram)
        assert.is_true(fragmentSide.reader:reset(datagram, offset, #datagram - offset + 1 - 4))
        local parsed, _, _, sequence = fragmentSide.packetHeader:read(fragmentSide.reader)
        assert.is_true(parsed)
        assert.equals(1, sequence)
        assert.is_true(right.acks:record(sequence))
        assert.is_true(right.connection:sendKeepAlive(1))
        local ack, address = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, address))
        assert.is_true(fragmentSide.connection:update(1, 32))
        assert.same({ 1, 1, 0, 0 }, { fragmentSide.orderedSend:getStatus() })
        assert.is_true(right.connection:update(3, 32))
    end)

    --- Invalid complete bodies never transfer ownership or consume a parent ID.
    --- @return nil
    it("rejects malformed fragmented bodies without admitting the block", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true)
        local block = ReliableBlock:new({ budget = budget, payload = "\42\43", fragmentBytes = 1,
            maximumFragments = 2, maximumRetries = 3, now = 0, deadline = 10 })
        assert.same({ nil, "established_fragmentation_disabled" }, { left.connection:enqueueFragmented(16, block, 0) })
        assert.same({ nil, "trailing_input" }, { fragmentSide.connection:enqueueFragmented(16, block, 0) })
        assert.same({ 0, 0, 0, 0 }, { fragmentSide.orderedSend:getStatus() })
        assert.is_true(block:fail())
        assert.is_true(block:dispose())
    end)

    --- Sender admission includes the eventual complete message header in the frame limit.
    --- @return nil
    it("rejects fragment bodies whose reconstructed frame exceeds the codec limit", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, true, true)
        local tooLarge = ReliableBlock:new({ budget = budget, payload = string.rep("x", 262142),
            fragmentBytes = 256, maximumFragments = 1024, maximumRetries = 3, now = 0, deadline = 10 })
        assert.same({ nil, "established_fragment_frame_too_large" },
            { fragmentSide.connection:enqueueFragmented(16, tooLarge, 0) })
        assert.is_true(tooLarge:fail())
        assert.is_true(tooLarge:dispose())

        local boundary = ReliableBlock:new({ budget = budget, payload = string.rep("x", 262141),
            fragmentBytes = 256, maximumFragments = 1024, maximumRetries = 3, now = 0, deadline = 10 })
        assert.same({ nil, "trailing_input" }, { fragmentSide.connection:enqueueFragmented(16, boundary, 0) })
        assert.is_true(boundary:fail())
        assert.is_true(boundary:dispose())
        assert.same({ 0, 0, 0, 0 }, { fragmentSide.orderedSend:getStatus() })
    end)

    --- ACKs are generated automatically and retire the correct retained message.
    --- @return nil
    it("delivers an ordered message and retires it after the peer acknowledgement", function()
        assert.equals(0, left.connection:enqueue(16, "\42", 0, 20))
        assert.same({ true, 1 }, { left.connection:update(0, 32) })
        deliver(rightTransport, right)
        local id, payload, lease = right.orderedReceive:pop()
        assert.equals(0, id)
        assert.equals("\16\1\0\42", payload)
        assert.is_true(lease:release().ok)
        assert.same({ true, 1 }, { right.connection:update(0, 32) })
        local ack, address = leftTransport:receive()
        assert.same({ true, "new", 1 }, { left.connection:receive(ack, address) })
        assert.is_true(left.connection:update(0.1, 32))
        assert.same({ 1, 1, 0, 0 }, { left.orderedSend:getStatus() })
        assert.is_true(right.connection:update(2, 32))
    end)

    --- Packet outcomes redirty lost state and acknowledge later current-value sends.
    --- @return nil
    it("reports bounded unreliable outcomes to replication bookkeeping", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, nil, nil, nil, nil, nil, 1)
        receiveSide = side(rightTransport, leftTransport:getLocalAddress())
        local pending = PendingChanges:new({ budget = budget, attributes = 1, packets = 2 })
        assert.is_true(pending:mark(1))
        assert.equals(0, fragmentSide.connection:getNextPacketSequence())
        assert.is_true(pending:begin(0, { 1 }))
        assert.same({ false, "truncated_input" }, { fragmentSide.connection:sendObserved(18, "", 0, 0) })
        assert.equals(0, fragmentSide.connection:getNextPacketSequence())
        assert.is_true(pending:cancelUnissued(0))
        assert.is_true(pending:begin(0, { 1 }))
        assert.is_true(pending:mark(1))
        assert.same({ true, 0 }, { fragmentSide.connection:sendObserved(18, "\5", 0, 0) })
        assert.is_true(pending:commit(0))
        assert.same({ 1 }, pending:pending())
        assert.same({ false, "established_observation_full" },
            { fragmentSide.connection:sendObserved(18, "\6", 0, 1) })
        assert.is_not_nil(rightTransport:receive())
        assert.is_true(fragmentSide.connection:update(1.1, 32))
        assert.has_error(function() fragmentSide.connection:dispose() end, "established_connection_in_use")
        local outcome, sequence = fragmentSide.connection:pollObserved()
        assert.equals("lost", outcome)
        assert.equals(0, sequence)
        assert.is_true(pending:resolve(sequence, outcome))
        assert.same({ 1 }, pending:pending())
        assert.is_true(pending:begin(1, { 1 }))
        assert.same({ true, 1 }, { fragmentSide.connection:sendObserved(18, "\6", 1.1, 1) })
        assert.is_true(pending:commit(1))
        deliver(rightTransport, receiveSide)
        assert.equals("\18\6", receiveSide.output:pop())
        assert.is_true(receiveSide.connection:update(1.1, 32))
        local ack, address = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, address, 1.1))
        assert.is_true(fragmentSide.connection:update(1.2, 32))
        outcome, sequence = fragmentSide.connection:pollObserved()
        assert.equals("acked", outcome)
        assert.equals(1, sequence)
        assert.is_true(pending:resolve(sequence, outcome))
        assert.same({}, pending:pending())
        assert.same({ nil, "established_observation_empty" }, { fragmentSide.connection:pollObserved() })
        assert.is_true(receiveSide.connection:update(3, 32))
        assert.is_true(pending:dispose())
    end)

    --- An ordered baseline record is retried and staged through established peers.
    --- @return nil
    it("stages an ordered baseline record after packet loss", function()
        local messageSchema = Schema:new({ budget = budget, maximumMessages = 2, maximumFields = 2,
            maximumBytes = 512 })
        messageSchema:message("Baseline", "ordered", "baseline"):field("record", T.blob(1, 32))
        messageSchema:message("Delta", "unreliable"):field("tick", T.uint32):field("record", T.blob(1, 32))
        assert.is_true(messageSchema:freeze())
        local messageBinding = MessageBinding:new({ schema = messageSchema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 64, maximumReliableBytes = 64 })
        assert.same({ "ready", 2 }, { messageBinding:step(2) })
        local messageCodec = assert(messageBinding:get(16))
        local stateMessageCodec = assert(messageBinding:get(17))
        local originalCodec, originalUnreliable = orderedCodec, unreliableCodec
        orderedCodec = messageCodec
        unreliableCodec = stateMessageCodec
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, nil, nil, nil, nil, nil, 2)
        receiveSide = side(rightTransport, leftTransport:getLocalAddress())
        orderedCodec, unreliableCodec = originalCodec, originalUnreliable
        local entitySchema = Schema:new({ budget = budget, maximumEntityClasses = 1,
            maximumFields = 2, maximumBytes = 512, poolSize = 1 })
        local entityClass = entitySchema:entityClass("Player"):attribute("position", T.uint8)
            :attribute("health", T.uint8)
        assert.is_true(entitySchema:freeze())
        local server = Server:new({ budget = budget, schema = entitySchema, maximumEntities = 1, tickRate = 30 })
        assert.is_true(server:start().ok)
        local session = assert(server:join({ name = "test" }))
        local world = server.world
        local entity = assert(world:spawn(entityClass, { position = 10 }))
        local recordWriter = Writer:new({ budget = budget, capacity = 32 })
        local valueWriter = Writer:new({ budget = budget, capacity = 32 })
        local bodyWriter = Writer:new({ budget = budget, capacity = 64 })
        local recordReader = Reader:new({ budget = budget, maximumBytes = 32 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        local bodyReader = Reader:new({ budget = budget, maximumBytes = 64 })
        local baseline = assert(BaselineReceiver:tryNew({ budget = budget, schema = entitySchema,
            capacity = 1, worldEpoch = 5, tick = 1, expectedEntities = 1,
            maximumCatchupChanges = 2, maximumCatchupBytes = 64 }))
        local client = Client:new({ budget = budget, schema = entitySchema })
        assert.is_true(client:connect("local-client", 1234).ok)
        local codec = BaselineRecord:new({ budget = budget, schema = entitySchema, idBits = 2, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3,
            classBits = 2, classMaximum = 1 })
        local receiver = ReplicationBaselineReceiver:new({ budget = budget, client = client, baseline = baseline,
            header = receiveSide.messageHeader, typeId = 16, stream = 1, firstId = 0,
            codec = messageCodec, recordCodec = codec, audience = "other", bodyReader = bodyReader,
            recordReader = recordReader, valueReader = valueReader })
        local sender = ReplicationBaselineSender:new({ budget = budget, connection = fragmentSide.connection,
            typeId = 16, recordCodec = codec, recordWriter = recordWriter, valueWriter = valueWriter,
            bodyWriter = bodyWriter })
        local stateCodec = StateRecord:new({ budget = budget, schema = entitySchema, idBits = 2, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local changes = PendingChanges:new({ budget = budget, attributes = 2, packets = 2 })
        local fanout = ReplicationFanout:new({ budget = budget, world = world, maximumViews = 1 })
        local fanoutRegistration = world:addSystem(fanout)
        assert.is_true(fanoutRegistration.ok)
        local stateSender = ReplicationStateSender:new({ budget = budget, connection = fragmentSide.connection,
            typeId = 18, recordWriter = recordWriter, valueWriter = valueWriter, bodyWriter = bodyWriter })
        local stateReceiver = ReplicationStateReceiver:new({ budget = budget, client = client, baseline = baseline,
            header = receiveSide.messageHeader, typeId = 18, codec = stateMessageCodec, stateCodec = stateCodec,
            bodyReader = bodyReader, recordReader = recordReader, valueReader = valueReader })
        assert.same({ nil, "invalid_baseline_record" }, { sender:send(entity, 1, 1, 1, "invalid", 0, 10) })
        --- Simulates an unexpected admission failure whose outcome is unknown.
        --- @return nil
        fragmentSide.connection.enqueue = function() error("injected_enqueue_failure") end
        assert.same({ nil, "replication_baseline_sender_failed" },
            { sender:send(entity, 1, 1, 1, "other", 0, 10) })
        fragmentSide.connection.enqueue = nil
        assert.same({ nil, "replication_baseline_sender_closed" },
            { sender:send(entity, 1, 1, 1, "other", 0, 10) })
        assert.is_true(sender:dispose())
        sender = ReplicationBaselineSender:new({ budget = budget, connection = fragmentSide.connection,
            typeId = 16, recordCodec = codec, recordWriter = recordWriter, valueWriter = valueWriter,
            bodyWriter = bodyWriter })
        local snapshot = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
            writer = recordWriter, valueWriter = valueWriter, capacity = 1, maximumBytes = 32, tick = 1 })
        assert.is_true(snapshot:add(entity, 1, 1, 1, "other"))
        local coordinator = BaselineCoordinator:new({ budget = budget, session = session,
            snapshot = snapshot, fanout = fanout, trackers = { changes } })
        assert.same({ nil, "baseline_snapshot_not_ready" }, { sender:sendSnapshot(snapshot, 1, 0, 10) })
        local source = TestBaselineClock:new()
        local clock = GuardedClock:new({ source = source })
        local driver = BaselineCoordinatorSystem:new({ budget = budget, server = server,
            coordinator = coordinator, sender = sender, clock = clock, deliveryTimeout = 10, workPerTick = 2 })
        local driverHandle = assert(server:addSystem(driver).value)
        assert.same({ nil, "replication_baseline_sender_in_use" }, { sender:sendSnapshot(snapshot, 1, 0, 10) })
        assert.same({ false, "replication_baseline_sender_in_use" }, { sender:dispose() })
        --- Simulates bounded ordered admission backpressure for the first scheduled attempt.
        --- @return nil id No message admitted.
        --- @return string reason Explicit temporary capacity refusal.
        fragmentSide.connection.enqueue = function() return nil, "reliable_window_full" end
        assert.is_true(server:update(1 / 30))
        fragmentSide.connection.enqueue = nil
        assert.same({ "blocked", 0, 1, "reliable_window_full" }, { driver:getTransferStatus() })
        assert.is_true(entity:set("position", 20))
        assert.is_true(server:update(1 / 30))
        assert.same({ "queued", 1, 1 }, { driver:getTransferStatus() })
        assert.is_true(fragmentSide.connection:update(0, 32))
        assert.is_not_nil(rightTransport:receive())
        assert.same({ 1 }, changes:pending())
        assert.same({ true, 1 }, { stateSender:send(entity, stateCodec, changes, { 1 }, 1, 1, 1, "other", 2, 0.2) })
        local statePacket, stateAddress = rightTransport:receive()
        assert.is_true(receiveSide.connection:receive(statePacket, stateAddress, 0.2))
        local stateFrame = assert(receiveSide.output:pop())
        assert.equals("queued", stateReceiver:receive(stateFrame).value)
        assert.is_true(fragmentSide.connection:update(1.1, 32))
        local datagram, address = rightTransport:receive()
        assert.is_not_nil(datagram)
        assert.is_true(receiveSide.connection:receive(datagram, address, 1.1))
        local id, frame, lease = receiveSide.orderedReceive:pop()
        assert.equals(0, id)
        assert.equals(0, receiver:receive(frame).value)
        assert.is_true(lease:release().ok)
        local wrongBaseline = assert(BaselineReceiver:tryNew({ budget = budget, schema = entitySchema,
            capacity = 1, worldEpoch = 5, tick = 1, expectedEntities = 1 }))
        local wrong = ReplicationBaselineReceiver:new({ budget = budget, client = client, baseline = wrongBaseline,
            header = receiveSide.messageHeader, typeId = 16, stream = 1, firstId = 1,
            codec = messageCodec, recordCodec = codec, audience = "other", bodyReader = bodyReader,
            recordReader = recordReader, valueReader = valueReader })
        assert.equals("unexpected_replication_baseline_sequence", wrong:receive(frame).error)
        assert.same({ nil, "baseline_rejected" }, { wrongBaseline:getStore() })
        assert.is_true(wrong:dispose())
        assert.is_true(wrongBaseline:dispose())
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.same({ "ready", 1 }, { baseline:step(recordReader, 8, valueReader) })
        assert.is_true(client:joinBaseline(nil, baseline).ok)
        assert.equals(20, client.world:get(1, 1, "position"))
        assert.equals(0, stateReceiver:receive(stateFrame).value)
        assert.is_true(receiveSide.connection:update(1.1, 32))
        local ack
        ack, address = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, address, 1.1))
        assert.is_true(fragmentSide.connection:update(1.1, 32))
        assert.is_true(server:update(1 / 30))
        assert.same({ "acknowledged", 1, 1 }, { driver:getTransferStatus() })
        assert.same({ "acked", 1 }, { stateSender:poll() })
        assert.is_true(receiveSide.connection:update(2.3, 32))
        assert.is_true(server:removeSystem(driverHandle).ok)
        assert.is_true(server:update(1 / 30))
        assert.is_true(driver:dispose())
        assert.is_true(coordinator:dispose())
        --- Creates another scheduled one-entity view at the next server tick.
        --- @param withState boolean? Whether the system drives state; defaults to false.
        --- @param requireConfirmation boolean? Whether application confirmation is required; defaults to false.
        --- @param deliveryTimeout number? Delivery timeout; defaults to ten seconds.
        --- @param views SyncEntityViews? Reserved lifecycle views; defaults to none.
        --- @return SyncBaselineSnapshot snapshot Borrowed record owner.
        --- @return SyncPendingChanges tracker Borrowed change tracker.
        --- @return SyncBaselineCoordinator coordinator Borrowed view coordinator.
        --- @return SyncBaselineCoordinatorSystem driver Registered transfer system.
        --- @return SyncHandle handle Server system registration.
        local function scheduledView(withState, requireConfirmation, deliveryTimeout, views)
            local selected = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
                writer = recordWriter, valueWriter = valueWriter, capacity = 1, maximumBytes = 32,
                tick = server._tick:getTick() + 1 })
            assert.is_true(selected:add(entity, 1, 1, 1, "other"))
            local tracker = PendingChanges:new({ budget = budget, attributes = 2, packets = 2 })
            local owner = BaselineCoordinator:new({ budget = budget, session = session,
                snapshot = selected, fanout = fanout, trackers = { tracker } })
            local system = BaselineCoordinatorSystem:new({ budget = budget, server = server,
                coordinator = owner, sender = sender, clock = clock, deliveryTimeout = deliveryTimeout or 10,
                workPerTick = 2,
                applicationTimeout = (withState or requireConfirmation) and 0.1 or nil,
                views = views,
                stateSender = withState and stateSender or nil, stateCodec = withState and stateCodec or nil })
            return selected, tracker, owner, system, assert(server:addSystem(system).value)
        end
        --- Removes a scheduled view and retires its owners.
        --- @param selected SyncBaselineSnapshot Borrowed record owner.
        --- @param tracker SyncPendingChanges Borrowed change tracker.
        --- @param owner SyncBaselineCoordinator Borrowed view coordinator.
        --- @param system SyncBaselineCoordinatorSystem Registered transfer system.
        --- @param handle SyncHandle Server system registration.
        --- @return nil
        local function retireView(selected, tracker, owner, system, handle)
            assert.is_true(server:removeSystem(handle).ok)
            assert.is_true(server:update(1 / 30))
            assert.is_true(system:dispose())
            assert.is_true(owner:dispose())
            assert.is_true(selected:dispose())
            assert.is_true(tracker:dispose())
        end
        source.time = 2.3
        assert.is_true(bodyWriter:reset())
        assert.is_true(messageCodec:write(bodyWriter, "x"))
        local earlier = assert(fragmentSide.connection:enqueue(16, assert(bodyWriter:finish()), 2.3, 20))
        local gapSnapshot, gapChanges, gapCoordinator, gapDriver, gapHandle = scheduledView()
        assert.is_true(server:update(1 / 30))
        assert.same({ "queued", 1, 1 }, { gapDriver:getTransferStatus() })
        local later = earlier + 1
        assert.is_not_nil(fragmentSide.orderedSend:prepare(later, 2.3, 1))
        assert.is_true(fragmentSide.orderedSend:commit(later))
        assert.is_true(fragmentSide.orderedSend:acknowledge(later))
        assert.is_true(server:update(1 / 30))
        assert.same({ "queued", 1, 1 }, { gapDriver:getTransferStatus() })
        assert.is_not_nil(fragmentSide.orderedSend:prepare(earlier, 2.3, 1))
        assert.is_true(fragmentSide.orderedSend:commit(earlier))
        assert.is_true(fragmentSide.orderedSend:acknowledge(earlier))
        assert.is_true(server:update(1 / 30))
        assert.same({ "acknowledged", 1, 1 }, { gapDriver:getTransferStatus() })
        retireView(gapSnapshot, gapChanges, gapCoordinator, gapDriver, gapHandle)
        local retrySnapshot, retryChanges, retryCoordinator, retryDriver, retryHandle = scheduledView()
        --- Simulates a permanently full ordered window.
        --- @return nil id No message admitted.
        --- @return string reason Explicit temporary capacity refusal.
        fragmentSide.connection.enqueue = function() return nil, "reliable_window_full" end
        assert.is_true(server:update(1 / 30))
        assert.same({ "blocked", 0, 1, "reliable_window_full" }, { retryDriver:getTransferStatus() })
        source.time = 12.3
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("baseline_system_delivery_timeout", retryDriver:getFailure())
        fragmentSide.connection.enqueue = nil
        retireView(retrySnapshot, retryChanges, retryCoordinator, retryDriver, retryHandle)
        local stalledSnapshot, stalledChanges, stalledCoordinator, stalledDriver, stalledHandle = scheduledView()
        local stalledId = fragmentSide.orderedSend._next
        assert.is_true(server:update(1 / 30))
        assert.same({ "queued", 1, 1 }, { stalledDriver:getTransferStatus() })
        source.time = 22.3
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("baseline_system_delivery_timeout", stalledDriver:getFailure())
        retireView(stalledSnapshot, stalledChanges, stalledCoordinator, stalledDriver, stalledHandle)
        assert.is_not_nil(fragmentSide.orderedSend:prepare(stalledId, 12.3, 1))
        assert.is_true(fragmentSide.orderedSend:commit(stalledId))
        assert.is_true(fragmentSide.orderedSend:acknowledge(stalledId))
        local lateSnapshot, lateChanges, lateCoordinator, lateDriver, lateHandle =
            scheduledView(false, false, 0.1)
        local lateId = fragmentSide.orderedSend._next
        assert.is_true(server:update(1 / 30))
        assert.is_not_nil(fragmentSide.orderedSend:prepare(lateId, 22.3, 1))
        assert.is_true(fragmentSide.orderedSend:commit(lateId))
        assert.is_true(fragmentSide.orderedSend:acknowledge(lateId))
        source.time = 22.5
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("baseline_system_delivery_timeout", lateDriver:getFailure())
        retireView(lateSnapshot, lateChanges, lateCoordinator, lateDriver, lateHandle)
        local fencedSnapshot, fencedChanges, fencedCoordinator, fencedDriver, fencedHandle = scheduledView()
        assert.is_true(session:enableReconnect("fixture-token-123456", 22.5, 10))
        --- Changes the attachment while the driver samples the clock.
        --- @return nil
        source.onRead = function()
            assert.is_true(session:detach(22.5))
            assert.is_true(session:resume("fixture-token-123456", 22.5))
        end
        local nextId = fragmentSide.orderedSend._next
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("baseline_coordinator_session_inactive", fencedDriver:getFailure())
        assert.equals(nextId, fragmentSide.orderedSend._next)
        source.onRead = nil
        retireView(fencedSnapshot, fencedChanges, fencedCoordinator, fencedDriver, fencedHandle)
        assert.is_true(fragmentSide.connection:update(22.5, 32))
        local timeoutSnapshot, timeoutChanges, timeoutCoordinator, timeoutDriver, timeoutHandle =
            scheduledView(false, true)
        local timeoutId = fragmentSide.orderedSend._next
        assert.is_true(server:update(1 / 30))
        assert.is_not_nil(fragmentSide.orderedSend:prepare(timeoutId, 22.5, 1))
        assert.is_true(fragmentSide.orderedSend:commit(timeoutId))
        assert.is_true(fragmentSide.orderedSend:acknowledge(timeoutId))
        assert.is_true(server:update(1 / 30))
        assert.equals("waiting", timeoutDriver:getConfirmationStatus())
        source.time = 22.7
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("baseline_system_confirmation_timeout", timeoutDriver:getFailure())
        retireView(timeoutSnapshot, timeoutChanges, timeoutCoordinator, timeoutDriver, timeoutHandle)
        local lateConfirmSnapshot, lateConfirmChanges, lateConfirmCoordinator, lateConfirmDriver, lateConfirmHandle =
            scheduledView(false, true)
        local lateConfirmId = fragmentSide.orderedSend._next
        assert.is_true(server:update(1 / 30))
        assert.is_not_nil(fragmentSide.orderedSend:prepare(lateConfirmId, 22.7, 1))
        assert.is_true(fragmentSide.orderedSend:commit(lateConfirmId))
        assert.is_true(fragmentSide.orderedSend:acknowledge(lateConfirmId))
        assert.is_true(server:update(1 / 30))
        source.time = 22.9
        assert.same({ false, "baseline_system_confirmation_timeout" },
            { lateConfirmDriver:confirmBaselineApplied() })
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        retireView(lateConfirmSnapshot, lateConfirmChanges, lateConfirmCoordinator, lateConfirmDriver,
            lateConfirmHandle)
        local guardedViews = EntityViews:new({ budget = budget, capacity = 1, generationMaximum = 3,
            exposureMaximum = 3, orderedMaximum = 255 })
        assert.same({ 1, 1 }, { guardedViews:reserve(entity, 1) })
        local guardedSnapshot, guardedChanges, guardedCoordinator, guardedDriver, guardedHandle =
            scheduledView(true, false, nil, guardedViews)
        local guardedId = fragmentSide.orderedSend._next
        assert.is_true(server:update(1 / 30))
        assert.is_not_nil(fragmentSide.orderedSend:prepare(guardedId, 22.9, 1))
        assert.is_true(fragmentSide.orderedSend:commit(guardedId))
        assert.is_true(fragmentSide.orderedSend:acknowledge(guardedId))
        assert.is_true(server:update(1 / 30))
        assert.is_true(guardedDriver:confirmBaselineApplied())
        assert.is_true(entity:set("position", 21))
        local stateSends = 0
        --- Detects a state send after the view was revoked.
        --- @return boolean accepted Unexpected admission.
        fragmentSide.connection.sendObserved = function() stateSends = stateSends + 1; return true, 0 end
        --- Revokes the view while the scheduler samples its clock.
        --- @return nil
        source.onRead = function()
            source.onRead = nil
            assert.is_true(guardedViews:leave(1, 1))
        end
        local guardedUpdated, guardedReason = server:update(1 / 30)
        fragmentSide.connection.sendObserved, source.onRead = nil, nil
        assert.same({ false, "server_system_failed" }, { guardedUpdated, guardedReason })
        assert.equals("baseline_system_view_inactive", guardedDriver:getFailure())
        assert.equals(0, stateSends)
        retireView(guardedSnapshot, guardedChanges, guardedCoordinator, guardedDriver, guardedHandle)
        assert.is_true(guardedViews:abandon())
        assert.is_true(guardedViews:dispose())
        local entityViews = EntityViews:new({ budget = budget, capacity = 1, generationMaximum = 3,
            exposureMaximum = 3, orderedMaximum = 255 })
        assert.same({ 1, 1 }, { entityViews:reserve(entity, 1) })
        local autoSnapshot, autoChanges, autoCoordinator, autoDriver, autoHandle =
            scheduledView(true, false, nil, entityViews)
        assert.same({ false, "baseline_system_not_queued" }, { autoDriver:confirmBaselineApplied() })
        assert.same({ nil, "replication_state_sender_in_use" }, { stateSender:poll() })
        assert.same({ false, "replication_state_sender_in_use" }, { stateSender:dispose() })
        local autoId = fragmentSide.orderedSend._next
        assert.is_true(server:update(1 / 30))
        assert.is_true(entity:set("position", 30))
        assert.is_true(entity:set("health", 40))
        assert.is_true(server:update(1 / 30))
        assert.same({ 1, 2 }, autoChanges:pending())
        assert.same({ "waiting" }, { autoDriver:getStateStatus() })
        assert.is_nil(rightTransport:receive())
        assert.is_not_nil(fragmentSide.orderedSend:prepare(autoId, 22.9, 1))
        assert.is_true(fragmentSide.orderedSend:commit(autoId))
        assert.is_true(fragmentSide.orderedSend:acknowledge(autoId))
        local endpoint = EstablishedEndpoint:new({ budget = budget, transport = leftTransport, capacity = 1 })
        assert.is_true(endpoint:register(fragmentSide.connection))
        local pump = EstablishedEndpointSystem:new({ budget = budget, server = server,
            endpoint = endpoint, clock = clock, maximumDatagrams = 8, maximumConnections = 1, connectionWork = 32 })
        local pumpHandle = assert(server:addSystem(pump).value)
        assert.same({ false, "established_endpoint_in_use" }, { endpoint:update(22.3, 8, 1, 32) })
        assert.is_true(server:update(1 / 30))
        assert.equals("waiting", autoDriver:getConfirmationStatus())
        assert.equals("spawning", entityViews:get(1, 1))
        assert.same({ "waiting" }, { autoDriver:getStateStatus() })
        assert.is_nil(rightTransport:receive())
        assert.is_true(autoDriver:confirmBaselineApplied())
        assert.is_true(autoDriver:confirmBaselineApplied())
        assert.equals("confirmed", autoDriver:getConfirmationStatus())
        assert.equals("alive", entityViews:get(1, 1))
        --- Simulates one definitely rejected transport submission.
        --- @return boolean accepted No packet was sent.
        --- @return string reason Transient capacity refusal.
        fragmentSide.connection.sendObserved = function() return false, "would_block" end
        assert.is_true(server:update(1 / 30))
        assert.same({ "blocked", "would_block" }, { autoDriver:getStateStatus() })
        assert.same({ 1, 2 }, autoChanges:pending())
        fragmentSide.connection.sendObserved = nil
        assert.is_true(server:update(1 / 30))
        assert.same({ "active" }, { autoDriver:getStateStatus() })
        assert.is_not_nil(rightTransport:receive())
        local reordered, reorderedAddress = rightTransport:receive()
        assert.is_not_nil(reordered)
        assert.is_true(receiveSide.connection:receive(reordered, reorderedAddress, 22.9))
        assert.equals(1, stateReceiver:receive(assert(receiveSide.output:pop())).value)
        assert.equals(30, client.world:get(1, 1, "position"))
        source.time = 30
        assert.is_true(server:update(1 / 30))
        assert.is_true(server:update(1 / 30))
        assert.is_true(server:update(1 / 30))
        assert.same({ "active" }, { autoDriver:getStateStatus() })
        local retried, retriedAddress = rightTransport:receive()
        assert.is_not_nil(retried)
        assert.is_true(receiveSide.connection:receive(retried, retriedAddress, 30))
        local retriedFrame = assert(receiveSide.output:pop())
        assert.equals(1, stateReceiver:receive(retriedFrame).value)
        local retriedSecond, retriedSecondAddress = rightTransport:receive()
        assert.is_not_nil(retriedSecond)
        assert.is_true(receiveSide.connection:receive(retriedSecond, retriedSecondAddress, 30))
        assert.equals(1, stateReceiver:receive(assert(receiveSide.output:pop())).value)
        assert.equals(30, client.world:get(1, 1, "position"))
        assert.equals(40, client.world:get(1, 1, "health"))
        assert.is_true(receiveSide.connection:update(30, 32))
        assert.is_true(server:update(1 / 30))
        assert.same({ 1, 0, 1, true }, { pump:getLastProgress() })
        assert.is_true(server:update(1 / 30))
        assert.equals(0, stateSender._count)
        assert.same({}, autoChanges:pending())
        assert.is_true(world:despawn(entity))
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("baseline_system_entity_inactive", autoDriver:getFailure())
        retireView(autoSnapshot, autoChanges, autoCoordinator, autoDriver, autoHandle)
        assert.is_true(receiveSide.connection:update(35, 32))
        assert.is_true(stateSender:dispose())
        assert.is_true(stateReceiver:dispose())
        assert.is_true(server:removeSystem(pumpHandle).ok)
        assert.is_true(server:update(1 / 30))
        assert.is_true(pump:dispose())
        assert.is_true(endpoint:unregister(fragmentSide.connection))
        endpoint:dispose()
        clock:dispose()
        source:dispose()
        assert.is_true(world:removeSystem(fanoutRegistration.value).ok)
        assert.is_true(server:update(1 / 30))
        assert.is_true(fanout:dispose())
        assert.is_true(changes:dispose())
        assert.is_true(stateCodec:dispose())
        assert.is_true(sender:dispose())
        assert.is_true(entityViews:abandon())
        assert.is_true(entityViews:dispose())
        assert.is_true(snapshot:dispose())
        assert.is_true(receiver:dispose())
        assert.is_true(client:dispose().ok)
        assert.is_true(codec:dispose())
        assert.is_true(baseline:dispose())
        recordWriter:dispose()
        valueWriter:dispose()
        bodyWriter:dispose()
        recordReader:dispose()
        valueReader:dispose()
        bodyReader:dispose()
        assert.is_true(server:stop("test").ok)
        entitySchema:dispose()
        messageBinding:dispose()
        messageSchema:dispose()
    end)

    --- Established state frames can be queued before publishing their baseline.
    --- @return nil
    it("catches up established state before activating the same baseline view", function()
        local messageSchema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 2,
            maximumBytes = 512 })
        messageSchema:message("Delta", "unreliable"):field("tick", T.uint32):field("record", T.blob(1, 32))
        assert.is_true(messageSchema:freeze())
        local messageBinding = MessageBinding:new({ schema = messageSchema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 64, maximumReliableBytes = 64 })
        assert.same({ "ready", 1 }, { messageBinding:step(1) })
        local messageCodec = assert(messageBinding:get(16))
        local originalCodec = unreliableCodec
        unreliableCodec = messageCodec
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress())
        receiveSide = side(rightTransport, leftTransport:getLocalAddress())
        unreliableCodec = originalCodec
        local entitySchema = Schema:new({ budget = budget, maximumEntityClasses = 1,
            maximumFields = 1, maximumBytes = 512, poolSize = 1 })
        local entityClass = entitySchema:entityClass("Player"):attribute("position", T.uint8)
        assert.is_true(entitySchema:freeze())
        local world = World:new({ budget = budget, schema = entitySchema, name = "test", maximumEntities = 1 })
        local entity = assert(world:spawn(entityClass, { position = 10 }))
        local recordWriter = Writer:new({ budget = budget, capacity = 32 })
        local valueWriter = Writer:new({ budget = budget, capacity = 32 })
        local bodyWriter = Writer:new({ budget = budget, capacity = 64 })
        local recordReader = Reader:new({ budget = budget, maximumBytes = 32 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        local bodyReader = Reader:new({ budget = budget, maximumBytes = 64 })
        local baseline = assert(BaselineReceiver:tryNew({ budget = budget, schema = entitySchema,
            capacity = 1, worldEpoch = 5, tick = 1, expectedEntities = 1,
            maximumCatchupChanges = 2, maximumCatchupBytes = 64 }))
        local initial = assert(AttributeCodec.encode(entity, { 1 }, "other", "initial", valueWriter))
        local client = Client:new({ budget = budget, schema = entitySchema })
        assert.is_true(client:connect("local-client", 1234).ok)
        local codec = StateRecord:new({ budget = budget, schema = entitySchema, idBits = 2, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local receiver = ReplicationStateReceiver:new({ budget = budget, client = client, baseline = baseline,
            header = receiveSide.messageHeader, typeId = 18, codec = messageCodec, stateCodec = codec,
            bodyReader = bodyReader, recordReader = recordReader, valueReader = valueReader })
        assert.is_true(entity:set("position", 20))
        local record = assert(codec:encode(entity, 1, 1, 1, { 1 }, "other", recordWriter, valueWriter))
        assert.is_true(bodyWriter:reset())
        assert.is_true(messageCodec:write(bodyWriter, 2, record))
        assert.is_true(fragmentSide.connection:send(18, bodyWriter:finish(), 0))
        deliver(rightTransport, receiveSide)
        local frame = assert(receiveSide.output:pop())
        assert.equals("queued", receiver:receive(frame).value)
        assert.equals("replication_state_receiver_world_changed", select(2, receiver:activate()))
        assert.is_true(baseline:add(1, 1, 1, entityClass, "other", { 1 }, valueReader, initial))
        assert.same({ false, "baseline_catchup_pending" }, { baseline:finish() })
        assert.equals("queued", receiver:receive(frame).value)
        assert.same({ "pending", 1 }, { baseline:step(recordReader, 1, valueReader) })
        assert.equals("queued", receiver:receive(frame).value)
        assert.same({ "ready", 2 }, { baseline:step(recordReader, 8, valueReader) })
        assert.is_true(entity:set("position", 30))
        record = assert(codec:encode(entity, 1, 1, 1, { 1 }, "other", recordWriter, valueWriter))
        assert.is_true(bodyWriter:reset())
        assert.is_true(messageCodec:write(bodyWriter, 3, record))
        assert.is_true(fragmentSide.connection:send(18, bodyWriter:finish(), 0))
        local datagram, address = rightTransport:receive()
        assert.is_true(receiveSide.connection:receive(datagram, address, 0))
        local later = assert(receiveSide.output:pop())
        --- Attempts cleanup during application to a ready, unpublished baseline.
        --- @param reader SyncByteReader Reader being reset.
        --- @param bytes string Complete record.
        --- @return boolean accepted Whether the reader accepted the record.
        --- @return string? reason Stable refusal.
        recordReader.reset = function(reader, bytes)
            assert.equals("client_in_use", client:disconnect().error)
            assert.equals("client_in_use", client:reconnect("1234567890123456", 0).error)
            assert.equals("client_in_use", client:connect("local-client", 1234).error)
            assert.equals("client_in_use", client:join(nil).error)
            assert.equals("client_in_use", client:joinBaseline(nil, baseline).error)
            assert.same({ false, "baseline_in_use" }, { baseline:dispose() })
            return Reader.reset(reader, bytes)
        end
        assert.equals(1, receiver:receive(later).value)
        recordReader.reset = nil
        assert.is_true(client:joinBaseline(nil, baseline).ok)
        assert.equals(30, client.world:get(1, 1, "position"))
        assert.equals(0, receiver:receive(frame).value)
        assert.equals("replication_state_receiver_not_staging", select(2, receiver:activate()))
        assert.is_true(receiveSide.connection:update(0, 32))
        local ack
        ack, address = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, address, 0))
        assert.is_true(fragmentSide.connection:update(0, 32))
        assert.is_true(receiveSide.connection:update(1.1, 32))
        assert.is_true(client:disconnect().ok)
        assert.equals("replication_state_receiver_world_changed", receiver:receive(frame).error)
        assert.is_true(receiver:dispose())
        assert.is_true(client:connect("local-client", 1234).ok)
        local pending = assert(BaselineReceiver:tryNew({ budget = budget, schema = entitySchema,
            capacity = 1, worldEpoch = 5, tick = 2, expectedEntities = 0,
            maximumCatchupChanges = 1, maximumCatchupBytes = 32 }))
        local staleReceiver = ReplicationStateReceiver:new({ budget = budget, client = client, baseline = pending,
            header = receiveSide.messageHeader, typeId = 18, codec = messageCodec, stateCodec = codec,
            bodyReader = bodyReader, recordReader = recordReader, valueReader = valueReader })
        local other = assert(BaselineReceiver:tryNew({ budget = budget, schema = entitySchema,
            capacity = 1, worldEpoch = 5, tick = 2, expectedEntities = 0 }))
        assert.is_true(other:finish())
        assert.is_true(client:joinBaseline(nil, other).ok)
        assert.equals("replication_state_receiver_world_changed", select(2, staleReceiver:activate()))
        assert.is_true(client:disconnect().ok)
        assert.is_true(client:connect("local-client", 1234).ok)
        assert.equals("replication_state_receiver_world_changed", staleReceiver:receive(frame).error)
        assert.equals("replication_state_receiver_world_changed", select(2, staleReceiver:activate()))
        assert.is_true(staleReceiver:dispose())
        assert.is_true(pending:dispose())
        assert.is_true(other:dispose())
        local overflow = assert(BaselineReceiver:tryNew({ budget = budget, schema = entitySchema,
            capacity = 1, worldEpoch = 5, tick = 1, expectedEntities = 0,
            maximumCatchupChanges = 1, maximumCatchupBytes = 32 }))
        local limited = ReplicationStateReceiver:new({ budget = budget, client = client, baseline = overflow,
            header = receiveSide.messageHeader, typeId = 18, codec = messageCodec, stateCodec = codec,
            bodyReader = bodyReader, recordReader = recordReader, valueReader = valueReader })
        assert.equals("queued", limited:receive(frame).value)
        assert.same({ false, "baseline_catchup_pending" }, { overflow:finish() })
        assert.equals("baseline_catchup_capacity", limited:receive(frame).error)
        assert.same({ nil, "baseline_catchup_capacity" }, { overflow:getStore() })
        assert.is_true(limited:dispose())
        assert.is_true(overflow:dispose())
        local failedReady = assert(BaselineReceiver:tryNew({ budget = budget, schema = entitySchema,
            capacity = 1, worldEpoch = 5, tick = 1, expectedEntities = 0 }))
        local invalid = ReplicationStateReceiver:new({ budget = budget, client = client, baseline = failedReady,
            header = receiveSide.messageHeader, typeId = 18, codec = messageCodec, stateCodec = codec,
            bodyReader = bodyReader, recordReader = recordReader, valueReader = valueReader })
        assert.is_true(failedReady:finish())
        assert.equals("trailing_input", invalid:receive(frame .. "\0").error)
        assert.same({ nil, "baseline_rejected" }, { failedReady:getStore() })
        assert.is_true(invalid:dispose())
        assert.is_true(failedReady:dispose())
        assert.is_true(client:dispose().ok)
        assert.is_true(codec:dispose())
        assert.is_true(baseline:dispose())
        recordWriter:dispose()
        valueWriter:dispose()
        bodyWriter:dispose()
        recordReader:dispose()
        valueReader:dispose()
        bodyReader:dispose()
        assert.is_true(world:dispose())
        entitySchema:dispose()
        messageBinding:dispose()
        messageSchema:dispose()
    end)

    --- A state sender resends the current authorized value after an observed packet loss.
    --- @return nil
    it("routes observed loss and acknowledgement into encoded replica changes", function()
        local messageSchema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 2,
            maximumBytes = 512 })
        messageSchema:message("Delta", "unreliable"):field("tick", T.uint32):field("record", T.blob(1, 32))
        assert.is_true(messageSchema:freeze())
        local messageBinding = MessageBinding:new({ schema = messageSchema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 64, maximumReliableBytes = 64 })
        assert.same({ "ready", 1 }, { messageBinding:step(1) })
        local messageCodec = assert(messageBinding:get(16))
        local originalCodec = unreliableCodec
        unreliableCodec = messageCodec
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, nil, nil, nil, nil, nil, 2)
        receiveSide = side(rightTransport, leftTransport:getLocalAddress())
        unreliableCodec = originalCodec
        local entitySchema = Schema:new({ budget = budget, maximumEntityClasses = 1,
            maximumFields = 1, maximumBytes = 512, poolSize = 1 })
        local entityClass = entitySchema:entityClass("Player"):attribute("position", T.uint8)
        assert.is_true(entitySchema:freeze())
        local world = World:new({ budget = budget, schema = entitySchema, name = "test", maximumEntities = 1 })
        local entity = assert(world:spawn(entityClass, { position = 10 }))
        local recordWriter = Writer:new({ budget = budget, capacity = 32 })
        local valueWriter = Writer:new({ budget = budget, capacity = 32 })
        local bodyWriter = Writer:new({ budget = budget, capacity = 64 })
        local recordReader = Reader:new({ budget = budget, maximumBytes = 32 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        local bodyReader = Reader:new({ budget = budget, maximumBytes = 64 })
        local baseline = assert(BaselineReceiver:tryNew({ budget = budget, schema = entitySchema,
            capacity = 1, worldEpoch = 5, tick = 1, expectedEntities = 1 }))
        local initial = assert(AttributeCodec.encode(entity, { 1 }, "other", "initial", valueWriter))
        assert.is_true(baseline:add(1, 1, 1, entityClass, "other", { 1 }, valueReader, initial))
        assert.is_true(baseline:finish())
        local client = Client:new({ budget = budget, schema = entitySchema })
        assert.is_true(client:connect("local-client", 1234).ok)
        assert.is_true(client:joinBaseline(nil, baseline).ok)
        local codec = StateRecord:new({ budget = budget, schema = entitySchema, idBits = 2, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local changes = PendingChanges:new({ budget = budget, attributes = 1, packets = 2 })
        local otherChanges = PendingChanges:new({ budget = budget, attributes = 1, packets = 2 })
        local sender = ReplicationStateSender:new({ budget = budget, connection = fragmentSide.connection,
            typeId = 18, recordWriter = recordWriter, valueWriter = valueWriter, bodyWriter = bodyWriter })
        local receiver = ReplicationStateReceiver:new({ budget = budget, client = client,
            header = receiveSide.messageHeader, typeId = 18, codec = messageCodec, stateCodec = codec,
            bodyReader = bodyReader, recordReader = recordReader, valueReader = valueReader })
        assert.same({ nil, "established_observation_in_use" }, { fragmentSide.connection:pollObserved() })
        assert.same({ false, "established_observation_in_use" },
            { fragmentSide.connection:sendObserved(18, "", 0, 0) })
        assert.has_error(function()
            ReplicationStateSender:new({ budget = budget, connection = fragmentSide.connection,
                typeId = 18, recordWriter = recordWriter, valueWriter = valueWriter, bodyWriter = bodyWriter })
        end, "established_observation_in_use")
        assert.is_true(changes:mark(1))
        assert.same({ false, "invalid_state_record" },
            { sender:send(entity, codec, changes, { 1 }, 1, 1, 1, "invalid", 2, 0) })
        assert.same({ 1 }, changes:pending())
        assert.is_true(entity:set("position", 20))
        assert.same({ true, 0 }, { sender:send(entity, codec, changes, { 1 }, 1, 1, 1, "other", 2, 0) })
        assert.same({ false, "replication_state_sender_in_use" }, { sender:dispose() })
        assert.is_not_nil(rightTransport:receive())
        assert.is_true(fragmentSide.connection:update(1.1, 32))
        assert.same({ "lost", 0 }, { sender:poll() })
        assert.same({ 1 }, changes:pending())
        assert.is_true(entity:set("position", 30))
        assert.is_true(changes:mark(1))
        assert.same({ true, 1 }, { sender:send(entity, codec, changes, { 1 }, 1, 1, 1, "other", 3, 1.1) })
        deliver(rightTransport, receiveSide)
        local frame = assert(receiveSide.output:pop())
        assert.equals(18, frame:byte(1))
        local malformed = receiver:receive(frame .. "\0")
        assert.is_false(malformed.ok)
        assert.equals("trailing_input", malformed.error)
        assert.equals(10, client.world:get(1, 1, "position"))
        local applied = receiver:receive(frame)
        assert.is_true(applied.ok)
        assert.equals(1, applied.value)
        assert.equals(30, client.world:get(1, 1, "position"))
        assert.is_true(receiveSide.connection:update(1.1, 32))
        local ack, address = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, address, 1.1))
        assert.is_true(fragmentSide.connection:update(1.2, 32))
        local originalResolve = PendingChanges.resolve
        PendingChanges.resolve = function() error("injected_resolve_failure") end
        local outcome, reason = sender:poll()
        PendingChanges.resolve = originalResolve
        assert.is_nil(outcome)
        assert.equals("replication_state_sender_resolution_failed", reason)
        assert.same({ "acked", 1 }, { sender:poll() })
        assert.same({}, changes:pending())
        assert.is_true(entity:set("position", 40))
        assert.is_true(changes:mark(1))
        assert.is_true(otherChanges:mark(1))
        assert.same({ true, 2 }, { sender:send(entity, codec, changes, { 1 }, 1, 1, 1, "other", 4, 1.2) })
        assert.same({ true, 3 }, { sender:send(entity, codec, otherChanges, { 1 }, 1, 1, 1, "other", 4, 1.2) })
        assert.is_not_nil(rightTransport:receive())
        local packet, source = rightTransport:receive()
        assert.is_true(receiveSide.connection:receive(packet, source, 1.2))
        assert.is_not_nil(receiveSide.output:pop())
        assert.is_true(receiveSide.connection:update(1.2, 32))
        ack, address = leftTransport:receive()
        assert.is_true(fragmentSide.connection:receive(ack, address, 1.2))
        assert.is_true(fragmentSide.connection:update(1.3, 32))
        assert.same({ "acked", 3 }, { sender:poll() })
        assert.same({}, otherChanges:pending())
        assert.is_true(fragmentSide.connection:update(3, 32))
        assert.same({ "lost", 2 }, { sender:poll() })
        assert.same({ 1 }, changes:pending())
        assert.is_true(entity:set("position", 50))
        assert.is_true(changes:mark(1))
        local originalCommit = PendingChanges.commit
        PendingChanges.commit = function() return false, "injected_commit_failure" end
        local accepted, failure, uncertain =
            sender:send(entity, codec, changes, { 1 }, 1, 1, 1, "other", 5, 3)
        PendingChanges.commit = originalCommit
        assert.is_false(accepted)
        assert.equals("injected_commit_failure", failure)
        assert.equals(4, uncertain)
        assert.is_true(sender:recover())
        assert.is_not_nil(rightTransport:receive())
        assert.is_true(fragmentSide.connection:update(4.5, 32))
        assert.same({ "lost", 4 }, { sender:poll() })
        assert.same({ 1 }, changes:pending())
        assert.is_true(receiveSide.connection:update(4.5, 32))
        assert.is_true(sender:dispose())
        assert.is_true(changes:dispose())
        assert.is_true(otherChanges:dispose())
        assert.is_true(client:disconnect().ok)
        local stale = receiver:receive(frame)
        assert.is_false(stale.ok)
        assert.equals("replication_state_receiver_world_changed", stale.error)
        assert.is_true(client:connect("local-client", 1234).ok)
        assert.is_true(client:joinBaseline(nil, baseline).ok)
        assert.equals("replication_state_receiver_world_changed", receiver:receive(frame).error)
        assert.is_true(receiver:dispose())
        assert.is_true(client:dispose().ok)
        assert.is_true(codec:dispose())
        assert.is_true(baseline:dispose())
        recordWriter:dispose()
        valueWriter:dispose()
        bodyWriter:dispose()
        recordReader:dispose()
        valueReader:dispose()
        bodyReader:dispose()
        assert.is_true(world:dispose())
        entitySchema:dispose()
        disposeSide(fragmentSide)
        disposeSide(receiveSide)
        fragmentSide, receiveSide = nil, nil
        messageBinding:dispose()
        messageSchema:dispose()
    end)

    --- Terminal cleanup delivers a conservative loss before allowing the connection to retire.
    --- @return nil
    it("retains observed packet loss through terminal cleanup", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, nil, nil, nil, nil, nil, 1)
        assert.same({ true, 0 }, { fragmentSide.connection:sendObserved(18, "\7", 0, 0) })
        local status
        for _ = 1, 32 do
            local ok
            ok, status = fragmentSide.connection:fail(1)
            assert.is_true(ok)
            if status == "done" then break end
        end
        assert.equals("done", status)
        assert.has_error(function() fragmentSide.connection:dispose() end, "established_connection_in_use")
        assert.same({ "lost", 0 }, { fragmentSide.connection:pollObserved() })
    end)

    --- Another send invalidates the candidate without clearing pre-reserved dirty state.
    --- @return nil
    it("rejects an observed send if another packet used its candidate sequence", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, nil, nil, nil, nil, nil, 1)
        local pending = PendingChanges:new({ budget = budget, attributes = 1, packets = 1 })
        assert.is_true(pending:mark(1))
        local candidate = assert(fragmentSide.connection:getNextPacketSequence())
        assert.is_true(pending:begin(candidate, { 1 }))
        assert.is_true(fragmentSide.connection:send(18, "\5", 0))
        assert.same({ false, "stale_packet_sequence" },
            { fragmentSide.connection:sendObserved(18, "\6", 0, candidate) })
        assert.is_true(pending:cancel(candidate))
        assert.same({ 1 }, pending:pending())
        assert.is_not_nil(rightTransport:receive())
        assert.is_true(fragmentSide.connection:update(1.1, 32))
        assert.is_true(pending:dispose())
    end)

    --- Definite backpressure releases observation capacity; uncertain sends retain an outcome.
    --- @return nil
    it("preserves observed outcomes across transport submission failures", function()
        fragmentSide = side(leftTransport, rightTransport:getLocalAddress(), nil, nil, nil, nil, nil, nil, 1)
        local original = MemoryTransport.send
        MemoryTransport.send = function() return Result.failure("queue_full") end
        local accepted, reason = fragmentSide.connection:sendObserved(18, "\7", 0, 0)
        MemoryTransport.send = original
        assert.is_false(accepted)
        assert.equals("queue_full", reason)
        assert.same({ nil, "established_observation_empty" }, { fragmentSide.connection:pollObserved() })
        MemoryTransport.send = function() return Result.failure("socket_send_failed") end
        local uncertain
        accepted, reason, uncertain = fragmentSide.connection:sendObserved(18, "\7", 0, 1)
        MemoryTransport.send = original
        assert.is_false(accepted)
        assert.equals("connection_send_uncertain", reason)
        assert.equals(1, uncertain)
        local status
        for _ = 1, 32 do
            local ok
            ok, status = fragmentSide.connection:fail(1)
            assert.is_true(ok)
            if status == "done" then break end
        end
        assert.equals("done", status)
        assert.same({ "lost", 1 }, { fragmentSide.connection:pollObserved() })
    end)

    --- A lost packet is retried using a new packet ID without duplicating ordered delivery.
    --- @return nil
    it("retransmits an unacknowledged message after packet loss", function()
        assert.equals(0, left.connection:enqueue(16, "\7", 0, 20))
        assert.is_true(left.connection:update(0, 32))
        assert.is_not_nil(rightTransport:receive())
        assert.is_true(left.connection:update(1.1, 32))
        local packet = deliver(rightTransport, right)
        local id, _, lease = right.orderedReceive:pop()
        assert.equals(0, id)
        assert.is_true(lease:release().ok)
        assert.is_true(leftTransport:send(packet, rightTransport:getLocalAddress()).ok)
        local duplicate, address = rightTransport:receive()
        assert.same({ true, "duplicate", 0 }, { right.connection:receive(duplicate, address) })
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { right.orderedReceive:pop() })
        assert.is_true(right.connection:update(1.1, 32))
        local ack, remote = leftTransport:receive()
        assert.same({ true, "new", 1 }, { left.connection:receive(ack, remote) })
        assert.is_true(left.connection:update(1.2, 32))
        assert.same({ 1, 1, 0, 0 }, { left.orderedSend:getStatus() })
        assert.is_true(right.connection:update(3.2, 32))
    end)

    --- Invalid bodies do not consume reliable message IDs.
    --- @return nil
    it("rejects malformed or trailing message bytes before queue admission", function()
        assert.same({ nil, "truncated_input" }, { left.connection:enqueue(16, "", 0, 20) })
        assert.same({ nil, "trailing_input" }, { left.connection:enqueue(16, "\1\2", 0, 20) })
        assert.same({ 0, 0, 0, 0 }, { left.orderedSend:getStatus() })
    end)

    --- Reliable-unordered messages use their own connection-wide ID space.
    --- @return nil
    it("delivers and acknowledges a reliable-unordered message", function()
        assert.equals(0, left.connection:enqueue(17, "\9", 0, 20))
        assert.is_true(left.connection:update(0, 32))
        deliver(rightTransport, right)
        local id, payload, lease = right.reliableReceive:pop()
        assert.equals(0, id)
        assert.equals("\17\0\9", payload)
        assert.is_true(lease:release().ok)
        assert.is_true(right.connection:update(0, 32))
        local ack, address = leftTransport:receive()
        assert.same({ true, "new", 1 }, { left.connection:receive(ack, address) })
        assert.is_true(left.connection:update(0.1, 32))
        assert.same({ 1, 1, 0, 0 }, { left.reliableSend:getStatus() })
        assert.is_true(right.connection:update(2, 32))
    end)

    --- Reordered packets cannot advance the ordered receive stream across its missing predecessor.
    --- @return nil
    it("retains out-of-order packets until the ordered gap closes", function()
        assert.equals(0, left.connection:enqueue(16, "\1", 0, 20))
        assert.equals(1, left.connection:enqueue(16, "\2", 0, 20))
        assert.is_true(left.connection:update(0, 32))
        assert.is_true(left.connection:update(0, 32))
        local first, source = rightTransport:receive()
        local second = rightTransport:receive()
        assert.same({ true, "new", 0 }, { right.connection:receive(second, source) })
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { right.orderedReceive:pop() })
        assert.same({ true, "new", 0 }, { right.connection:receive(first, source) })
        for expected = 0, 1 do
            local id, _, lease = right.orderedReceive:pop()
            assert.equals(expected, id)
            assert.is_true(lease:release().ok)
        end
        assert.is_true(right.connection:update(0, 32))
        local ack, address = leftTransport:receive()
        assert.same({ true, "new", 2 }, { left.connection:receive(ack, address) })
        assert.is_true(left.connection:update(0.1, 32))
        assert.same({ 2, 2, 0, 0 }, { left.orderedSend:getStatus() })
        assert.is_true(right.connection:update(2, 32))
    end)

    --- Terminal failure retires retained sends and packet accounting with bounded work.
    --- @return nil
    it("incrementally releases outstanding packet and message obligations on failure", function()
        assert.equals(0, left.connection:enqueue(16, "\8", 0, 20))
        assert.is_true(left.connection:update(0, 32))
        local status
        for _ = 1, 16 do
            local ok
            ok, status = left.connection:fail(1)
            assert.is_true(ok)
            if status == "done" then break end
            assert.equals("pending", status)
        end
        assert.equals("done", status)
        assert.same({ false, "established_connection_closed" }, { left.connection:update(1, 32) })
        assert.same({ 0, 8 }, { left.tracker:getCounts() })
        assert.same({ 0, 8 }, { left.references:getCounts() })
    end)

    --- A failed payload release retains the terminal cleanup owner for retry.
    --- @return nil
    it("retries terminal cleanup after a retained payload release fails", function()
        assert.equals(0, left.connection:enqueue(16, "\8", 0, 20))
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_cleanup_failed" }, { left.connection:fail(1) })
        Reservation.release = originalRelease
        local status
        for _ = 1, 16 do
            local ok
            ok, status = left.connection:fail(1)
            assert.is_true(ok)
            if status == "done" then break end
        end
        assert.equals("done", status)
    end)

    --- An ACK-associated message reference remains available if its payload lease cannot be released.
    --- @return nil
    it("retries a failed reliable-message release after acknowledgement", function()
        assert.equals(0, left.connection:enqueue(16, "\8", 0, 20))
        assert.is_true(left.connection:update(0, 32))
        deliver(rightTransport, right)
        local _, _, lease = right.orderedReceive:pop()
        assert.is_true(lease:release().ok)
        assert.is_true(right.connection:update(0, 32))
        local ack, address = leftTransport:receive()
        assert.same({ true, "new", 1 }, { left.connection:receive(ack, address) })
        Reservation.release = function() error("injected_release_failure") end
        assert.same({ false, "reliable_release_failed" }, { left.connection:update(0.1, 32) })
        Reservation.release = originalRelease
        assert.same({ 0, 1, 1, 4 }, { left.orderedSend:getStatus() })
        assert.is_true(left.connection:update(0.1, 32))
        assert.same({ 1, 1, 0, 0 }, { left.orderedSend:getStatus() })
        assert.is_true(right.connection:update(2, 32))
    end)

    --- All four message modes share the established packet and ACK lifecycle.
    --- @return nil
    it("delivers all four unfragmented modes through established connections", function()
        assert.same({ true }, { left.connection:send(18, "\5", 0) })
        assert.same({ true, 0 }, { left.connection:send(19, "\6", 0) })
        assert.equals(0, left.connection:enqueue(16, "\7", 0, 20))
        assert.equals(0, left.connection:enqueue(17, "\8", 0, 20))
        assert.same({ true, 2 }, { left.connection:update(0, 32) })
        for _ = 1, 4 do deliver(rightTransport, right) end
        assert.equals("\18\5", right.output:pop())
        assert.equals("\19\2\0\6", right.output:pop())
        local _, _, orderedLease = right.orderedReceive:pop()
        local _, _, reliableLease = right.reliableReceive:pop()
        assert.is_not_nil(orderedLease)
        assert.is_not_nil(reliableLease)
        assert.is_true(orderedLease:release().ok)
        assert.is_true(reliableLease:release().ok)
        assert.is_true(right.connection:update(0, 32))
        local ack, address = leftTransport:receive()
        assert.same({ true, "new", 4 }, { left.connection:receive(ack, address) })
        assert.is_true(left.connection:update(0.1, 32))
        assert.same({ 1, 1, 0, 0 }, { left.orderedSend:getStatus() })
        assert.same({ 1, 1, 0, 0 }, { left.reliableSend:getStatus() })
        assert.is_true(right.connection:update(2, 32))
    end)

    --- Freshness is independent for each sequenced stream and stale payloads are not delivered.
    --- @return nil
    it("suppresses reordered stale sequenced messages", function()
        assert.same({ true, 0 }, { left.connection:send(19, "\3", 0) })
        assert.same({ true, 1 }, { left.connection:send(19, "\4", 0) })
        local first, source = rightTransport:receive()
        local second = rightTransport:receive()
        assert.same({ true, "new", 0 }, { right.connection:receive(second, source) })
        assert.same({ true, "new", 0 }, { right.connection:receive(first, source) })
        assert.equals("\19\34\0\4", right.output:pop())
        assert.is_nil(right.output:pop())
        assert.is_true(right.connection:update(0, 32))
        local ack, address = leftTransport:receive()
        assert.same({ true, "new", 2 }, { left.connection:receive(ack, address) })
        assert.is_true(left.connection:update(0.1, 32))
        assert.is_true(right.connection:update(2, 32))
    end)

    --- Empty keep-alives use packet accounting without provoking an ACK-only loop.
    --- @return nil
    it("sends a bounded keep-alive without creating an acknowledgement loop", function()
        assert.same({ false, "invalid_reliable_time" }, { left.connection:sendKeepAlive(-1) })
        assert.is_true(left.connection:sendKeepAlive(0))
        local packet, source = rightTransport:receive()
        assert.same({ true, "new", 0 }, { right.connection:receive(packet, source) })
        assert.is_true(right.connection:update(0, 32))
        assert.is_nil(leftTransport:receive())
        assert.is_true(left.connection:update(2, 32))
    end)

    --- Definite transport backpressure does not falsely report a keep-alive as sent.
    --- @return nil
    it("retries keep-alive submission after a full transport queue", function()
        local limited = MemoryNetwork:new({ maximumQueuedDatagrams = 1 })
        local from = MemoryTransport:new({ network = limited })
        local to = MemoryTransport:new({ network = limited })
        assert.is_true(from:bind("from", 23001).ok)
        local destination = assert(to:bind("to", 23002).value)
        local isolated = side(from, destination)
        assert.is_true(from:send("queued", destination).ok)
        assert.same({ false, "queue_full" }, { isolated.connection:sendKeepAlive(0) })
        assert.equals("queued", to:receive())
        assert.is_true(isolated.connection:sendKeepAlive(0))
        assert.is_truthy(to:receive())
        assert.is_true(isolated.connection:update(2, 32))
        disposeSide(isolated)
        assert.is_true(from:close().ok)
        assert.is_true(to:close().ok)
        assert.is_true(limited:dispose().ok)
    end)

    --- Registered endpoints route authenticated established data and progress delivery.
    --- @return nil
    it("routes reliable messages through bounded established endpoints", function()
        local leftEndpoint = EstablishedEndpoint:new({ budget = budget, transport = leftTransport, capacity = 1 })
        local rightEndpoint = EstablishedEndpoint:new({ budget = budget, transport = rightTransport, capacity = 1 })
        assert.is_true(leftEndpoint:register(left.connection))
        assert.is_true(rightEndpoint:register(right.connection))
        assert.has_error(function() left.connection:dispose() end, "established_connection_in_use")
        assert.equals(0, left.connection:enqueue(16, "\8", 0, 20))
        assert.same({ false, "established_connection_in_use" }, { leftEndpoint:unregister(left.connection) })
        assert.is_true(leftTransport:send("\29nopejunk", rightTransport:getLocalAddress()).ok)
        assert.same({ true, 0, 0, 1, true }, { leftEndpoint:update(0, 32, 1, 32) })
        assert.same({ true, 2, 1, 1, true }, { rightEndpoint:update(0, 32, 1, 32) })
        local id, _, lease = right.orderedReceive:pop()
        assert.equals(0, id)
        assert.is_true(lease:release().ok)
        assert.same({ true, 1, 0, 1, true }, { leftEndpoint:update(0.1, 32, 1, 32) })
        assert.same({ 1, 1, 0, 0 }, { left.orderedSend:getStatus() })
        assert.same({ true, 0, 0, 1, true }, { rightEndpoint:update(2, 32, 1, 32) })
        assert.is_true(leftEndpoint:unregister(left.connection))
        assert.is_true(rightEndpoint:unregister(right.connection))
        leftEndpoint:dispose()
        rightEndpoint:dispose()
    end)

    --- Registration rejects duplicate routes and update progress rotates across slots.
    --- @return nil
    it("bounds and fairly advances distinct registrations", function()
        local peer = rightTransport:getLocalAddress()
        local other, duplicate = side(leftTransport, peer, "othr"), side(leftTransport, peer)
        local endpoint = EstablishedEndpoint:new({ budget = budget, transport = leftTransport, capacity = 2 })
        assert.is_true(endpoint:register(left.connection))
        assert.same({ false, "duplicate_established_endpoint_token" }, { endpoint:register(duplicate.connection) })
        assert.is_true(endpoint:register(other.connection))
        assert.same({ false, "established_endpoint_full" }, { endpoint:register(duplicate.connection) })
        assert.same({ false, "invalid_established_endpoint_work" }, { endpoint:update(1, 0, 1, 1) })
        assert.same({ true, 0, 0, 1, true }, { endpoint:update(1, 1, 1, 1) })
        assert.equals(1, left.connection._time)
        assert.equals(0, other.connection._time)
        assert.same({ true, 0, 0, 1, true }, { endpoint:update(2, 1, 1, 1) })
        assert.equals(2, other.connection._time)
        assert.is_true(rightTransport:send("\0", leftTransport:getLocalAddress()).ok)
        assert.is_true(rightTransport:send("\0", leftTransport:getLocalAddress()).ok)
        assert.same({ true, 1, 1, 1, false }, { endpoint:update(2, 1, 1, 1) })
        assert.same({ true, 1, 1, 1, false }, { endpoint:update(2, 1, 1, 1) })
        assert.same({ true, 0, 0, 1, true }, { endpoint:update(2, 1, 1, 1) })
        assert.same({ false, "invalid_established_endpoint_time" }, { endpoint:update(1, 1, 1, 1) })
        assert.is_true(endpoint:unregister(left.connection))
        assert.is_true(endpoint:unregister(other.connection))
        endpoint:dispose()
        disposeSide(other)
        disposeSide(duplicate)
    end)

    --- Failed rollback is retried before later transport traffic is consumed.
    --- @return nil
    it("recovers pending receive rollback before routing another datagram", function()
        local endpoint = EstablishedEndpoint:new({ budget = budget, transport = rightTransport, capacity = 1 })
        assert.is_true(endpoint:register(right.connection))
        assert.is_true(left.connection:send(18, "\8", 0))
        local packet = assert(rightTransport:receive())
        local headerBytes = 1 + 4 + left.packetHeader._bitCount / 8
        local malformed = packet:sub(1, headerBytes) .. "\0TAG!"
        assert.is_true(leftTransport:send(malformed, rightTransport:getLocalAddress()).ok)
        assert.is_true(leftTransport:send(packet, rightTransport:getLocalAddress()).ok)
        PacketAdmission.abort = function() return false, "injected_abort_failure" end
        assert.same({ false, "packet_rollback_failed" }, { endpoint:update(0, 8, 1, 8) })
        assert.same({ false, "packet_rollback_failed" }, { endpoint:update(0, 8, 1, 8) })
        assert.is_nil(right.output:pop())
        PacketAdmission.abort = originalAbort
        assert.same({ true, 1, 0, 1, true }, { endpoint:update(0, 8, 1, 8) })
        assert.is_truthy(right.output:pop())
        assert.is_true(left.connection:receive(leftTransport:receive()))
        assert.is_true(left.connection:update(0.1, 8))
        assert.is_true(endpoint:update(2, 8, 1, 8))
        assert.is_true(endpoint:unregister(right.connection))
        endpoint:dispose()
    end)

    --- Two independent established sides exchange an ordered message over a real UDP socket pair.
    --- @return nil
    it("delivers and acknowledges an ordered message over IPv4 loopback", function()
        local available, socket = pcall(require, "socket")
        if not available then pending("LuaSocket is unavailable"); return end
        disposeSide(left)
        disposeSide(right)
        local from, to = UdpTransport:new(), UdpTransport:new()
        udpOwners = { from, to }
        local source = assert(from:bind("127.0.0.1", 0).value)
        local destination = assert(to:bind("127.0.0.1", 0).value)
        left, right = side(from, destination), side(to, source)
        local leftEndpoint = EstablishedEndpoint:new({ budget = budget, transport = from, capacity = 1 })
        local rightEndpoint = EstablishedEndpoint:new({ budget = budget, transport = to, capacity = 1 })
        assert.is_true(leftEndpoint:register(left.connection))
        assert.is_true(rightEndpoint:register(right.connection))
        assert.equals(0, left.connection:enqueue(16, "\77", 0, 20))
        assert.is_true(leftEndpoint:update(0, 32, 1, 32))
        local ready = socket.select({ to._socket }, nil, 1)
        assert.is_truthy(ready and ready[1], "udp_loopback_timeout")
        assert.same({ true, 1, 0, 1, true }, { rightEndpoint:update(0, 32, 1, 32) })
        local id, _, lease = right.orderedReceive:pop()
        assert.equals(0, id)
        assert.is_true(lease:release().ok)
        ready = socket.select({ from._socket }, nil, 1)
        assert.is_truthy(ready and ready[1], "udp_loopback_timeout")
        assert.same({ true, 1, 0, 1, true }, { leftEndpoint:update(0.1, 32, 1, 32) })
        assert.same({ 1, 1, 0, 0 }, { left.orderedSend:getStatus() })
        assert.is_true(rightEndpoint:update(2, 32, 1, 32))
        assert.is_true(leftEndpoint:unregister(left.connection))
        assert.is_true(rightEndpoint:unregister(right.connection))
        leftEndpoint:dispose()
        rightEndpoint:dispose()
    end)

    --- A real UDP acknowledgement reaches the bounded application outcome queue.
    --- @return nil
    it("reports an observed unreliable packet outcome over IPv4 loopback", function()
        local available, socket = pcall(require, "socket")
        if not available then pending("LuaSocket is unavailable"); return end
        disposeSide(left)
        disposeSide(right)
        local from, to = UdpTransport:new(), UdpTransport:new()
        udpOwners = { from, to }
        local source = assert(from:bind("127.0.0.1", 0).value)
        local destination = assert(to:bind("127.0.0.1", 0).value)
        left, right = side(from, destination, nil, nil, nil, nil, nil, nil, 1), side(to, source)
        local leftEndpoint = EstablishedEndpoint:new({ budget = budget, transport = from, capacity = 1 })
        local rightEndpoint = EstablishedEndpoint:new({ budget = budget, transport = to, capacity = 1 })
        assert.is_true(leftEndpoint:register(left.connection))
        assert.is_true(rightEndpoint:register(right.connection))
        assert.same({ true, 0 }, { left.connection:sendObserved(18, "\77", 0, 0) })
        local ready = socket.select({ to._socket }, nil, 1)
        assert.is_truthy(ready and ready[1], "udp_loopback_timeout")
        assert.is_true(rightEndpoint:update(0, 32, 1, 32))
        assert.equals("\18\77", right.output:pop())
        ready = socket.select({ from._socket }, nil, 1)
        assert.is_truthy(ready and ready[1], "udp_loopback_timeout")
        assert.is_true(leftEndpoint:update(0.1, 32, 1, 32))
        assert.same({ false, "established_connection_in_use" }, { leftEndpoint:unregister(left.connection) })
        assert.same({ "acked", 0 }, { left.connection:pollObserved() })
        assert.is_true(rightEndpoint:update(2, 32, 1, 32))
        assert.is_true(leftEndpoint:unregister(left.connection))
        assert.is_true(rightEndpoint:unregister(right.connection))
        leftEndpoint:dispose()
        rightEndpoint:dispose()
    end)

    --- Two pre-established endpoints exchange every unfragmented delivery mode over UDP.
    --- @return nil
    it("exchanges all four delivery modes in both directions over IPv4 loopback", function()
        local available, socket = pcall(require, "socket")
        if not available then pending("LuaSocket is unavailable"); return end
        disposeSide(left)
        disposeSide(right)
        local from, to = UdpTransport:new(), UdpTransport:new()
        udpOwners = { from, to }
        local source = assert(from:bind("127.0.0.1", 0).value)
        local destination = assert(to:bind("127.0.0.1", 0).value)
        left, right = side(from, destination), side(to, source)
        local leftEndpoint = EstablishedEndpoint:new({ budget = budget, transport = from, capacity = 1 })
        local rightEndpoint = EstablishedEndpoint:new({ budget = budget, transport = to, capacity = 1 })
        assert.is_true(leftEndpoint:register(left.connection))
        assert.is_true(rightEndpoint:register(right.connection))

        --- Submits one message of each selected delivery mode.
        --- @param value table Established test side.
        --- @param endpoint SyncEstablishedEndpoint Router for this side.
        --- @param now number Monotonic active-time observation.
        --- @return nil
        local function sendMixed(value, endpoint, now)
            assert.is_true(value.connection:send(18, "\5", now))
            assert.same({ true, 0 }, { value.connection:send(19, "\6", now) })
            assert.equals(0, value.connection:enqueue(16, "\7", now, 20))
            assert.equals(0, value.connection:enqueue(17, "\8", now, 20))
            assert.is_true(endpoint:update(now, 32, 1, 32))
        end

        --- Drains UDP packets through the endpoint and verifies every delivery output.
        --- @param transport SyncUdpTransport Receiving socket.
        --- @param target table Established test side.
        --- @param endpoint SyncEstablishedEndpoint Receiving router.
        --- @param now number Monotonic active-time observation.
        --- @return nil
        local function receiveMixed(transport, target, endpoint, now)
            for _ = 1, 8 do
                if target.output:getCount() == 2 and target.orderedReceive._count == 1
                    and target.reliableReceive._count == 1 then break end
                local ready = socket.select({ transport._socket }, nil, 1)
                assert.is_truthy(ready and ready[1], "udp_loopback_timeout")
                assert.is_true(endpoint:update(now, 32, 1, 32))
            end
            assert.equals("\18\5", target.output:pop())
            assert.equals("\19\2\0\6", target.output:pop())
            local _, _, orderedLease = target.orderedReceive:pop()
            local _, _, reliableLease = target.reliableReceive:pop()
            assert.is_not_nil(orderedLease)
            assert.is_not_nil(reliableLease)
            assert.is_true(orderedLease:release().ok)
            assert.is_true(reliableLease:release().ok)
        end

        sendMixed(left, leftEndpoint, 0)
        receiveMixed(to, right, rightEndpoint, 0)
        sendMixed(right, rightEndpoint, 0.1)
        receiveMixed(from, left, leftEndpoint, 0.2)
        local ready = socket.select({ to._socket }, nil, 1)
        assert.is_truthy(ready and ready[1], "udp_loopback_timeout")
        assert.is_true(rightEndpoint:update(0.3, 32, 1, 32))
        assert.same({ 1, 1, 0, 0 }, { left.orderedSend:getStatus() })
        assert.same({ 1, 1, 0, 0 }, { left.reliableSend:getStatus() })
        assert.same({ 1, 1, 0, 0 }, { right.orderedSend:getStatus() })
        assert.same({ 1, 1, 0, 0 }, { right.reliableSend:getStatus() })
        assert.is_true(leftEndpoint:update(2, 32, 1, 32))
        assert.is_true(leftEndpoint:unregister(left.connection))
        assert.is_true(rightEndpoint:unregister(right.connection))
        leftEndpoint:dispose()
        rightEndpoint:dispose()
    end)
end)
