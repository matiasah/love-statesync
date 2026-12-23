--- Captures bounded immutable diagnostic records without sampling clocks, retaining owners or producing output.

local Class = require("statesync.core.Class")
local Declaration = require("statesync.core.LogDeclaration")
local Context = require("statesync.core.LogContext")
local Privacy = require("statesync.core.LogPrivacy")
local Limits = require("statesync.core.Limits")
local limits = Limits.bootstrap()

--- @class SyncLogRecord
--- @field schemaVersion integer Fixed diagnostic schema version one.
--- @field streamId string Reviewed local pipeline-generation identity, not cluster order.
--- @field sequence integer Nonnegative admission sequence through the bootstrap sequence limit.
--- @field level "debug"|"info"|"warn"|"error" Copied registered severity.
--- @field component string Validated fixed component path.
--- @field name string Copied registered site name.
--- @field message string Copied static human-readable description.
--- @field monotonicSeconds number Finite supplied local observation, not Unix time.
--- @field timestampUnixNano string? Exact canonical unsigned 64-bit decimal Unix nanoseconds.
--- @field context SyncLogContext Immutable flattened scalar context.
--- @field fields table<string, string|number|boolean> Read-only captured field lookup.
--- @field traceId string? Nonzero lowercase 32-digit hexadecimal trace identity.
--- @field spanId string? Nonzero lowercase 16-digit hexadecimal span identity, only with a trace.
--- @field traceFlags integer? Supplied correlation flags from zero through 255, only with a trace.
--- @field private _names table<integer, string> Read-only sorted present field names.
--- @field private _count integer Number of present captured fields.
--- @field private _bytes integer Complete logical canonical key/scalar accounting.
--- @field private _fieldMeta table Shared class-method lookup.
--- @field private _options table<string, boolean> Finite accepted constructor keys.
--- @field private _emptyContext SyncLogContext Shared immutable empty context.
--- @field private _baseBytes integer Fixed canonical key bytes plus three numeric scalars.
local LogRecord = Class.define("SyncLogRecord")
LogRecord._fieldMeta = { __index = LogRecord }
LogRecord._options = {
    streamId = true, sequence = true, declaration = true, component = true, values = true,
    context = true, monotonicSeconds = true, timestampUnixNano = true,
    traceId = true, spanId = true, traceFlags = true, privacy = true,
}
LogRecord._emptyContext = Context:new({})
LogRecord._baseBytes = 24 + #("schemaVersionstreamIdsequencelevelcomponentnamemessagemonotonicSecondscontextfields")

--- Rejects ordinary mutation without retaining a global record registry.
--- @param _self SyncLogRecord Target record, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function LogRecord._immutable(_self, _key, _value)
    error("log_record_is_immutable", 2)
end

--- Checks reviewed stream-generation identities shared by capture and retained history.
--- @param value any Candidate fixed local generation name.
--- @return boolean valid Whether this is a bounded ASCII stream identity.
function LogRecord._validStream(value)
    return type(value) == "string" and #value <= limits:get("logNameBytes")
        and value:match("^[A-Za-z0-9][A-Za-z0-9_.-]*$") ~= nil
end

--- Checks component segments under the same name/path ceilings as scoped logger handles.
--- @param value any Candidate fixed component path.
--- @return boolean valid Whether every nonempty segment is an admitted ASCII component.
function LogRecord._validComponent(value)
    if type(value) ~= "string" or #value == 0 or #value > limits:get("logScopeBytes")
        or value:sub(-1) == "." then return false end
    local start = 1
    while start <= #value do
        local stop = value:find(".", start, true) or #value + 1
        local part = value:sub(start, stop - 1)
        if #part > limits:get("logNameBytes") or not part:match("^[A-Za-z_][A-Za-z0-9_]*$") then
            return false
        end
        start = stop + 1
    end
    return true
end

--- Checks exact canonical decimal nanoseconds without numeric conversion or locale comparison.
--- @param value any Candidate unsigned 64-bit decimal timestamp.
--- @return boolean valid Whether the supplied string is canonical and in range.
function LogRecord._validTimestamp(value)
    if type(value) ~= "string" or #value == 0 or #value > 20 or not value:match("^[0-9]+$")
        or (#value > 1 and value:byte(1) == 48) then return false end
    if #value < 20 then return true end
    local maximum = "18446744073709551615"
    for index = 1, 20 do
        local digit, limit = value:byte(index), maximum:byte(index)
        if digit ~= limit then return digit < limit end
    end
    return true
end

--- Checks canonical nonzero trace identifiers without coercion or normalization.
--- @param value any Candidate hexadecimal identity.
--- @param width integer Required hexadecimal digits.
--- @return boolean valid Whether this is a nonzero lowercase identity of the exact width.
function LogRecord._validTraceId(value, width)
    return type(value) == "string" and #value == width and value:match("^[0-9a-f]+$") ~= nil
        and value:find("[^0]") ~= nil
end

--- Measures required canonical keys/scalars from already validated capture metadata.
--- @param streamId string Validated fixed generation.
--- @param declaration SyncLogDeclaration Validated immutable site.
--- @param component string Validated fixed component path.
--- @param context SyncLogContext Validated immutable context.
--- @param fieldBytes integer Validated owned dynamic-field accounting.
--- @return integer bytes Base canonical accounting, excluding optional UTC/trace fields.
function LogRecord._measureBase(streamId, declaration, component, context, fieldBytes)
    return LogRecord._baseBytes + #streamId + #declaration.level
        + #component + #declaration.name + #declaration.message + context:getScalarBytes() + fieldBytes
end

--- Captures validated local observations and scalars without granting queue/retention admission.
--- @param _self SyncLogRecord Class receiver, ignored by the immutable value factory.
--- @param options table Stream/sequence/component/declaration/time plus optional values/context/UTC/trace/privacy.
--- @return SyncLogRecord record Independent immutable canonical diagnostic value.
function LogRecord.new(_self, options)
    Declaration.plain(options)
    for key in next, options do assert(LogRecord._options[key], "invalid_log_record_option") end
    local declaration, context, values, privacy = options.declaration, options.context, options.values, options.privacy
    local streamId, sequence, component, observation = options.streamId, options.sequence,
        options.component, options.monotonicSeconds
    local timestamp, traceId, spanId, flags = options.timestampUnixNano, options.traceId,
        options.spanId, options.traceFlags
    assert(Class.isInstance(declaration, Declaration), "invalid_log_record_declaration")
    if context == nil then context = LogRecord._emptyContext end
    assert(Class.isInstance(context, Context), "invalid_log_record_context")
    if privacy ~= nil then
        assert(Class.isInstance(privacy, Privacy), "invalid_log_privacy")
        privacy:checkDeclaration(declaration)
        privacy:checkContext(context)
    end
    assert(LogRecord._validStream(streamId), "invalid_log_stream")
    assert(type(sequence) == "number" and sequence >= 0
        and sequence <= limits:get("sequenceValue") and sequence % 1 == 0, "invalid_log_sequence")
    assert(LogRecord._validComponent(component), "invalid_log_component")
    assert(type(observation) == "number" and observation >= 0
        and observation <= limits:get("clockSeconds"), "invalid_log_observation")
    assert(timestamp == nil or LogRecord._validTimestamp(timestamp), "invalid_log_timestamp")
    assert(traceId == nil or LogRecord._validTraceId(traceId, 32), "invalid_log_trace")
    assert(spanId == nil or (traceId ~= nil and LogRecord._validTraceId(spanId, 16)), "invalid_log_trace")
    assert(flags == nil or (traceId ~= nil and type(flags) == "number"
        and flags >= 0 and flags <= 255 and flags % 1 == 0), "invalid_log_trace")
    local fieldBytes, reason = declaration:measureValues(values)
    assert(fieldBytes ~= nil, reason)
    local bytes = LogRecord._measureBase(streamId, declaration, component, context, fieldBytes)
    if timestamp ~= nil then bytes = bytes + #"timestampUnixNano" + #timestamp end
    if traceId ~= nil then bytes = bytes + #"traceId" + #traceId end
    if spanId ~= nil then bytes = bytes + #"spanId" + #spanId end
    if flags ~= nil then bytes = bytes + #"traceFlags" + 8 end
    assert(bytes <= limits:get("logRecordBytes"), "log_record_capacity")
    local fields, names = {}, {}
    if values then
        for index = 1, declaration:getFieldCount() do
            local name = declaration:getField(index)
            local value = rawget(values, name)
            if value ~= nil then
                fields[name], names[#names + 1] = value, name
            end
        end
    end
    -- The bounded owned snapshot, not an earlier caller-map observation, is authoritative.
    local capturedBytes, capturedReason = declaration:measureValues(fields)
    assert(capturedBytes ~= nil, capturedReason)
    bytes = bytes - fieldBytes + capturedBytes
    assert(bytes <= limits:get("logRecordBytes"), "log_record_capacity")
    local state = setmetatable({
        schemaVersion = 1, streamId = streamId, sequence = sequence,
        level = declaration.level, component = component, name = declaration.name,
        message = declaration.message, monotonicSeconds = observation,
        timestampUnixNano = timestamp, context = context, fields = Declaration._readonly(fields),
        traceId = traceId, spanId = spanId, traceFlags = flags,
        _names = Declaration._readonly(names), _count = #names, _bytes = bytes,
    }, LogRecord._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = LogRecord._immutable, __metatable = LogRecord,
    })
end

--- Reads the exact present field count, excluding absent optional values.
--- @return integer count Captured present scalar fields.
function LogRecord:getFieldCount()
    return self._count
end

--- Reads one present field in declaration-sorted order without creating a value object.
--- @param index integer One-based present field index.
--- @return string name Captured field name.
--- @return string|number|boolean value Captured scalar, including false and zero.
function LogRecord:getField(index)
    assert(type(index) == "number" and index >= 1 and index <= self._count
        and index % 1 == 0, "invalid_log_record_field_index")
    local name = self._names[index]
    return name, self.fields[name]
end

--- Reads complete logical canonical accounting without implying encoded/native/deep heap size.
--- @return integer bytes Canonical key and scalar bytes.
function LogRecord:getScalarBytes()
    return self._bytes
end

--- Allocates an independent mutable canonical map, including independent context/field maps.
--- @return table snapshot Caller-owned canonical scalar snapshot with absent optional metadata omitted.
function LogRecord:toTable()
    local fields = {}
    for index = 1, self._count do
        local name = self._names[index]
        fields[name] = self.fields[name]
    end
    return {
        schemaVersion = self.schemaVersion, streamId = self.streamId, sequence = self.sequence,
        level = self.level, component = self.component, name = self.name, message = self.message,
        monotonicSeconds = self.monotonicSeconds, timestampUnixNano = self.timestampUnixNano,
        traceId = self.traceId, spanId = self.spanId, traceFlags = self.traceFlags,
        context = self.context:toTable(), fields = fields,
    }
end

return LogRecord
