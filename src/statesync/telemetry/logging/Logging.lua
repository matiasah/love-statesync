--- Selects one immutable library-wide logging representation profile per loaded Lua-state copy.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local ByteBuilder = require("statesync.core.ByteBuilder")
local LogFormatter = require("statesync.telemetry.logging.LogFormatter")
local LogRecordBatch = require("statesync.telemetry.logging.LogRecordBatch")
local maximumNameBytes = Limits.bootstrap():get("logNameBytes")

--- @class SyncLogFormatInfo
--- @field name string Captured representation name.
--- @field version integer Captured representation version.
--- @field contentType string Captured printable ASCII media-type label.
--- @field framing "line"|"record" Complete line or record-buffer framing.
--- @field explicit boolean Whether the game supplied a non-nil format selection.
--- @field frozen boolean Whether configuration has been irreversibly locked.

--- @class SyncLibraryLogProfile
--- @field info SyncLogFormatInfo Immutable captured metadata.
--- @field formatter SyncLogFormatter? Borrowed custom provider; nil for built-in selections.

--- @class SyncLogBatchWriterMethods
--- @field check fun(self: SyncByteBuilder, length: integer):boolean,string? Captured capacity check.
--- @field offset fun(self: SyncByteBuilder):integer Captured alignment check.
--- @field reject fun(self: SyncByteBuilder):false,string Captured sticky rejection.

--- @class SyncLogging
--- @field private _current SyncLibraryLogProfile Current library-copy profile.
--- @field private _configuring boolean Whether a custom declaration is being validated.
--- @field private _formatting boolean Whether a batch formatting call is active.
--- @field private _builtins table<string, string> Fixed built-in names mapped to their content types.
--- @field private _formatterModules table<string, string> Fixed built-in names mapped to their modules.
local Logging = Class.define("SyncLogging")
Logging._configuring = false
Logging._formatting = false
Logging._builtins = {
    text = "text/plain; charset=utf-8",
    jsonl = "application/x-ndjson",
    logfmt = "text/plain; charset=utf-8",
}
Logging._formatterModules = {
    text = "statesync.telemetry.logging.TextLogFormatter",
    jsonl = "statesync.telemetry.logging.JsonLinesLogFormatter",
    logfmt = "statesync.telemetry.logging.LogfmtLogFormatter",
}

--- Rejects ordinary mutation of captured public metadata.
--- @param _self SyncLogFormatInfo Target snapshot, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Logging._immutable(_self, _key, _value)
    error("logging_profile_is_immutable", 2)
end

--- Captures metadata without retaining a caller-owned descriptor.
--- @param descriptor SyncLogFormatterDescriptor Previously validated representation metadata.
--- @param explicit boolean Whether selection was explicit.
--- @param frozen boolean Whether configuration is locked.
--- @return SyncLogFormatInfo info Immutable independent snapshot.
function Logging._snapshot(descriptor, explicit, frozen)
    local state = {
        name = descriptor.name, version = descriptor.version, contentType = descriptor.contentType,
        framing = descriptor.framing, explicit = explicit, frozen = frozen,
    }
    return setmetatable({}, { __index = state, __newindex = Logging._immutable, __metatable = false })
end

--- Copies the built-in representation declaration without selecting or freezing a profile.
--- @param name string Supported built-in name.
--- @return SyncLogFormatterDescriptor descriptor Independent canonical metadata.
function Logging._describeBuiltin(name)
    assert(type(name) == "string" and Logging._builtins[name], "unsupported_logging_format")
    return { name = name, version = 1, contentType = Logging._builtins[name], framing = "line" }
end

--- Validates and copies one selection without publishing partial configuration.
--- @param options table Plain configuration containing only an optional format.
--- @return SyncLibraryLogProfile profile Independently captured proposed profile.
function Logging._capture(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_logging_configuration")
    for key in next, options do assert(key == "format", "invalid_logging_configuration") end
    local selected, formatter = options.format
    local explicit = selected ~= nil
    if selected == nil then selected = "text" end
    local descriptor
    if type(selected) == "string" then
        descriptor = Logging._describeBuiltin(selected)
    else
        formatter = LogFormatter.validate(selected)
        descriptor = formatter:describe()
        assert(type(descriptor) == "table" and getmetatable(descriptor) == nil, "invalid_log_formatter_descriptor")
        for key in next, descriptor do
            assert(key == "name" or key == "version" or key == "contentType" or key == "framing",
                "invalid_log_formatter_descriptor")
        end
        assert(type(descriptor.name) == "string" and #descriptor.name <= maximumNameBytes
            and descriptor.name:match("^[A-Za-z][A-Za-z0-9_.-]*$"), "invalid_log_formatter_name")
        assert(not Logging._builtins[descriptor.name], "reserved_log_formatter_name")
        assert(type(descriptor.version) == "number" and descriptor.version >= 1
            and descriptor.version <= 65535 and descriptor.version % 1 == 0, "invalid_log_formatter_version")
        assert(type(descriptor.contentType) == "string" and #descriptor.contentType >= 1
            and #descriptor.contentType <= 128 and not descriptor.contentType:find("[^\032-\126]"),
            "invalid_log_formatter_content_type")
        assert(descriptor.framing == "line" or descriptor.framing == "record", "invalid_log_formatter_framing")
    end
    return { info = Logging._snapshot(descriptor, explicit, false), formatter = formatter }
end

--- Rejects per-object instances of library-copy configuration.
--- @param _self SyncLogging Class receiver, ignored.
--- @return SyncLogging logging Never returned.
function Logging.new(_self)
    error("logging_is_library_configuration", 2)
end

--- Replaces the pre-freeze profile transactionally; empty options restore the default.
--- @param options table Plain optional format selection; omission of format selects default text.
--- @return SyncLogFormatInfo info Captured selection, without enabling output.
function Logging:configure(options)
    assert(self == Logging, "invalid_logging_receiver")
    assert(not Logging._configuring, "logging_configuration_in_use")
    assert(not Logging._formatting, "logging_format_in_use")
    assert(not Logging._current.info.frozen, "logging_configuration_locked")
    Logging._configuring = true
    local ok, profile = pcall(Logging._capture, options)
    Logging._configuring = false
    if not ok then error(profile, 0) end
    Logging._current = profile
    return profile.info
end

--- Reads an immutable snapshot without freezing configuration or allocating a new value.
--- @return SyncLogFormatInfo info Current default or explicit representation metadata.
function Logging:formatInfo()
    assert(self == Logging, "invalid_logging_receiver")
    return Logging._current.info
end

--- Locks the selected profile for future Telemetry construction without executing a formatter.
--- @return SyncLogFormatInfo info Frozen captured representation contract.
--- @return SyncLogFormatter? formatter Borrowed custom provider, absent for built-in selections.
function Logging:_freeze()
    assert(self == Logging, "invalid_logging_receiver")
    assert(not Logging._configuring, "logging_configuration_in_use")
    local profile = Logging._current
    if not profile.info.frozen then
        profile = { info = Logging._snapshot(profile.info, profile.info.explicit, true), formatter = profile.formatter }
        Logging._current = profile
    end
    return profile.info, profile.formatter
end

--- Formats a validated batch using the already captured library-wide provider.
--- @param batch SyncLogRecordBatch Immutable canonical records.
--- @param writer SyncByteBuilder Caller-owned checked bounded writer.
--- @param methods SyncLogBatchWriterMethods Captured class-owned writer operations.
--- @param info SyncLogFormatInfo Frozen representation metadata.
--- @param formatter SyncLogFormatter? Borrowed custom provider, absent for built-ins.
--- @return integer? failedIndex First failed record, absent after complete formatting.
--- @return string? reason Stable failure code, absent after complete formatting.
function Logging._formatBatch(batch, writer, methods, info, formatter)
    if not formatter then
        local class = require(Logging._formatterModules[info.name])
        formatter = class:new()
    end
    LogFormatter.validate(formatter)
    for index = 1, batch:getCount() do
        local called, outcome = pcall(formatter.format, formatter, batch:getRecord(index), writer)
        if not called then return index, "formatter_exception" end
        if not Class.isInstance(outcome, Result) or (outcome.ok ~= true and outcome.ok ~= false) then
            return index, "invalid_formatter_result"
        end
        if not outcome.ok then
            local reason = outcome.error
            if type(reason) ~= "string" or #reason > 64 or not reason:match("^[a-z][a-z0-9_]*$") then
                reason = "invalid_formatter_result"
            end
            return index, reason
        end
        if methods.offset(writer) ~= 0 then return index, "log_writer_unaligned" end
        local ready, reason = methods.check(writer, 0)
        if not ready then
            if type(reason) ~= "string" or #reason > 64 or not reason:match("^[a-z][a-z0-9_]*$") then
                reason = "log_writer_unavailable"
            end
            return index, reason
        end
    end
end

--- Appends a complete immutable batch using the single library-wide selected representation.
--- Failures after formatting starts poison the writer; this does not finalize or deliver bytes.
--- @param batch SyncLogRecordBatch Immutable ordered canonical records.
--- @param writer SyncByteBuilder Borrowed byte-aligned builder, never reset or finalized here.
--- @return SyncResult result Frozen format metadata or explicit failure and optional record index.
function Logging:formatBatch(batch, writer)
    assert(self == Logging, "invalid_logging_receiver")
    if Logging._formatting or Logging._configuring then return Result.failure("logging_format_in_use") end
    if not Class.isInstance(batch, LogRecordBatch) then return Result.failure("invalid_log_record_batch") end
    if not pcall(ByteBuilder.validate, writer) then return Result.failure("invalid_log_writer") end
    local writerClass = getmetatable(writer)
    local methods = {
        check = Class._lookup(writerClass, "checkCapacity"),
        offset = Class._lookup(writerClass, "getBitOffset"),
        reject = Class._lookup(writerClass, "reject"),
    }
    Logging._formatting = true
    local counted, count = pcall(LogRecordBatch.getCount, batch)
    if not counted or type(count) ~= "number" or count < 1
        or count > Limits.bootstrap():get("logBatchRecords") or count % 1 ~= 0 then
        Logging._formatting = false
        return Result.failure("invalid_log_record_batch")
    end
    if Logging._current.info.framing == "record" and count ~= 1 then
        Logging._formatting = false
        return Result.failure("log_batch_framing_unsupported")
    end
    local checked, ready = pcall(methods.check, writer, 0)
    if not checked or ready ~= true then
        Logging._formatting = false
        return Result.failure("log_writer_unavailable")
    end
    local aligned, offset = pcall(methods.offset, writer)
    if not aligned or offset ~= 0 then
        Logging._formatting = false
        return Result.failure("log_writer_unaligned")
    end
    local info, formatter = Logging:_freeze()
    local called, index, failure = pcall(Logging._formatBatch, batch, writer, methods, info, formatter)
    if not called then index, failure = nil, "formatter_exception" end
    if index or failure then
        local rejected, accepted = pcall(methods.reject, writer)
        Logging._formatting = false
        if not rejected or accepted ~= false then return Result.failure("log_batch_writer_rejection_failed") end
        return Result.failure("log_batch_format_failed", { index = index, reason = failure })
    end
    Logging._formatting = false
    return Result.success(info)
end

Logging._current = Logging._capture({})

return Logging
