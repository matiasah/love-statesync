--- Reads bounded immutable message slices with sticky errors and canonical bit alignment.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local Varint = require("statesync.codec.Varint")
local Ieee754 = require("statesync.codec.Ieee754")
local Result = require("statesync.core.Result")
local Utf8 = require("statesync.core.Utf8")
local Integer64 = require("statesync.codec.Integer64")
local maximumStringBytes = Limits.bootstrap():get("codecStringBytes")
local maximumBlobBytes = Limits.bootstrap():get("codecBlobBytes")

--- @class SyncByteReader
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Cold input-reference capacity reservation.
--- @field private _maximumBytes integer Maximum whole retained input string.
--- @field private _input string Borrowed immutable input, empty when retired/uninitialized.
--- @field private _position integer Current unread byte, including partially consumed bits.
--- @field private _limit integer Last permitted byte of the current immutable slice.
--- @field private _bitsValue integer Unconsumed high bits shifted to the low end.
--- @field private _remainingBits integer Unconsumed bits in the current byte, zero when aligned.
--- @field private _error string? First sticky failure, cleared only by a successful reset.
--- @field private _disposed boolean Whether read admission is closed.
--- @field private _retiring boolean Whether cleanup is active.
--- @field private _retired boolean Whether all owned resources retired.
--- @field private _integer64Adapter SyncNativeInteger64|false Optional owned native-value workspace.
--- @field private _integer64Mode "number"|"cdata" Frozen value representation, including after retirement.
--- @field private _results table<string, SyncResult> Finite shared immutable parse outcomes.
local ByteReader = Class.define("SyncByteReader")

--- Constructs only finite code-only results, never per-message or peer-payload envelopes.
--- @return table<string, SyncResult> results Shared success/failure catalogue.
function ByteReader._createResults()
    local results = { success = Result.success() }
    for _, code in ipairs({
        "reader_uninitialized", "invalid_bytes", "reader_input_limit", "invalid_offset", "invalid_byte_length",
        "nonzero_padding", "truncated_input", "invalid_width", "invalid_varuint", "noncanonical_varuint",
        "non_finite_float", "negative_zero", "invalid_bit_width", "invalid_bit_limit", "trailing_input", "reader_closed",
        "invalid_string_limit", "string_too_long", "invalid_utf8", "invalid_blob_limit", "blob_too_long", "invalid_value",
        "integer_out_of_range", "invalid_integer_word", "invalid_integer_mode",
        "integer64_closed",
    }) do results[code] = Result.failure(code) end
    return results
end

ByteReader._results = ByteReader._createResults()

--- Initializes diagnostics and only an explicitly selected native integer representation.
--- @param reader SyncByteReader Cold reader.
--- @param options table Validated constructor declarations.
--- @param parent SyncLogger Validated logging parent.
--- @return nil
function ByteReader._initialize(reader, options, parent)
    reader.logger = LoggerFactory.derive(parent, "ByteReader")
    if options.integer64 == "cdata" then
        local native = require("statesync.codec.backend.NativeInteger64")
        local ok, adapter = pcall(native.new, native, { budget = options.budget, logger = reader.logger })
        if not ok then
            if Class.isInstance(adapter, native) then reader._integer64Adapter = adapter end
            error("reader_native_initialization_failed", 2)
        end
        reader._integer64Adapter = adapter
    end
end

--- Constructs a reusable input owner without sampling, decoding or retaining peer input.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options table Budget, maximumBytes, optional logger and integer64 ("number" by default).
--- @return SyncByteReader reader Uninitialized reserved reader.
function ByteReader:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_reader_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumBytes" or key == "logger" or key == "integer64", "invalid_reader_option")
    end
    assert(options.integer64 == nil or options.integer64 == "number" or options.integer64 == "cdata", "invalid_reader_integer64")
    assert(Class.isInstance(options.budget, Budget), "invalid_reader_budget")
    local maximum = options.maximumBytes
    assert(type(maximum) == "number" and maximum >= 1 and maximum % 1 == 0
        and maximum <= Limits.bootstrap():get("codecBufferBytes"), "invalid_reader_capacity")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local reader = setmetatable({
        _maximumBytes = maximum, _input = "", _position = 1, _limit = 0,
        _bitsValue = 0, _remainingBits = 0, _error = "reader_uninitialized", _disposed = false,
        _retiring = false, _retired = false, _integer64Adapter = false,
        _integer64Mode = options.integer64 or "number",
    }, self)
    assert(Class.isInstance(reader, ByteReader), "invalid_reader_class")
    local admission = options.budget:reserve({ items = 1, bytes = maximum })
    assert(admission.ok, "reader_capacity_unavailable")
    reader._reservation = admission.value
    local initialized = pcall(ByteReader._initialize, reader, options, parent)
    if not initialized then
        if not pcall(ByteReader.dispose, reader) then error(reader, 0) end
        error("reader_initialization_failed", 2)
    end
    return reader
end

--- Sets only the first parse failure without converting or retaining rejected values.
--- @param reason string Stable internal failure code.
--- @return nil
function ByteReader:_fail(reason)
    if self._error == nil then self._error = reason end
end

--- Replaces input with one validated slice; failed reset releases the previous reference.
--- @param bytes any Candidate bounded whole input string.
--- @param offset integer? First slice byte; defaults to one.
--- @param length integer? Slice bytes; defaults to the remainder of the string.
--- @return boolean accepted Whether the complete input/slice declaration was accepted.
--- @return string? reason Stable failure code on failure.
function ByteReader:reset(bytes, offset, length)
    if self._disposed then return false, "reader_closed" end
    self._input, self._position, self._limit = "", 1, 0
    self._bitsValue, self._remainingBits, self._error = 0, 0, nil
    if type(bytes) ~= "string" then self:_fail("invalid_bytes")
    elseif #bytes > self._maximumBytes then self:_fail("reader_input_limit")
    else
        if offset == nil then offset = 1 end
        if type(offset) ~= "number" or offset < 1 or offset > #bytes + 1 or offset % 1 ~= 0 then
            self:_fail("invalid_offset")
        else
            if length == nil then length = #bytes - offset + 1 end
            if type(length) ~= "number" or length < 0 or length > #bytes - offset + 1 or length % 1 ~= 0 then
                self:_fail("invalid_byte_length")
            else
                self._input, self._position, self._limit = bytes, offset, offset + length - 1
                return true
            end
        end
    end
    return false, self._error
end

--- Captures scalar cursor/cache state for a qualified compound field's failure rollback.
--- @return integer position Current unread byte.
--- @return integer bitsValue Cached unconsumed high bits.
--- @return integer remainingBits Cached unconsumed bit count.
function ByteReader:_saveCursor()
    return self._position, self._bitsValue, self._remainingBits
end

--- Restores only cursor/cache state after failure, never input, slice, lifetime or validity.
--- @param position integer Previously captured position in this unchanged input.
--- @param bitsValue integer Previously captured cached high bits.
--- @param remainingBits integer Previously captured unconsumed bit count.
--- @return nil
function ByteReader:_restoreFailedCursor(position, bitsValue, remainingBits)
    assert(self._error ~= nil, "reader_rollback_requires_failure")
    self._position, self._bitsValue, self._remainingBits = position, bitsValue, remainingBits
end

--- Checks alignment and slice space without publishing any cursor progress.
--- @param length integer Required validated byte count.
--- @return integer? position Aligned start, absent after a sticky failure.
function ByteReader:_start(length)
    if self._error then return end
    local position = self._position
    if self._remainingBits ~= 0 then
        if self._bitsValue ~= 0 then self:_fail("nonzero_padding"); return end
        position = position + 1
    end
    if length > self._limit - position + 1 then self:_fail("truncated_input"); return end
    return position
end

--- Publishes an already successful aligned read without callbacks or allocation.
--- @param position integer Next unread byte.
--- @return nil
function ByteReader:_commit(position)
    self._position, self._bitsValue, self._remainingBits = position, 0, 0
end

--- Reads an exact unsigned byte-aligned integer through 48 bits.
--- @param width integer Byte width from one through six.
--- @return integer? value Decoded integer, absent after failure.
function ByteReader:readUnsigned(width)
    if self._error then return end
    if not UnsignedLE._validWidth(width) then self:_fail("invalid_width"); return end
    local position = self:_start(width)
    if not position then return end
    local value, nextPosition = UnsignedLE.decode(self._input, position, width)
    self:_commit(nextPosition)
    return value
end

--- Reads a two's-complement byte-aligned integer through 48 bits.
--- @param width integer Byte width from one through six.
--- @return integer? value Decoded signed integer, absent after failure.
function ByteReader:readSigned(width)
    local value = self:readUnsigned(width)
    if value == nil then return end
    if value >= 2 ^ (width * 8 - 1) then return value - 256 ^ width end
    return value
end

--- Reads an eight-byte field through the construction-frozen integer representation.
--- @param signed boolean Whether to interpret the high bit as a two's-complement sign.
--- @param skip boolean? Whether to validate without materializing; defaults to false.
--- @return integer|ffi.cdata*|true|nil value Exact value or true after a validating skip.
function ByteReader:_integer64(signed, skip)
    local position = self:_start(8)
    if not position then return end
    if skip and self._integer64Adapter then
        self:_commit(position + 8)
        return true
    end
    local low = UnsignedLE.decode(self._input, position, 4)
    local high = UnsignedLE.decode(self._input, position + 4, 4)
    local value, reason
    if self._integer64Adapter then value, reason = self._integer64Adapter:join(low, high, signed)
    else value, reason = Integer64.join(low, high, signed) end
    if value == nil then self:_fail(reason); return end
    self:_commit(position + 8)
    if skip then return true end
    return value
end

--- Reads an unsigned eight-byte field in numeric mode or explicitly selected full uint64_t mode.
--- @return integer|ffi.cdata*|nil value Selected exact representation, absent after a sticky failure.
function ByteReader:readUnsigned64()
    return self:_integer64(false)
end

--- Reads a signed eight-byte field in numeric mode or explicitly selected full int64_t mode.
--- @return integer|ffi.cdata*|nil value Selected exact representation, absent after a sticky failure.
function ByteReader:readSigned64()
    return self:_integer64(true)
end

--- Skips one unsigned eight-byte field while preserving the selected mode's domain checks.
--- @return true? skipped True on success, absent after a sticky failure.
function ByteReader:skipUnsigned64()
    return self:_integer64(false, true)
end

--- Skips one signed eight-byte field without allocating a native scalar snapshot.
--- @return true? skipped True on success, absent after a sticky failure.
function ByteReader:skipSigned64()
    return self:_integer64(true, true)
end

--- Reads a canonical varuint without inspecting bytes beyond this message slice.
--- @return integer? value Decoded unsigned 32-bit integer, absent after failure.
function ByteReader:readVaruint()
    local position = self:_start(0)
    if not position then return end
    for index = position, math.min(self._limit, position + 4) do
        local byte = self._input:byte(index)
        if byte < 128 or index == position + 4 then
            local value, nextPosition, reason = Varint.decodeUnsigned(self._input, position)
            if value == nil then self:_fail(reason); return end
            self:_commit(nextPosition)
            return value
        end
    end
    self:_fail("truncated_input")
end

--- Reads a canonical zigzag signed 32-bit integer.
--- @return integer? value Decoded signed integer, absent after failure.
function ByteReader:readVarint()
    local value = self:readVaruint()
    if value == nil then return end
    if value % 2 == 1 then return -(value + 1) / 2 end
    return value / 2
end

--- Reads one finite canonical binary32 value inside the declared message slice.
--- @return number? value Decoded number, absent after failure.
function ByteReader:readFloat32()
    local position = self:_start(4)
    if not position then return end
    local value, nextPosition, reason = Ieee754.decode32(self._input, position)
    if value == nil then self:_fail(reason); return end
    self:_commit(nextPosition)
    return value
end

--- Reads one finite canonical binary64 value inside the declared message slice.
--- @return number? value Decoded number, absent after failure.
function ByteReader:readFloat64()
    local position = self:_start(8)
    if not position then return end
    local value, nextPosition, reason = Ieee754.decode64(self._input, position)
    if value == nil then self:_fail(reason); return end
    self:_commit(nextPosition)
    return value
end

--- Reads least-significant-first bits without crossing the declared message slice.
--- @param count integer Bit width from zero through 48.
--- @param maximum integer? Inclusive semantic maximum; defaults to the width's full range.
--- @return integer? value Exact unsigned bits, absent after failure.
function ByteReader:readBits(count, maximum)
    if self._error then return end
    if type(count) ~= "number" or count < 0 or count > 48 or count % 1 ~= 0 then
        self:_fail("invalid_bit_width"); return
    end
    if maximum ~= nil and (type(maximum) ~= "number" or maximum < 0
        or maximum >= 2 ^ count or maximum % 1 ~= 0) then
        self:_fail("invalid_bit_limit"); return
    end
    local available = (self._limit - self._position + 1) * 8
    if self._remainingBits ~= 0 then available = available - 8 + self._remainingBits end
    if count > available then self:_fail("truncated_input"); return end
    local value, multiplier = 0, 1
    local position, bitsValue, remainingBits = self._position, self._bitsValue, self._remainingBits
    while count > 0 do
        if remainingBits == 0 then
            bitsValue = self._input:byte(position)
            remainingBits = 8
        end
        local width = math.min(count, remainingBits)
        local radix = 2 ^ width
        value = value + bitsValue % radix * multiplier
        bitsValue = math.floor(bitsValue / radix)
        remainingBits, count = remainingBits - width, count - width
        multiplier = multiplier * radix
        if remainingBits == 0 then position = position + 1 end
    end
    if maximum ~= nil and value > maximum then self:_fail("invalid_value"); return end
    self._position, self._bitsValue, self._remainingBits = position, bitsValue, remainingBits
    return value
end

--- Reads one packed boolean without confusing false with parse failure.
--- @return boolean? value Decoded boolean, absent after failure.
function ByteReader:readBool()
    local value = self:readBits(1)
    if value == nil then return end
    return value == 1
end

--- Validates a complete raw field before copying, skipping or publishing cursor progress.
--- @param length integer Nonnegative field byte count.
--- @return integer? position Admitted aligned start, absent after a sticky failure.
function ByteReader:_raw(length)
    if self._error then return end
    if type(length) ~= "number" or length < 0 or length > self._maximumBytes or length % 1 ~= 0 then
        self:_fail("invalid_byte_length"); return
    end
    return self:_start(length)
end

--- Copies a bounded raw byte field only after its whole slice is admitted.
--- @param length integer Nonnegative field byte count.
--- @return string? bytes Allocating raw field snapshot, absent after failure.
function ByteReader:readBytes(length)
    local position = self:_raw(length)
    if not position then return end
    local bytes = self._input:sub(position, position + length - 1)
    self:_commit(position + length)
    return bytes
end

--- Skips one complete bounded raw field without allocating a substring or interpreting text.
--- @param length integer Nonnegative field byte count.
--- @return true? skipped True on success, absent after a sticky failure.
function ByteReader:skipBytes(length)
    local position = self:_raw(length)
    if not position then return end
    self:_commit(position + length)
    return true
end

--- Checks a complete length-prefixed field without copying or publishing its cursor.
--- @param width integer Length prefix width, one, two or four bytes.
--- @param maximumBytes integer Field byte ceiling, including zero for empty-only content.
--- @param text boolean Whether the field requires UTF-8 validation.
--- @return integer? position Content start, absent after failure.
--- @return integer? length Validated content bytes, absent after failure.
function ByteReader:_prefixed(width, maximumBytes, text)
    if self._error then return end
    if width ~= 1 and width ~= 2 and width ~= 4 then self:_fail("invalid_width"); return end
    local ceiling = text and maximumStringBytes or maximumBlobBytes
    if type(maximumBytes) ~= "number" or maximumBytes < 0 or maximumBytes % 1 ~= 0
        or maximumBytes > ceiling or maximumBytes >= 256 ^ width then
        self:_fail(text and "invalid_string_limit" or "invalid_blob_limit"); return
    end
    local position = self:_start(width)
    if not position then return end
    local length = UnsignedLE.decode(self._input, position, width)
    position = position + width
    if length > maximumBytes then self:_fail(text and "string_too_long" or "blob_too_long"); return end
    if length > self._limit - position + 1 then self:_fail("truncated_input"); return end
    if text then
        local valid, reason = Utf8.validateSlice(self._input, position, length, maximumBytes)
        if not valid then self:_fail(reason); return end
    end
    return position, length
end

--- Copies length-prefixed UTF-8 only after validating its whole field and enclosing slice.
--- @param width integer Length prefix width, one, two or four bytes.
--- @param maximumBytes integer Maximum text bytes, at most 65535 and the prefix maximum.
--- @return string? text Allocating validated field value, absent after failure.
function ByteReader:readString(width, maximumBytes)
    local position, length = self:_prefixed(width, maximumBytes, true)
    if not position then return end
    local text = self._input:sub(position, position + length - 1)
    self:_commit(position + length)
    return text
end

--- Skips text with exactly the same bounds and UTF-8 validation as a materializing read.
--- @param width integer Length prefix width, one, two or four bytes.
--- @param maximumBytes integer Maximum text bytes, at most 65535 and the prefix maximum.
--- @return true? skipped True on success, absent after a sticky failure.
function ByteReader:skipString(width, maximumBytes)
    local position, length = self:_prefixed(width, maximumBytes, true)
    if not position then return end
    self:_commit(position + length)
    return true
end

--- Copies a complete bounded length-prefixed binary field without interpreting UTF-8.
--- @param width integer Length prefix width, one, two or four bytes.
--- @param maximumBytes integer Maximum binary bytes, at most 262144 and the prefix maximum.
--- @return string? bytes Allocating binary snapshot, absent after failure.
function ByteReader:readBlob(width, maximumBytes)
    local position, length = self:_prefixed(width, maximumBytes, false)
    if not position then return end
    local bytes = self._input:sub(position, position + length - 1)
    self:_commit(position + length)
    return bytes
end

--- Skips a binary field with the same length/slice validation and no substring allocation.
--- @param width integer Length prefix width, one, two or four bytes.
--- @param maximumBytes integer Maximum binary bytes, at most 262144 and the prefix maximum.
--- @return true? skipped True on success, absent after a sticky failure.
function ByteReader:skipBlob(width, maximumBytes)
    local position, length = self:_prefixed(width, maximumBytes, false)
    if not position then return end
    self:_commit(position + length)
    return true
end

--- Rejects a semantic value using one finite code without changing cursor or bit state.
--- @return nil
function ByteReader:reject()
    self:_fail("invalid_value")
end

--- Validates padding and exact end-of-message consumption without ignoring trailing bytes.
--- @return SyncResult result Shared immutable success or first sticky failure.
function ByteReader:finish()
    local position = self:_start(0)
    if not position then return assert(ByteReader._results[self._error], "reader_failure_invariant") end
    if position ~= self._limit + 1 then
        self:_fail("trailing_input")
        return ByteReader._results.trailing_input
    end
    self:_commit(position)
    return ByteReader._results.success
end

--- Reads error status without making progress or clearing it.
--- @return boolean valid Whether the initialized reader has no sticky error.
function ByteReader:ok()
    return self._error == nil
end

--- Reads the construction-frozen integer representation without touching native storage.
--- @return "number"|"cdata" mode Frozen host value mode.
function ByteReader:getInteger64Mode()
    return self._integer64Mode
end

--- Reads the first sticky parse failure without inspecting more input.
--- @return string? reason First failure, absent while valid.
function ByteReader:getError()
    return self._error
end

--- Reads the absolute current byte position, including partially consumed bits.
--- @return integer position Current unread byte.
function ByteReader:getPosition()
    return self._position
end

--- Reads consumed low bits within the current byte without progress.
--- @return integer offset Consumed low bits, or zero when byte-aligned.
function ByteReader:getBitOffset()
    if self._remainingBits == 0 then return 0 end
    return 8 - self._remainingBits
end

--- Retires nested native storage, diagnostics and reader accounting in retryable order.
--- @return nil
function ByteReader:_retire()
    if self._integer64Adapter then self._integer64Adapter:dispose() end
    self._integer64Adapter = false
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "reader_reservation_release_failed")
        self._reservation = nil
    end
    self._retired = true
end

--- Fences input and retries cleanup without closing borrowed owners.
--- @return nil
function ByteReader:dispose()
    if self._retiring then error("reader_in_use", 2) end
    if self._retired then return end
    self._input, self._position, self._limit = "", 1, 0
    self._bitsValue, self._remainingBits, self._error, self._disposed, self._retiring =
        0, 0, "reader_closed", true, true
    local ok = pcall(ByteReader._retire, self)
    self._retiring = false
    if not ok then error("reader_disposal_failed", 2) end
end

return ByteReader
