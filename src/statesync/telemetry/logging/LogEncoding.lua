--- Supplies bounded shared JSON-style scalar escaping and locale-independent round-trip decimal rendering.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")
local ByteBuilder = require("statesync.core.ByteBuilder")
local Record = require("statesync.telemetry.logging.LogRecord")

--- @class SyncLogEncoding
--- @field private _escapes table<integer, string> Fixed JSON escape alphabet.
--- @field private _success SyncResult Shared complete-format success, not delivery admission.
--- @field private _invalidRecord SyncResult Shared rejected record identity.
--- @field private _invalidWriter SyncResult Shared rejected output identity.
--- @field private _unaligned SyncResult Shared rejected packed-bit output.
local Encoding = Class.define("SyncLogEncoding")
Encoding._success = Result.success()
Encoding._invalidRecord = Result.failure("invalid_log_record")
Encoding._invalidWriter = Result.failure("invalid_log_writer")
Encoding._unaligned = Result.failure("log_writer_unaligned")

--- Builds the fixed escape alphabet once, not once per control character.
--- @return table<integer, string> escapes Canonical JSON escapes.
function Encoding._createEscapes()
    local escapes = { [34] = '\\"', [92] = "\\\\" }
    for byte = 0, 31 do escapes[byte] = string.format("\\u%04x", byte) end
    escapes[8], escapes[9], escapes[10], escapes[12], escapes[13] = "\\b", "\\t", "\\n", "\\f", "\\r"
    return escapes
end

Encoding._escapes = Encoding._createEscapes()

--- Checks a canonical value and open byte-aligned writer without resetting caller-owned output.
--- @param record any Candidate immutable record.
--- @param writer any Candidate output builder.
--- @return boolean valid Whether formatting may append to the builder.
--- @return SyncResult? failure Explicit precondition failure, absent on success.
function Encoding.check(record, writer)
    local validWriter = pcall(ByteBuilder.validate, writer)
    if not validWriter then return false, Encoding._invalidWriter end
    if not Class.isInstance(record, Record) then return false, Encoding._invalidRecord end
    if writer:getBitOffset() ~= 0 then
        writer:reject()
        return false, Encoding._unaligned
    end
    local available, reason = writer:checkCapacity(0)
    if not available then return false, Result.failure(reason) end
    return true
end

--- Finishes a formatting attempt without allowing failed partial bytes to be finalized.
--- @param writer SyncByteBuilder Borrowed checked builder.
--- @param accepted boolean Whether the complete framed record was appended.
--- @return SyncResult result Complete-format success or stable output failure.
function Encoding.result(writer, accepted)
    if accepted then return Encoding._success end
    local reason = writer:getError() or "log_format_failed"
    writer:reject()
    return Result.failure(reason)
end

--- Writes a quoted JSON-style string without changing the caller's framing.
--- @param writer SyncByteBuilder Checked byte-aligned builder.
--- @param value string Validated UTF-8 scalar or fixed ASCII metadata.
--- @return boolean accepted Whether the complete quoted string was appended.
function Encoding.string(writer, value)
    if type(value) ~= "string" then writer:reject(); return false end
    return writer:writeBytes('"') and Encoding.text(writer, value) and writer:writeBytes('"')
end

--- Escapes an unquoted human message in bounded chunks without admitting raw controls.
--- @param writer SyncByteBuilder Checked byte-aligned builder.
--- @param value string Validated UTF-8 message.
--- @return boolean accepted Whether the complete escaped body was appended.
function Encoding.text(writer, value)
    if type(value) ~= "string" then writer:reject(); return false end
    local start = 1
    for index = 1, #value do
        local escaped = Encoding._escapes[value:byte(index)]
        if escaped then
            if index > start and not writer:writeBytes(value:sub(start, index - 1)) then return false end
            if not writer:writeBytes(escaped) then return false end
            start = index + 1
        end
    end
    return start > #value or writer:writeBytes(value:sub(start))
end

--- Normalizes trusted stdio decimal separators without changing host locale or coercing objects.
--- @param value any Candidate finite binary64 scalar.
--- @param pattern "%.17g"|"%.3f" Library-owned numeric presentation.
--- @return string? encoded Decimal text, absent on invalid scalar or unsupported locale output.
function Encoding._decimal(value, pattern)
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then return end
    local probe = string.format("%.1f", 0.5)
    if probe:sub(1, 1) ~= "0" or probe:sub(-1) ~= "5" or #probe < 3 then return end
    local point = probe:sub(2, -2)
    local encoded = string.format(pattern, value)
    local exponent = encoded:find("[eE]")
    if point ~= "." then
        local first, last = encoded:find(point, 1, true)
        if first and (not exponent or first < exponent) then
            encoded = encoded:sub(1, first - 1) .. "." .. encoded:sub(last + 1)
        end
    end
    if #encoded > 32 or encoded:find("[^0-9eE+%.%-]") then return end
    return encoded
end

--- Renders finite binary64 values with seventeen digits and a normalized ASCII decimal/exponent.
--- @param value any Candidate finite numeric scalar, never coerced.
--- @return string? encoded Round-trippable JSON/logfmt number, absent after invalid input/locale output.
function Encoding.number(value)
    local encoded = Encoding._decimal(value, "%.17g")
    if not encoded then return end
    local exponent = encoded:find("[eE]")
    if exponent then
        local suffix = encoded:sub(exponent + 1)
        local sign = suffix:sub(1, 1)
        if sign == "-" or sign == "+" then suffix = suffix:sub(2)
        else sign = "+" end
        suffix = suffix:gsub("^0+", "")
        if suffix == "" then suffix = "0" end
        encoded = encoded:sub(1, exponent - 1) .. "e" .. sign .. suffix
    end
    return encoded
end

--- Appends deterministic flattened context and field tokens shared by human text and logfmt.
--- @param writer SyncByteBuilder Checked bounded output.
--- @param record SyncLogRecord Immutable captured record.
--- @return boolean accepted Whether every complete typed token was appended.
function Encoding.fields(writer, record)
    for index = 1, record.context:getCount() do
        local name, value = record.context:get(index)
        if not (writer:writeBytes(" context.") and writer:writeBytes(name)
            and writer:writeBytes("=") and Encoding.scalar(writer, value)) then return false end
    end
    for index = 1, record:getFieldCount() do
        local name, value = record:getField(index)
        if not (writer:writeBytes(" fields.") and writer:writeBytes(name)
            and writer:writeBytes("=") and Encoding.scalar(writer, value)) then return false end
    end
    return true
end

--- Writes one finite scalar without invoking object conversion or treating false as absence.
--- @param writer SyncByteBuilder Checked byte-aligned builder.
--- @param value string|number|boolean Captured scalar.
--- @return boolean accepted Whether the entire scalar was appended.
function Encoding.scalar(writer, value)
    local kind = type(value)
    if kind == "string" then return Encoding.string(writer, value) end
    if kind == "boolean" then return writer:writeBytes(value and "true" or "false") end
    local encoded = Encoding.number(value)
    if encoded then return writer:writeBytes(encoded) end
    writer:reject()
    return false
end

return Encoding
