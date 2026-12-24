--- Authenticates and admits established connected datagrams before applying peer acknowledgements.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reader = require("statesync.codec.ByteReader")
local Address = require("statesync.transport.Address")
local Envelope = require("statesync.connection.RoutingEnvelope")
local PacketHeader = require("statesync.connection.PacketHeader")
local PacketTracker = require("statesync.connection.PacketTracker")
local PacketReceiver = require("statesync.connection.PacketReceiver")
local PacketVerifier = require("statesync.connection.PacketVerifier")

--- @class SyncConnectionReceiverOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field verifier SyncPacketVerifier Exclusively borrowed keyed packet verifier.
--- @field peer SyncAddress Expected immutable remote address and port.
--- @field token string Selected binary routing token, 4, 8, 12 or 16 bytes.
--- @field reader SyncByteReader Exclusively borrowed input reader.
--- @field header SyncPacketHeader Exclusively borrowed connected-header codec.
--- @field packets SyncPacketReceiver Exclusively borrowed unfragmented-body receiver.
--- @field tracker SyncPacketTracker Borrowed sent-packet tracker; access must be serialized.
--- @field dataKind integer Selected connected data-packet kind.
--- @field maximumDatagramBytes integer Maximum complete datagram bytes, at most 1200.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncConnectionReceiver
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned routing-token accounting.
--- @field private _verifier SyncPacketVerifier? Borrowed keyed verifier.
--- @field private _verifierAcquired boolean Whether exclusive verifier ownership is held.
--- @field private _peer SyncAddress? Borrowed immutable expected remote endpoint.
--- @field private _token string? Selected routing token.
--- @field private _reader SyncByteReader? Borrowed input reader.
--- @field private _header SyncPacketHeader? Borrowed connected-header codec.
--- @field private _packets SyncPacketReceiver? Borrowed body receiver.
--- @field private _tracker SyncPacketTracker? Borrowed sent-packet tracker.
--- @field private _kind integer Selected data-packet kind.
--- @field private _tagBytes integer Fixed authenticated tag length.
--- @field private _maximumBytes integer Maximum accepted complete datagram bytes.
--- @field private _failed boolean Whether a terminal internal failure fenced admission.
--- @field private _closed boolean Whether final cleanup has begun.
--- @field private _busy boolean Whether verification, admission or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local ConnectionReceiver = Class.define("SyncConnectionReceiver")

--- Creates a receive path only after the caller has established and selected its protected profile.
--- Constructor cleanup failure throws the fenced owner for an explicit cleanup retry.
--- @param options SyncConnectionReceiverOptions Selected peer, profile and borrowed capabilities.
--- @return SyncConnectionReceiver receiver Open established-packet receive path.
function ConnectionReceiver:new(options)
    assert(self == ConnectionReceiver, "invalid_connection_receiver_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_connection_receiver_options")
    for key in next, options do
        assert(key == "budget" or key == "verifier" or key == "peer" or key == "token" or key == "reader"
            or key == "header" or key == "packets" or key == "tracker" or key == "dataKind"
            or key == "maximumDatagramBytes" or key == "logger", "invalid_connection_receiver_option")
    end
    local budget, verifier, reader, header = options.budget, options.verifier, options.reader, options.header
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"), "invalid_connection_receiver_budget")
    PacketVerifier.validate(verifier)
    assert(not verifier._active, "packet_verifier_in_use")
    assert(Address.isAddress(options.peer) and options.peer.port ~= 0, "invalid_connection_receiver_peer")
    local token = options.token
    assert(type(token) == "string" and #token >= 4 and #token <= 16 and #token % 4 == 0,
        "invalid_connection_receiver_token")
    assert(Class.isInstance(reader, Reader) and not reader._disposed, "invalid_connection_receiver_reader")
    assert(Class.isInstance(header, PacketHeader) and not header._closed, "invalid_connection_receiver_header")
    assert(Class.isInstance(options.packets, PacketReceiver) and not options.packets._closed
        and not options.packets._failed and not options.packets._pending, "invalid_connection_receiver_packets")
    assert(Class.isInstance(options.tracker, PacketTracker) and not options.tracker._closed,
        "invalid_connection_receiver_tracker")
    local window = options.packets._admission._acknowledgements
    local sequenceMaximum = 2 ^ header._packetBits - 1
    assert(not window._disposed and window._width == header._ackBits and window._maximum <= sequenceMaximum
        and options.tracker._maximum <= sequenceMaximum, "inconsistent_connection_receiver_profile")
    assert(PacketHeader._width(options.dataKind, 0, 2 ^ header._kindBits - 1), "invalid_connection_receiver_kind")
    local maximum = options.maximumDatagramBytes
    assert(PacketHeader._width(maximum, 1, Limits.bootstrap():get("bootstrapDatagramBytes"))
        and maximum <= reader._maximumBytes, "invalid_connection_receiver_maximum")
    local called, tagBytes = pcall(verifier.getTagBytes, verifier)
    assert(called and PacketHeader._width(tagBytes, 1, maximum), "invalid_packet_verifier_tag_bytes")
    assert(1 + #token + math.ceil(header._bitCount / 8) + tagBytes <= maximum,
        "connection_receiver_datagram_too_small")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _verifier = verifier, _verifierAcquired = false, _peer = options.peer, _token = token,
        _reader = reader, _header = header, _packets = options.packets, _tracker = options.tracker,
        _kind = options.dataKind, _tagBytes = tagBytes, _maximumBytes = maximum,
        _failed = false, _closed = false, _busy = false,
    }, ConnectionReceiver)
    local admitted = Budget.reserve(budget, { items = 1, bytes = #token + 16 })
    assert(admitted.ok, "connection_receiver_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(ConnectionReceiver._initialize, owner, parent)
    if not initialized then
        if not pcall(ConnectionReceiver.dispose, owner) then error(owner, 0) end
        error("connection_receiver_initialization_failed", 2)
    end
    return owner
end

--- Acquires the verifier and derives diagnostics before publishing the receive path.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function ConnectionReceiver:_initialize(parent)
    assert(self._verifier:_acquire(), "packet_verifier_in_use")
    self._verifierAcquired = true
    self.logger = LoggerFactory.derive(parent, "ConnectionReceiver")
end

--- Verifies routing and authentication before touching a connected header or acknowledgement.
--- @param datagram any Candidate complete immutable datagram.
--- @param source any Candidate immutable remote address.
--- @param now number? Compensated active time for optional fragment admission.
--- @return boolean accepted Whether the packet was admitted or already accepted.
--- @return string status new, duplicate, or a stable refusal.
--- @return integer|string|nil detail Newly acknowledged packet count, or original rollback refusal.
function ConnectionReceiver:_receive(datagram, source, now)
    if type(datagram) ~= "string" or #datagram > self._maximumBytes then return false, "invalid_connected_datagram" end
    if not Address.isAddress(source) or source.key ~= self._peer.key then return false, "connection_peer_mismatch" end
    local kind, tokenOffset, tokenLength, payloadOffset = Envelope.inspect(datagram)
    if kind ~= "connected" or tokenLength ~= #self._token
        or datagram:sub(tokenOffset, tokenOffset + tokenLength - 1) ~= self._token then
        return false, "connection_route_mismatch"
    end
    local bodyLength = #datagram - payloadOffset + 1 - self._tagBytes
    if bodyLength < 0 then return false, "truncated_connected_datagram" end
    local called, verified = pcall(self._verifier.verify, self._verifier, datagram)
    if not called or type(verified) ~= "boolean" then
        self._failed = true
        return false, "packet_verifier_failed"
    end
    if not verified then return false, "packet_authentication_failed" end
    local reset, reason = self._reader:reset(datagram, payloadOffset, bodyLength)
    if not reset then return false, reason end
    local parsed, packetKind, flags, sequence = self._header:read(self._reader)
    if not parsed then return false, packetKind end
    if packetKind ~= self._kind or (flags ~= 0 and flags ~= self._header._ackFlag) then
        return false, "unsupported_connected_packet"
    end
    local valid, failure = self._tracker:validateAcknowledgement(self._header)
    if not valid then return false, failure end
    local accepted, status, original = self._packets:receive(self._reader, sequence, now)
    if not accepted then
        if self._packets._failed then self._failed = true end
        return false, status, original
    end
    local count = self._tracker:acknowledge(self._header)
    if count == nil then self._failed = true; return false, "connection_receiver_ack_invariant" end
    return true, status, count
end

--- Processes one established data datagram without reading from a transport.
--- @param datagram any Candidate complete immutable datagram.
--- @param source any Candidate immutable remote address.
--- @param now number? Compensated active time; defaults to the packet receiver's last observation.
--- @return boolean accepted Whether the packet was admitted or already accepted.
--- @return string status new, duplicate, or a stable refusal.
--- @return integer|string|nil detail Newly acknowledged packet count, or original rollback refusal.
function ConnectionReceiver:receive(datagram, source, now)
    if self._closed or self._failed then return false, "connection_receiver_closed" end
    if self._busy or self._packets._pending then return false, "connection_receiver_in_use" end
    self._busy = true
    local called, accepted, status, detail = pcall(ConnectionReceiver._receive, self, datagram, source, now)
    self._busy = false
    if not called then self._failed = true; return false, "connection_receiver_internal_error" end
    return accepted, status, detail
end

--- Retries pending packet rollback, including after a terminal receive failure.
--- @return boolean aborted Whether the packet rollback completed.
--- @return string? reason Busy, closed, missing packet or retryable rollback failure.
function ConnectionReceiver:abort()
    if self._closed then return false, "connection_receiver_closed" end
    if self._busy then return false, "connection_receiver_in_use" end
    return self._packets:abort()
end

--- Fences the receive path after any pending packet rollback has completed.
--- @return nil
function ConnectionReceiver:dispose()
    if self._busy or (self._packets and self._packets._pending) then error("connection_receiver_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._busy = true, true
    local retired = pcall(ConnectionReceiver._retire, self)
    self._busy = false
    if not retired then error("connection_receiver_disposal_failed", 2) end
end

--- Releases diagnostics, verifier borrowing and accounting without closing borrowed owners.
--- @return nil
function ConnectionReceiver:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._verifierAcquired then self._verifier:_release(); self._verifierAcquired = false end
    if self._reservation then
        assert(self._reservation:release().ok, "connection_receiver_reservation_release_failed")
        self._reservation = nil
    end
    self._verifier, self._peer, self._token, self._reader = nil, nil, nil, nil
    self._header, self._packets, self._tracker = nil, nil, nil
end

return ConnectionReceiver
