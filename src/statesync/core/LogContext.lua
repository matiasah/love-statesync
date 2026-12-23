--- Captures bounded immutable scalar logging context without retaining parents or caller tables.

local Class = require("statesync.core.Class")
local Declaration = require("statesync.core.LogDeclaration")
local Limits = require("statesync.core.Limits")
local Utf8 = require("statesync.core.Utf8")
local limits = Limits.bootstrap()

--- @class SyncLogContext
--- @field private _values table<string, string|number|boolean> Read-only copied scalar values.
--- @field private _names table<integer, string> Read-only sorted field names.
--- @field private _count integer Number of captured fields.
--- @field private _bytes integer Logical key/scalar bytes, not deep heap admission.
--- @field private _fieldMeta table Shared class-method lookup.
local LogContext = Class.define("SyncLogContext")
LogContext._fieldMeta = { __index = LogContext }

--- Rejects ordinary mutation without a global instance registry.
--- @param _self SyncLogContext Target context, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function LogContext._immutable(_self, _key, _value)
    error("log_context_is_immutable", 2)
end

--- Validates context while retaining names only for bootstrap no-output handles.
--- @param values table? Additional plain scalar values; defaults to none.
--- @param inherited table<string, boolean>? Previously validated plain name set; defaults to none.
--- @param inheritedBytes integer? Previous logical byte accounting; defaults to zero.
--- @return table<string, boolean> keys Independent mutable name set with no scalar values.
--- @return integer bytes Total bounded logical key/scalar accounting.
function LogContext._captureNames(values, inherited, inheritedBytes)
    local keys, count, bytes = {}, 0, inheritedBytes
    if bytes == nil then bytes = 0 end
    assert(type(bytes) == "number" and bytes >= 0 and bytes % 1 == 0
        and bytes <= limits:get("logContextBytes"), "invalid_log_context")
    if inherited ~= nil then
        Declaration.plain(inherited)
        for key, present in next, inherited do
            count = count + 1
            assert(count <= limits:get("logContextFields"), "log_context_capacity")
            assert(present == true, "invalid_log_context")
            Declaration.validateName(key, false)
            Declaration.safeName(key)
            keys[key] = true
        end
    end
    if values ~= nil then
        Declaration.plain(values)
        for key, value in next, values do
            count = count + 1
            assert(count <= limits:get("logContextFields"), "log_context_capacity")
            Declaration.validateName(key, false)
            Declaration.safeName(key)
            assert(not keys[key], "log_context_collision")
            local kind, valueBytes = type(value), 8
            if kind == "string" then
                assert(Utf8.validate(value, limits:get("logStringBytes")), "invalid_log_context")
                valueBytes = #value
            else
                assert(kind == "boolean" or (kind == "number" and value == value
                    and value ~= math.huge and value ~= -math.huge), "invalid_log_context")
            end
            bytes = bytes + #key + valueBytes
            assert(bytes <= limits:get("logContextBytes"), "log_context_capacity")
            keys[key] = true
        end
    end
    return keys, bytes
end

--- Copies a complete noncolliding context without retaining its parent or source map.
--- @param _self SyncLogContext Class receiver, ignored by the immutable value factory.
--- @param options table Optional values and parent context; omitted values mean no new fields.
--- @return SyncLogContext context Independent immutable scalar snapshot.
function LogContext.new(_self, options)
    Declaration.plain(options)
    for key in next, options do
        assert(key == "values" or key == "parent", "invalid_log_context_option")
    end
    local values, parent = options.values, options.parent
    local copied, inherited, inheritedBytes = {}, nil, 0
    if parent ~= nil then
        assert(Class.isInstance(parent, LogContext), "invalid_log_context_parent")
        inherited = {}
        for index = 1, parent:getCount() do
            local key, value = parent:get(index)
            inherited[key], copied[key] = true, value
        end
        inheritedBytes = parent:getScalarBytes()
    end
    local keys = LogContext._captureNames(values, inherited, inheritedBytes)
    if values then
        for key in next, keys do
            local value = rawget(values, key)
            if value ~= nil then
                assert(not inherited or not inherited[key], "log_context_collision")
                copied[key] = value
            end
        end
    end
    -- Allocation-time finalizers may mutate the caller's map after initial validation.
    local verified, bytes = LogContext._captureNames(copied)
    local names = {}
    for key in next, verified do names[#names + 1] = key end
    table.sort(names)
    local state = setmetatable({
        _values = Declaration._readonly(copied), _names = Declaration._readonly(names),
        _count = #names, _bytes = bytes,
    }, LogContext._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = LogContext._immutable, __metatable = LogContext,
    })
end

--- Derives an independent snapshot without permitting inherited field replacement.
--- @param values table Plain additional scalar fields, including an empty map.
--- @return SyncLogContext context Flattened immutable child.
function LogContext:with(values)
    Declaration.plain(values)
    return LogContext:new({ parent = self, values = values })
end

--- Reads the exact captured field count.
--- @return integer count Zero through the bootstrap context-field limit.
function LogContext:getCount()
    return self._count
end

--- Reads one captured pair in deterministic name order without creating a value object.
--- @param index integer One-based captured field index.
--- @return string name Captured ASCII name.
--- @return string|number|boolean value Captured scalar, including false or an empty string.
function LogContext:get(index)
    assert(type(index) == "number" and index >= 1 and index <= self._count
        and index % 1 == 0, "invalid_log_context_index")
    local name = self._names[index]
    return name, self._values[name]
end

--- Reads logical accounting without claiming a retention reservation or deep heap bound.
--- @return integer bytes Key/string bytes plus eight per number/boolean.
function LogContext:getScalarBytes()
    return self._bytes
end

--- Allocates an independent mutable flat map rather than exposing internal storage.
--- @return table<string, string|number|boolean> values Caller-owned scalar copy.
function LogContext:toTable()
    local values = {}
    for index = 1, self._count do
        local name = self._names[index]
        values[name] = self._values[name]
    end
    return values
end

return LogContext
