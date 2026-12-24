--- Submits authenticated established datagrams with pre-admitted packet outcomes and references.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Writer = require("statesync.codec.ByteWriter")
local Address = require("statesync.transport.Address")
local Transport = require("statesync.transport.Transport")
local Envelope = require("statesync.connection.RoutingEnvelope")
local AckWindow = require("statesync.connection.AckWindow")
local PacketHeader = require("statesync.connection.PacketHeader")
local PacketTracker = require("statesync.connection.PacketTracker")
local PacketReferences = require("statesync.connection.PacketReferences")
local PacketSigner = require("statesync.connection.PacketSigner")
local Congestion = require("statesync.connection.Congestion")

--- @class SyncConnectionSendReference
--- @field owner integer Connection-local message ID-space identity.
--- @field message integer Message ID within that identity space.
--- @field fragment integer? Fragment index; defaults to an unfragmented message.

--- @class SyncConnectionSenderOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field signer SyncPacketSigner Exclusively borrowed keyed packet signer.
--- @field transport SyncTransport Borrowed bound transport, serialized with other users.
--- @field peer SyncAddress Destination endpoint.
--- @field token string Selected binary routing token.
--- @field writer SyncByteWriter Exclusively borrowed bounded writer.
--- @field header SyncPacketHeader Borrowed connected-header codec.
--- @field acknowledgements SyncAckWindow Borrowed receive acknowledgement window.
--- @field tracker SyncPacketTracker Borrowed packet-outcome tracker.
--- @field references SyncPacketReferences Borrowed packet-to-message associations.
--- @field congestion SyncCongestion Borrowed send-credit controller.
--- @field dataKind integer Selected connected data-packet kind.
--- @field maximumDatagramBytes integer Maximum complete datagram bytes.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncConnectionSender
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned temporary datagram accounting.
--- @field private _signer SyncPacketSigner? Borrowed keyed signer.
--- @field private _signerAcquired boolean Whether exclusive signer use is held.
--- @field private _transport SyncTransport? Borrowed transport.
--- @field private _peer SyncAddress? Borrowed immutable destination.
--- @field private _token string? Selected routing token.
--- @field private _writer SyncByteWriter? Borrowed writer.
--- @field private _header SyncPacketHeader? Borrowed connected-header codec.
--- @field private _acks SyncAckWindow? Borrowed acknowledgement window.
--- @field private _tracker SyncPacketTracker? Borrowed packet tracker.
--- @field private _references SyncPacketReferences? Borrowed message-reference owner.
--- @field private _congestion SyncCongestion? Borrowed congestion controller.
--- @field private _kind integer Selected data-packet kind.
--- @field private _tagBytes integer Selected authentication-tag size.
--- @field private _maximumBytes integer Maximum complete datagram bytes.
--- @field private _next integer Next unissued packet sequence.
--- @field private _sequence integer? Packet sequence in a pending transaction.
--- @field private _slot integer? Tracker slot in a pending transaction.
--- @field private _referencesPending boolean Whether packet references require resolution.
--- @field private _creditPending boolean Whether congestion credit requires resolution.
--- @field private _submitted boolean Whether transport submission may have occurred.
--- @field private _failed boolean Whether terminal failure fenced submission.
--- @field private _closed boolean Whether cleanup has begun.
--- @field private _busy boolean Whether submission or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local ConnectionSender = Class.define("SyncConnectionSender")

--- Creates a sender for an already selected authenticated plaintext profile.
--- Constructor cleanup failure throws the fenced owner for an explicit retry.
--- @param options SyncConnectionSenderOptions Selected peer, profile and borrowed owners.
--- @return SyncConnectionSender sender Open established-packet sender.
function ConnectionSender:new(options)
    assert(self == ConnectionSender, "invalid_connection_sender_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_connection_sender_options")
    for key in next, options do
        assert(key == "budget" or key == "signer" or key == "transport" or key == "peer" or key == "token"
            or key == "writer" or key == "header" or key == "acknowledgements" or key == "tracker"
            or key == "references" or key == "congestion" or key == "dataKind"
            or key == "maximumDatagramBytes" or key == "logger", "invalid_connection_sender_option")
    end
    local budget, writer, header = options.budget, options.writer, options.header
    local tracker, references, acks, congestion = options.tracker, options.references, options.acknowledgements,
        options.congestion
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"), "invalid_connection_sender_budget")
    PacketSigner.validate(options.signer)
    assert(not options.signer._active, "packet_signer_in_use")
    Transport.validate(options.transport)
    assert(options.transport._state == "bound", "invalid_connection_sender_transport")
    assert(Address.isAddress(options.peer) and options.peer.port ~= 0, "invalid_connection_sender_peer")
    local token = options.token
    assert(type(token) == "string" and #token >= 4 and #token <= 16 and #token % 4 == 0,
        "invalid_connection_sender_token")
    assert(Class.isInstance(writer, Writer) and not writer._disposed, "invalid_connection_sender_writer")
    assert(Class.isInstance(header, PacketHeader) and not header._closed, "invalid_connection_sender_header")
    assert(Class.isInstance(acks, AckWindow) and not acks._disposed, "invalid_connection_sender_acks")
    assert(Class.isInstance(tracker, PacketTracker) and not tracker._closed and not tracker._pendingSlot,
        "invalid_connection_sender_tracker")
    assert(Class.isInstance(references, PacketReferences) and not references._closed and not references._pending,
        "invalid_connection_sender_references")
    assert(Class.isInstance(congestion, Congestion) and not congestion._closed and not congestion._pending,
        "invalid_connection_sender_congestion")
    local maximum = options.maximumDatagramBytes
    assert(PacketHeader._width(maximum, 1, Limits.bootstrap():get("bootstrapDatagramBytes"))
        and maximum <= writer._capacity and maximum <= options.transport._maximumDatagramBytes
        and maximum <= congestion._burst, "invalid_connection_sender_maximum")
    assert(PacketHeader._width(options.dataKind, 0, 2 ^ header._kindBits - 1), "invalid_connection_sender_kind")
    assert(acks._width == header._ackBits and acks._maximum <= 2 ^ header._packetBits - 1
        and tracker._maximum <= 2 ^ header._packetBits - 1 and references._maximumSequence >= tracker._maximum,
        "inconsistent_connection_sender_profile")
    assert(tracker._lastIssued == nil and references._lastIssued == nil, "connection_sender_sequence_in_use")
    local called, tagBytes = pcall(options.signer.getTagBytes, options.signer)
    assert(called and PacketHeader._width(tagBytes, 1, maximum), "invalid_packet_signer_tag_bytes")
    assert(1 + #token + math.ceil(header._bitCount / 8) + tagBytes <= maximum,
        "connection_sender_datagram_too_small")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _signer = options.signer, _signerAcquired = false, _transport = options.transport, _peer = options.peer,
        _token = token, _writer = writer, _header = header, _acks = acks, _tracker = tracker,
        _references = references, _congestion = congestion, _kind = options.dataKind, _tagBytes = tagBytes,
        _maximumBytes = maximum, _next = 0, _referencesPending = false, _creditPending = false,
        _submitted = false, _failed = false, _closed = false, _busy = false,
    }, ConnectionSender)
    local admitted = Budget.reserve(budget, { items = 1, bytes = 2 * maximum + #token })
    assert(admitted.ok, "connection_sender_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(ConnectionSender._initialize, owner, parent) then
        if not pcall(ConnectionSender.dispose, owner) then error(owner, 0) end
        error("connection_sender_initialization_failed", 2)
    end
    return owner
end

--- Acquires exclusive signer use and derives diagnostics.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function ConnectionSender:_initialize(parent)
    assert(self._signer:_acquire(), "packet_signer_in_use")
    self._signerAcquired = true
    self.logger = LoggerFactory.derive(parent, "ConnectionSender")
end

--- Cancels pre-submission ownership after a definite local refusal.
--- @return boolean canceled Whether every reservation was canceled.
function ConnectionSender:_cancel()
    if self._creditPending then
        if not self._congestion:cancel() then return false end
        self._creditPending = false
    end
    if self._referencesPending then
        if not self._references:cancel(self._sequence) then return false end
        self._referencesPending = false
    end
    if self._slot then
        if not self._tracker:cancel(self._slot, self._sequence) then return false end
        self._slot = nil
    end
    self._sequence, self._submitted = nil, false
    return true
end

--- Commits packet tracking after accepted or uncertain transport submission.
--- @return boolean committed Whether all pre-admitted owners committed.
function ConnectionSender:_commit()
    if self._slot then
        if not self._tracker:commit(self._slot, self._sequence) then return false end
        self._slot = nil
    end
    if self._referencesPending then
        if not self._references:commit(self._sequence) then return false end
        self._referencesPending = false
    end
    if self._creditPending then
        if not self._congestion:commit() then return false end
        self._creditPending = false
    end
    self._sequence, self._submitted = nil, false
    return true
end

--- Constructs and submits one bounded datagram after reserving every packet association.
--- @param body string Complete encoded packet body assembled by the caller.
--- @param entries SyncConnectionSendReference[] Plain dense array of carried reliable references.
--- @param now number Monotonic send observation.
--- @return boolean accepted Whether transport accepted the complete datagram.
--- @return integer|string sequence Packet sequence on success or stable refusal.
--- @return integer? uncertainSequence Sequence retained after an uncertain submission.
function ConnectionSender:_send(body, entries, now)
    if type(body) ~= "string" or type(entries) ~= "table" or getmetatable(entries) ~= nil then
        return false, "invalid_connection_packet"
    end
    local count = 0
    for key in next, entries do
        count = count + 1
        if not PacketHeader._width(key, 1, self._references._maximumReferences) then
            return false, "invalid_connection_references"
        end
    end
    for index = 1, count do
        local entry = rawget(entries, index)
        if type(entry) ~= "table" or getmetatable(entry) ~= nil then return false, "invalid_connection_references" end
        for key in next, entry do
            if key ~= "owner" and key ~= "message" and key ~= "fragment" then
                return false, "invalid_connection_references"
            end
        end
    end
    if self._next > self._tracker._maximum then return false, "profile_capacity" end
    local sequence = self._next
    local slot, reason = self._tracker:begin(sequence, now)
    if not slot then return false, reason end
    self._next, self._sequence, self._slot = sequence + 1, sequence, slot
    local opened
    opened, reason = self._references:begin(sequence)
    if not opened then
        if not self:_cancel() then self._failed = true; return false, "connection_sender_invariant" end
        return false, reason
    end
    self._referencesPending = true
    for index = 1, count do
        local entry = entries[index]
        local added
        added, reason = self._references:add(entry.owner, entry.message, entry.fragment)
        if not added then
            if not self:_cancel() then self._failed = true; return false, "connection_sender_invariant" end
            return false, reason
        end
    end
    local writer = self._writer
    local built = writer:reset() and Envelope.writeConnected(writer, self._token)
        and self._header:write(writer, self._kind, 0, sequence, self._acks) and writer:writeBytes(body)
    if not built or writer:getLength() + self._tagBytes > self._maximumBytes then
        reason = writer:getError() or "datagram_too_large"
        if not self:_cancel() then self._failed = true; return false, "connection_sender_invariant" end
        return false, reason
    end
    local unsigned = writer:finish()
    local called, tag = pcall(self._signer.sign, self._signer, unsigned)
    if not called or type(tag) ~= "string" or #tag ~= self._tagBytes then
        self._failed = true
        if not self:_cancel() then return false, "connection_sender_invariant" end
        return false, "packet_signer_failed"
    end
    local datagram = unsigned .. tag
    local reserved
    reserved, reason = self._congestion:begin(#datagram)
    if not reserved then
        if not self:_cancel() then self._failed = true; return false, "connection_sender_invariant" end
        return false, reason
    end
    self._creditPending = true
    self._submitted = true
    local sent, result = pcall(self._transport.send, self._transport, datagram, self._peer)
    if sent and result and result.ok and result.value == #datagram then
        if not self:_commit() then self._failed = true; return false, "connection_sender_invariant", sequence end
        return true, sequence
    end
    if sent and result and not result.ok and (result.error == "would_block" or result.error == "queue_full") then
        self._submitted = false
        if not self:_cancel() then self._failed = true; return false, "connection_sender_invariant" end
        return false, result.error
    end
    self._failed = true
    if not self:_commit() then return false, "connection_sender_invariant", sequence end
    return false, "connection_send_uncertain", sequence
end

--- Submits one pre-encoded packet body and retained message references.
--- @param body any Complete encoded unfragmented packet body.
--- @param entries any Plain dense array of carried reliable references.
--- @param now any Finite nondecreasing monotonic observation.
--- @return boolean accepted Whether transport accepted the entire datagram.
--- @return integer|string sequence Packet sequence on success or stable refusal.
--- @return integer? uncertainSequence Sequence retained after an uncertain submission.
function ConnectionSender:send(body, entries, now)
    if self._closed or self._failed then return false, "connection_sender_closed" end
    if self._busy then return false, "connection_sender_in_use" end
    self._busy = true
    local called, accepted, reason, sequence = pcall(ConnectionSender._send, self, body, entries, now)
    self._busy = false
    if not called then
        self._failed = true
        local pending, submitted = self._sequence, self._submitted
        if pending ~= nil then
            local recovered, completed = pcall(submitted and ConnectionSender._commit or ConnectionSender._cancel, self)
            if not recovered or not completed then return false, "connection_sender_cleanup_failed", pending end
        end
        if submitted then return false, "connection_send_uncertain", pending end
        return false, "connection_sender_internal_error"
    end
    return accepted, reason, sequence
end

--- Retries pending transaction cleanup after a terminal internal failure.
--- @return boolean recovered Whether pending tracking was settled.
--- @return string? reason Busy or retryable cleanup refusal.
function ConnectionSender:recover()
    if self._closed then return false, "connection_sender_closed" end
    if self._busy then return false, "connection_sender_in_use" end
    if self._sequence == nil then return true end
    self._busy = true
    local recovered, completed = pcall(self._submitted and ConnectionSender._commit or ConnectionSender._cancel, self)
    self._busy = false
    if not recovered or not completed then return false, "connection_sender_cleanup_failed" end
    return true
end

--- Retires the sender without closing borrowed owners or discarding packet outcomes.
--- @return nil
function ConnectionSender:dispose()
    if self._busy or self._sequence ~= nil then error("connection_sender_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._busy = true, true
    local retired = pcall(ConnectionSender._retire, self)
    self._busy = false
    if not retired then error("connection_sender_disposal_failed", 2) end
end

--- Releases diagnostics, signer borrowing and scratch accounting.
--- @return nil
function ConnectionSender:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._signerAcquired then self._signer:_release(); self._signerAcquired = false end
    if self._reservation then
        assert(self._reservation:release().ok, "connection_sender_reservation_release_failed")
        self._reservation = nil
    end
    self._signer, self._transport, self._peer, self._token = nil, nil, nil, nil
    self._writer, self._header, self._acks, self._tracker = nil, nil, nil, nil
    self._references, self._congestion = nil, nil
end

return ConnectionSender
