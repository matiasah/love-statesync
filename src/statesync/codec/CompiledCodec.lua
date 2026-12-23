--- Owns one bounded qualified message plan, scoped logger and explicit admission lifetime.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local Format = require("statesync.codec.Format")
local Result = require("statesync.core.Result")
local LoggerFactory = require("statesync.core.LoggerFactory")
local FormatCodec = require("statesync.codec.FormatCodec")
local ByteReader = require("statesync.codec.ByteReader")
local ByteWriter = require("statesync.codec.ByteWriter")
local FlagsType = require("statesync.codec.FlagsType")
local OptionalType = require("statesync.codec.OptionalType")
local ArrayType = require("statesync.codec.ArrayType")
local StructType = require("statesync.codec.StructType")
local WireType = require("statesync.codec.WireType")
local Field = require("statesync.codec.plan.Field")
local maximumBytes = Limits.bootstrap():get("codecBufferBytes")

--- @class SyncCompiledCodec:SyncFormatCodec
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _format SyncFormat? Borrowed immutable declaration; released on retirement.
--- @field private _first SyncCodecField? Owned immutable plan head; absent for empty/retired plans.
--- @field private _signature string Copied layout identity.
--- @field private _minimumBytes integer Whole-format lower byte bound.
--- @field private _maximumBytes integer Whole-format upper byte bound, not a storage grant.
--- @field private _integer64Requirement "number"|"cdata"|nil Required representation when typed64 is present.
--- @field private _containsFlagTypes boolean Whether any immutable field contains a flags declaration.
--- @field private _reservation SyncReservation? Owned logical plan-slot admission.
--- @field private _disposed boolean Whether encoding/decoding admission has closed.
--- @field private _retiring boolean Whether a retirement callback is active.
--- @field private _done SyncResult Shared retirement success.
--- @field private _busy SyncResult Shared reentrant retirement rejection.
--- @field private _retireFailed SyncResult Shared retryable cleanup failure.
local CompiledCodec = Class.define("SyncCompiledCodec", FormatCodec)
CompiledCodec._done = Result.success()
CompiledCodec._busy = Result.failure("codec_in_use")
CompiledCodec._retireFailed = Result.failure("codec_dispose_failed")

--- Checks whether a qualified type contains named flags at any recursive depth.
--- @param _self SyncCompiledCodec Stateless receiver, ignored.
--- @param wireType SyncWireType Immutable qualified type declaration.
--- @return boolean contains Whether the type or one of its children is a flags type.
function CompiledCodec._containsFlags(_self, wireType)
    if Class.isInstance(wireType, FlagsType) then return true end
    if WireType.isNamed(wireType)
        or Class.isInstance(wireType, OptionalType) or Class.isInstance(wireType, ArrayType) then
        return CompiledCodec._containsFlags(CompiledCodec, wireType._inner)
    end
    if Class.isInstance(wireType, StructType) then
        for index = 1, wireType._format:getFieldCount() do
            local _, inner = wireType._format:getField(index)
            if CompiledCodec._containsFlags(CompiledCodec, inner) then return true end
        end
    end
    return false
end

--- Captures mutable composite input and converts named flag maps before output starts.
--- @param _self SyncCompiledCodec Stateless receiver, ignored.
--- @param wireType SyncWireType Immutable qualified type declaration.
--- @param value any Candidate field value, including nil for optional children.
--- @return any? captured Private snapshot or converted numeric flag mask.
--- @return string? reason Stable validation failure; nil also represents valid optional absence.
function CompiledCodec._snapshotFlags(_self, wireType, value)
    if Class.isInstance(wireType, FlagsType) then
        if type(value) ~= "table" then return value end
        return wireType:_tableMask(value)
    end
    if Class.isInstance(wireType, OptionalType) then
        if value == nil then return nil end
        return CompiledCodec._snapshotFlags(CompiledCodec, wireType._inner, value)
    end
    if WireType.isNamed(wireType) then
        return CompiledCodec._snapshotFlags(CompiledCodec, wireType._inner, value)
    end
    if Class.isInstance(wireType, ArrayType) then
        local count, reason = wireType:_count(value)
        if count == nil then return nil, reason end
        local captured = { n = count }
        for index = 1, count do
            local item, itemReason = CompiledCodec._snapshotFlags(
                CompiledCodec, wireType._inner, rawget(value, index))
            if item == nil and itemReason ~= nil then return nil, itemReason end
            captured[index] = item
        end
        return captured
    end
    if Class.isInstance(wireType, StructType) then
        local valid, reason = wireType:_shape(value)
        if not valid then return nil, reason end
        local captured = {}
        for index = 1, wireType._format:getFieldCount() do
            local name, inner = wireType._format:getField(index)
            local item, itemReason = CompiledCodec._snapshotFlags(
                CompiledCodec, inner, rawget(value, name))
            if item == nil and itemReason ~= nil then return nil, itemReason end
            if item ~= nil then captured[name] = item end
        end
        return captured
    end
    return value
end

--- Builds all private metadata before deriving the sole external owned resource.
--- @param _self SyncCompiledCodec Class receiver, ignored by this concrete factory.
--- @param format SyncFormat Previously qualified immutable field declaration.
--- @param reservation SyncReservation Pre-admitted plan slots, transferred only on success.
--- @param parent SyncLogger Compiler diagnostic parent; its lifetime is independent.
--- @param cachedPlan table? Compiler-owned immutable plan entry; absent on a cache miss.
--- @return SyncCompiledCodec codec Caller-owned compiled plan.
function CompiledCodec.new(_self, format, reservation, parent, cachedPlan)
    local first
    local containsFlagTypes = false
    for index = 1, format:getFieldCount() do
        local _, wireType = format:getField(index)
        if CompiledCodec._containsFlags(CompiledCodec, wireType) then
            containsFlagTypes = true
            break
        end
    end
    if cachedPlan then
        first = cachedPlan.first
    else
        for index = format:getFieldCount(), 1, -1 do
            local _, wireType = format:getField(index)
            first = Field:new(wireType, first)
        end
    end
    local minimum, maximum = format:getSizeBounds()
    local codec = setmetatable({
        _format = format, _first = first, _reservation = reservation,
        _signature = format:getSignature(), _minimumBytes = minimum, _maximumBytes = maximum,
        _integer64Requirement = format:getInteger64Requirement(), _disposed = false, _retiring = false,
        _containsFlagTypes = containsFlagTypes,
    }, CompiledCodec)
    FormatCodec.validateRole(codec)
    codec.logger = LoggerFactory.derive(parent, "FormatCodec")
    return codec
end

--- Measures validated domains, exact arity and the whole-message ceiling without output.
--- @param ... any Exact positional values.
--- @return integer? bytes Encoded bytes; absent on failure.
--- @return integer? fieldIndex Invalid position; zero denotes a whole-message failure.
--- @return string? reason Stable validation failure.
function CompiledCodec:_measure(...)
    if self._disposed then return nil, 0, "codec_closed" end
    local bytes, index, reason = self._format:measureValues(...)
    if bytes == nil then return nil, index, reason end
    if bytes > maximumBytes then return nil, 0, "codec_message_limit" end
    return bytes
end

--- Validates exact positional values before a send is queued.
--- @param ... any Exact positional values.
--- @return boolean valid Whether values fit the plan and whole-message ceiling.
--- @return integer? fieldIndex Invalid position; zero denotes a whole-message failure.
--- @return string? reason Stable validation failure.
function CompiledCodec:validate(...)
    local bytes, index, reason = self:_measure(...)
    if bytes == nil then return false, index, reason end
    return true
end

--- Preflights and writes fixed-result positional values, completing alignment in the dispatch frame.
--- @param writer SyncByteWriter Current concrete bounded builder.
--- @param ... any Exact positional values.
--- @return boolean accepted Whether the complete instance was written and byte-aligned.
--- @return string? reason Stable domain, lifetime, representation or writer failure.
function CompiledCodec:write(writer, ...)
    assert(Class.isInstance(writer, ByteWriter), "invalid_codec_writer")
    if not writer:ok() then return false, writer:getError() end
    if self._disposed then writer:reject(); return false, "codec_closed" end
    local format, bits = self._format, 0
    local count = format:getFieldCount()
    if select("#", ...) ~= count then writer:reject(); return false, "invalid_value_count" end
    local capturedValues
    for index = 1, count do
        local wireType = format._types[index]
        local value = (select(index, ...))
        if self._containsFlagTypes and type(value) == "table"
            and CompiledCodec._containsFlags(CompiledCodec, wireType) then
            local captured, captureReason = CompiledCodec._snapshotFlags(CompiledCodec, wireType, value)
            if captured == nil then writer:reject(); return false, captureReason end
            capturedValues = capturedValues or {}
            capturedValues[index] = captured
            value = captured
        end
        bits = Format._appendBits(bits, 0, format._alignments[index])
        local amount, reason = format._measures[index](wireType, value, bits % 8)
        if amount == nil then writer:reject(); return false, reason end
        bits = Format._appendBits(bits, amount, false)
    end
    local bytes = math.ceil(bits / 8)
    if bytes > maximumBytes then writer:reject(); return false, "codec_message_limit" end
    if self._integer64Requirement and writer:getInteger64Mode() ~= self._integer64Requirement then
        writer:reject()
        return false, "codec_integer64_mode"
    end
    if not writer:checkCapacity(bytes) then return false, writer:getError() end
    if not writer:writeBytes("") then return false, writer:getError() end
    local field, index = self._first, 1
    while field do
        local value = capturedValues and capturedValues[index]
        if value == nil then value = (select(index, ...)) end
        if not field._write(field._type, writer, value) then return false, writer:getError() end
        field, index = field._next, index + 1
    end
    if not writer:writeBytes("") then return false, writer:getError() end
    return true
end

--- Starts one self-delimiting instance without widening the caller's enclosing slice.
--- @param reader SyncByteReader Current bounded reader.
--- @return boolean ready Whether field dispatch may proceed.
function CompiledCodec:_beginRead(reader)
    assert(Class.isInstance(reader, ByteReader), "invalid_codec_reader")
    if not reader:ok() then return false end
    if self._disposed or (self._integer64Requirement
        and reader:getInteger64Mode() ~= self._integer64Requirement) then
        reader:reject()
        return false
    end
    return reader:skipBytes(0) == true
end

--- Withholds all decoded fields until the instance's terminal padding has passed.
--- @param _self SyncCompiledCodec Stateless receiver, ignored.
--- @param reader SyncByteReader Current bounded reader.
--- @param ... any Tentatively decoded positional values.
--- @return any ... Exact values only after the entire message passes.
function CompiledCodec._finishRead(_self, reader, ...)
    if reader:skipBytes(0) ~= true then return end
    return ...
end

--- Decodes one self-delimiting instance and never publishes a partially valid tuple.
--- @param reader SyncByteReader Current bounded enclosing slice.
--- @return any ... Positional fields; zero values on failure or valid empty format.
function CompiledCodec:read(reader)
    if not self:_beginRead(reader) then return end
    if not self._first then return self:_finishRead(reader) end
    return self:_finishRead(reader, self._first:read(reader))
end

--- Skips one self-delimiting instance with equivalent domain and terminal-padding checks.
--- @param reader SyncByteReader Current bounded enclosing slice.
--- @return boolean skipped Whether the entire instance was valid.
function CompiledCodec:skip(reader)
    if not self:_beginRead(reader) then return false end
    if self._first and not self._first:skip(reader) then return false end
    return reader:skipBytes(0) == true
end

--- Reads stable metadata after compilation or retirement.
--- @return string signature Canonical format descriptor, not a negotiated profile.
function CompiledCodec:getSignature()
    return self._signature
end

--- Reads intrinsic whole-format bounds, not owner capacity or a memory reservation.
--- @return integer minimumBytes Minimum encoded bytes.
--- @return integer maximumBytes Maximum encoded bytes.
function CompiledCodec:getSizeBounds()
    return self._minimumBytes, self._maximumBytes
end

--- Retires the diagnostic handle before releasing metadata accounting and references.
--- @return nil
function CompiledCodec:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    assert(self._reservation:release().ok, "codec_reservation_release_failed")
    self._reservation, self._first, self._format = nil, nil, nil
end

--- Closes all operations; failed logger cleanup keeps admission quarantined for retry.
--- @return SyncResult result Shared success, in-use rejection or explicit cleanup failure.
function CompiledCodec:dispose()
    if self._retiring then return CompiledCodec._busy end
    if self._reservation == nil then return CompiledCodec._done end
    self._disposed, self._retiring = true, true
    local retired = pcall(CompiledCodec._retire, self)
    self._retiring = false
    if not retired then return CompiledCodec._retireFailed end
    return CompiledCodec._done
end

return CompiledCodec
