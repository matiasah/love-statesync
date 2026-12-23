--- Encodes and decodes profiled message type and delivery fields without interpreting bodies.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")

--- @class SyncMessageHeaderOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field typeBits integer Message-type width, 4 through 32 bits.
--- @field typeMaximum integer Highest accepted message-type ID.
--- @field streamBits integer Stream width, 5 through 24 bits.
--- @field streamMaximum integer Highest accepted stream ID.
--- @field sequencedBits integer Sequenced-message ID width, 8 through 48 bits.
--- @field sequencedMaximum integer Highest accepted sequenced-message ID.
--- @field reliableBits integer Reliable-unordered ID width, 8 through 48 bits.
--- @field reliableMaximum integer Highest accepted reliable-unordered message ID.
--- @field orderedBits integer Ordered-message ID width, 8 through 48 bits.
--- @field orderedMaximum integer Highest accepted ordered-message ID.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @alias SyncDeliveryMode "unreliable"|"sequenced"|"reliable"|"ordered"

--- @class SyncMessageHeader
--- @field protected logger SyncLogger? Owned diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _typeBits integer Message-type width.
--- @field private _typeMaximum integer Greatest permitted message-type ID.
--- @field private _streamBits integer Stream width.
--- @field private _streamMaximum integer Greatest permitted stream ID.
--- @field private _sequencedBits integer Sequenced-message ID width.
--- @field private _sequencedMaximum integer Greatest permitted sequenced-message ID.
--- @field private _reliableBits integer Reliable-unordered ID width.
--- @field private _reliableMaximum integer Greatest permitted reliable-unordered message ID.
--- @field private _orderedBits integer Ordered-message ID width.
--- @field private _orderedMaximum integer Greatest permitted ordered-message ID.
--- @field private _closed boolean Whether codec use is fenced.
--- @field private _retiring boolean Whether resource retirement is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local MessageHeader = Class.define("SyncMessageHeader")

--- Checks a finite whole number within inclusive limits.
--- @param value any Candidate number.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether the value is an exact bounded integer.
function MessageHeader._inRange(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Validates one explicit profile width and its independent semantic maximum.
--- @param width any Candidate field bit width.
--- @param maximum any Candidate greatest semantic value.
--- @param minimumWidth integer Inclusive minimum bit width.
--- @param maximumWidth integer Inclusive maximum bit width.
--- @return boolean valid Whether both values form a representable bounded field.
function MessageHeader._field(width, maximum, minimumWidth, maximumWidth)
    return MessageHeader._inRange(width, minimumWidth, maximumWidth)
        and MessageHeader._inRange(maximum, 0, 2 ^ width - 1)
end

--- Creates a codec for one explicit, already selected message profile.
--- Constructor cleanup failure throws the fenced owner for explicit retry.
--- @param options SyncMessageHeaderOptions Caller-selected widths, maxima and borrowed budget.
--- @return SyncMessageHeader header Open profile-local codec.
function MessageHeader:new(options)
    assert(self == MessageHeader, "invalid_message_header_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_message_header_options")
    for key in next, options do
        assert(key == "budget" or key == "logger" or key == "typeBits" or key == "typeMaximum"
            or key == "streamBits" or key == "streamMaximum"
            or key == "sequencedBits" or key == "sequencedMaximum"
            or key == "reliableBits" or key == "reliableMaximum"
            or key == "orderedBits" or key == "orderedMaximum", "invalid_message_header_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_message_header_budget")
    assert(budget:getLimits():has("items"), "message_header_budget_requires_items")
    assert(MessageHeader._field(options.typeBits, options.typeMaximum, 4, 32), "invalid_message_type_profile")
    assert(MessageHeader._field(options.streamBits, options.streamMaximum, 5, 24), "invalid_message_stream_profile")
    assert(MessageHeader._field(options.sequencedBits, options.sequencedMaximum, 8, 48),
        "invalid_sequenced_message_profile")
    assert(MessageHeader._field(options.reliableBits, options.reliableMaximum, 8, 48),
        "invalid_reliable_message_profile")
    assert(MessageHeader._field(options.orderedBits, options.orderedMaximum, 8, 48),
        "invalid_ordered_message_profile")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _typeBits = options.typeBits, _typeMaximum = options.typeMaximum,
        _streamBits = options.streamBits, _streamMaximum = options.streamMaximum,
        _sequencedBits = options.sequencedBits, _sequencedMaximum = options.sequencedMaximum,
        _reliableBits = options.reliableBits, _reliableMaximum = options.reliableMaximum,
        _orderedBits = options.orderedBits, _orderedMaximum = options.orderedMaximum,
        _closed = false, _retiring = false,
    }, MessageHeader)
    local admitted = Budget.reserve(budget, { items = 1 })
    assert(admitted.ok, "message_header_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "MessageHeader")
    if not initialized then
        if not pcall(MessageHeader.dispose, owner) then error(owner, 0) end
        error("message_header_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Selects the delivery-specific ID width, maximum and stream presence.
--- @param mode any Candidate delivery mode.
--- @return integer? bits ID width, zero for unreliable, absent for an invalid mode.
--- @return integer? maximum Greatest permitted ID, zero for unreliable.
--- @return boolean? stream Whether this mode contains a stream ID.
function MessageHeader:_delivery(mode)
    if mode == "unreliable" then return 0, 0, false end
    if mode == "sequenced" then return self._sequencedBits, self._sequencedMaximum, true end
    if mode == "reliable" then return self._reliableBits, self._reliableMaximum, false end
    if mode == "ordered" then return self._orderedBits, self._orderedMaximum, true end
end

--- Writes a complete type-and-delivery header after semantic and capacity preflight.
--- @param writer SyncByteWriter Borrowed byte-aligned writer.
--- @param mode SyncDeliveryMode Delivery property of the bound message type.
--- @param typeId any Message-type ID within the selected semantic maximum.
--- @param stream any Stream ID for sequenced/ordered modes, otherwise nil.
--- @param id any Message ID for sequenced/reliable/ordered modes, otherwise nil.
--- @return boolean written Whether the complete header was appended.
--- @return string? reason Sticky writer refusal or message_header_closed.
function MessageHeader:write(writer, mode, typeId, stream, id)
    if self._closed then return false, "message_header_closed" end
    assert(Class.isInstance(writer, Writer), "invalid_message_header_writer")
    if not writer:ok() then return false, writer:getError() end
    local bits, maximum, hasStream = self:_delivery(mode)
    if writer:getBitOffset() ~= 0 or bits == nil
        or not MessageHeader._inRange(typeId, 0, self._typeMaximum)
        or (hasStream and not MessageHeader._inRange(stream, 0, self._streamMaximum))
        or (not hasStream and stream ~= nil)
        or (bits > 0 and not MessageHeader._inRange(id, 0, maximum))
        or (bits == 0 and id ~= nil) then
        return writer:reject()
    end
    local typeExtent = math.ceil(self._typeBits / 8) * 8
    local deliveryBits = bits + (hasStream and self._streamBits or 0)
    local deliveryExtent = math.ceil(deliveryBits / 8) * 8
    if not writer:checkBitCapacity(typeExtent + deliveryExtent) then return false, writer:getError() end
    writer:writeBits(typeId, self._typeBits)
    writer:writeBits(0, typeExtent - self._typeBits)
    if hasStream then writer:writeBits(stream, self._streamBits) end
    if bits > 0 then writer:writeBits(id, bits) end
    writer:writeBits(0, deliveryExtent - deliveryBits)
    return true
end

--- Rolls back a failed type or delivery read while retaining the sticky reader error.
--- @param reader SyncByteReader Reader with sticky failure.
--- @param position integer Saved byte position.
--- @param bits integer Saved bit cache.
--- @param remaining integer Saved remaining bit count.
--- @return false accepted Always false.
--- @return string reason Sticky reader failure.
function MessageHeader._readFailure(reader, position, bits, remaining)
    reader:_restoreFailedCursor(position, bits, remaining)
    return false, reader:getError()
end

--- Reads and validates the byte-aligned type ID before the caller resolves its delivery mode.
--- @param reader SyncByteReader Borrowed byte-aligned reader.
--- @return boolean accepted Whether the complete canonical type field was parsed.
--- @return integer|string typeId Message type ID or stable failure reason.
function MessageHeader:readType(reader)
    if self._closed then return false, "message_header_closed" end
    assert(Class.isInstance(reader, Reader), "invalid_message_header_reader")
    if not reader:ok() then return false, reader:getError() end
    local position, savedBits, remaining = reader:_saveCursor()
    if reader:getBitOffset() ~= 0 then reader:reject() end
    local id = reader:readBits(self._typeBits)
    local padding = reader:readBits(math.ceil(self._typeBits / 8) * 8 - self._typeBits)
    if not reader:ok() then return MessageHeader._readFailure(reader, position, savedBits, remaining) end
    if id > self._typeMaximum or padding ~= 0 then
        reader:reject()
        return MessageHeader._readFailure(reader, position, savedBits, remaining)
    end
    return true, id
end

--- Reads delivery metadata for a type whose mode the caller has already resolved.
--- @param reader SyncByteReader Borrowed byte-aligned reader after the type field.
--- @param mode SyncDeliveryMode Resolved delivery property of that type.
--- @return boolean accepted Whether complete canonical delivery metadata was parsed.
--- @return integer|string|nil stream Stream ID, nil when absent, or stable failure reason.
--- @return integer? id Message ID, nil for unreliable delivery.
function MessageHeader:readDelivery(reader, mode)
    if self._closed then return false, "message_header_closed" end
    assert(Class.isInstance(reader, Reader), "invalid_message_header_reader")
    if not reader:ok() then return false, reader:getError() end
    local position, savedBits, remaining = reader:_saveCursor()
    local bits, maximum, hasStream = self:_delivery(mode)
    if reader:getBitOffset() ~= 0 or bits == nil then
        reader:reject()
        return MessageHeader._readFailure(reader, position, savedBits, remaining)
    end
    local stream, id
    if hasStream then stream = reader:readBits(self._streamBits) end
    if bits > 0 then id = reader:readBits(bits) end
    local deliveryBits = bits + (hasStream and self._streamBits or 0)
    local padding = reader:readBits(math.ceil(deliveryBits / 8) * 8 - deliveryBits)
    if not reader:ok() then return MessageHeader._readFailure(reader, position, savedBits, remaining) end
    if (hasStream and stream > self._streamMaximum) or (id and id > maximum) or padding ~= 0 then
        reader:reject()
        return MessageHeader._readFailure(reader, position, savedBits, remaining)
    end
    return true, stream, id
end

--- Fences the codec and retires its owned diagnostic and accounting handles.
--- @return nil
function MessageHeader:dispose()
    if self._retiring then error("message_header_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._retiring = true, true
    local retired = pcall(MessageHeader._retire, self)
    self._retiring = false
    if not retired then error("message_header_disposal_failed", 2) end
end

--- Retires owned resources in retryable order without touching borrowed parents.
--- @return nil
function MessageHeader:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "message_header_reservation_release_failed")
        self._reservation = nil
    end
end

return MessageHeader
