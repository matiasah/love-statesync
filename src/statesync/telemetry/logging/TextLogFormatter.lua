--- Encodes uniform escaped human-readable diagnostic lines without clocks, color or output ownership.

local Class = require("statesync.core.Class")
local Formatter = require("statesync.telemetry.logging.LogFormatter")
local Encoding = require("statesync.telemetry.logging.LogEncoding")
local Logging = require("statesync.telemetry.logging.Logging")
local Time = require("statesync.telemetry.logging.LogTime")

--- @class SyncTextLogFormatter:SyncLogFormatter
--- @field private _levels table<string, string> Fixed locale-independent ASCII severity labels.
local Text = Class.define("SyncTextLogFormatter", Formatter)
Text._levels = { debug = "DEBUG", info = "INFO", warn = "WARN", error = "ERROR" }

--- Constructs the stateless built-in without selecting or freezing library configuration.
--- @param _self SyncTextLogFormatter Class receiver, ignored by the leaf constructor.
--- @param options? nil Unsupported per-object configuration; defaults to nil.
--- @return SyncTextLogFormatter formatter Immutable human-readable provider.
function Text.new(_self, options)
    return Formatter._builtin(Text, options)
end

--- Returns independent metadata for the default library representation.
--- @param _self SyncTextLogFormatter Stateless receiver, ignored.
--- @return SyncLogFormatterDescriptor descriptor Canonical default-text metadata.
function Text.describe(_self)
    return Logging._describeBuiltin("text")
end

--- Appends one escaped human line without finalizing, resetting or publishing output.
--- @param _self SyncTextLogFormatter Stateless receiver, ignored.
--- @param record SyncLogRecord Captured canonical record.
--- @param writer SyncByteBuilder Borrowed bounded output.
--- @return SyncResult result Complete formatting, not queue admission or delivery.
function Text.format(_self, record, writer)
    local valid, failure = Encoding.check(record, writer)
    if not valid then return failure end
    return Encoding.result(writer, Text._write(record, writer))
end

--- Writes time, fixed severity, scope, escaped message and sorted typed correlation/context/fields.
--- @param record SyncLogRecord Checked immutable record.
--- @param writer SyncByteBuilder Checked open byte-aligned output.
--- @return boolean accepted Whether the complete framed line was appended.
function Text._write(record, writer)
    local time = Time.display(record)
    if not time then writer:reject(); return false end
    if not (writer:writeBytes(time) and writer:writeBytes(" ") and writer:writeBytes(Text._levels[record.level])
        and writer:writeBytes(" ") and writer:writeBytes(record.component) and writer:writeBytes(" ")
        and writer:writeBytes(record.name) and writer:writeBytes(" - ")
        and Encoding.text(writer, record.message)) then return false end
    if record.traceId ~= nil and not (writer:writeBytes(" trace_id=")
        and writer:writeBytes(record.traceId)) then return false end
    if record.spanId ~= nil and not (writer:writeBytes(" span_id=")
        and writer:writeBytes(record.spanId)) then return false end
    if record.traceFlags ~= nil and not (writer:writeBytes(" trace_flags=")
        and Encoding.scalar(writer, record.traceFlags)) then return false end
    return Encoding.fields(writer, record) and writer:writeBytes("\n")
end

return Text
