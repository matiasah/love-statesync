--- Encodes the typed deterministic logfmt.v1 profile without I/O or per-object presentation settings.

local Class = require("statesync.core.Class")
local Formatter = require("statesync.telemetry.logging.LogFormatter")
local Encoding = require("statesync.telemetry.logging.LogEncoding")
local Logging = require("statesync.telemetry.logging.Logging")

--- @class SyncLogfmtLogFormatter:SyncLogFormatter
local Logfmt = Class.define("SyncLogfmtLogFormatter", Formatter)

--- Constructs a stateless provider without configuring or freezing the library.
--- @param _self SyncLogfmtLogFormatter Class receiver, ignored by the leaf constructor.
--- @param options? nil Unsupported per-object configuration; defaults to nil.
--- @return SyncLogfmtLogFormatter formatter Immutable logfmt provider.
function Logfmt.new(_self, options)
    return Formatter._builtin(Logfmt, options)
end

--- Returns independent metadata for the version-one logfmt representation.
--- @param _self SyncLogfmtLogFormatter Stateless receiver, ignored.
--- @return SyncLogFormatterDescriptor descriptor Canonical logfmt metadata.
function Logfmt.describe(_self)
    return Logging._describeBuiltin("logfmt")
end

--- Appends one complete typed token line without resetting, finalizing or publishing output.
--- @param _self SyncLogfmtLogFormatter Stateless receiver, ignored.
--- @param record SyncLogRecord Captured canonical record.
--- @param writer SyncByteBuilder Borrowed bounded output.
--- @return SyncResult result Complete formatting, not admission or sink delivery.
function Logfmt.format(_self, record, writer)
    local valid, failure = Encoding.check(record, writer)
    if not valid then return failure end
    return Encoding.result(writer, Logfmt._write(record, writer))
end

--- Writes stable canonical metadata then sorted namespace-separated scalar tokens.
--- @param record SyncLogRecord Checked immutable record.
--- @param writer SyncByteBuilder Checked byte-aligned output.
--- @return boolean accepted Whether the entire LF-terminated record was appended.
function Logfmt._write(record, writer)
    if not (writer:writeBytes("schemaVersion=1 streamId=") and Encoding.string(writer, record.streamId)
        and writer:writeBytes(" sequence=") and Encoding.scalar(writer, record.sequence)
        and writer:writeBytes(" level=") and Encoding.string(writer, record.level)
        and writer:writeBytes(" component=") and Encoding.string(writer, record.component)
        and writer:writeBytes(" name=") and Encoding.string(writer, record.name)
        and writer:writeBytes(" message=") and Encoding.string(writer, record.message)
        and writer:writeBytes(" monotonicSeconds=") and Encoding.scalar(writer, record.monotonicSeconds)) then
        return false
    end
    if record.timestampUnixNano ~= nil and not (writer:writeBytes(" timestampUnixNano=")
        and Encoding.string(writer, record.timestampUnixNano)) then return false end
    if record.traceId ~= nil and not (writer:writeBytes(" traceId=")
        and Encoding.string(writer, record.traceId)) then return false end
    if record.spanId ~= nil and not (writer:writeBytes(" spanId=")
        and Encoding.string(writer, record.spanId)) then return false end
    if record.traceFlags ~= nil and not (writer:writeBytes(" traceFlags=")
        and Encoding.scalar(writer, record.traceFlags)) then return false end
    return Encoding.fields(writer, record) and writer:writeBytes("\n")
end

return Logfmt
