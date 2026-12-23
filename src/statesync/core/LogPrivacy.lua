--- Captures immutable extra diagnostic-name exclusions without stripping fields, coercing values or retaining owners.

local Class = require("statesync.core.Class")
local Declaration = require("statesync.core.LogDeclaration")
local Context = require("statesync.core.LogContext")
local Limits = require("statesync.core.Limits")
local limits = Limits.bootstrap()

--- @class SyncLogPrivacy
--- @field private _denied table<string, boolean> Read-only copied normalized additional exclusions.
--- @field private _fieldMeta table Shared class-method lookup.
local Privacy = Class.define("SyncLogPrivacy")
Privacy._fieldMeta = { __index = Privacy }

--- Rejects mutation of a published privacy definition.
--- @param _self SyncLogPrivacy Target profile, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function Privacy._immutable(_self, _key, _value)
    error("log_privacy_is_immutable", 2)
end

--- Copies bounded safe additional names without permitting any hard-rule or metadata override.
--- @param _self SyncLogPrivacy Class receiver, ignored by the immutable value factory.
--- @param options table Optional fields map of safe reviewed names to true; omitted fields means no extras.
--- @return SyncLogPrivacy privacy Independent immutable compatibility policy.
function Privacy.new(_self, options)
    Declaration.plain(options)
    for key in next, options do assert(key == "fields", "invalid_log_privacy_option") end
    local definitions = options.fields
    if definitions == nil then definitions = {} end
    Declaration.plain(definitions)
    local denied, count = {}, 0
    for name, enabled in next, definitions do
        count = count + 1
        assert(count <= limits:get("logRedactedNames"), "log_privacy_capacity")
        assert(enabled == true, "invalid_log_privacy_rule")
        Declaration.validateName(name, false)
        Declaration.safeName(name)
        local normalized = Declaration._normalizeName(name)
        assert(not denied[normalized], "log_privacy_name_collision")
        denied[normalized] = true
    end
    local state = setmetatable({ _denied = Declaration._readonly(denied) }, Privacy._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = Privacy._immutable, __metatable = Privacy,
    })
end

--- Rejects every incompatible declared field, including optional fields absent from a current emission.
--- @param declaration SyncLogDeclaration Immutable copied site metadata.
--- @return nil
function Privacy:checkDeclaration(declaration)
    assert(Class.isInstance(declaration, Declaration), "invalid_log_record_declaration")
    for index = 1, declaration:getFieldCount() do
        local name = declaration:getField(index)
        assert(not self._denied[Declaration._normalizeName(name)], "private_log_field")
    end
end

--- Rejects incompatible context names across the complete flattened inherited snapshot.
--- @param context SyncLogContext Immutable flattened context.
--- @return nil
function Privacy:checkContext(context)
    assert(Class.isInstance(context, Context), "invalid_log_record_context")
    for index = 1, context:getCount() do
        local name = context:get(index)
        assert(not self._denied[Declaration._normalizeName(name)], "private_log_context")
    end
end

return Privacy
