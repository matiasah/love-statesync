--- Captures immutable safe log-site declarations and validates bounded scalar-value snapshots.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local Utf8 = require("statesync.core.Utf8")
local limits = Limits.bootstrap()

--- @class SyncLogField
--- @field type "string"|"number"|"boolean" Declared scalar kind.
--- @field optional boolean Whether absence is allowed.
--- @field maxBytes integer? Maximum string bytes; absent for nonstrings.

--- @class SyncLogDeclaration
--- @field name string Stable ASCII site name.
--- @field level "debug"|"info"|"warn"|"error" Declared severity.
--- @field message string Bounded static UTF-8 description.
--- @field private _fields table<string, SyncLogField> Private copied field metadata.
--- @field private _names table<integer, string> Read-only sorted field names.
--- @field private _count integer Number of declared fields.
--- @field private _fieldMeta table Shared class-method lookup.
--- @field private _levels table<string, boolean> Valid static severities.
--- @field private _reserved table<string, boolean> Reserved or hard-excluded names.
local LogDeclaration = Class.define("SyncLogDeclaration")
LogDeclaration._fieldMeta = { __index = LogDeclaration }
LogDeclaration._levels = { debug = true, info = true, warn = true, error = true }
LogDeclaration._reserved = {
    schemaversion = true, streamid = true, sequence = true, level = true,
    component = true, name = true, message = true, monotonicseconds = true,
    timestampunixnano = true, context = true, fields = true,
    traceid = true, spanid = true, traceflags = true,
    password = true, secret = true, token = true, ticket = true,
    authorization = true, authorizationheader = true, credentials = true,
    body = true, payload = true, assetcontents = true, privatesessionstate = true,
    camerapayload = true, address = true, ip = true, accountid = true, sessionid = true,
}

--- Checks declaration containers without invoking supplied metamethods.
--- @param value any Candidate plain table.
--- @return table value Validated original table.
function LogDeclaration.plain(value)
    assert(type(value) == "table" and getmetatable(value) == nil, "invalid_log_declaration")
    return value
end

--- Checks fixed ASCII names without converting arbitrary values.
--- @param value any Candidate name.
--- @param site boolean Whether dots are permitted in a registered site name.
--- @return string name Validated name.
function LogDeclaration.validateName(value, site)
    assert(type(value) == "string" and #value <= limits:get("logNameBytes")
        and value:match(site and "^[A-Za-z][A-Za-z0-9_.]*$" or "^[A-Za-z_][A-Za-z0-9_]*$"),
        "invalid_log_name")
    return value
end

--- Folds one admitted ASCII uppercase byte without host-locale case mapping.
--- @param letter string One uppercase ASCII byte.
--- @return string lower Corresponding lowercase ASCII byte.
function LogDeclaration._asciiLower(letter)
    return string.char(letter:byte() + 32)
end

--- Normalizes previously admitted field identifiers consistently across hard and additional privacy rules.
--- @param name string Previously validated ASCII field name.
--- @return string normalized ASCII lowercase identifier with underscores removed.
function LogDeclaration._normalizeName(name)
    return (name:gsub("[A-Z]", LogDeclaration._asciiLower):gsub("_", ""))
end

--- Rejects reserved metadata and obvious hard-excluded diagnostic data names.
--- @param name string Previously validated ASCII field name.
--- @return nil
function LogDeclaration.safeName(name)
    assert(not LogDeclaration._reserved[LogDeclaration._normalizeName(name)], "unsafe_log_field")
end

--- Tests a static severity without mutating policy or allocating.
--- @param value any Candidate severity.
--- @return boolean valid Whether this is a supported severity name.
function LogDeclaration.isLevel(value)
    return type(value) == "string" and LogDeclaration._levels[value] == true
end

--- Rejects ordinary mutation of declarations and private indexes.
--- @param _self any Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function LogDeclaration._immutable(_self, _key, _value)
    error("log_declaration_is_immutable", 2)
end

--- Protects a freshly owned index without a global instance registry.
--- @param values table Owned copied values.
--- @return table proxy Read-only lookup.
function LogDeclaration._readonly(values)
    return setmetatable({}, { __index = values, __newindex = LogDeclaration._immutable, __metatable = false })
end

--- Copies bounded static metadata without retaining caller-owned tables.
--- @param _self SyncLogDeclaration Class receiver, ignored by the immutable value factory.
--- @param descriptor table Exact site name, level, message and typed fields.
--- @return SyncLogDeclaration declaration Immutable declaration value.
function LogDeclaration.new(_self, descriptor)
    LogDeclaration.plain(descriptor)
    for key in next, descriptor do
        assert(key == "name" or key == "level" or key == "message" or key == "fields", "invalid_log_declaration")
    end
    local name, level, message, definitions = descriptor.name, descriptor.level, descriptor.message, descriptor.fields
    LogDeclaration.validateName(name, true)
    assert(LogDeclaration.isLevel(level), "invalid_log_level")
    assert(Utf8.validate(message, limits:get("logMessageBytes")), "invalid_log_message")
    LogDeclaration.plain(definitions)
    local fields, names, count = {}, {}, 0
    for key, field in next, definitions do
        count = count + 1
        assert(count <= limits:get("logFields"), "log_field_capacity")
        LogDeclaration.validateName(key, false)
        LogDeclaration.safeName(key)
        LogDeclaration.plain(field)
        local kind, optional, maximum = field.type, field.optional, field.maxBytes
        for option in next, field do
            assert(option == "type" or option == "optional" or option == "maxBytes", "invalid_log_field")
        end
        assert(kind == "string" or kind == "number" or kind == "boolean", "invalid_log_field")
        assert(optional == nil or type(optional) == "boolean", "invalid_log_field")
        if kind == "string" then
            assert(type(maximum) == "number" and maximum >= 0
                and maximum <= limits:get("logStringBytes") and maximum % 1 == 0, "invalid_log_field")
        else
            assert(maximum == nil, "invalid_log_field")
        end
        fields[key] = { type = kind, optional = optional == true, maxBytes = maximum }
        names[count] = key
    end
    table.sort(names)
    local state = setmetatable({
        name = name, level = level, message = message,
        _fields = LogDeclaration._readonly(fields), _names = LogDeclaration._readonly(names), _count = count,
    }, LogDeclaration._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = LogDeclaration._immutable, __metatable = LogDeclaration,
    })
end

--- Reads the exact copied field count.
--- @return integer count Declared scalar fields.
function LogDeclaration:getFieldCount()
    return self._count
end

--- Reads sorted field metadata without exposing the private field object.
--- @param index integer One-based declared field index.
--- @return string name Copied field name.
--- @return "string"|"number"|"boolean" kind Declared scalar kind.
--- @return boolean optional Whether nil is accepted.
--- @return integer? maximumBytes String ceiling, absent for other kinds.
function LogDeclaration:getField(index)
    assert(type(index) == "number" and index >= 1 and index <= self._count
        and index % 1 == 0, "invalid_log_field_index")
    local name = self._names[index]
    local field = self._fields[name]
    return name, field.type, field.optional, field.maxBytes
end

--- Compares complete semantic metadata without serializing it.
--- @param other any Candidate declaration.
--- @return boolean same Whether all captured metadata agrees.
function LogDeclaration:matches(other)
    if not Class.isInstance(other, LogDeclaration) or self.name ~= other.name or self.level ~= other.level
        or self.message ~= other.message or self._count ~= other._count then return false end
    for index = 1, self._count do
        local name = self._names[index]
        local field, compared = self._fields[name], other._fields[name]
        if not compared or field.type ~= compared.type or field.optional ~= compared.optional
            or field.maxBytes ~= compared.maxBytes then return false end
    end
    return true
end

--- Validates exact declared scalar values without copying or invoking caller metamethods.
--- @param values any Plain declared-value map, or nil when every field is optional.
--- @return integer? bytes Logical present-key/string bytes plus eight bytes per numeric/boolean value.
--- @return string? reason Stable validation failure; absent on success.
function LogDeclaration:measureValues(values)
    if values ~= nil then
        if type(values) ~= "table" or getmetatable(values) ~= nil then return nil, "invalid_log_values" end
        for name in next, values do
            if type(name) ~= "string" or self._fields[name] == nil then return nil, "unknown_log_field" end
        end
    end
    local bytes = 0
    for index = 1, self._count do
        local name = self._names[index]
        local field = self._fields[name]
        local value = values and rawget(values, name)
        if value == nil then
            if not field.optional then return nil, "missing_log_field" end
        else
            if type(value) ~= field.type then return nil, "invalid_log_value" end
            local valueBytes = 8
            if field.type == "string" then
                if not Utf8.validate(value, field.maxBytes) then return nil, "invalid_log_value" end
                valueBytes = #value
            elseif field.type == "number" and (value ~= value or value == math.huge or value == -math.huge) then
                return nil, "invalid_log_value"
            end
            bytes = bytes + #name + valueBytes
        end
    end
    return bytes
end

--- Copies validated scalar values for a separately admitted owning record.
--- @param values any Plain declared-value map, or nil for an all-optional empty capture.
--- @return table<string, string|number|boolean>? captured Independent mutable scalar copy; absent on failure.
--- @return integer? bytes Logical scalar-byte accounting, not deep heap/native admission.
--- @return string? reason Stable failure; absent on success.
function LogDeclaration:captureValues(values)
    local bytes, reason = self:measureValues(values)
    if bytes == nil then return nil, nil, reason end
    local copied = {}
    if values then
        for index = 1, self._count do
            local name = self._names[index]
            copied[name] = rawget(values, name)
        end
    end
    -- Publish only the validated owned copy, even if allocation-time finalizers changed the source.
    local capturedBytes, capturedReason = self:measureValues(copied)
    if capturedBytes == nil then return nil, nil, capturedReason end
    return copied, capturedBytes
end

return LogDeclaration
