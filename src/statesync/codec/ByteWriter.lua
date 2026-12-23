--- Builds bounded canonical scalar/bit messages in reused storage before one final string.

local Class = require("statesync.core.Class")
local ByteBuilder = require("statesync.core.ByteBuilder")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local Ieee754 = require("statesync.codec.Ieee754")
local Utf8 = require("statesync.core.Utf8")
local Integer64 = require("statesync.codec.Integer64")
local maximumStringBytes = Limits.bootstrap():get("codecStringBytes")
local maximumBlobBytes = Limits.bootstrap():get("codecBlobBytes")

--- @class SyncByteWriter:SyncByteBuilder
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _backend SyncByteBackend|false Owned reserved storage.
--- @field private _capacity integer Reserved output byte capacity.
--- @field private _position integer Next byte available for a flushed value.
--- @field private _bitsValue integer Pending low-order bit accumulator.
--- @field private _pendingBits integer Pending bits, zero through eight (eight flushes immediately).
--- @field private _output string? Retained immutable finalized snapshot, absent before finish/reset.
--- @field private _finished boolean Whether the current message has been finalized.
--- @field private _error string? First sticky build failure.
--- @field private _disposed boolean Whether output admission is closed.
--- @field private _retiring boolean Whether cleanup is active.
--- @field private _retired boolean Whether all owned resources retired.
--- @field private _integer64Adapter SyncNativeInteger64|false Optional owned native-value workspace.
--- @field private _integer64Mode "number"|"cdata" Frozen value representation, including after retirement.
local ByteWriter = Class.define("SyncByteWriter", ByteBuilder)

--- Initializes logging and only the explicitly selected backend inside a cleanup boundary.
--- @param writer SyncByteWriter Cold writer.
--- @param options table Validated constructor options.
--- @param parent SyncLogger Validated logging parent.
--- @return nil
function ByteWriter._initialize(writer, options, parent)
    writer.logger = LoggerFactory.derive(parent, "ByteWriter")
    local backendClass
    if options.backend == "ffi" then backendClass = require("statesync.codec.backend.FfiBackend")
    else backendClass = require("statesync.codec.backend.PureBackend") end
    local ok, backend = pcall(backendClass.new, backendClass, {
        budget = options.budget, capacity = options.capacity, logger = writer.logger,
    })
    if not ok then
        if Class.isInstance(backend, backendClass) then writer._backend = backend end
        error("writer_backend_initialization_failed", 2)
    end
    writer._backend = backend
    if options.integer64 == "cdata" then
        local native = require("statesync.codec.backend.NativeInteger64")
        local nativeOk, adapter = pcall(native.new, native, { budget = options.budget, logger = writer.logger })
        if not nativeOk then
            if Class.isInstance(adapter, native) then writer._integer64Adapter = adapter end
            error("writer_native_initialization_failed", 2)
        end
        writer._integer64Adapter = adapter
    end
end

--- Constructs one reusable message builder without implicit buffer growth.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options table Budget/capacity, optional backend ("pure"), integer64 ("number") and logger.
--- @return SyncByteWriter writer Empty open builder.
function ByteWriter:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_writer_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "backend" or key == "logger" or key == "integer64",
            "invalid_writer_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_writer_budget")
    assert(options.backend == nil or options.backend == "pure" or options.backend == "ffi", "invalid_writer_backend")
    assert(options.integer64 == nil or options.integer64 == "number" or options.integer64 == "cdata", "invalid_writer_integer64")
    assert(type(options.capacity) == "number" and options.capacity >= 1 and options.capacity % 1 == 0
        and options.capacity <= Limits.bootstrap():get("codecBufferBytes"), "invalid_writer_capacity")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local writer = setmetatable({
        _backend = false, _capacity = options.capacity, _position = 1, _bitsValue = 0,
        _pendingBits = 0, _finished = false, _disposed = false, _retiring = false, _retired = false,
        _integer64Adapter = false,
        _integer64Mode = options.integer64 or "number",
    }, self)
    assert(Class.isInstance(writer, ByteWriter), "invalid_writer_class")
    local initialized = pcall(ByteWriter._initialize, writer, options, parent)
    if not initialized then
        if not pcall(ByteWriter.dispose, writer) then error(writer, 0) end
        error("writer_initialization_failed", 2)
    end
    return writer
end

--- Latches the first build failure without formatting rejected values.
--- @param reason string Stable internal failure code.
--- @return false rejected Operation rejection.
--- @return string reason First sticky error.
function ByteWriter:_fail(reason)
    if self._error == nil then self._error = reason end
    return false, self._error
end

--- Checks the current build state without modifying finalized bytes.
--- @return boolean active Whether writing is still eligible.
function ByteWriter:_active()
    if self._error then return false end
    if self._finished then self:_fail("writer_finished"); return false end
    return true
end

--- Writes an already checked byte and advances its owned storage position.
--- @param value integer Unsigned byte.
--- @return nil
function ByteWriter:_put(value)
    local backend = assert(self._backend, "writer_storage_missing")
    assert(backend:writeByte(self._position, value), "writer_storage_invariant")
    self._position = self._position + 1
end

--- Flushes pending low bits with canonical zero high-bit padding.
--- @return nil
function ByteWriter:_flushBits()
    if self._pendingBits == 0 then return end
    self:_put(self._bitsValue)
    self._bitsValue, self._pendingBits = 0, 0
end

--- Admits a byte-aligned extent without publishing padding or payload progress.
--- @param length integer Validated byte count.
--- @return boolean available Whether alignment and the whole field fit.
function ByteWriter:_space(length)
    local padding = self._pendingBits > 0 and 1 or 0
    if length > self._capacity - self._position + 1 - padding then self:_fail("writer_capacity"); return false end
    return true
end

--- Checks a complete aligned field before publishing any padding or payload bytes.
--- @param length integer Validated byte count.
--- @return boolean available Whether alignment and the whole field fit.
function ByteWriter:_align(length)
    if not self:_space(length) then return false end
    self:_flushBits()
    return true
end

--- Preflights a complete byte-aligned extent without reserving or advancing storage.
--- @param length any Nonnegative whole byte count; counts exceeding capacity fail.
--- @return boolean available Whether the active build can append this whole extent.
--- @return string? reason First sticky lifetime, length or capacity failure.
function ByteWriter:checkCapacity(length)
    if not self:_active() then return false, self._error end
    if type(length) ~= "number" or length < 0 or length % 1 ~= 0 then
        return self:_fail("invalid_byte_length")
    end
    if not self:_space(length) then return false, self._error end
    return true
end

--- Preflights a packed extent without alignment, mutation or a retained reservation.
--- @param count any Nonnegative whole intrinsic bits, including internal field padding.
--- @return boolean available Whether the active build can append this whole extent.
--- @return string? reason First sticky lifetime, width or capacity failure.
function ByteWriter:checkBitCapacity(count)
    if not self:_active() then return false, self._error end
    if type(count) ~= "number" or count < 0 or count % 1 ~= 0 then return self:_fail("invalid_bit_width") end
    if math.ceil((self._pendingBits + count) / 8) > self._capacity - self._position + 1 then
        return self:_fail("writer_capacity")
    end
    return true
end

--- Writes a prevalidated exact unsigned value without creating intermediate strings.
--- @param value integer Exact nonnegative integer.
--- @param width integer Byte count through six.
--- @return nil
function ByteWriter:_unsigned(value, width)
    for _ = 1, width do
        self:_put(value % 256)
        value = math.floor(value / 256)
    end
end

--- Copies an already validated complete raw string into admitted storage.
--- @param bytes string Field bytes whose full space was checked before entry.
--- @return nil
function ByteWriter:_bytes(bytes)
    for index = 1, #bytes do self:_put(bytes:byte(index)) end
end

--- Resets logical message state without reallocating or claiming secure erasure.
--- @return boolean accepted Whether the open writer was reset.
--- @return string? reason writer_closed after disposal.
function ByteWriter:reset()
    if self._disposed then return false, "writer_closed" end
    self._position, self._bitsValue, self._pendingBits = 1, 0, 0
    self._output, self._finished, self._error = nil, false, nil
    return true
end

--- Appends one exact byte-aligned unsigned integer through 48 bits.
--- @param value any Candidate unsigned integer.
--- @param width integer Byte count from one through six.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeUnsigned(value, width)
    if not self:_active() then return false, self._error end
    if not UnsignedLE._validWidth(width) then return self:_fail("invalid_width") end
    if type(value) ~= "number" or value < 0 or value >= 256 ^ width or value % 1 ~= 0 then
        return self:_fail("invalid_unsigned_integer")
    end
    if not self:_align(width) then return false, self._error end
    self:_unsigned(value, width)
    return true
end

--- Appends one byte-aligned two's-complement signed integer through 48 bits.
--- @param value any Candidate signed integer.
--- @param width integer Byte count from one through six.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeSigned(value, width)
    if not self:_active() then return false, self._error end
    if not UnsignedLE._validWidth(width) then return self:_fail("invalid_width") end
    local magnitude = 2 ^ (width * 8 - 1)
    if type(value) ~= "number" or value < -magnitude or value >= magnitude or value % 1 ~= 0 then
        return self:_fail("invalid_signed_integer")
    end
    if value < 0 then value = value + 256 ^ width end
    return self:writeUnsigned(value, width)
end

--- Admits a construction-selected integer representation before mutating alignment or either word.
--- @param value any Candidate exact Lua integer or strictly typed native scalar.
--- @param signed boolean Whether negative values are allowed.
--- @return boolean accepted Whether the complete field was admitted.
--- @return string? reason First sticky error on failure.
function ByteWriter:_integer64(value, signed)
    if not self:_active() then return false, self._error end
    local low, high, reason
    if self._integer64Adapter then low, high, reason = self._integer64Adapter:split(value, signed)
    else low, high, reason = Integer64.split(value, signed) end
    if low == nil then return self:_fail(reason) end
    if not self:_align(8) then return false, self._error end
    self:_unsigned(low, 4)
    self:_unsigned(high, 4)
    return true
end

--- Appends an unsigned eight-byte integer in the construction-selected representation.
--- @param value any Candidate numeric-mode unsigned integer or full uint64_t scalar.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky type/range/capacity error.
function ByteWriter:writeUnsigned64(value)
    return self:_integer64(value, false)
end

--- Appends a signed eight-byte integer in the construction-selected representation.
--- @param value any Candidate numeric-mode signed integer or full int64_t scalar.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky type/range/capacity error.
function ByteWriter:writeSigned64(value)
    return self:_integer64(value, true)
end

--- Appends a minimal canonical unsigned 32-bit LEB128 value.
--- @param value any Candidate unsigned 32-bit integer.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeVaruint(value)
    if not self:_active() then return false, self._error end
    if type(value) ~= "number" or value < 0 or value > 4294967295 or value % 1 ~= 0 then
        return self:_fail("invalid_varuint")
    end
    local length, remaining = 1, value
    while remaining >= 128 do length, remaining = length + 1, math.floor(remaining / 128) end
    if not self:_align(length) then return false, self._error end
    while value >= 128 do
        self:_put(value % 128 + 128)
        value = math.floor(value / 128)
    end
    self:_put(value)
    return true
end

--- Appends a canonical zigzag signed 32-bit LEB128 value.
--- @param value any Candidate signed 32-bit integer.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeVarint(value)
    if not self:_active() then return false, self._error end
    if type(value) ~= "number" or value < -2147483648 or value > 2147483647 or value % 1 ~= 0 then
        return self:_fail("invalid_varint")
    end
    if value < 0 then return self:writeVaruint(-value * 2 - 1) end
    return self:writeVaruint(value * 2)
end

--- Appends finite nearest-even binary32 without a standalone field string.
--- @param value any Candidate finite Lua number.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeFloat32(value)
    if not self:_active() then return false, self._error end
    if not Ieee754._finite(value) then return self:_fail("invalid_float") end
    local exponent, fraction = Ieee754._parts(value, 23, 127)
    if exponent >= 255 then return self:_fail("float32_overflow") end
    local word = exponent * 8388608 + fraction
    if value < 0 and word ~= 0 then word = word + 2147483648 end
    return self:writeUnsigned(word, 4)
end

--- Appends finite binary64 using separate exact words, not an inexact uint64 number.
--- @param value any Candidate finite Lua number.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeFloat64(value)
    if not self:_active() then return false, self._error end
    if not Ieee754._finite(value) then return self:_fail("invalid_float") end
    local exponent, fraction = Ieee754._parts(value, 52, 1023)
    local low = fraction % 4294967296
    local high = exponent * 1048576 + math.floor(fraction / 4294967296)
    if value < 0 and (exponent ~= 0 or fraction ~= 0) then high = high + 2147483648 end
    if not self:_align(8) then return false, self._error end
    self:_unsigned(low, 4)
    self:_unsigned(high, 4)
    return true
end

--- Appends least-significant-first bits with whole-field capacity validation.
--- @param value any Candidate exact unsigned bit value.
--- @param count integer Bit width from zero through 48.
--- @return boolean accepted Whether all bits were admitted.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeBits(value, count)
    if not self:_active() then return false, self._error end
    if type(count) ~= "number" or count < 0 or count > 48 or count % 1 ~= 0 then
        return self:_fail("invalid_bit_width")
    end
    if type(value) ~= "number" or value < 0 or value >= 2 ^ count or value % 1 ~= 0 then
        return self:_fail("invalid_bits")
    end
    if math.ceil((self._pendingBits + count) / 8) > self._capacity - self._position + 1 then
        return self:_fail("writer_capacity")
    end
    while count > 0 do
        local width = math.min(count, 8 - self._pendingBits)
        local radix = 2 ^ width
        self._bitsValue = self._bitsValue + value % radix * 2 ^ self._pendingBits
        self._pendingBits, count = self._pendingBits + width, count - width
        value = math.floor(value / radix)
        if self._pendingBits == 8 then self:_flushBits() end
    end
    return true
end

--- Appends one packed boolean without accepting truthy nonboolean values.
--- @param value any Candidate boolean.
--- @return boolean accepted Whether the bit was written.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeBool(value)
    if not self:_active() then return false, self._error end
    if type(value) ~= "boolean" then return self:_fail("invalid_boolean") end
    return self:writeBits(value and 1 or 0, 1)
end

--- Copies a whole raw byte field into already reserved storage.
--- @param bytes any Candidate raw string, without text/UTF-8 interpretation.
--- @return boolean accepted Whether the complete field was written.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeBytes(bytes)
    if not self:_active() then return false, self._error end
    if type(bytes) ~= "string" then return self:_fail("invalid_bytes") end
    if not self:_align(#bytes) then return false, self._error end
    self:_bytes(bytes)
    return true
end

--- Copies a validated byte slice without constructing an intermediate substring.
--- @param bytes any Candidate raw string, without text/UTF-8 interpretation.
--- @param offset any One-based slice start, through one past the input.
--- @param length any Nonnegative byte count contained within the input.
--- @return boolean accepted Whether the complete slice was written.
--- @return string? reason First sticky semantic, lifetime or capacity failure.
function ByteWriter:writeBytesSlice(bytes, offset, length)
    if not self:_active() then return false, self._error end
    if type(bytes) ~= "string" then return self:_fail("invalid_bytes") end
    if type(offset) ~= "number" or offset < 1 or offset > #bytes + 1 or offset % 1 ~= 0
        or type(length) ~= "number" or length < 0 or length > #bytes - offset + 1 or length % 1 ~= 0 then
        return self:_fail("invalid_byte_slice")
    end
    if not self:_align(length) then return false, self._error end
    for index = offset, offset + length - 1 do self:_put(bytes:byte(index)) end
    return true
end

--- Admits and appends a complete length-prefixed field without intermediate strings.
--- @param bytes any Candidate content, never coerced or repaired.
--- @param width integer Length prefix width, one, two or four bytes.
--- @param maximumBytes integer Maximum content bytes within the text/binary and prefix ceilings.
--- @param text boolean Whether the field requires UTF-8 validation.
--- @return boolean accepted Whether prefix, content and any alignment were admitted.
--- @return string? reason First sticky error on failure.
function ByteWriter:_prefixed(bytes, width, maximumBytes, text)
    if not self:_active() then return false, self._error end
    if width ~= 1 and width ~= 2 and width ~= 4 then return self:_fail("invalid_width") end
    local ceiling = text and maximumStringBytes or maximumBlobBytes
    if type(maximumBytes) ~= "number" or maximumBytes < 0 or maximumBytes % 1 ~= 0
        or maximumBytes > ceiling or maximumBytes >= 256 ^ width then
        return self:_fail(text and "invalid_string_limit" or "invalid_blob_limit")
    end
    if text then
        local valid, reason = Utf8.validate(bytes, maximumBytes)
        if not valid then return self:_fail(reason) end
    else
        if type(bytes) ~= "string" then return self:_fail("invalid_bytes") end
        if #bytes > maximumBytes then return self:_fail("blob_too_long") end
    end
    if not self:_align(width + #bytes) then return false, self._error end
    self:_unsigned(#bytes, width)
    self:_bytes(bytes)
    return true
end

--- Appends a complete UTF-8 field with a byte-count prefix and whole-field admission.
--- @param text any Candidate text, never coerced or repaired.
--- @param width integer Length prefix width, one, two or four bytes.
--- @param maximumBytes integer Maximum text bytes, at most 65535 and the prefix maximum.
--- @return boolean accepted Whether prefix, text and any alignment were admitted.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeString(text, width, maximumBytes)
    return self:_prefixed(text, width, maximumBytes, true)
end

--- Appends a complete binary field and its byte-count prefix without UTF-8 interpretation.
--- @param bytes any Candidate raw string.
--- @param width integer Length prefix width, one, two or four bytes.
--- @param maximumBytes integer Maximum binary bytes, at most 262144 and the prefix maximum.
--- @return boolean accepted Whether prefix, content and any alignment were admitted.
--- @return string? reason First sticky error on failure.
function ByteWriter:writeBlob(bytes, width, maximumBytes)
    return self:_prefixed(bytes, width, maximumBytes, false)
end

--- Rejects a semantic value without exposing dynamic error text or mutating buffered fields.
--- @return false rejected Semantic rejection or existing build/lifetime failure.
--- @return string reason First sticky error, invalid_value for an otherwise active build.
function ByteWriter:reject()
    if not self:_active() then return false, self._error end
    return self:_fail("invalid_value")
end

--- Finalizes once with zero padding; repeated successful calls reuse its output string.
--- @return string? bytes Immutable finalized message.
--- @return string? reason First sticky error on failure.
function ByteWriter:finish()
    if self._error then return nil, self._error end
    if self._finished then return self._output end
    self:_flushBits()
    local backend = assert(self._backend, "writer_storage_missing")
    local bytes = assert(backend:finish(self._position - 1), "writer_finish_invariant")
    self._output, self._finished = bytes, true
    return bytes
end

--- Reads validity without building output, flushing bits or driving progress.
--- @return boolean valid Whether the current message has no sticky error.
function ByteWriter:ok()
    return self._error == nil
end

--- Reads the first sticky failure without conversion or progress.
--- @return string? reason First build failure, absent while valid.
function ByteWriter:getError()
    return self._error
end

--- Reads the construction-frozen integer representation without touching native storage.
--- @return "number"|"cdata" mode Frozen host value mode.
function ByteWriter:getInteger64Mode()
    return self._integer64Mode
end

--- Reads the current packed offset without flushing or finalizing output.
--- @return integer offset Pending low bits, zero through seven; zero after retirement.
function ByteWriter:getBitOffset()
    return self._pendingBits
end

--- Reads eventual output length including a not-yet-flushed partial bit byte.
--- @return integer length Current output bytes, without finalization.
function ByteWriter:getLength()
    return self._position - 1 + (self._pendingBits > 0 and 1 or 0)
end

--- Retires nested native/storage owners and diagnostics in retryable order.
--- @return nil
function ByteWriter:_retire()
    if self._integer64Adapter then self._integer64Adapter:dispose() end
    self._integer64Adapter = false
    if self._backend then self._backend:dispose(); self._backend = false end
    if self.logger then self.logger:dispose(); self.logger = nil end
    self._retired = true
end

--- Fences output and retries cleanup without closing borrowed accounting parents.
--- @return nil
function ByteWriter:dispose()
    if self._retiring then error("writer_in_use", 2) end
    if self._retired then return end
    self._output, self._disposed, self._error, self._retiring = nil, true, "writer_closed", true
    self._position, self._bitsValue, self._pendingBits = 1, 0, 0
    local ok = pcall(ByteWriter._retire, self)
    self._retiring = false
    if not ok then error("writer_disposal_failed", 2) end
end

return ByteWriter
