--- Encodes canonical diagnostic records as deterministic bounded UTF-8 JSON Lines without I/O.

local Class = require("statesync.core.Class")
local Formatter = require("statesync.telemetry.logging.LogFormatter")
local Encoding = require("statesync.telemetry.logging.LogEncoding")
local Logging = require("statesync.telemetry.logging.Logging")

--- @class SyncJsonLinesLogFormatter:SyncLogFormatter
local JsonLines = Class.define("SyncJsonLinesLogFormatter", Formatter)

--- Constructs a stateless provider without selecting a profile, owning output or freezing configuration.
--- @param _self SyncJsonLinesLogFormatter Class receiver, ignored by the leaf factory.
--- @param options? nil No per-object configuration is supported; defaults to nil.
--- @return SyncJsonLinesLogFormatter formatter Immutable JSON Lines provider.
function JsonLines.new(_self, options)
    return Formatter._builtin(JsonLines, options)
end

--- Describes the built-in profile without mutating library selection.
--- @param _self SyncJsonLinesLogFormatter Stateless receiver, ignored.
--- @return SyncLogFormatterDescriptor descriptor Independent canonical built-in metadata.
function JsonLines.describe(_self)
    return Logging._describeBuiltin("jsonl")
end

--- Appends one fixed-order JSON object plus LF without finalizing, resetting or publishing the writer.
--- @param _self SyncJsonLinesLogFormatter Stateless receiver, ignored.
--- @param record SyncLogRecord Immutable captured canonical record.
--- @param writer SyncByteBuilder Borrowed route-owned byte-aligned output builder.
--- @return SyncResult result Complete-format success, never queue admission or sink delivery.
function JsonLines.format(_self, record, writer)
    local valid, failure = Encoding.check(record, writer)
    if not valid then return failure end
    return Encoding.result(writer, JsonLines._write(record, writer))
end

--- Writes canonical headers, sorted maps and optional correlation in one deterministic order.
--- @param record SyncLogRecord Checked immutable captured record.
--- @param writer SyncByteBuilder Checked bounded output builder.
--- @return boolean accepted Whether the complete line was appended.
function JsonLines._write(record, writer)
    if not (writer:writeBytes('{"schemaVersion":1,"streamId":') and Encoding.string(writer, record.streamId)
        and writer:writeBytes(',"sequence":') and Encoding.scalar(writer, record.sequence)
        and writer:writeBytes(',"level":') and Encoding.string(writer, record.level)
        and writer:writeBytes(',"component":') and Encoding.string(writer, record.component)
        and writer:writeBytes(',"name":') and Encoding.string(writer, record.name)
        and writer:writeBytes(',"message":') and Encoding.string(writer, record.message)
        and writer:writeBytes(',"monotonicSeconds":') and Encoding.scalar(writer, record.monotonicSeconds)) then
        return false
    end
    if record.timestampUnixNano ~= nil and not (writer:writeBytes(',"timestampUnixNano":')
        and Encoding.string(writer, record.timestampUnixNano)) then return false end
    if not writer:writeBytes(',"context":{') then return false end
    for index = 1, record.context:getCount() do
        local name, value = record.context:get(index)
        if index > 1 and not writer:writeBytes(",") then return false end
        if not (Encoding.string(writer, name) and writer:writeBytes(":") and Encoding.scalar(writer, value)) then
            return false
        end
    end
    if not writer:writeBytes('},"fields":{') then return false end
    for index = 1, record:getFieldCount() do
        local name, value = record:getField(index)
        if index > 1 and not writer:writeBytes(",") then return false end
        if not (Encoding.string(writer, name) and writer:writeBytes(":") and Encoding.scalar(writer, value)) then
            return false
        end
    end
    if not writer:writeBytes("}") then return false end
    if record.traceId ~= nil and not (writer:writeBytes(',"traceId":')
        and Encoding.string(writer, record.traceId)) then return false end
    if record.spanId ~= nil and not (writer:writeBytes(',"spanId":')
        and Encoding.string(writer, record.spanId)) then return false end
    if record.traceFlags ~= nil and not (writer:writeBytes(',"traceFlags":')
        and Encoding.scalar(writer, record.traceFlags)) then return false end
    return writer:writeBytes("}\n")
end

return JsonLines
