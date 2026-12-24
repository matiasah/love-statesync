--- Exercises complete packet-body parsing and transactional admission.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local RingBuffer = require("statesync.core.RingBuffer")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local MessageBinding = require("statesync.schema.MessageBinding")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local UdpTransport = require("statesync.transport.UdpTransport")
local Envelope = require("statesync.connection.RoutingEnvelope")
local AckWindow = require("statesync.connection.AckWindow")
local PacketHeader = require("statesync.connection.PacketHeader")
local MessageHeader = require("statesync.connection.MessageHeader")
local PacketAdmission = require("statesync.connection.PacketAdmission")
local ReliableReceiver = require("statesync.connection.ReliableReceiver")
local OrderedWindow = require("statesync.connection.OrderedWindow")
local SequencedWindow = require("statesync.connection.SequencedWindow")
local PacketReceiver = require("statesync.connection.PacketReceiver")
local FragmentHeader = require("statesync.connection.FragmentHeader")
local FragmentEnvelope = require("statesync.connection.FragmentEnvelope")
local FragmentRegistry = require("statesync.connection.FragmentRegistry")

--- Registers integrated message-body and admission cases.
--- @return nil
describe("PacketReceiver", function()
    local budget, schema, binding, reader, writer, header, acks, admission, reliable, ordered, receiver, output, sequenced
    local firstCodec, secondCodec, thirdCodec, fourthCodec, declarations, release, udpOwners
    local fragmentHeader, fragmentEnvelope, fragmentRegistry, fragmentOutput, fragmentReader, fragmentWriter
    local fragmentSchema, fragmentBinding

    --- Creates selected codecs and bounded receive owners.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
        udpOwners = {}
        schema = Schema:new({ budget = budget, maximumMessages = 4, maximumFields = 1, maximumBytes = 256 })
        schema:message("First", "reliable"):field("value", T.uint8)
        schema:message("Second", "ordered", "events"):field("value", T.bool)
        schema:message("Third", "unreliable"):field("value", T.uint8)
        schema:message("Fourth", "sequenced", "latest"):field("value", T.uint8)
        assert.is_true(schema:freeze())
        binding = MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ "ready", 4 }, { binding:step(4) })
        firstCodec, secondCodec = assert(binding:get(16)), assert(binding:get(17))
        thirdCodec, fourthCodec = assert(binding:get(18)), assert(binding:get(19))
        reader = Reader:new({ budget = budget, maximumBytes = 128 })
        writer = Writer:new({ budget = budget, capacity = 128 })
        header = MessageHeader:new({
            budget = budget, typeBits = 5, typeMaximum = 31, streamBits = 5, streamMaximum = 31,
            sequencedBits = 8, sequencedMaximum = 255, reliableBits = 8, reliableMaximum = 255,
            orderedBits = 8, orderedMaximum = 255,
        })
        acks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        admission = PacketAdmission:new({ budget = budget, acknowledgements = acks, maximumOwners = 3 })
        reliable = ReliableReceiver:new({ budget = budget, capacity = 2, maximumBytes = 32, maximumSequence = 255 })
        ordered = OrderedWindow:new({ budget = budget, capacity = 2, maximumBytes = 32, maximumSequence = 255 })
        sequenced = SequencedWindow:new({ budget = budget, maximumSequence = 255 })
        output = RingBuffer:new({ budget = budget, capacity = 4, maximumBytes = 64 })
        declarations = {
            { typeId = 16, mode = "reliable", codec = firstCodec, receiver = reliable },
            { typeId = 17, mode = "ordered", stream = 1, codec = secondCodec, receiver = ordered },
            { typeId = 18, mode = "unreliable", codec = thirdCodec },
            { typeId = 19, mode = "sequenced", stream = 2, codec = fourthCodec, receiver = sequenced },
        }
        receiver = PacketReceiver:new({ budget = budget, header = header, admission = admission, output = output,
            bindings = declarations, maximumFrames = 4, maximumFrameBytes = 16 })
        release = Reservation.release
        fragmentHeader, fragmentEnvelope, fragmentRegistry, fragmentOutput, fragmentReader, fragmentWriter =
            nil, nil, nil, nil, nil, nil
        fragmentSchema, fragmentBinding = nil, nil
    end)

    --- Releases all owned resources after each case.
    --- @return nil
    after_each(function()
        Reservation.release = release
        for _, transport in ipairs(udpOwners) do assert.is_true(transport:close().ok) end
        receiver:dispose()
        assert.is_true(reliable:fail())
        assert.is_true(ordered:fail())
        assert.is_true(reliable:dispose())
        assert.is_true(ordered:dispose())
        if fragmentOutput then
            while fragmentOutput:pop() do end
            assert.is_true(fragmentRegistry:fail(4))
            fragmentRegistry:dispose()
            assert.is_true(fragmentOutput:dispose().ok)
            fragmentEnvelope:dispose()
            fragmentHeader:dispose()
            fragmentReader:dispose()
            fragmentWriter:dispose()
            fragmentBinding:dispose()
            fragmentSchema:dispose()
        end
        admission:dispose()
        assert.is_true(sequenced:dispose())
        while output:pop() do end
        assert.is_true(output:dispose().ok)
        acks:dispose()
        header:dispose()
        reader:dispose()
        writer:dispose()
        binding:dispose()
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Replaces the ordinary fixture with a fragmented reliable two-byte body.
    --- @param progress boolean? Enable authenticated progress controls; defaults to false.
    --- @return nil
    local function enableFragments(progress)
        receiver:dispose()
        assert.is_true(reliable:dispose())
        reliable = ReliableReceiver:new({ budget = budget, capacity = 2, maximumBytes = 32,
            maximumSequence = 255, enableFragmentation = true })
        fragmentSchema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 2, maximumBytes = 256 })
        fragmentSchema:message("Fragmented", "reliable"):field("first", T.uint8):field("second", T.uint8)
        assert.is_true(fragmentSchema:freeze())
        fragmentBinding = MessageBinding:new({ schema = fragmentSchema, budget = budget, maximumTypeId = 31,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ "ready", 1 }, { fragmentBinding:step(1) })
        declarations[1].codec, declarations[1].receiver = assert(fragmentBinding:get(16)), reliable
        fragmentHeader = FragmentHeader:new({ budget = budget, blockBits = 8, blockMaximum = 255,
            indexBits = 4, indexMaximum = 15, countBits = 4, countMaximum = 15 })
        fragmentEnvelope = FragmentEnvelope:new({ budget = budget, fragments = fragmentHeader, messages = header,
            maximumBytes = 32, maximumFragments = 8, maximumFragmentBytes = 8 })
        fragmentRegistry = FragmentRegistry:new({ budget = budget, capacity = 4, maximumBytes = 32,
            maximumFragmentBytes = 8, maximumFragments = 8, maximumBlockId = 255 })
        fragmentOutput = RingBuffer:new({ budget = budget, capacity = 1, maximumBytes = 0 })
        fragmentReader = Reader:new({ budget = budget, maximumBytes = 32 })
        fragmentWriter = Writer:new({ budget = budget, capacity = 16 })
        receiver = PacketReceiver:new({ budget = budget, header = header, admission = admission, output = output,
            bindings = declarations, maximumFrames = 4, maximumFrameBytes = 16,
            fragments = { envelope = fragmentEnvelope, typeId = 0, registry = fragmentRegistry,
                output = fragmentOutput, reader = fragmentReader, writer = fragmentWriter, timeout = 10,
                progressType = progress and 1 or nil } })
    end

    --- Builds one fragment of a reliable message body.
    --- @param index integer Zero-based fragment index.
    --- @param payload string Complete encoded body.
    --- @return string bytes Packet body with one fragment frame.
    local function fragmentBody(index, payload)
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "unreliable", 0, nil, nil))
        assert.is_true(fragmentEnvelope:write(writer, 0, index, 16, "reliable", nil, 0, payload, 1))
        return writer:finish()
    end

    --- Progress controls require a canonical complete body and a contiguous retained block range.
    --- @return nil
    it("rejects malformed or unobserved authenticated fragment progress without acknowledging it", function()
        enableFragments(true)
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "unreliable", 1, nil, nil))
        assert.is_true(writer:writeUnsigned(1, 1))
        assert.is_true(writer:writeUnsigned(0, 6))
        local progress = writer:finish()
        assert.is_true(reader:reset(progress:sub(1, 1) .. "\2" .. progress:sub(3)))
        assert.same({ false, "invalid_fragment_progress" }, { receiver:receive(reader, 0, 0) })
        assert.same({ true, "new" }, { acks:classify(0) })
        assert.is_true(reader:reset(progress))
        assert.same({ false, "invalid_fragment_progress" }, { receiver:receive(reader, 0, 0) })
        assert.same({ true, "new" }, { acks:classify(0) })
        assert.is_true(reader:reset(progress:sub(1, #progress - 1)))
        assert.is_false(receiver:receive(reader, 0, 0))
        assert.same({ true, "new" }, { acks:classify(0) })
        assert.is_true(reader:reset(progress .. "\0"))
        assert.is_false(receiver:receive(reader, 0, 0))
        assert.same({ true, "new" }, { acks:classify(0) })
        assert.is_true(reader:reset(fragmentBody(0, "\97\98")))
        assert.same({ true, "new" }, { receiver:receive(reader, 0, 0) })
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "unreliable", 1, nil, nil))
        assert.is_true(writer:writeUnsigned(1, 1))
        assert.is_true(writer:writeUnsigned(1, 6))
        assert.is_true(reader:reset(writer:finish()))
        assert.same({ false, "invalid_fragment_progress" }, { receiver:receive(reader, 1, 0) })
        assert.same({ true, "new" }, { acks:classify(1) })
        assert.is_true(reader:reset(progress))
        assert.same({ false, "invalid_fragment_progress" }, { receiver:receive(reader, 1, 0) })
        assert.same({ true, "new" }, { acks:classify(1) })
        assert.is_true(reader:reset(fragmentBody(1, "\97\98")))
        assert.same({ true, "new" }, { receiver:receive(reader, 1, 0) })
        assert.is_true(reader:reset(progress))
        assert.same({ true, "new" }, { receiver:receive(reader, 2, 0) })
        assert.equals(1, receiver:getFragmentProgress())
    end)

    --- Reordered fragments become the same framed bytes as unfragmented delivery.
    --- @return nil
    it("validates and admits reordered fragmented parents before acknowledgement", function()
        enableFragments()
        assert.is_true(reader:reset(fragmentBody(1, "\97\98")))
        assert.same({ true, "new" }, { receiver:receive(reader, 0, 1) })
        assert.is_nil(fragmentOutput:pop())
        assert.is_true(reader:reset(fragmentBody(0, "\97\98")))
        assert.same({ true, "new" }, { receiver:receive(reader, 1, 2) })
        local block = assert(fragmentOutput:peek())
        local fulfill = ReliableReceiver.fulfillFragment
        ReliableReceiver.fulfillFragment = function() return false, "injected_dispatch_failure" end
        local dispatched, status = receiver:dispatchFragment()
        ReliableReceiver.fulfillFragment = fulfill
        assert.same({ false, "injected_dispatch_failure" }, { dispatched, status })
        assert.equals(block, fragmentOutput:peek())
        assert.same({ true, "dispatched" }, { receiver:dispatchFragment() })
        assert.same({ true, "empty" }, { receiver:dispatchFragment() })
        assert.is_true(reader:reset(fragmentBody(0, "\99\98")))
        assert.same({ false, "conflicting_fragment" }, { receiver:receive(reader, 2, 3) })
        assert.same({ true, 1 }, { acks:getAck() })
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "unreliable", 0, nil, nil))
        assert.is_true(fragmentEnvelope:write(writer, 1, 0, 16, "reliable", nil, 0, "\97\98", 1))
        assert.is_true(reader:reset(writer:finish()))
        assert.same({ false, "conflicting_fragment_parent" }, { receiver:receive(reader, 2, 3) })
        local id, payload, lease, _, blockId = reliable:pop()
        assert.equals(0, id)
        assert.equals(0, blockId)
        assert.equals("\16\0\97\98", payload)
        assert.is_true(lease:release().ok)
        assert.is_true(fragmentRegistry:complete(0))
        assert.is_true(reader:reset(fragmentBody(0, "\97\98")))
        assert.same({ true, "new" }, { receiver:receive(reader, 2, 4) })
        assert.is_nil(fragmentOutput:pop())
    end)

    --- A full completion queue rolls back a new block and permits an exact retry.
    --- @return nil
    it("does not acknowledge or leak a new block when completion output is full", function()
        enableFragments()
        assert.is_true(fragmentOutput:push(99, 0).ok)
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "unreliable", 0, nil, nil))
        assert.is_true(fragmentEnvelope:write(writer, 0, 0, 16, "reliable", nil, 0, "\97\98", 2))
        local packet = writer:finish()
        assert.is_true(reader:reset(packet))
        assert.same({ false, "fragment_output_queue_full" }, { receiver:receive(reader, 0, 1) })
        assert.same({ false, 0 }, { acks:getAck() })
        assert.equals(0, fragmentRegistry._count)
        assert.equals(99, fragmentOutput:pop())
        assert.is_true(reader:reset(packet))
        assert.same({ true, "new" }, { receiver:receive(reader, 0, 1) })
        assert.is_not_nil(fragmentOutput:pop())
    end)

    --- A failure retiring an empty block remains pending after packet rollback succeeds.
    --- @return nil
    it("retries newly opened block cleanup after packet rollback", function()
        enableFragments()
        assert.is_true(fragmentOutput:push(99, 0).ok)
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "unreliable", 0, nil, nil))
        assert.is_true(fragmentEnvelope:write(writer, 0, 0, 16, "reliable", nil, 0, "\97\98", 2))
        assert.is_true(reader:reset(writer:finish()))
        local discard = FragmentRegistry.discardEmpty
        FragmentRegistry.discardEmpty = function() return false, "injected_cleanup_failure" end
        local accepted, reason, original = receiver:receive(reader, 0, 1)
        FragmentRegistry.discardEmpty = discard
        assert.same({ false, "packet_rollback_failed", "fragment_output_queue_full" },
            { accepted, reason, original })
        assert.equals(1, fragmentRegistry._count)
        assert.same({ false, 0 }, { acks:getAck() })
        assert.is_true(receiver:abort())
        assert.equals(0, fragmentRegistry._count)
        assert.equals(99, fragmentOutput:pop())
    end)

    --- An invalid complete body cannot publish or acknowledge its final fragment.
    --- @return nil
    it("rolls back a final fragment when the assembled body is invalid", function()
        enableFragments()
        assert.is_true(reader:reset(fragmentBody(0, "\97\98\99")))
        assert.same({ true, "new" }, { receiver:receive(reader, 0, 1) })
        assert.is_true(reader:reset(fragmentBody(1, "\97\98\99")))
        assert.same({ true, "new" }, { receiver:receive(reader, 1, 2) })
        assert.is_true(reader:reset(fragmentBody(2, "\97\98\99")))
        assert.same({ false, "trailing_input" }, { receiver:receive(reader, 2, 3) })
        assert.same({ true, 1 }, { acks:getAck() })
        assert.is_nil(fragmentOutput:pop())
        local block, status = fragmentRegistry:open({ block = 0, parentType = 16, mode = "reliable", id = 0,
            totalBytes = 3, fragmentBytes = 1, fragmentCount = 3, now = 3, deadline = 13 })
        assert.equals("existing", status)
        assert.same({ 2, 3, 2, 0, false }, { block:getStatus() })
    end)

    --- Terminal cleanup preserves unfinished owners and queues until a failed release succeeds.
    --- @return nil
    it("incrementally cleans reliable, fragment and unreliable receive obligations", function()
        enableFragments()
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "unreliable", 0, nil, nil))
        assert.is_true(fragmentEnvelope:write(writer, 0, 0, 16, "reliable", nil, 0, "\97\98", 2))
        assert.is_true(reader:reset(writer:finish()))
        assert.is_true(receiver:receive(reader, 0, 1))
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "ordered", 17, 1, 0))
        assert.is_true(secondCodec:write(writer, true))
        assert.is_true(header:write(writer, "unreliable", 18, nil, nil))
        assert.is_true(thirdCodec:write(writer, 7))
        assert.is_true(reader:reset(writer:finish()))
        assert.is_true(receiver:receive(reader, 1, 1))
        local target = ordered._leases[1]
        Reservation.release = function(value)
            if value == target then error("injected_release_failure") end
            return release(value)
        end
        local progressed, reason = receiver:fail(32)
        Reservation.release = release
        assert.same({ false, "ordered_cleanup_failed" }, { progressed, reason })
        assert.is_not_nil(fragmentOutput:peek())
        assert.equals(1, fragmentRegistry._count)
        local status
        for _ = 1, 16 do
            local work
            progressed, status, work = receiver:fail(1)
            assert.is_true(progressed)
            assert.is_true(work <= 1)
            if status == "done" then break end
        end
        assert.equals("done", status)
        assert.is_nil(fragmentOutput:peek())
        assert.is_nil(output:peek())
        assert.equals(0, fragmentRegistry._count)
        assert.same({ nil, "reliable_receiver_closed" }, { reliable:getStatus() })
        assert.same({ nil, "ordered_window_closed" }, { ordered:getStatus() })
    end)

    --- Registry cleanup retains fragment ownership when a fragment lease cannot be released.
    --- @return nil
    it("retries fragment registry cleanup after terminal receive failure", function()
        enableFragments()
        assert.is_true(reader:reset(fragmentBody(0, "\97\98")))
        assert.is_true(receiver:receive(reader, 0, 1))
        local block = assert(fragmentRegistry:open({ block = 0, parentType = 16, mode = "reliable", id = 0,
            totalBytes = 2, fragmentBytes = 1, fragmentCount = 2, now = 1, deadline = 11 }))
        local target = block._leases[1]
        Reservation.release = function(value)
            if value == target then error("injected_release_failure") end
            return release(value)
        end
        local progressed, reason = receiver:fail(32)
        Reservation.release = release
        assert.same({ false, "fragment_cleanup_failed" }, { progressed, reason })
        assert.equals(1, fragmentRegistry._count)
        local status
        repeat
            progressed, status = receiver:fail(1)
            assert.is_true(progressed)
        until status == "done"
        assert.equals(0, fragmentRegistry._count)
    end)

    --- Encodes a reliable message followed by an ordered boolean message.
    --- @param stream integer Ordered stream ID.
    --- @return string bytes Complete unfragmented packet body.
    local function body(stream)
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "reliable", 16, nil, 0))
        assert.is_true(firstCodec:write(writer, 97))
        assert.is_true(header:write(writer, "ordered", 17, stream, 0))
        assert.is_true(secondCodec:write(writer, true))
        return writer:finish()
    end

    --- Encodes all four delivery modes in a single packet body.
    --- @param sequence integer Sequenced-message ID.
    --- @return string bytes Complete mixed packet body.
    local function mixed(sequence)
        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "reliable", 16, nil, 0))
        assert.is_true(firstCodec:write(writer, 97))
        assert.is_true(header:write(writer, "sequenced", 19, 2, sequence))
        assert.is_true(fourthCodec:write(writer, 6))
        assert.is_true(header:write(writer, "unreliable", 18, nil, nil))
        assert.is_true(thirdCodec:write(writer, 5))
        assert.is_true(header:write(writer, "ordered", 17, 1, 0))
        assert.is_true(secondCodec:write(writer, true))
        return writer:finish()
    end

    --- All four delivery modes share packet admission, while sequenced staleness is per stream.
    --- @return nil
    it("admits mixed delivery modes and drops stale sequenced frames", function()
        assert.is_true(reader:reset(mixed(4)))
        assert.same({ true, "new" }, { receiver:receive(reader, 0) })
        assert.same({ true, 0 }, { acks:getAck() })
        assert.equals(4, sequenced:getHighest())
        assert.equals("\19\130\0\6", output:pop())
        assert.equals("\18\5", output:pop())
        assert.is_nil(output:pop())
        local _, _, firstLease = reliable:pop()
        local _, _, secondLease = ordered:pop()
        assert.is_true(firstLease:release().ok)
        assert.is_true(secondLease:release().ok)

        assert.is_true(writer:reset())
        assert.is_true(header:write(writer, "sequenced", 19, 2, 3))
        assert.is_true(fourthCodec:write(writer, 7))
        assert.is_true(header:write(writer, "unreliable", 18, nil, nil))
        assert.is_true(thirdCodec:write(writer, 8))
        assert.is_true(reader:reset(writer:finish()))
        assert.same({ true, "new" }, { receiver:receive(reader, 1) })
        assert.equals(4, sequenced:getHighest())
        assert.equals("\18\8", output:pop())
        assert.is_nil(output:pop())
    end)

    --- Queue pressure rejects and rolls back every delivery mode until output becomes available.
    --- @return nil
    it("rolls back mixed frames when unreliable output has no capacity", function()
        for _ = 1, 4 do assert.is_true(output:push("x", 1).ok) end
        local bytes = mixed(4)
        assert.is_true(reader:reset(bytes))
        assert.same({ false, "packet_output_full" }, { receiver:receive(reader, 0) })
        assert.same({ false, 0 }, { acks:getAck() })
        assert.is_nil(sequenced:getHighest())
        assert.same({ nil, nil, nil, "reliable_message_pending" }, { reliable:pop() })
        for _ = 1, 4 do assert.equals("x", output:pop()) end

        assert.is_true(reader:reset(bytes))
        assert.same({ true, "new" }, { receiver:receive(reader, 0) })
        assert.equals(4, sequenced:getHighest())
        assert.equals("\19\130\0\6", output:pop())
        assert.equals("\18\5", output:pop())
        local _, _, firstLease = reliable:pop()
        local _, _, secondLease = ordered:pop()
        assert.is_true(firstLease:release().ok)
        assert.is_true(secondLease:release().ok)
    end)

    --- A late malformed frame discards output staged earlier in the packet.
    --- @return nil
    it("does not publish unreliable output or sequence progress on a later parse error", function()
        local bytes = mixed(4)
        assert.is_true(reader:reset(bytes:sub(1, #bytes - 1)))
        assert.same({ false, "truncated_input" }, { receiver:receive(reader, 0) })
        assert.same({ false, 0 }, { acks:getAck() })
        assert.is_nil(sequenced:getHighest())
        assert.is_nil(output:pop())
        assert.same({ nil, nil, nil, "reliable_message_pending" }, { reliable:pop() })
    end)

    --- Output appended during publication is removed if packet commit refuses.
    --- @return nil
    it("restores existing output if packet admission fails after appends", function()
        assert.is_true(output:push("first", 5).ok)
        assert.is_true(output:push("second", 6).ok)
        assert.is_true(output:push("existing", 8).ok)
        assert.equals("first", output:pop())
        assert.equals("second", output:pop())
        assert.is_true(reader:reset(mixed(4)))
        local commit = PacketAdmission.commit
        PacketAdmission.commit = function() return false, "injected_commit_refusal" end
        local accepted, reason = receiver:receive(reader, 0)
        PacketAdmission.commit = commit
        assert.is_false(accepted)
        assert.equals("injected_commit_refusal", reason)
        assert.same({ false, 0 }, { acks:getAck() })
        assert.is_nil(sequenced:getHighest())
        assert.equals("existing", output:pop())
        assert.is_nil(output:pop())
        assert.same({ nil, nil, nil, "reliable_message_pending" }, { reliable:pop() })
    end)

    --- A real memory datagram is parsed using independently bound schema codecs.
    --- @return nil
    it("admits four-mode coalesced frames over memory transport and suppresses a duplicate packet", function()
        local network = MemoryNetwork:new()
        local client, server = MemoryTransport:new({ network = network }), MemoryTransport:new({ network = network })
        local clientAddress = assert(client:bind("client", 24001).value)
        local serverAddress = assert(server:bind("server", 24002).value)
        local packet = mixed(4)
        assert.is_true(writer:reset())
        assert.is_true(Envelope.writeConnected(writer, "test"))
        local senderAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local packetHeader = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        assert.is_true(packetHeader:write(writer, 1, 0, 0, senderAcks))
        assert.is_true(writer:writeBytes(packet))
        local datagram = writer:finish()

        for attempt = 1, 2 do
            assert.is_true(client:send(datagram, serverAddress).ok)
            local bytes, source = server:receive()
            assert.equals(clientAddress.key, source.key)
            local kind, _, _, offset = Envelope.inspect(bytes)
            assert.equals("connected", kind)
            assert.is_true(reader:reset(bytes, offset))
            local ok, _, _, sequence = packetHeader:read(reader)
            assert.is_true(ok)
            assert.same({ true, attempt == 1 and "new" or "duplicate" }, { receiver:receive(reader, sequence) })
        end
        assert.same({ true, 0 }, { acks:getAck() })
        local id, payload, lease = reliable:pop()
        assert.equals(0, id)
        assert.equals("\16\0\97", payload)
        assert.is_true(lease:release().ok)
        id, payload, lease = ordered:pop()
        assert.equals(0, id)
        assert.equals("\17\1\0\1", payload)
        assert.is_true(lease:release().ok)
        assert.same({ nil, nil, nil, "ordered_message_pending" }, { ordered:pop() })
        assert.equals("\19\130\0\6", output:pop())
        assert.equals("\18\5", output:pop())
        assert.is_nil(output:pop())
        packetHeader:dispose()
        senderAcks:dispose()
        assert.is_true(client:close().ok)
        assert.is_true(server:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- Two independent receive stacks exchange all four modes over real UDP loopback.
    --- @return nil
    it("admits four-mode frames in both directions over IPv4 loopback", function()
        local available, socket = pcall(require, "socket")
        if not available then pending("LuaSocket is unavailable"); return end
        local client, server = UdpTransport:new(), UdpTransport:new()
        udpOwners = { client, server }
        local clientAddress = assert(client:bind("127.0.0.1", 0).value)
        local serverAddress = assert(server:bind("127.0.0.1", 0).value)
        local remoteAcks = AckWindow:new({ budget = budget, width = 8, maximum = 255 })
        local remoteAdmission = PacketAdmission:new({ budget = budget, acknowledgements = remoteAcks, maximumOwners = 3 })
        local remoteReliable = ReliableReceiver:new({ budget = budget, capacity = 2,
            maximumBytes = 32, maximumSequence = 255 })
        local remoteOrdered = OrderedWindow:new({ budget = budget, capacity = 2, maximumBytes = 32, maximumSequence = 255 })
        local remoteSequenced = SequencedWindow:new({ budget = budget, maximumSequence = 255 })
        local remoteOutput = RingBuffer:new({ budget = budget, capacity = 4, maximumBytes = 64 })
        local remote = PacketReceiver:new({ budget = budget, header = header, admission = remoteAdmission,
            output = remoteOutput, maximumFrames = 4, maximumFrameBytes = 16, bindings = {
                { typeId = 16, mode = "reliable", codec = firstCodec, receiver = remoteReliable },
                { typeId = 17, mode = "ordered", stream = 1, codec = secondCodec, receiver = remoteOrdered },
                { typeId = 18, mode = "unreliable", codec = thirdCodec },
                { typeId = 19, mode = "sequenced", stream = 2, codec = fourthCodec, receiver = remoteSequenced },
            } })
        local packetHeader = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
            packetBits = 8, ackBits = 8, ackValidBit = 0 })
        local bytes = mixed(4)

        --- Sends one packet and receives its four-mode body on the other stack.
        --- @param source SyncUdpTransport Sending transport.
        --- @param destination SyncUdpTransport Receiving transport.
        --- @param destinationAddress SyncAddress Receiver endpoint.
        --- @param localAcks SyncAckWindow Sender's receive acknowledgement window.
        --- @param target SyncPacketReceiver Target body receiver.
        --- @return nil
        local function exchange(source, destination, destinationAddress, localAcks, target)
            assert.is_true(writer:reset())
            assert.is_true(Envelope.writeConnected(writer, "test"))
            assert.is_true(packetHeader:write(writer, 1, 0, 0, localAcks))
            assert.is_true(writer:writeBytes(bytes))
            assert.is_true(source:send(writer:finish(), destinationAddress).ok)
            local readable = socket.select({ destination._socket }, nil, 1)
            assert.is_truthy(readable and readable[1], "udp_loopback_timeout")
            local datagram, address = destination:receive()
            assert.equals(source:getLocalAddress().key, address.key)
            local kind, _, _, offset = Envelope.inspect(datagram)
            assert.equals("connected", kind)
            assert.is_true(reader:reset(datagram, offset))
            local ok, _, _, sequence = packetHeader:read(reader)
            assert.is_true(ok)
            assert.same({ true, "new" }, { target:receive(reader, sequence) })
        end

        exchange(client, server, serverAddress, acks, remote)
        exchange(server, client, clientAddress, remoteAcks, receiver)
        for _, values in ipairs({
            { reliable, ordered, output, sequenced }, { remoteReliable, remoteOrdered, remoteOutput, remoteSequenced },
        }) do
            local _, _, firstLease = values[1]:pop()
            local _, _, secondLease = values[2]:pop()
            assert.is_true(firstLease:release().ok)
            assert.is_true(secondLease:release().ok)
            assert.equals("\19\130\0\6", values[3]:pop())
            assert.equals("\18\5", values[3]:pop())
            assert.equals(4, values[4]:getHighest())
        end
        remote:dispose()
        assert.is_true(remoteReliable:dispose())
        assert.is_true(remoteOrdered:dispose())
        assert.is_true(remoteSequenced:dispose())
        remoteAdmission:dispose()
        remoteAcks:dispose()
        assert.is_true(remoteOutput:dispose().ok)
        packetHeader:dispose()
    end)

    --- A malformed later frame must roll back an earlier reliable frame.
    --- @return nil
    it("rejects truncation, noncanonical body padding and wrong streams atomically", function()
        local good = body(1)
        local samples = {
            { good:sub(1, #good - 1), "truncated_input" },
            { good:sub(1, #good - 1) .. "\2", "nonzero_padding" },
            { body(2), "packet_wrong_stream" },
        }
        for _, sample in ipairs(samples) do
            assert.is_true(reader:reset(sample[1]))
            assert.same({ false, sample[2] }, { receiver:receive(reader, 0) })
            assert.same({ false, 0 }, { acks:getAck() })
            assert.same({ nil, nil, nil, "reliable_message_pending" }, { reliable:pop() })
        end
        assert.is_true(reader:reset(good))
        assert.same({ true, "new" }, { receiver:receive(reader, 0) })
        local _, _, firstLease = reliable:pop()
        local _, _, secondLease = ordered:pop()
        assert.is_true(firstLease:release().ok)
        assert.is_true(secondLease:release().ok)
    end)

    --- Failed rollback remains retryable and does not acknowledge the malformed packet.
    --- @return nil
    it("retains a failed rollback for explicit retry", function()
        local bytes = body(1)
        assert.is_true(reader:reset(bytes:sub(1, #bytes - 1)))
        Reservation.release = function() error("injected_release_failure") end
        local accepted, reason, original = receiver:receive(reader, 0)
        Reservation.release = release
        assert.is_false(accepted)
        assert.equals("packet_rollback_failed", reason)
        assert.equals("truncated_input", original)
        assert.same({ false, 0 }, { acks:getAck() })
        assert.is_true(receiver:abort())
        assert.is_true(reader:reset(bytes))
        assert.same({ true, "new" }, { receiver:receive(reader, 0) })
        local _, _, firstLease = reliable:pop()
        local _, _, secondLease = ordered:pop()
        assert.is_true(firstLease:release().ok)
        assert.is_true(secondLease:release().ok)
    end)

    --- Ambiguous ordered namespaces and repeated type IDs cannot be bound.
    --- @return nil
    it("rejects duplicate types and inconsistent ordered stream ownership", function()
        local duplicate = {
            declarations[1], { typeId = 16, mode = "ordered", stream = 1, codec = secondCodec, receiver = ordered },
        }
        assert.has_error(function()
            PacketReceiver:new({ budget = budget, header = header, admission = admission, output = output,
                bindings = duplicate, maximumFrames = 2, maximumFrameBytes = 16 })
        end, "duplicate_packet_type")
        local aliases = {
            declarations[2], { typeId = 18, mode = "ordered", stream = 2, codec = secondCodec, receiver = ordered },
        }
        assert.has_error(function()
            PacketReceiver:new({ budget = budget, header = header, admission = admission, output = output,
                bindings = aliases, maximumFrames = 2, maximumFrameBytes = 16 })
        end, "inconsistent_ordered_packet_stream")
    end)

    --- Limits and unknown types reject the packet without publishing earlier frames.
    --- @return nil
    it("enforces frame count, frame size and selected type limits", function()
        local bytes = body(1)
        assert.is_true(reader:reset(bytes:sub(1, 3) .. "\31"))
        assert.same({ false, "packet_unknown_type" }, { receiver:receive(reader, 0) })
        assert.same({ false, 0 }, { acks:getAck() })
        assert.same({ nil, nil, nil, "reliable_message_pending" }, { reliable:pop() })

        receiver:dispose()
        receiver = PacketReceiver:new({ budget = budget, header = header, admission = admission, output = output,
            bindings = declarations, maximumFrames = 1, maximumFrameBytes = 16 })
        assert.is_true(reader:reset(bytes))
        assert.same({ false, "packet_frame_limit" }, { receiver:receive(reader, 0) })
        assert.same({ false, 0 }, { acks:getAck() })
        assert.same({ nil, nil, nil, "reliable_message_pending" }, { reliable:pop() })

        receiver:dispose()
        receiver = PacketReceiver:new({ budget = budget, header = header, admission = admission, output = output,
            bindings = declarations, maximumFrames = 2, maximumFrameBytes = 2 })
        assert.is_true(reader:reset(bytes))
        assert.same({ false, "packet_frame_too_large" }, { receiver:receive(reader, 0) })
        assert.same({ false, 0 }, { acks:getAck() })
        assert.same({ nil, nil, nil, "reliable_message_pending" }, { reliable:pop() })
    end)

    --- The receiver keeps its own selected mapping rather than mutable caller records.
    --- @return nil
    it("uses the mapping snapshot even if caller declarations change", function()
        local bytes = body(1)
        declarations[1].typeId, declarations[1].codec = 25, secondCodec
        declarations[2].stream = 7
        assert.is_true(reader:reset(bytes))
        assert.same({ true, "new" }, { receiver:receive(reader, 0) })
        local _, _, firstLease = reliable:pop()
        local _, _, secondLease = ordered:pop()
        assert.is_true(firstLease:release().ok)
        assert.is_true(secondLease:release().ok)
    end)

    --- The body size check applies before parsing or packet admission.
    --- @return nil
    it("rejects oversized packet-body slices before recording an acknowledgement", function()
        local largeReader = Reader:new({ budget = budget, maximumBytes = 1201 })
        assert.is_true(largeReader:reset(string.rep("\0", 1201)))
        assert.same({ false, "packet_too_large" }, { receiver:receive(largeReader, 0) })
        assert.same({ false, 0 }, { acks:getAck() })
        largeReader:dispose()
    end)
end)
