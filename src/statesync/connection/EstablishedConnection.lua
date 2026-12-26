--- Drives established messages and optional fragmented sends through packet owners.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local CompiledCodec = require("statesync.codec.CompiledCodec")
local MessageHeader = require("statesync.connection.MessageHeader")
local ConnectionSender = require("statesync.connection.ConnectionSender")
local ConnectionReceiver = require("statesync.connection.ConnectionReceiver")
local ReliableSender = require("statesync.connection.ReliableSender")
local ReliableBlock = require("statesync.connection.ReliableBlock")
local FragmentEnvelope = require("statesync.connection.FragmentEnvelope")
local RttEstimator = require("statesync.connection.RttEstimator")

--- @class SyncEstablishedConnectionBinding
--- @field typeId integer Selected message type.
--- @field mode SyncDeliveryMode Delivery mode.
--- @field stream integer? Selected ordered or sequenced stream.
--- @field codec SyncCompiledCodec Borrowed body codec.
--- @field sender SyncReliableSender? Exclusively borrowed reliable message-ID owner.
--- @field owner integer? Connection-local identity for this reliable message-ID space.

--- @class SyncEstablishedConnectionOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field sender SyncConnectionSender Exclusively borrowed established sender.
--- @field receiver SyncConnectionReceiver Exclusively borrowed established receiver.
--- @field reader SyncByteReader Exclusively borrowed body-validation reader.
--- @field writer SyncByteWriter Exclusively borrowed frame builder.
--- @field header SyncMessageHeader Borrowed message-header codec.
--- @field estimator SyncRttEstimator Exclusively borrowed retransmission estimator.
--- @field bindings SyncEstablishedConnectionBinding[] Dense selected type mappings.
--- @field fragmentEnvelope SyncFragmentEnvelope? Exclusively borrowed selected fragment codec; defaults to disabled.
--- @field fragmentType integer? Reserved outer fragment message type; required with fragmentEnvelope.
--- @field fragmentWindow integer? Maximum outstanding block-ID span, 1 through 256; defaults to disabled.
--- @field fragmentProgressType integer? Reserved outgoing fragment-progress control type; defaults to disabled.
--- @field cleanupReceive boolean? Whether terminal failure also clears borrowed receive obligations; defaults to false.
--- @field maximumObservedPackets integer? Retained application packet outcomes; defaults to zero.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncEstablishedConnection
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned binding and transient-frame accounting.
--- @field private _sender SyncConnectionSender? Borrowed established sender.
--- @field private _receiver SyncConnectionReceiver? Borrowed established receiver.
--- @field private _reader SyncByteReader? Borrowed body-validation reader.
--- @field private _writer SyncByteWriter? Borrowed message-frame builder.
--- @field private _header SyncMessageHeader? Borrowed message-header codec.
--- @field private _estimator SyncRttEstimator? Borrowed retransmission estimator.
--- @field private _bindings table<integer, SyncEstablishedConnectionBinding>? Copied type-indexed mappings.
--- @field private _owners SyncReliableSender[]? Distinct borrowed message-ID owners.
--- @field private _ownerIds integer[]? Connection-local identity for each owner.
--- @field private _ownerCount integer Number of distinct reliable ID owners.
--- @field private _sequenced table<integer, integer>? Next sequenced-message ID per stream.
--- @field private _cursor integer Next owner to scan for due transmissions.
--- @field private _dispatchTurn boolean Whether the next update prioritizes one fragment completion.
--- @field private _reference SyncConnectionSendReference[]? Reused single-reference transaction.
--- @field private _emptyReferences table? Reused empty reference list.
--- @field private _fragmentEnvelope SyncFragmentEnvelope? Borrowed selected fragment codec.
--- @field private _fragmentType integer? Reserved outer fragment type.
--- @field private _nextBlock integer Next non-reused outgoing fragment block ID.
--- @field private _fragmentWindow integer? Maximum tracked outgoing block-ID span.
--- @field private _fragmentFloor integer Lowest outgoing block ID not yet fully acknowledged.
--- @field private _fragmentCompleted table<integer, boolean>? Completed IDs in the bounded tracking window.
--- @field private _fragmentProgressType integer? Reserved outgoing progress-control type.
--- @field private _fragmentProgressSent integer? Most recently sent retirement floor.
--- @field private _fragmentProgressConfirmed integer? Highest floor confirmed by a packet acknowledgement.
--- @field private _fragmentProgressDue number? Earliest retransmission observation for the last floor.
--- @field private _endpoint SyncEstablishedEndpoint? Endpoint exclusively routing this connection.
--- @field private _pendingOutcome string? Tracker outcome not yet accepted by packet references.
--- @field private _pendingSequence integer? Packet sequence for the pending outcome.
--- @field private _pendingSentAt number? Original send observation for the pending outcome.
--- @field private _pendingOwner integer? Owner identity for a consumed reference awaiting acknowledgement.
--- @field private _pendingMessage integer? Message ID for a consumed reference awaiting acknowledgement.
--- @field private _pendingFragment integer? Fragment index for a consumed fragment acknowledgement.
--- @field private _pendingBlock integer? Block identity retained across retryable ACK cleanup.
--- @field private _ackDue boolean Whether received message data needs an outgoing acknowledgement.
--- @field private _failOwner integer Next send owner to release during terminal failure.
--- @field private _cleanupReceive boolean Whether terminal cleanup includes receive obligations.
--- @field private _observedCapacity integer Maximum outstanding or unconsumed observed packets.
--- @field private _observedCount integer Number of reserved observed packets.
--- @field private _observed table<integer, table> Fixed observed-packet slots.
--- @field private _observedIndex table<integer, integer> Packet sequence to observed slot.
--- @field private _observedCursor integer Next observed slot to poll.
--- @field private _observedReference SyncConnectionSendReference[] Reused observed-packet reference.
--- @field private _observer table? Exclusive observed-packet consumer.
--- @field private _time number Last accepted nondecreasing active-time observation.
--- @field private _failed boolean Whether a terminal invariant or delivery failure fenced admission.
--- @field private _closed boolean Whether final cleanup has begun.
--- @field private _busy boolean Whether an operation or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local EstablishedConnection = Class.define("SyncEstablishedConnection")
EstablishedConnection._progressOwner = Limits.bootstrap():get("sequenceValue")
EstablishedConnection._observedOwner = Limits.bootstrap():get("sequenceValue") - 1

--- Validates and counts bounded type mappings without retaining caller tables.
--- @param bindings any Candidate dense array.
--- @param header SyncMessageHeader Selected message header.
--- @return integer count Number of mappings.
function EstablishedConnection._validateBindings(bindings, header)
    assert(type(bindings) == "table" and getmetatable(bindings) == nil, "invalid_established_connection_bindings")
    local count = 0
    for key in next, bindings do
        count = count + 1
        assert(MessageHeader._inRange(key, 1, 256), "invalid_established_connection_bindings")
    end
    assert(count > 0, "invalid_established_connection_bindings")
    for index = 1, count do
        local item = rawget(bindings, index)
        assert(type(item) == "table" and getmetatable(item) == nil, "invalid_established_connection_binding")
        for key in next, item do
            assert(key == "typeId" or key == "mode" or key == "stream" or key == "codec"
                or key == "sender" or key == "owner", "invalid_established_connection_binding")
        end
        assert(MessageHeader._inRange(item.typeId, 0, header._typeMaximum), "invalid_established_connection_identity")
        assert(Class.isInstance(item.codec, CompiledCodec) and not item.codec._disposed,
            "invalid_established_connection_codec")
        if item.mode == "ordered" or item.mode == "reliable" then
            assert(MessageHeader._inRange(item.owner, 0, Limits.bootstrap():get("sequenceValue"))
                and Class.isInstance(item.sender, ReliableSender) and not item.sender._closed
                and not item.sender._failed and not item.sender._pending and item.sender._count == 0,
                "invalid_established_connection_sender")
        else
            assert(item.sender == nil and item.owner == nil, "invalid_established_connection_sender")
        end
        if item.mode == "ordered" then
            assert(MessageHeader._inRange(item.stream, 0, header._streamMaximum)
                and item.sender._maximumSequence <= header._orderedMaximum, "invalid_established_connection_stream")
        elseif item.mode == "reliable" then
            assert(item.stream == nil
                and item.sender._maximumSequence <= header._reliableMaximum, "invalid_established_connection_mode")
        elseif item.mode == "sequenced" then
            assert(MessageHeader._inRange(item.stream, 0, header._streamMaximum),
                "invalid_established_connection_stream")
        else
            assert(item.mode == "unreliable" and item.stream == nil, "invalid_established_connection_mode")
        end
        for previous = 1, index - 1 do
            local other = rawget(bindings, previous)
            assert(other.typeId ~= item.typeId, "duplicate_established_connection_type")
            if other.sender and item.sender then
                assert((other.sender == item.sender) == (other.owner == item.owner),
                    "inconsistent_established_connection_owner")
                if other.mode == item.mode then
                    if item.mode == "reliable" then
                        assert(other.sender == item.sender, "inconsistent_established_connection_owner")
                    else
                        assert((other.stream == item.stream) == (other.sender == item.sender),
                            "inconsistent_established_connection_stream")
                    end
                else
                    assert(other.sender ~= item.sender, "inconsistent_established_connection_owner")
                end
            end
        end
    end
    return count
end

--- Creates one already established message path with finite work per update.
--- Constructor cleanup failure throws the fenced owner for an explicit retry.
--- @param options SyncEstablishedConnectionOptions Selected profile and exclusively borrowed owners.
--- @return SyncEstablishedConnection connection Open established message path.
function EstablishedConnection:new(options)
    assert(self == EstablishedConnection, "invalid_established_connection_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_established_connection_options")
    for key in next, options do
        assert(key == "budget" or key == "sender" or key == "receiver" or key == "reader" or key == "writer"
            or key == "header" or key == "estimator" or key == "bindings" or key == "fragmentEnvelope"
            or key == "fragmentType" or key == "fragmentWindow" or key == "fragmentProgressType"
            or key == "cleanupReceive" or key == "maximumObservedPackets" or key == "logger",
            "invalid_established_connection_option")
    end
    local budget, sender, receiver, header = options.budget, options.sender, options.receiver, options.header
    assert(options.cleanupReceive == nil or type(options.cleanupReceive) == "boolean",
        "invalid_established_receive_cleanup")
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"), "invalid_established_connection_budget")
    assert(Class.isInstance(sender, ConnectionSender) and not sender._closed and not sender._failed
        and not sender._busy and sender._sequence == nil, "invalid_established_connection_sender")
    assert(Class.isInstance(receiver, ConnectionReceiver) and not receiver._closed and not receiver._failed
        and not receiver._busy and not receiver._packets._pending, "invalid_established_connection_receiver")
    assert(sender._tracker == receiver._tracker
        and sender._acks == receiver._packets._admission._acknowledgements
        and sender._peer.key == receiver._peer.key and sender._token == receiver._token
        and sender._tracker._freeCount == sender._tracker._capacity and sender._references._count == 0,
        "inconsistent_established_connection_owners")
    assert(Class.isInstance(options.reader, Reader) and not options.reader._disposed,
        "invalid_established_connection_reader")
    assert(Class.isInstance(options.writer, Writer) and not options.writer._disposed,
        "invalid_established_connection_writer")
    assert(Class.isInstance(header, MessageHeader) and not header._closed, "invalid_established_connection_header")
    assert(Class.isInstance(options.estimator, RttEstimator) and not options.estimator._closed,
        "invalid_established_connection_estimator")
    local count = EstablishedConnection._validateBindings(options.bindings, header)
    local observedCapacity = options.maximumObservedPackets
    if observedCapacity == nil then observedCapacity = 0 end
    assert(MessageHeader._inRange(observedCapacity, 0, sender._tracker._capacity),
        "invalid_established_observed_capacity")
    if observedCapacity > 0 then
        for index = 1, count do
            assert(options.bindings[index].owner ~= EstablishedConnection._observedOwner,
                "invalid_established_observed_owner")
        end
    end
    if options.fragmentEnvelope ~= nil then
        assert(Class.isInstance(options.fragmentEnvelope, FragmentEnvelope) and not options.fragmentEnvelope._closed
            and not options.fragmentEnvelope._reader and options.fragmentEnvelope._messages == header
            and options.fragmentEnvelope._fragments and not options.fragmentEnvelope._fragments._closed
            and MessageHeader._inRange(options.fragmentType, 0, header._typeMaximum),
            "invalid_established_fragment_profile")
        for index = 1, count do
            assert(options.bindings[index].typeId ~= options.fragmentType, "duplicate_established_fragment_type")
        end
        assert(options.fragmentWindow == nil or MessageHeader._inRange(options.fragmentWindow, 1, 256),
            "invalid_established_fragment_window")
        if options.fragmentProgressType ~= nil then
            assert(options.fragmentWindow and MessageHeader._inRange(options.fragmentProgressType, 0, header._typeMaximum)
                and options.fragmentProgressType ~= options.fragmentType, "invalid_fragment_progress_type")
            local frameBytes = math.ceil(header._typeBits / 8) + 7
            local datagramBytes = 1 + #sender._token + math.ceil(sender._header._bitCount / 8)
                + sender._tagBytes + frameBytes
            assert(frameBytes <= options.writer._capacity and datagramBytes <= sender._maximumBytes,
                "invalid_fragment_progress_type")
            for index = 1, count do
                assert(options.bindings[index].typeId ~= options.fragmentProgressType
                    and options.bindings[index].owner ~= EstablishedConnection._progressOwner,
                    "invalid_fragment_progress_type")
            end
        end
    else
        assert(options.fragmentType == nil and options.fragmentWindow == nil and options.fragmentProgressType == nil,
            "invalid_established_fragment_profile")
    end
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _sender = sender, _receiver = receiver, _reader = options.reader, _writer = options.writer,
        _header = header, _estimator = options.estimator, _bindings = {}, _owners = {}, _ownerIds = {},
        _ownerCount = 0, _cursor = 1, _dispatchTurn = true, _sequenced = {},
        _reference = { { owner = 0, message = 0 } },
        _emptyReferences = {},
        _fragmentEnvelope = options.fragmentEnvelope, _fragmentType = options.fragmentType, _nextBlock = 0,
        _fragmentWindow = options.fragmentWindow, _fragmentFloor = 0,
        _fragmentCompleted = options.fragmentWindow and {} or nil,
        _fragmentProgressType = options.fragmentProgressType,
        _observedCapacity = observedCapacity, _observedCount = 0, _observed = {},
        _observedIndex = {}, _observedCursor = 1,
        _observedReference = { { owner = EstablishedConnection._observedOwner, message = 0 } },
        _time = 0, _ackDue = false, _failOwner = 1, _cleanupReceive = options.cleanupReceive or false,
        _failed = false, _closed = false, _busy = false,
    }, EstablishedConnection)
    if options.fragmentProgressType then
        owner._fragmentProgressSent, owner._fragmentProgressConfirmed, owner._fragmentProgressDue = 0, 0, 0
    end
    local admitted = Budget.reserve(budget, {
        items = 4 + 8 * count + (options.fragmentWindow or 0) + (options.fragmentProgressType and 4 or 0)
            + (observedCapacity > 0 and 4 + 4 * observedCapacity or 0),
        bytes = sender._maximumBytes,
    })
    assert(admitted.ok, "established_connection_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(EstablishedConnection._initialize, owner, options.bindings, count, parent) then
        if not pcall(EstablishedConnection.dispose, owner) then error(owner, 0) end
        error("established_connection_initialization_failed", 2)
    end
    return owner
end

--- Copies the selected mappings and initializes unique owner indexes.
--- @param bindings SyncEstablishedConnectionBinding[] Validated caller mappings.
--- @param count integer Mapping count.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function EstablishedConnection:_initialize(bindings, count, parent)
    for index = 1, self._observedCapacity do
        self._observed[index] = { state = "free", sequence = 0 }
    end
    if self._fragmentWindow then
        for index = 1, self._fragmentWindow do self._fragmentCompleted[index] = false end
    end
    for index = 1, count do
        local item = bindings[index]
        self._bindings[item.typeId] = {
            typeId = item.typeId, mode = item.mode, stream = item.stream, codec = item.codec,
            sender = item.sender, owner = item.owner,
        }
        if item.sender then
            local found = false
            for previous = 1, self._ownerCount do
                if self._owners[previous] == item.sender then found = true; break end
            end
            if not found then
                self._ownerCount = self._ownerCount + 1
                self._owners[self._ownerCount], self._ownerIds[self._ownerCount] = item.sender, item.owner
            end
        elseif item.mode == "sequenced" and self._sequenced[item.stream] == nil then
            self._sequenced[item.stream] = 0
        end
    end
    self.logger = LoggerFactory.derive(parent, "EstablishedConnection")
end

--- Finds the sender associated with one connection-local ID-space identity.
--- @param owner integer Selected ID-space identity.
--- @return SyncReliableSender? sender Matching sender, absent for an invalid identity.
function EstablishedConnection:_findOwner(owner)
    for index = 1, self._ownerCount do
        if self._ownerIds[index] == owner then return self._owners[index] end
    end
end

--- Admits a caller-created block into the selected reliable message ID space.
--- The connection takes block ownership only after body and fragment-profile validation.
--- @param typeId any Selected reliable or ordered message type.
--- @param block any Fresh caller-owned reliable block containing the encoded body.
--- @param now any Finite nondecreasing active-time observation.
--- @return integer? id Contiguous parent message ID, absent on refusal.
--- @return string? reason Stable profile, validation or bounded admission refusal.
function EstablishedConnection:enqueueFragmented(typeId, block, now)
    if self._closed or self._failed then return nil, "established_connection_closed" end
    if self._busy then return nil, "established_connection_in_use" end
    if not self._fragmentEnvelope then return nil, "established_fragmentation_disabled" end
    if not ReliableSender._clock(now) or now < self._time then return nil, "invalid_reliable_time" end
    if not MessageHeader._inRange(typeId, 0, self._header._typeMaximum) then
        return nil, "invalid_established_connection_message"
    end
    local entry = self._bindings[typeId]
    if not entry or not entry.sender or not Class.isInstance(block, ReliableBlock) or block._closed
        or block._failed or block._busy or block._sendOwner or block._pending ~= nil then
        return nil, "invalid_established_fragment"
    end
    self._busy = true
    local called, id, reason = pcall(EstablishedConnection._enqueueFragmented, self, entry, block, now)
    self._busy = false
    if not called then self._failed = true; return nil, "established_connection_internal_error" end
    return id, reason
end

--- Validates and admits an outgoing fragmented parent without creating a packet.
--- @param entry SyncEstablishedConnectionBinding Selected parent binding.
--- @param block SyncReliableBlock Fresh caller-owned parent block.
--- @param now number Monotonic active-time observation.
--- @return integer? id Assigned reliable message ID.
--- @return string? reason Validation, profile or admission refusal.
function EstablishedConnection:_enqueueFragmented(entry, block, now)
    self._time = now
    local envelope, header, sender = self._fragmentEnvelope, self._header, self._sender
    local fragmentHeader = envelope._fragments
    if envelope._closed or envelope._reader or fragmentHeader._closed or header._closed then
        return nil, "established_fragment_codec_unavailable"
    end
    if self._nextBlock > fragmentHeader._blockMaximum then return nil, "profile_capacity" end
    if self._fragmentWindow and self._nextBlock - self._fragmentFloor >= self._fragmentWindow then
        return nil, "fragment_progress_window_full"
    end
    if #block._payload > envelope._maximumBytes or block._fragmentBytes > envelope._maximumFragmentBytes
        or block._count > envelope._maximumFragments or block._count > fragmentHeader._countMaximum
        or block._count - 1 > fragmentHeader._indexMaximum then return nil, "invalid_established_fragment" end
    local bits, _, hasStream = header:_delivery(entry.mode)
    local frameHeaderBytes = math.ceil(header._typeBits / 8)
        + math.ceil((bits + (hasStream and header._streamBits or 0)) / 8)
    if #block._payload + frameHeaderBytes > Limits.bootstrap():get("codecBufferBytes") then
        return nil, "established_fragment_frame_too_large"
    end
    local overhead = 1 + #sender._token + math.ceil(sender._header._bitCount / 8) + sender._tagBytes
        + math.ceil(header._typeBits / 8) * 2
        + math.ceil((fragmentHeader._blockBits + fragmentHeader._indexBits + fragmentHeader._countBits) / 8)
        + 7 + math.ceil((bits + (hasStream and header._streamBits or 0)) / 8)
    if overhead + math.min(block._fragmentBytes, #block._payload) > sender._maximumBytes
        or overhead + math.min(block._fragmentBytes, #block._payload) > self._writer._capacity then
        return nil, "datagram_too_large"
    end
    local reset, reason = self._reader:reset(block._payload)
    if not reset then return nil, reason end
    local valid
    valid, reason = entry.codec:skip(self._reader)
    if not valid then return nil, reason or self._reader:getError() or "invalid_reliable_body" end
    local finished = self._reader:finish()
    if not finished.ok then return nil, finished.error end
    local id, failure = entry.sender:enqueueBlock(block, now)
    if id == nil then return nil, failure end
    block._wireType, block._wireMode, block._wireStream, block._wireBlock =
        entry.typeId, entry.mode, entry.stream, self._nextBlock
    self._nextBlock = self._nextBlock + 1
    return id
end

--- Validates and admits one complete encoded body into its reliable ID space.
--- @param typeId any Selected reliable message type.
--- @param body any Canonical encoded message body.
--- @param now any Finite nondecreasing active-time observation.
--- @param deadline any Absolute active-time delivery deadline.
--- @return integer? id Admitted contiguous message ID.
--- @return string? reason Stable validation or bounded admission refusal.
function EstablishedConnection:enqueue(typeId, body, now, deadline)
    if self._closed or self._failed then return nil, "established_connection_closed" end
    if self._busy then return nil, "established_connection_in_use" end
    if not ReliableSender._clock(now) or now < self._time then return nil, "invalid_reliable_time" end
    if not MessageHeader._inRange(typeId, 0, self._header._typeMaximum) then
        return nil, "invalid_established_connection_message"
    end
    local entry = self._bindings[typeId]
    if not entry or not entry.sender or type(body) ~= "string" then
        return nil, "invalid_established_connection_message"
    end
    if #body > self._sender._maximumBytes then return nil, "datagram_too_large" end
    self._busy = true
    local called, id, reason = pcall(EstablishedConnection._enqueue, self, entry, body, now, deadline)
    self._busy = false
    if not called then self._failed = true; return nil, "established_connection_internal_error" end
    return id, reason
end

--- Validates a body, encodes its selected header, then admits the immutable frame.
--- @param entry SyncEstablishedConnectionBinding Selected copied mapping.
--- @param body string Complete encoded body.
--- @param now number Monotonic active-time observation.
--- @param deadline any Absolute active-time deadline.
--- @return integer? id Admitted message ID.
--- @return string? reason Validation, profile or admission refusal.
function EstablishedConnection:_enqueue(entry, body, now, deadline)
    self._time = now
    local _, id = entry.sender:getStatus()
    if type(id) ~= "number" then return nil, id end
    local frame, reason = self:_encode(entry, body, id)
    if not frame then return nil, reason end
    local admitted, failure = entry.sender:enqueue(frame, now, deadline)
    if admitted == nil then return nil, failure end
    if admitted ~= id then self._failed = true; return nil, "established_connection_sequence_invariant" end
    return admitted
end

--- Validates one body and constructs the complete unfragmented frame.
--- @param entry SyncEstablishedConnectionBinding Selected copied mapping.
--- @param body string Complete encoded body.
--- @param id integer? Selected message ID; absent for unreliable delivery.
--- @return string? frame Complete encoded frame.
--- @return string? reason Validation or datagram-size refusal.
function EstablishedConnection:_encode(entry, body, id)
    local reader = self._reader
    local reset, reason = reader:reset(body)
    if not reset then return nil, reason end
    local skipped
    skipped, reason = entry.codec:skip(reader)
    if not skipped then return nil, reason or reader:getError() or "invalid_reliable_body" end
    local finished = reader:finish()
    if not finished.ok then return nil, finished.error end
    local writer = self._writer
    local written
    written, reason = writer:reset()
    if not written then return nil, reason end
    written, reason = self._header:write(writer, entry.mode, entry.typeId, entry.stream, id)
    if not written then return nil, reason or writer:getError() or "frame_encoding_failed" end
    written, reason = writer:writeBytes(body)
    if not written then return nil, reason or writer:getError() or "frame_encoding_failed" end
    local frame = writer:finish()
    local overhead = 1 + #self._sender._token + self._sender._header._bitCount / 8 + self._sender._tagBytes
    if #frame > self._sender._maximumBytes - overhead then return nil, "datagram_too_large" end
    return frame
end

--- Sends one unreliable or sequenced message without retaining it for retry.
--- @param typeId any Selected unreliable or sequenced type.
--- @param body any Canonical encoded message body.
--- @param now any Finite nondecreasing active-time observation.
--- @return boolean accepted Whether the complete datagram was locally accepted.
--- @return integer|string|nil id Sequenced ID, or stable refusal; nil for unreliable success.
function EstablishedConnection:send(typeId, body, now)
    if self._closed or self._failed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    if not ReliableSender._clock(now) or now < self._time then return false, "invalid_reliable_time" end
    if not MessageHeader._inRange(typeId, 0, self._header._typeMaximum) then
        return false, "invalid_established_connection_message"
    end
    local entry = self._bindings[typeId]
    if not entry or entry.sender or type(body) ~= "string" then
        return false, "invalid_established_connection_message"
    end
    if #body > self._sender._maximumBytes then return false, "datagram_too_large" end
    self._busy = true
    local called, accepted, result = pcall(EstablishedConnection._send, self, entry, body, now)
    self._busy = false
    if not called then self._failed = true; return false, "established_connection_internal_error" end
    return accepted, result
end

--- Validates, frames and submits an unreliable or sequenced message.
--- @param entry SyncEstablishedConnectionBinding Selected copied mapping.
--- @param body string Complete encoded body.
--- @param now number Monotonic active-time observation.
--- @return boolean accepted Whether transport accepted the complete datagram.
--- @return integer|string|nil id Sequenced ID or stable refusal.
function EstablishedConnection:_send(entry, body, now)
    self._time = now
    local id
    if entry.mode == "sequenced" then
        id = self._sequenced[entry.stream]
        if id > self._header._sequencedMaximum then return false, "profile_capacity" end
    end
    local frame, reason = self:_encode(entry, body, id)
    if not frame then return false, reason end
    local credited
    credited, reason = self._sender._congestion:update(now)
    if not credited then return false, reason end
    if id ~= nil then self._sequenced[entry.stream] = id + 1 end
    local accepted
    accepted, reason = self._sender:send(frame, self._emptyReferences, now)
    if not accepted then
        if self._sender._failed then self._failed = true end
        return false, reason
    end
    self._ackDue = false
    return true, id
end

--- Reads the next candidate packet sequence without reserving it.
--- @return integer? sequence Candidate sequence, absent on refusal.
--- @return string? reason Stable refusal; another send may invalidate the candidate.
function EstablishedConnection:getNextPacketSequence()
    if self._closed or self._failed then return nil, "established_connection_closed" end
    if self._busy then return nil, "established_connection_in_use" end
    if self._sender._next > self._sender._tracker._maximum then return nil, "profile_capacity" end
    return self._sender._next
end

--- Exclusively borrows the observed-packet channel for one coordinating owner.
--- @param owner table Unique caller-owned identity.
--- @return boolean claimed Whether the empty channel was acquired.
--- @return string? reason Stable disabled, busy or invalid-owner refusal.
function EstablishedConnection:claimObserved(owner)
    if self._closed or self._failed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    if self._observedCapacity == 0 then return false, "established_observation_disabled" end
    if type(owner) ~= "table" then return false, "invalid_established_observer" end
    if self._observer or self._observedCount ~= 0 then return false, "established_observation_in_use" end
    self._observer = owner
    return true
end

--- Releases a quiescent observed-packet channel without discarding outcomes.
--- @param owner table Exact identity that acquired the channel.
--- @return boolean released Whether exclusive ownership ended.
--- @return string? reason Stable ownership, busy or outstanding-work refusal.
function EstablishedConnection:releaseObserved(owner)
    if self._closed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    if type(owner) ~= "table" or self._observer ~= owner then return false, "invalid_established_observer" end
    if self._observedCount ~= 0 then return false, "established_observation_in_use" end
    self._observer = nil
    return true
end

--- Sends an unreliable message while retaining its eventual packet outcome.
--- @param typeId any Selected unreliable message type.
--- @param body any Canonical encoded message body.
--- @param now any Finite nondecreasing active-time observation.
--- @param expectedSequence integer Candidate obtained before reserving application state.
--- @param owner table? Exact channel owner when claimed; defaults to nil.
--- @return boolean accepted Whether the datagram was accepted.
--- @return integer|string sequence Packet sequence on success or stable refusal.
--- @return integer? uncertainSequence Sequence retained after an uncertain submission.
function EstablishedConnection:sendObserved(typeId, body, now, expectedSequence, owner)
    if self._closed or self._failed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    if self._observedCapacity == 0 then return false, "established_observation_disabled" end
    if self._observer ~= owner then return false, "established_observation_in_use" end
    if self._observedCount == self._observedCapacity then return false, "established_observation_full" end
    if not ReliableSender._clock(now) or now < self._time then return false, "invalid_reliable_time" end
    if not MessageHeader._inRange(expectedSequence, 0, self._sender._tracker._maximum)
        or expectedSequence ~= self._sender._next then return false, "stale_packet_sequence" end
    if not MessageHeader._inRange(typeId, 0, self._header._typeMaximum) then
        return false, "invalid_established_connection_message"
    end
    local entry = self._bindings[typeId]
    if not entry or entry.mode ~= "unreliable" or type(body) ~= "string" then
        return false, "invalid_established_connection_message"
    end
    if #body > self._sender._maximumBytes then return false, "datagram_too_large" end
    self._busy = true
    local called, accepted, result, uncertain =
        pcall(EstablishedConnection._sendObserved, self, entry, body, now, expectedSequence)
    self._busy = false
    if not called then
        self._failed = true
        if self._observedIndex[expectedSequence] and self._sender._next > expectedSequence then
            return false, "established_connection_internal_error", expectedSequence
        end
        return false, "established_connection_internal_error"
    end
    return accepted, result, uncertain
end

--- Reserves outcome storage before submitting one unreliable datagram.
--- @param entry SyncEstablishedConnectionBinding Selected unreliable mapping.
--- @param body string Complete encoded body.
--- @param now number Monotonic active-time observation.
--- @param expectedSequence integer Candidate reserved by the caller.
--- @return boolean accepted Whether the datagram was accepted.
--- @return integer|string sequence Packet sequence or stable refusal.
--- @return integer? uncertainSequence Sequence retained after an uncertain submission.
function EstablishedConnection:_sendObserved(entry, body, now, expectedSequence)
    self._time = now
    local frame, reason = self:_encode(entry, body)
    if not frame then return false, reason end
    local credited
    credited, reason = self._sender._congestion:update(now)
    if not credited then return false, reason end
    local sequence = self._sender._next
    if sequence > self._sender._tracker._maximum then return false, "profile_capacity" end
    if sequence ~= expectedSequence then return false, "stale_packet_sequence" end
    local index
    for candidate = 1, self._observedCapacity do
        if self._observed[candidate].state == "free" then index = candidate; break end
    end
    if not index then self._failed = true; return false, "established_observation_invariant" end
    local slot = self._observed[index]
    slot.sequence, slot.state = sequence, "pending"
    self._observedIndex[sequence] = index
    self._observedCount = self._observedCount + 1
    self._observedReference[1].message = sequence
    local accepted, result, uncertain = self._sender:send(frame, self._observedReference, now)
    if not accepted and uncertain == nil then
        self._observedIndex[sequence] = nil
        slot.sequence, slot.state = 0, "free"
        self._observedCount = self._observedCount - 1
    elseif (accepted and result ~= sequence) or (uncertain ~= nil and uncertain ~= sequence) then
        self._failed = true
        return false, "established_observation_invariant", sequence
    end
    if not accepted then
        if self._sender._failed then self._failed = true end
        return false, result, uncertain
    end
    self._ackDue = false
    return true, sequence
end

--- Captures an admitted packet's terminal outcome in its pre-reserved slot.
--- @param sequence integer Packet sequence from the packet reference.
--- @param message integer Sequence captured in the packet reference.
--- @param fragment integer? Fragment index; must be absent.
--- @param outcome "acked"|"lost" Terminal packet outcome.
--- @return boolean stored Whether the outcome was retained.
--- @return string? reason Stable invariant refusal.
function EstablishedConnection:_observeOutcome(sequence, message, fragment, outcome)
    local index = self._observedIndex[sequence]
    local slot = index and self._observed[index]
    if not slot or slot.state ~= "pending" or slot.sequence ~= message or fragment ~= nil then
        return false, "established_observation_invariant"
    end
    slot.state = outcome
    return true
end

--- Consumes one retained application packet outcome, including during terminal cleanup.
--- @param owner table? Exact channel owner when claimed; defaults to nil.
--- @return "acked"|"lost"|nil outcome Terminal status, absent when no outcome is ready.
--- @return integer|string sequence Original packet sequence or stable refusal.
function EstablishedConnection:pollObserved(owner)
    if self._closed then return nil, "established_connection_closed" end
    if self._busy then return nil, "established_connection_in_use" end
    if self._observedCapacity == 0 then return nil, "established_observation_disabled" end
    if self._observer ~= owner then return nil, "established_observation_in_use" end
    for offset = 0, self._observedCapacity - 1 do
        local index = (self._observedCursor + offset - 1) % self._observedCapacity + 1
        local slot = self._observed[index]
        if slot.state == "acked" or slot.state == "lost" then
            local outcome, sequence = slot.state, slot.sequence
            self._observedIndex[sequence] = nil
            slot.sequence, slot.state = 0, "free"
            self._observedCount = self._observedCount - 1
            self._observedCursor = index % self._observedCapacity + 1
            return outcome, sequence
        end
    end
    return nil, "established_observation_empty"
end

--- Sends an empty authenticated packet when the caller determines a keep-alive is due.
--- @param now any Finite nondecreasing active-time observation.
--- @return boolean accepted Whether the complete datagram was locally accepted.
--- @return string? reason Stable refusal; successful submission does not prove peer progress.
function EstablishedConnection:sendKeepAlive(now)
    if self._closed or self._failed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    if not ReliableSender._clock(now) or now < self._time then return false, "invalid_reliable_time" end
    self._busy = true
    local called, accepted, reason = pcall(EstablishedConnection._sendKeepAlive, self, now)
    self._busy = false
    if not called then self._failed = true; return false, "established_connection_internal_error" end
    return accepted, reason
end

--- Submits an empty packet through the normal congestion and packet-accounting path.
--- @param now number Monotonic active-time observation.
--- @return boolean accepted Whether transport accepted the complete datagram.
--- @return string? reason Stable congestion or submission refusal.
function EstablishedConnection:_sendKeepAlive(now)
    self._time = now
    local credited, reason = self._sender._congestion:update(now)
    if not credited then return false, reason end
    local accepted
    accepted, reason = self._sender:send("", self._emptyReferences, now)
    if not accepted then
        if self._sender._failed then self._failed = true end
        return false, reason
    end
    self._ackDue = false
    return true
end

--- Passes one transport-delivered datagram through the selected verified receive path.
--- @param datagram any Complete candidate datagram.
--- @param source any Candidate remote address.
--- @param now number? Compensated active time; defaults to the connection's last observation.
--- @return boolean accepted Whether the packet was admitted or already accepted.
--- @return string status New, duplicate or stable refusal.
--- @return integer|string|nil detail Newly acknowledged packet count or rollback refusal.
function EstablishedConnection:receive(datagram, source, now)
    if self._closed or self._failed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    if now == nil then now = self._time end
    if not ReliableSender._clock(now) or now < self._time then return false, "invalid_reliable_time" end
    self._time = now
    self._busy = true
    local called, accepted, status, detail = pcall(self._receiver.receive, self._receiver, datagram, source, now)
    self._busy = false
    if not called then self._failed = true; return false, "established_connection_internal_error" end
    if self._receiver._failed then self._failed = true end
    if accepted and (status == "new" or status == "duplicate") then
        local overhead = 1 + #self._receiver._token + self._receiver._header._bitCount / 8 + self._receiver._tagBytes
        if #datagram > overhead then self._ackDue = true end
    end
    return accepted, status, detail
end

--- Retries rollback after the receive path reports a pending packet rollback.
--- @return boolean aborted Whether the packet rollback completed.
--- @return string? reason Busy or retryable rollback refusal.
function EstablishedConnection:abortReceive()
    if self._closed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    return self._receiver:abort()
end

--- Completes retained ACK work before polling another association.
--- @return boolean processed Whether the retained message was acknowledged.
--- @return string? reason Retryable release or terminal owner refusal.
function EstablishedConnection:_ackPending()
    if self._pendingOwner == nil then return true end
    local owner = self:_findOwner(self._pendingOwner)
    if not owner then self._failed = true; return false, "established_connection_owner_invariant" end
    local accepted, reason
    if self._pendingFragment ~= nil then
        if self._fragmentWindow and self._pendingBlock == nil then
            local slot = self._pendingMessage % owner._capacity + 1
            if owner._ids[slot] == self._pendingMessage and not owner._leases[slot] then
                self._pendingBlock = owner._payloads[slot]._wireBlock
            end
        end
        accepted, reason = owner:acknowledgeFragment(self._pendingMessage, self._pendingFragment)
    else
        accepted, reason = owner:acknowledge(self._pendingMessage)
    end
    if not accepted then return false, reason end
    if self._fragmentWindow and reason == "complete" then
        local block = self._pendingBlock
        if block == nil or block < self._fragmentFloor or block >= self._nextBlock then
            self._failed = true
            return false, "fragment_progress_invariant"
        end
        self._fragmentCompleted[block % self._fragmentWindow + 1] = true
        while self._fragmentFloor < self._nextBlock do
            local slot = self._fragmentFloor % self._fragmentWindow + 1
            if not self._fragmentCompleted[slot] then break end
            self._fragmentCompleted[slot] = false
            self._fragmentFloor = self._fragmentFloor + 1
        end
    end
    self._pendingOwner, self._pendingMessage, self._pendingFragment, self._pendingBlock = nil, nil, nil, nil
    return true
end

--- Reads the contiguous floor of fully acknowledged outgoing fragment blocks.
--- @return integer? floor First uncompleted block ID, or nil on refusal.
--- @return string? reason Closed, busy or tracking-disabled status.
function EstablishedConnection:getFragmentRetirementFloor()
    if self._closed or self._failed then return nil, "established_connection_closed" end
    if self._busy then return nil, "established_connection_in_use" end
    if not self._fragmentWindow then return nil, "fragment_progress_disabled" end
    return self._fragmentFloor
end

--- Transfers bounded packet outcomes and references without losing retryable ACK work.
--- @param now number Current active-time observation.
--- @param maximumWork integer Maximum number of outcome/reference transitions.
--- @return boolean processed Whether bounded processing succeeded.
--- @return integer|string work Transitions performed or refusal reason.
function EstablishedConnection:_outcomes(now, maximumWork)
    local work = 0
    local references, tracker = self._sender._references, self._sender._tracker
    while work < maximumWork do
        if self._pendingOwner ~= nil then
            local accepted, reason = self:_ackPending()
            if not accepted then return false, reason end
            work = work + 1
        elseif self._pendingOutcome ~= nil then
            local accepted, reason = references:resolve(self._pendingSequence, self._pendingOutcome)
            if not accepted then self._failed = true; return false, reason end
            local outcome, sentAt = self._pendingOutcome, self._pendingSentAt
            self._pendingOutcome, self._pendingSequence, self._pendingSentAt = nil, nil, nil
            if outcome == "acked" then
                local observed, failure = self._estimator:observe(sentAt, now)
                if not observed then self._failed = true; return false, failure end
            end
            work = work + 1
        else
            local outcome, sequence, owner, message, fragment, reason = references:poll()
            if outcome then
                if self._observedCapacity > 0 and owner == EstablishedConnection._observedOwner then
                    local stored, failure = self:_observeOutcome(sequence, message, fragment, outcome)
                    if not stored then self._failed = true; return false, failure end
                elseif self._fragmentProgressType and owner == EstablishedConnection._progressOwner then
                    if fragment ~= nil or message >= self._fragmentFloor then
                        self._failed = true
                        return false, "fragment_progress_invariant"
                    end
                    if outcome == "acked" then
                        self._fragmentProgressConfirmed = math.max(self._fragmentProgressConfirmed, message + 1)
                    end
                elseif not self:_findOwner(owner) then
                    self._failed = true
                    return false, "established_connection_reference_invariant"
                elseif outcome == "acked" then
                    self._pendingOwner, self._pendingMessage, self._pendingFragment = owner, message, fragment
                end
                work = work + 1
            elseif reason ~= "packet_references_empty" then
                self._failed = true
                return false, reason
            else
                local sequence, sentAt
                outcome, sequence, sentAt, reason = tracker:poll()
                if not outcome then
                    if reason == "packet_outcome_empty" then return true, work end
                    self._failed = true
                    return false, reason
                end
                self._pendingOutcome, self._pendingSequence, self._pendingSentAt = outcome, sequence, sentAt
                work = work + 1
            end
        end
    end
    return true, work
end

--- Sends one authenticated progress control and retains its packet association until resolved.
--- @param now number Current active-time observation.
--- @param timeout number Current retransmission timeout.
--- @return boolean accepted Whether the complete datagram was accepted.
--- @return string? reason Stable construction, timing or submission refusal.
function EstablishedConnection:_sendFragmentProgress(now, timeout)
    if now + timeout > Limits.bootstrap():get("clockSeconds") or now + timeout <= now then
        self._failed = true
        return false, "invalid_fragment_progress_deadline"
    end
    local writer = self._writer
    local written, reason = writer:reset()
    if written then written, reason = self._header:write(writer, "unreliable", self._fragmentProgressType, nil, nil) end
    if written then written, reason = writer:writeUnsigned(1, 1) end
    if written then written, reason = writer:writeUnsigned(self._fragmentFloor - 1, 6) end
    if not written then self._failed = true; return false, reason or "fragment_progress_encoding_failed" end
    local frame = writer:finish()
    local reference = self._reference[1]
    reference.owner, reference.message, reference.fragment =
        EstablishedConnection._progressOwner, self._fragmentFloor - 1, nil
    local accepted
    accepted, reason = self._sender:send(frame, self._reference, now)
    if not accepted then
        if self._sender._failed then self._failed = true end
        return false, reason
    end
    self._fragmentProgressSent, self._fragmentProgressDue = self._fragmentFloor, now + timeout
    self._ackDue = false
    return true
end

--- Fences the path and incrementally releases reliable sends with unknown delivery outcomes.
--- @param maximumWork any Maximum cleanup transitions, from 1 through 32.
--- @return boolean progressed Whether the cleanup step succeeded.
--- @return string status pending, done or a retryable cleanup refusal.
function EstablishedConnection:fail(maximumWork)
    if self._closed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    if not MessageHeader._inRange(maximumWork, 1, 32) then return false, "invalid_established_connection_work" end
    self._failed, self._busy, self._ackDue = true, true, false
    local called, progressed, status = pcall(EstablishedConnection._fail, self, maximumWork)
    self._busy = false
    if not called then return false, "established_connection_cleanup_failed" end
    return progressed, status
end

--- Retires at most the selected number of owners, outcomes or packet references.
--- @param maximumWork integer Maximum cleanup transitions.
--- @return boolean progressed Whether this cleanup step succeeded.
--- @return string status pending, done or a retryable cleanup refusal.
function EstablishedConnection:_fail(maximumWork)
    local work = 0
    if self._sender._sequence ~= nil then
        local recovered, reason = self._sender:recover()
        if not recovered then return false, reason end
        work = work + 1
    end
    if self._receiver._packets._pending and work < maximumWork then
        local aborted, reason = self._receiver:abort()
        if not aborted then return false, reason end
        work = work + 1
    end
    while self._failOwner <= self._ownerCount and work < maximumWork do
        local released, reason = self._owners[self._failOwner]:fail()
        if not released then return false, reason end
        self._failOwner, work = self._failOwner + 1, work + 1
    end
    if self._failOwner <= self._ownerCount or work == maximumWork then return true, "pending" end
    if self._cleanupReceive and self._receiver._packets._failPhase ~= "done" then
        local progressed, status, consumed = self._receiver._packets:fail(maximumWork - work)
        if not progressed then return false, status end
        work = work + consumed
        if status ~= "done" or work == maximumWork then return true, "pending" end
    end
    self._pendingOwner, self._pendingMessage, self._pendingFragment, self._pendingBlock = nil, nil, nil, nil
    local tracker, references = self._sender._tracker, self._sender._references
    while work < maximumWork do
        if self._pendingOutcome then
            local resolved, reason = references:resolve(self._pendingSequence, "lost")
            if not resolved then return false, reason end
            self._pendingOutcome, self._pendingSequence, self._pendingSentAt = nil, nil, nil
            work = work + 1
        else
            local outcome, sequence, owner, message, fragment, referenceReason = references:poll()
            if outcome then
                if self._observedCapacity > 0 and owner == EstablishedConnection._observedOwner then
                    local stored, reason = self:_observeOutcome(sequence, message, fragment, "lost")
                    if not stored then return false, reason end
                end
                work = work + 1
            else
                if referenceReason ~= "packet_references_empty" then return false, referenceReason end
                local sequence, sentAt, trackerReason
                outcome, sequence, sentAt, trackerReason = tracker:poll()
                if outcome then
                    self._pendingOutcome, self._pendingSequence, self._pendingSentAt = outcome, sequence, sentAt
                    work = work + 1
                else
                    if trackerReason ~= "packet_outcome_empty" then return false, trackerReason end
                    local marked = false
                    for slot = 1, tracker._capacity do
                        if tracker._states[slot] == 1 then
                            local accepted, reason = tracker:markLost(tracker._sequences[slot])
                            if not accepted then return false, reason end
                            marked = true
                            work = work + 1
                            break
                        end
                    end
                    if not marked then
                        if tracker._freeCount ~= tracker._capacity or references._count ~= 0 then
                            return false, "established_connection_cleanup_invariant"
                        end
                        for index = 1, self._observedCapacity do
                            if self._observed[index].state == "pending" then
                                self._observed[index].state = "lost"
                                return true, "pending"
                            end
                        end
                        return true, "done"
                    end
                end
            end
        end
    end
    return true, "pending"
end

--- Drives packet outcomes and at most one due transmission per bounded work unit.
--- @param now any Finite nondecreasing active-time observation.
--- @param maximumWork any Maximum transitions/sends, from 1 through 32.
--- @return boolean updated Whether the update completed without terminal failure.
--- @return integer|string work Transitions performed or a stable refusal.
function EstablishedConnection:update(now, maximumWork)
    if self._closed or self._failed then return false, "established_connection_closed" end
    if self._busy then return false, "established_connection_in_use" end
    if not ReliableSender._clock(now) or now < self._time then return false, "invalid_reliable_time" end
    if not MessageHeader._inRange(maximumWork, 1, 32) then return false, "invalid_established_connection_work" end
    self._busy = true
    local called, updated, result = pcall(EstablishedConnection._update, self, now, maximumWork)
    self._busy = false
    if not called then self._failed = true; return false, "established_connection_internal_error" end
    return updated, result
end

--- Attempts one due fragment using pre-admitted packet references and congestion credit.
--- @param block SyncReliableBlock Connection-owned fragmented parent.
--- @param ownerId integer Connection-local message ID-space identity.
--- @param id integer Parent message ID within that space.
--- @param now number Monotonic active-time observation.
--- @return boolean healthy Whether scheduling avoided a terminal or retryable refusal.
--- @return boolean|string sent Whether one fragment was sent, or a stable refusal.
function EstablishedConnection:_sendFragment(block, ownerId, id, now)
    if not self._fragmentEnvelope or block._wireBlock == nil or block._wireType == nil then
        self._failed = true
        return false, "established_fragment_invariant"
    end
    for index = 0, block._count - 1 do
        if not block._acked[index + 1] then
            local attempts = block:getAttempts(index)
            local delay = self._estimator:getBackoff(attempts)
            local payload, reason = block:prepare(index, now, delay)
            if payload then
                local writer = self._writer
                local written, failure = writer:reset()
                if written then
                    written, failure = self._header:write(writer, "unreliable", self._fragmentType, nil, nil)
                end
                if written then
                    written, failure = self._fragmentEnvelope:write(writer, block._wireBlock, index, block._wireType,
                        block._wireMode, block._wireStream, id, payload, block._fragmentBytes)
                end
                if not written then
                    local canceled = block:cancel(index)
                    self._failed = true
                    if not canceled then return false, "reliable_attempt_invariant" end
                    return false, failure or "fragment_encoding_failed"
                end
                local frame = writer:finish()
                local reference = self._reference[1]
                reference.owner, reference.message, reference.fragment = ownerId, id, index
                local accepted, status, uncertain = self._sender:send(frame, self._reference, now)
                if accepted then
                    if not block:commit(index) then self._failed = true; return false, "reliable_commit_invariant" end
                    self._ackDue = false
                    return true, true
                end
                local resolved
                if self._sender._failed and uncertain ~= nil then resolved = block:commit(index)
                else resolved = block:cancel(index) end
                if self._sender._failed then self._failed = true end
                if not resolved then self._failed = true; return false, "reliable_attempt_invariant" end
                return false, status
            elseif reason ~= "reliable_retry_not_due" then
                self._failed = true
                return false, reason
            end
        end
    end
    return true, false
end

--- Processes ACKs, expires timed-out packets and transmits due reliable messages.
--- @param now number Current active-time observation.
--- @param maximumWork integer Maximum transitions or sends.
--- @return boolean updated Whether the bounded update succeeded.
--- @return integer|string work Work performed or a stable refusal.
function EstablishedConnection:_update(now, maximumWork)
    self._time = now
    local congestion = self._sender._congestion
    local credited, reason = congestion:update(now)
    if not credited then return false, reason end
    local work = 0
    local packets = self._receiver._packets
    if packets._fragments then
        local registry = packets._fragments.registry
        local healthy, failure = registry:completeTaken(1)
        if not healthy then return false, failure end
        if packets._fragmentProgress and packets._fragmentProgress > registry._floor then
            healthy, failure = registry:retireBefore(packets._fragmentProgress)
            if not healthy and failure ~= "fragment_block_in_use" then return false, failure end
        end
        healthy, failure = registry:checkTimeouts(now, 1)
        if not healthy then
            if registry._failed then self._failed = true end
            return false, failure
        end
        if self._dispatchTurn then
            local dispatched, status = packets:dispatchFragment()
            if not dispatched then
                if packets._failed then self._failed = true end
                return false, status
            end
            if status == "dispatched" then work = work + 1 end
        end
        self._dispatchTurn = not self._dispatchTurn
    end
    if work == maximumWork then return true, work end
    local processed, outcomeWork = self:_outcomes(now, maximumWork - work)
    if not processed then return false, outcomeWork end
    work = work + outcomeWork
    if work == maximumWork then return true, work end
    local _, _, timeout = self._estimator:get()
    if timeout == nil then self._failed = true; return false, "rtt_estimator_closed" end
    local tracker = self._sender._tracker
    for slot = 1, tracker._capacity do
        if work == maximumWork then break end
        if tracker._states[slot] == 1 and now - tracker._times[slot] >= timeout then
            local lost, failure = tracker:markLost(tracker._sequences[slot])
            if not lost then self._failed = true; return false, failure end
            work = work + 1
        end
    end
    if work == maximumWork then return true, work end
    processed, reason = self:_outcomes(now, maximumWork - work)
    if not processed then return false, reason end
    work = work + reason
    if work == maximumWork then return true, work end
    if self._fragmentProgressType and self._fragmentFloor > self._fragmentProgressConfirmed
        and (self._fragmentFloor > self._fragmentProgressSent or now >= self._fragmentProgressDue) then
        local sent, failure = self:_sendFragmentProgress(now, timeout)
        if not sent then return false, failure end
        work = work + 1
        if work == maximumWork then return true, work end
    end
    local visited = 0
    while visited < self._ownerCount and work < maximumWork do
        local index = self._cursor
        self._cursor = index % self._ownerCount + 1
        visited = visited + 1
        local owner = self._owners[index]
        local healthy, failure = owner:checkTimeout(now)
        if not healthy then self._failed = true; return false, failure end
        local base, nextId = owner:getStatus()
        for id = base, nextId - 1 do
            local attempts, attemptReason = owner:getAttempts(id)
            if attemptReason == "reliable_message_is_fragmented" then
                local block = owner._payloads[id % owner._capacity + 1]
                local healthyFragment, sent = self:_sendFragment(block, self._ownerIds[index], id, now)
                if not healthyFragment then return false, sent end
                if sent then work = work + 1; break end
            end
            if attempts ~= nil then
                local delay = self._estimator:getBackoff(attempts)
                local frame, refusal = owner:prepare(id, now, delay)
                if frame then
                    local reference = self._reference[1]
                    reference.owner, reference.message, reference.fragment = self._ownerIds[index], id, nil
                    local accepted, status, uncertain = self._sender:send(frame, self._reference, now)
                    if accepted then
                        if not owner:commit(id) then self._failed = true; return false, "reliable_commit_invariant" end
                        self._ackDue = false
                        work = work + 1
                    else
                        if self._sender._failed then
                            local resolved
                            if uncertain ~= nil then resolved = owner:commit(id)
                            else resolved = owner:cancel(id) end
                            self._failed = true
                            if not resolved then return false, "reliable_attempt_invariant" end
                            return false, status
                        end
                        if not owner:cancel(id) then self._failed = true; return false, "reliable_cancel_invariant" end
                        return false, status
                    end
                    break
                elseif refusal ~= "reliable_retry_not_due" then
                    self._failed = true
                    return false, refusal
                end
            end
        end
    end
    if self._ackDue and work < maximumWork then
        local accepted, failure = self._sender:send("", self._emptyReferences, now)
        if not accepted then
            if self._sender._failed then self._failed = true end
            return false, failure
        end
        self._ackDue = false
        work = work + 1
    end
    return true, work
end

--- Retires the coordination owner only after its packet and ACK obligations have drained.
--- @return nil
function EstablishedConnection:dispose()
    if self._busy or self._endpoint then error("established_connection_in_use", 2) end
    if not self._reservation then return end
    if self._pendingOutcome or self._pendingOwner ~= nil or self._observedCount ~= 0 or self._observer then
        error("established_connection_in_use", 2)
    end
    if self._sender._sequence ~= nil or self._sender._tracker._freeCount ~= self._sender._tracker._capacity
        or self._sender._references._count ~= 0 then error("established_connection_in_use", 2) end
    for index = 1, self._ownerCount do
        if self._owners[index]._count ~= 0 or self._owners[index]._pending ~= nil then
            error("established_connection_in_use", 2)
        end
    end
    self._closed, self._busy = true, true
    local retired = pcall(EstablishedConnection._retire, self)
    self._busy = false
    if not retired then error("established_connection_disposal_failed", 2) end
end

--- Releases copied mappings and accounting without closing borrowed owners.
--- @return nil
function EstablishedConnection:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "established_connection_reservation_release_failed")
        self._reservation = nil
    end
    self._sender, self._receiver, self._reader, self._writer, self._header = nil, nil, nil, nil, nil
    self._fragmentEnvelope = nil
    self._estimator, self._bindings, self._owners, self._ownerIds, self._reference = nil, nil, nil, nil, nil
    self._sequenced, self._emptyReferences, self._fragmentCompleted = nil, nil, nil
    self._observed, self._observedIndex, self._observedReference = nil, nil, nil
end

return EstablishedConnection
