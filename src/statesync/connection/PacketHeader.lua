--- Encodes and decodes a bounded profiled connected header without performing authentication.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local AckWindow = require("statesync.connection.AckWindow")

--- @class SyncPacketHeaderOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field kindBits integer Packet-kind width, 1 through 8.
--- @field flagBits integer Flag width, 1 through 16.
--- @field packetBits integer Packet sequence width, 8 through 48.
--- @field ackBits integer Acknowledgement bitmap width, 8 through 128.
--- @field ackValidBit integer Zero-based position of the version-selected acknowledgement-valid flag.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncPacketHeader
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned bitmap storage reservation.
--- @field private _kindBits integer Packet-kind bit width.
--- @field private _flagBits integer Flags bit width.
--- @field private _packetBits integer Packet and acknowledgement sequence width.
--- @field private _ackBits integer Acknowledgement bitmap width.
--- @field private _ackFlag integer Numeric acknowledgement-valid flag mask.
--- @field private _byteCount integer Bitmap storage bytes.
--- @field private _bitCount integer Complete header length including zero padding.
--- @field private _bitmap integer[]? Last successfully decoded bitmap.
--- @field private _pending integer[]? Scratch bitmap for atomic decoding.
--- @field private _readValid boolean Whether a complete header is available for inspection.
--- @field private _readAckValid boolean Whether the last decoded header contains an acknowledgement.
--- @field private _readAck integer Highest acknowledged sequence from the last successful decode.
--- @field private _closed boolean Whether codec use is fenced.
--- @field private _retiring boolean Whether cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local PacketHeader = Class.define("SyncPacketHeader")

--- Initializes fixed bitmap storage and a dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function PacketHeader:_initialize(parent)
    for index = 1, self._byteCount do
        self._bitmap[index], self._pending[index] = 0, 0
    end
    self.logger = LoggerFactory.derive(parent, "PacketHeader")
end

--- Validates an integral finite field width.
--- @param value any Candidate width.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether value is a bounded integer.
function PacketHeader._width(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Reserves fixed decode storage for one caller-selected connected-header profile.
--- Failed constructor rollback throws the fenced owner for cleanup retry.
--- @param options SyncPacketHeaderOptions Profile widths, acknowledgement flag, budget and logger.
--- @return SyncPacketHeader header Open profile-local codec.
function PacketHeader:new(options)
    assert(self == PacketHeader, "invalid_packet_header_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_packet_header_options")
    for key in next, options do
        assert(key == "budget" or key == "kindBits" or key == "flagBits" or key == "packetBits"
            or key == "ackBits" or key == "ackValidBit" or key == "logger", "invalid_packet_header_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_packet_header_budget")
    assert(PacketHeader._width(options.kindBits, 1, 8), "invalid_packet_kind_width")
    assert(PacketHeader._width(options.flagBits, 1, 16), "invalid_packet_flag_width")
    assert(PacketHeader._width(options.packetBits, 8, 48), "invalid_packet_sequence_width")
    assert(PacketHeader._width(options.ackBits, 8, Limits.bootstrap():get("ackBitmapBits")),
        "invalid_packet_ack_width")
    assert(PacketHeader._width(options.ackValidBit, 0, options.flagBits - 1), "invalid_ack_valid_bit")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local bits = options.kindBits + options.flagBits + 2 * options.packetBits + options.ackBits
    local count = math.ceil(options.ackBits / 8)
    local owner = setmetatable({
        _kindBits = options.kindBits, _flagBits = options.flagBits, _packetBits = options.packetBits,
        _ackBits = options.ackBits, _ackFlag = 2 ^ options.ackValidBit, _byteCount = count,
        _bitCount = math.ceil(bits / 8) * 8, _bitmap = {}, _pending = {},
        _readValid = false, _readAckValid = false, _readAck = 0, _closed = false, _retiring = false,
    }, PacketHeader)
    local admitted = Budget.reserve(options.budget, { items = 1 + 2 * count })
    assert(admitted.ok, "packet_header_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(PacketHeader._initialize, owner, parent)
    if not initialized then
        if not pcall(PacketHeader.dispose, owner) then error(owner, 0) end
        error("packet_header_initialization_failed", 2)
    end
    return owner
end

--- Builds one header after validating its complete fixed extent and acknowledgement source.
--- @param writer SyncByteWriter Borrowed byte-aligned writer with remaining capacity.
--- @param kind any Packet kind fitting the selected width.
--- @param flags any Flags excluding the codec-owned acknowledgement-valid bit.
--- @param sequence any Non-wrapping packet sequence fitting the selected width.
--- @param window SyncAckWindow Receive-side window matching the selected bitmap width.
--- @return boolean accepted Whether the complete header was written.
--- @return string? reason Sticky writer refusal or packet_header_closed.
function PacketHeader:write(writer, kind, flags, sequence, window)
    if self._closed then return false, "packet_header_closed" end
    assert(Class.isInstance(writer, Writer), "invalid_packet_header_writer")
    if not writer:ok() then return false, writer:getError() end
    if writer:getBitOffset() ~= 0
        or not PacketHeader._width(kind, 0, 2 ^ self._kindBits - 1)
        or not PacketHeader._width(flags, 0, 2 ^ self._flagBits - 1)
        or math.floor(flags / self._ackFlag) % 2 ~= 0
        or not PacketHeader._width(sequence, 0, 2 ^ self._packetBits - 1)
        or not Class.isInstance(window, AckWindow) then
        return writer:reject()
    end
    local width = AckWindow.getWidth(window)
    local valid, ack = AckWindow.getAck(window)
    if width ~= self._ackBits or valid == nil or ack >= 2 ^ self._packetBits then
        return writer:reject()
    end
    if not writer:checkBitCapacity(self._bitCount) then return false, writer:getError() end
    if valid then flags = flags + self._ackFlag end
    writer:writeBits(kind, self._kindBits)
    writer:writeBits(flags, self._flagBits)
    writer:writeBits(sequence, self._packetBits)
    writer:writeBits(ack, self._packetBits)
    for index = 0, self._byteCount - 1 do
        local bits = math.min(8, self._ackBits - index * 8)
        writer:writeBits(AckWindow.getByte(window, index), bits)
    end
    local padding = self._bitCount - self._kindBits - self._flagBits - 2 * self._packetBits - self._ackBits
    writer:writeBits(0, padding)
    return true
end

--- Rejects a malformed header while restoring the caller's original reader cursor.
--- @param reader SyncByteReader Reader with sticky failure.
--- @param position integer Saved byte position.
--- @param bits integer Saved cached bit value.
--- @param remaining integer Saved bit count.
--- @return false accepted Always false.
--- @return string reason Reader's sticky failure.
function PacketHeader._readFailure(reader, position, bits, remaining)
    reader:_restoreFailedCursor(position, bits, remaining)
    return false, reader:getError()
end

--- Parses a complete byte-aligned header atomically; verification/authentication is external.
--- @param reader SyncByteReader Borrowed reader positioned at the connected header.
--- @return boolean accepted Whether the entire canonical header was parsed.
--- @return integer|string kind Packet kind or a stable failure reason.
--- @return integer? flags Decoded flags including acknowledgement-valid.
--- @return integer? sequence Sender packet sequence.
--- @return boolean? ackValid Whether acknowledgement is present.
--- @return integer? ack Highest admitted packet or zero when absent.
function PacketHeader:read(reader)
    if self._closed then return false, "packet_header_closed" end
    assert(Class.isInstance(reader, Reader), "invalid_packet_header_reader")
    self._readValid = false
    if not reader:ok() then return false, reader:getError() end
    local position, savedBits, remaining = reader:_saveCursor()
    if reader:getBitOffset() ~= 0 then reader:reject() end
    local kind = reader:readBits(self._kindBits)
    local flags = reader:readBits(self._flagBits)
    local sequence = reader:readBits(self._packetBits)
    local ack = reader:readBits(self._packetBits)
    if not reader:ok() then return PacketHeader._readFailure(reader, position, savedBits, remaining) end
    local valid = math.floor(flags / self._ackFlag) % 2 == 1
    for index = 0, self._byteCount - 1 do
        local offset = index * 8
        local bits = math.min(8, self._ackBits - offset)
        local value = reader:readBits(bits)
        if not reader:ok() then return PacketHeader._readFailure(reader, position, savedBits, remaining) end
        local allowed = valid and math.max(0, math.min(bits, ack - offset)) or 0
        if value >= 2 ^ allowed then
            reader:reject()
            return PacketHeader._readFailure(reader, position, savedBits, remaining)
        end
        self._pending[index + 1] = value
    end
    local padding = self._bitCount - self._kindBits - self._flagBits - 2 * self._packetBits - self._ackBits
    local pad = reader:readBits(padding)
    if not reader:ok() then return PacketHeader._readFailure(reader, position, savedBits, remaining) end
    if pad ~= 0 or (not valid and ack ~= 0) then
        reader:reject()
        return PacketHeader._readFailure(reader, position, savedBits, remaining)
    end
    self._bitmap, self._pending = self._pending, self._bitmap
    self._readValid, self._readAckValid, self._readAck = true, valid, ack
    return true, kind, flags, sequence, valid, ack
end

--- Reads the acknowledgement in the most recently parsed complete header.
--- @return boolean? valid Whether an acknowledgement is present, absent on failure.
--- @return integer|string ack Highest acknowledged sequence, zero if absent, or failure reason.
function PacketHeader:getAck()
    if self._closed then return nil, "packet_header_closed" end
    if not self._readValid then return nil, "packet_header_unavailable" end
    return self._readAckValid, self._readAck
end

--- Reads the configured acknowledgement bitmap width.
--- @return integer? width Bitmap bits, absent after retirement begins.
--- @return string? reason packet_header_closed after retirement begins.
function PacketHeader:getAckWidth()
    if self._closed then return nil, "packet_header_closed" end
    return self._ackBits
end

--- Reads a byte from the last successfully parsed acknowledgement bitmap.
--- @param index any Zero-based bitmap byte index.
--- @return integer? value Bitmap byte, absent on failure.
--- @return string? reason Closed, no valid header or invalid byte index.
function PacketHeader:getAckByte(index)
    if self._closed then return nil, "packet_header_closed" end
    if not self._readValid then return nil, "packet_header_unavailable" end
    if not PacketHeader._width(index, 0, self._byteCount - 1) then return nil, "invalid_ack_byte_index" end
    return self._bitmap[index + 1]
end

--- Fences the codec and releases retained storage, diagnostics and capacity.
--- @return nil
function PacketHeader:dispose()
    if self._retiring then error("packet_header_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._readValid, self._retiring = true, false, true
    local retired = pcall(PacketHeader._retire, self)
    self._retiring = false
    if not retired then error("packet_header_disposal_failed", 2) end
end

--- Releases owned storage and capabilities in retryable order.
--- @return nil
function PacketHeader:_retire()
    self._bitmap, self._pending = nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "packet_header_reservation_release_failed")
        self._reservation = nil
    end
end

return PacketHeader
