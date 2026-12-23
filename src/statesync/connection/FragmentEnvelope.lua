--- Encodes and parses versioned fragment parent identity, geometry and payload slices.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local FragmentHeader = require("statesync.connection.FragmentHeader")
local MessageHeader = require("statesync.connection.MessageHeader")

--- @class SyncFragmentEnvelopeOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field fragments SyncFragmentHeader Exclusively borrowed fragment identity codec.
--- @field messages SyncMessageHeader Exclusively borrowed parent message codec.
--- @field maximumBytes integer Maximum complete parent bytes, 1 through 262144.
--- @field maximumFragments integer Maximum fragments per parent, 1 through 1024.
--- @field maximumFragmentBytes integer Maximum fragment data bytes, 1 through 1200.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncFragmentEnvelope
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _fragments SyncFragmentHeader? Borrowed fragment identity codec.
--- @field private _messages SyncMessageHeader? Borrowed parent message codec.
--- @field private _maximumBytes integer Maximum complete parent length.
--- @field private _maximumFragments integer Maximum fragment count.
--- @field private _maximumFragmentBytes integer Maximum per-fragment data length.
--- @field private _reader SyncByteReader? Exclusively borrowed pending reader.
--- @field private _input string? Caller-accounted immutable input while a read is pending.
--- @field private _limit integer? Pending reader's original slice limit.
--- @field private _position integer? Saved initial reader position.
--- @field private _bits integer? Saved initial bit cache.
--- @field private _remaining integer? Saved initial bit count.
--- @field private _expectedPosition integer? Cursor after parent-type inspection.
--- @field private _block integer? Pending block identity.
--- @field private _index integer? Pending fragment index.
--- @field private _count integer? Pending fragment count.
--- @field private _parentType integer? Pending parent message type.
--- @field private _closed boolean Whether use has been fenced.
--- @field private _retiring boolean Whether cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local FragmentEnvelope = Class.define("SyncFragmentEnvelope")

--- Creates a bounded version-one envelope codec around selected profile codecs.
--- Failed constructor rollback throws the fenced owner for an explicit cleanup retry.
--- @param options SyncFragmentEnvelopeOptions Borrowed codecs and negotiated bounds.
--- @return SyncFragmentEnvelope envelope Open codec without a pending read.
function FragmentEnvelope:new(options)
    assert(self == FragmentEnvelope, "invalid_fragment_envelope_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_fragment_envelope_options")
    for key in next, options do
        assert(key == "budget" or key == "fragments" or key == "messages" or key == "maximumBytes"
            or key == "maximumFragments" or key == "maximumFragmentBytes" or key == "logger",
            "invalid_fragment_envelope_option")
    end
    local budget, fragments, messages = options.budget, options.fragments, options.messages
    assert(Class.isInstance(budget, Budget) and not budget._disposed and budget:getLimits():has("items"),
        "invalid_fragment_envelope_budget")
    assert(Class.isInstance(fragments, FragmentHeader) and not fragments._closed,
        "invalid_fragment_envelope_header")
    assert(Class.isInstance(messages, MessageHeader) and not messages._closed,
        "invalid_fragment_envelope_message_header")
    assert(FragmentHeader._inRange(options.maximumBytes, 1, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_fragment_envelope_bytes")
    assert(FragmentHeader._inRange(options.maximumFragments, 1, 1024),
        "invalid_fragment_envelope_count")
    assert(FragmentHeader._inRange(options.maximumFragmentBytes, 1, Limits.bootstrap():get("bootstrapDatagramBytes")),
        "invalid_fragment_envelope_fragment_bytes")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _fragments = fragments, _messages = messages, _maximumBytes = options.maximumBytes,
        _maximumFragments = options.maximumFragments, _maximumFragmentBytes = options.maximumFragmentBytes,
        _closed = false, _retiring = false,
    }, FragmentEnvelope)
    local admitted = Budget.reserve(budget, { items = 1 })
    assert(admitted.ok, "fragment_envelope_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "FragmentEnvelope")
    if not initialized then
        if not pcall(FragmentEnvelope.dispose, owner) then error(owner, 0) end
        error("fragment_envelope_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Validates geometry and returns the expected data slice length.
--- @param total any Complete parent byte length.
--- @param fragmentBytes any Fixed nominal fragment size.
--- @param index any Zero-based fragment index.
--- @param count any Declared fragment count.
--- @return integer? length Exact fragment data length, absent on invalid geometry.
function FragmentEnvelope:_length(total, fragmentBytes, index, count)
    if not FragmentHeader._inRange(total, 1, self._maximumBytes)
        or not FragmentHeader._inRange(fragmentBytes, 1, self._maximumFragmentBytes)
        or not FragmentHeader._inRange(count, 1, self._maximumFragments)
        or not FragmentHeader._inRange(index, 0, count - 1)
        or count ~= math.ceil(total / fragmentBytes) then return nil end
    return math.min(fragmentBytes, total - index * fragmentBytes)
end

--- Appends one complete version-one fragment envelope from an immutable parent slice.
--- The outer fragment type, packet header, authentication and transport are caller-owned.
--- @param writer SyncByteWriter Borrowed byte-aligned writer.
--- @param block any Non-reused block ID.
--- @param index any Zero-based fragment index.
--- @param parentType any Original message type ID.
--- @param mode SyncDeliveryMode Original reliable or ordered delivery mode.
--- @param stream any Original ordered stream ID, otherwise nil.
--- @param id any Original reliable or ordered message ID.
--- @param payload any Complete immutable parent body.
--- @param fragmentBytes any Fixed nominal fragment size.
--- @return boolean written Whether the complete envelope was appended.
--- @return string? reason Closed, pending, codec or sticky writer refusal.
function FragmentEnvelope:write(writer, block, index, parentType, mode, stream, id, payload, fragmentBytes)
    if self._closed then return false, "fragment_envelope_closed" end
    if self._reader then return false, "fragment_envelope_in_use" end
    assert(Class.isInstance(writer, Writer), "invalid_fragment_envelope_writer")
    if not writer:ok() then return false, writer:getError() end
    local fragments, messages = self._fragments, self._messages
    if fragments._closed or messages._closed then return false, "fragment_envelope_codec_closed" end
    local total = type(payload) == "string" and #payload or 0
    local count = FragmentHeader._inRange(fragmentBytes, 1, self._maximumFragmentBytes)
        and math.ceil(total / fragmentBytes) or 0
    local length = self:_length(total, fragmentBytes, index, count)
    local bits, maximum, hasStream = messages:_delivery(mode)
    if writer:getBitOffset() ~= 0 or not length or (mode ~= "reliable" and mode ~= "ordered")
        or not FragmentHeader._inRange(block, 0, fragments._blockMaximum)
        or not FragmentHeader._inRange(index, 0, fragments._indexMaximum)
        or not FragmentHeader._inRange(count, 1, fragments._countMaximum)
        or not FragmentHeader._inRange(parentType, 0, messages._typeMaximum)
        or not FragmentHeader._inRange(id, 0, maximum)
        or (hasStream and not FragmentHeader._inRange(stream, 0, messages._streamMaximum))
        or (not hasStream and stream ~= nil) then return writer:reject() end
    local identityBytes = math.ceil((fragments._blockBits + fragments._indexBits + fragments._countBits) / 8)
    local typeBytes = math.ceil(messages._typeBits / 8)
    local deliveryBytes = math.ceil((bits + (hasStream and messages._streamBits or 0)) / 8)
    if not writer:checkCapacity(identityBytes + 1 + typeBytes + deliveryBytes + 6 + length) then
        return false, writer:getError()
    end
    assert(fragments:write(writer, block, index, count))
    assert(writer:writeUnsigned(1, 1))
    assert(messages:write(writer, mode, parentType, stream, id))
    assert(writer:writeUnsigned(total, 4))
    assert(writer:writeUnsigned(fragmentBytes, 2))
    assert(writer:writeBytesSlice(payload, index * fragmentBytes + 1, length))
    return true
end

--- Clears pending metadata without altering the borrowed reader.
--- @return nil
function FragmentEnvelope:_clear()
    self._reader, self._input, self._limit = nil, nil, nil
    self._position, self._bits, self._remaining, self._expectedPosition = nil, nil, nil, nil
    self._block, self._index, self._count, self._parentType = nil, nil, nil, nil
end

--- Rejects a pending parse and restores the original cursor with a sticky error.
--- @return false accepted Always false.
--- @return string reason Sticky reader failure.
function FragmentEnvelope:_reject()
    local reader = self._reader
    if reader:ok() then reader:reject() end
    local reason = reader:getError()
    reader:_restoreFailedCursor(self._position, self._bits, self._remaining)
    self:_clear()
    return false, reason
end

--- Parses the fragment identity and parent type before delivery-mode resolution.
--- The caller must account for its entire immutable input until finish or abort.
--- @param reader SyncByteReader Exclusively borrowed byte-aligned reader.
--- @return boolean accepted Whether the prefix was parsed.
--- @return integer|string parentType Original message type ID or stable refusal.
function FragmentEnvelope:begin(reader)
    if self._closed then return false, "fragment_envelope_closed" end
    if self._reader then return false, "fragment_envelope_in_use" end
    assert(Class.isInstance(reader, Reader), "invalid_fragment_envelope_reader")
    if not reader:ok() then return false, reader:getError() end
    if self._fragments._closed or self._messages._closed then return false, "fragment_envelope_codec_closed" end
    self._reader, self._input, self._limit = reader, reader._input, reader._limit
    self._position, self._bits, self._remaining = reader:_saveCursor()
    local accepted, block, index, count = self._fragments:read(reader)
    if not accepted then return self:_reject() end
    local version = reader:readUnsigned(1)
    if reader:ok() and (version ~= 1 or count > self._maximumFragments) then reader:reject() end
    local typeAccepted, parentType = self._messages:readType(reader)
    if not typeAccepted then return self:_reject() end
    self._block, self._index, self._count, self._parentType = block, index, count, parentType
    self._expectedPosition = reader:getPosition()
    return true, parentType
end

--- Completes a pending parse after the caller resolves the original delivery mode.
--- Returned data offsets borrow the reader input; the caller must admit and retain any copy.
--- @param mode SyncDeliveryMode Resolved original reliable or ordered delivery mode.
--- @return boolean accepted Whether the entire envelope was parsed.
--- @return integer|string block Block ID or stable refusal.
--- @return integer? index Fragment index.
--- @return integer? count Fragment count.
--- @return integer? parentType Original message type ID.
--- @return integer? stream Original ordered stream ID, absent for reliable.
--- @return integer? id Original reliable or ordered message ID.
--- @return integer? total Complete parent byte count.
--- @return integer? fragmentBytes Fixed nominal fragment byte count.
--- @return integer? offset Absolute data start in the reader's input.
--- @return integer? length Exact fragment data length.
function FragmentEnvelope:finish(mode)
    if self._closed then return false, "fragment_envelope_closed" end
    local reader = self._reader
    if not reader then return false, "fragment_envelope_not_started" end
    if reader._input ~= self._input or reader._limit ~= self._limit
        or reader:getPosition() ~= self._expectedPosition or reader:getBitOffset() ~= 0 then
        self:_clear()
        return false, "fragment_envelope_reader_changed"
    end
    if self._messages._closed or (mode ~= "reliable" and mode ~= "ordered") then return self:_reject() end
    local accepted, stream, id = self._messages:readDelivery(reader, mode)
    if not accepted then return self:_reject() end
    local total, fragmentBytes = reader:readUnsigned(4), reader:readUnsigned(2)
    if not reader:ok() then return self:_reject() end
    local length = self:_length(total, fragmentBytes, self._index, self._count)
    if not length then return self:_reject() end
    local offset = reader:getPosition()
    if not reader:skipBytes(length) then return self:_reject() end
    local block, index, count, parentType = self._block, self._index, self._count, self._parentType
    self:_clear()
    return true, block, index, count, parentType, stream, id, total, fragmentBytes, offset, length
end

--- Rejects an unresolved parent type and restores the pending reader cursor.
--- @return boolean rejected Always false.
--- @return string reason Sticky reader failure or missing-read refusal.
function FragmentEnvelope:abort()
    if self._closed then return false, "fragment_envelope_closed" end
    if not self._reader then return false, "fragment_envelope_not_started" end
    local reader = self._reader
    if reader._input ~= self._input or reader._limit ~= self._limit
        or reader:getPosition() ~= self._expectedPosition or reader:getBitOffset() ~= 0 then
        self:_clear()
        return false, "fragment_envelope_reader_changed"
    end
    return self:_reject()
end

--- Fences the codec and retires only owned diagnostics and accounting.
--- @return nil
function FragmentEnvelope:dispose()
    if self._retiring then error("fragment_envelope_in_use", 2) end
    if self._reader then error("fragment_envelope_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._retiring = true, true
    local retired = pcall(FragmentEnvelope._retire, self)
    self._retiring = false
    if not retired then error("fragment_envelope_disposal_failed", 2) end
end

--- Releases diagnostics and fixed accounting after fencing.
--- @return nil
function FragmentEnvelope:_retire()
    self._fragments, self._messages = nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "fragment_envelope_reservation_release_failed")
        self._reservation = nil
    end
end

return FragmentEnvelope
