--- Provides bounded scoped no-output loggers with construction-time declarations.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LogSite = require("statesync.core.LogSite")
local LogDeclaration = require("statesync.core.LogDeclaration")
local LogContext = require("statesync.core.LogContext")
local Result = require("statesync.core.Result")
local Limits = require("statesync.core.Limits")
local limits = Limits.bootstrap()

--- @class SyncNoopLogRegistry
--- @field declarations table<string, SyncLogDeclaration> Family-local immutable declarations.
--- @field count integer Number of interned family declarations.
--- @field owners integer Live dedicated logger handles in this family.

--- @class SyncFilteredLogOutcome
--- @field outcome "filtered" Deliberate no-output outcome.
--- @field admittedRoutes integer Always zero.
--- @field rejectedRoutes integer Always zero.
local FilteredOutcome = Class.define("SyncFilteredLogOutcome")
FilteredOutcome.outcome = "filtered"
FilteredOutcome.admittedRoutes = 0
FilteredOutcome.rejectedRoutes = 0

--- @class SyncNoopLogSite:SyncLogSite
--- @field private _owner SyncNoopLogger Logger controlling this site's lifetime.
--- @field private _declaration SyncLogDeclaration? Interned declaration, cleared on retirement.
local NoopLogSite = Class.define("SyncNoopLogSite", LogSite)

--- @class SyncNoopLogger:SyncLogger
--- @field private _scope string Immutable component path under the public API.
--- @field private _contextKeys table<string, boolean> Copied names, without scalar values.
--- @field private _contextBytes integer Conservative inherited scalar-byte accounting.
--- @field private _sites table<string, SyncNoopLogSite> Owned bound site handles.
--- @field private _registry SyncNoopLogRegistry? Family metadata, absent after retirement.
--- @field private _disposed boolean Whether this handle has retired.
--- @field private _liveHandles integer Shared Lua-state live logger/site count.
--- @field private _declarationCount integer Total descriptors in all live logger families.
--- @field private _filtered SyncResult Shared immutable successful filtered admission.
--- @field private _closed SyncResult Shared immutable post-disposal failure.
local NoopLogger = Class.define("SyncNoopLogger", Logger)
NoopLogger._liveHandles = 0
NoopLogger._declarationCount = 0

--- Rejects changes to the shared immutable filtered outcome.
--- @param _outcome SyncFilteredLogOutcome Target value, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function NoopLogger._immutableOutcome(_outcome, _key, _value)
    error("log_outcome_is_immutable", 2)
end

NoopLogger._filtered = Result.success(setmetatable({}, {
    __index = FilteredOutcome,
    __newindex = NoopLogger._immutableOutcome,
    __metatable = FilteredOutcome,
}))
NoopLogger._closed = Result.failure("logging_closed")

--- Checks declaration containers without invoking supplied metamethods.
--- @param value any Candidate plain table.
--- @return table value Validated original table.
function NoopLogger._plain(value)
    return LogDeclaration.plain(value)
end

--- Checks fixed ASCII names rather than converting arbitrary values.
--- @param value any Candidate name.
--- @param site boolean Whether dots are permitted in a registered site name.
--- @return string name Validated name.
function NoopLogger._name(value, site)
    return LogDeclaration.validateName(value, site)
end

--- Copies bounded context names while discarding values that can never be emitted.
--- @param context table? New scalar context; defaults to none.
--- @param inherited table<string, boolean>? Parent names; defaults to none.
--- @param inheritedBytes integer? Parent byte accounting; defaults to zero.
--- @return table<string, boolean> keys Independent bound-name set.
--- @return integer bytes Total conservative scalar-byte accounting.
function NoopLogger._context(context, inherited, inheritedBytes)
    return LogContext._captureNames(context, inherited, inheritedBytes)
end

--- Allocates one handle only after its complete metadata validation.
--- @param scope string Validated immutable path.
--- @param keys table<string, boolean> Owned context names.
--- @param bytes integer Validated context accounting.
--- @param registry SyncNoopLogRegistry? Family registry; defaults to a new family.
--- @return SyncNoopLogger logger Dedicated handle.
function NoopLogger._allocate(scope, keys, bytes, registry)
    assert(#scope <= limits:get("logScopeBytes"), "log_scope_capacity")
    assert(NoopLogger._liveHandles < limits:get("logHandles"), "log_handle_capacity")
    registry = registry or { declarations = {}, count = 0, owners = 0 }
    local logger = setmetatable({
        _scope = scope, _contextKeys = keys, _contextBytes = bytes,
        _sites = {}, _disposed = false, _registry = registry,
    }, NoopLogger)
    Logger.validate(logger)
    registry.owners = registry.owners + 1
    NoopLogger._liveHandles = NoopLogger._liveHandles + 1
    return logger
end

--- Constructs a dedicated root handle without installing output or a formatter.
--- @param _self SyncNoopLogger Class receiver, ignored by the leaf factory.
--- @param options table Component, optional context and optional validated severity.
--- @return SyncNoopLogger logger Dedicated root handle.
function NoopLogger.new(_self, options)
    NoopLogger._plain(options)
    for key in next, options do
        assert(key ~= "format" and key ~= "formatter", "logging_format_is_library_wide")
        assert(key == "component" or key == "context" or key == "level", "invalid_logging_option")
    end
    local component = NoopLogger._name(options.component, false)
    if options.level ~= nil then
        assert(LogDeclaration.isLevel(options.level), "invalid_log_level")
    end
    local keys, bytes = NoopLogger._context(options.context)
    return NoopLogger._allocate(component, keys, bytes)
end

--- Derives a dedicated child without retaining its component or parent logger.
--- @param component string Fixed ASCII subsystem or class name.
--- @param context table? Additional noncolliding scalar context; defaults to none.
--- @return SyncNoopLogger logger Independent child handle.
function NoopLogger:child(component, context)
    assert(not self._disposed, "logging_closed")
    NoopLogger._name(component, false)
    local keys, bytes = NoopLogger._context(context, self._contextKeys, self._contextBytes)
    return NoopLogger._allocate(self._scope .. "." .. component, keys, bytes, self._registry)
end

--- Derives additional context while preserving the original scope and handle.
--- @param context table Additional noncolliding scalar context.
--- @return SyncNoopLogger logger Independent context-bound handle.
function NoopLogger:withContext(context)
    assert(not self._disposed, "logging_closed")
    NoopLogger._plain(context)
    local keys, bytes = NoopLogger._context(context, self._contextKeys, self._contextBytes)
    return NoopLogger._allocate(self._scope, keys, bytes, self._registry)
end

--- Copies a bounded static declaration without retaining caller-owned tables.
--- @param descriptor table Site declaration.
--- @return SyncLogDeclaration declaration Validated immutable private copy.
function NoopLogger._capture(descriptor)
    return LogDeclaration:new(descriptor)
end

--- Compares canonical declaration copies without serializing them.
--- @param left SyncLogDeclaration Existing declaration.
--- @param right SyncLogDeclaration New declaration.
--- @return boolean same Whether all static metadata agrees.
function NoopLogger._same(left, right)
    return left:matches(right)
end

--- Registers a validated interned declaration and binds it to this handle.
--- @param descriptor table Static name, level, message and typed fields.
--- @return SyncNoopLogSite site Bound no-output diagnostic port.
function NoopLogger:site(descriptor)
    assert(not self._disposed, "logging_closed")
    local captured = NoopLogger._capture(descriptor)
    local registry = assert(self._registry, "logging_registry_missing")
    local existing = registry.declarations[captured.name]
    assert(not existing or NoopLogger._same(existing, captured), "conflicting_log_site")
    if self._sites[captured.name] then return self._sites[captured.name] end
    assert(NoopLogger._liveHandles < limits:get("logHandles"), "log_handle_capacity")
    if not existing then
        assert(registry.count < limits:get("logFamilyDescriptors")
            and NoopLogger._declarationCount < limits:get("logDescriptors"), "log_descriptor_capacity")
    end
    local site = NoopLogSite:new({ owner = self, declaration = existing or captured })
    if not existing then
        registry.declarations[captured.name] = captured
        registry.count = registry.count + 1
        NoopLogger._declarationCount = NoopLogger._declarationCount + 1
    end

    NoopLogger._liveHandles = NoopLogger._liveHandles + 1
    self._sites[captured.name] = site
    return site
end

--- Exposes the fixed path without exposing or mutating construction context.
--- @return string scope Immutable component path.
function NoopLogger:getScope()
    return self._scope
end

--- Retires this handle and its sites without closing independent children.
--- @return nil
function NoopLogger:dispose()
    if self._disposed then return end
    self._disposed = true
    local retired = 1
    for _, site in next, self._sites do
        retired = retired + 1
        site._declaration = nil
    end
    local registry = assert(self._registry, "logging_registry_missing")
    registry.owners = registry.owners - 1
    if registry.owners == 0 then
        NoopLogger._declarationCount = NoopLogger._declarationCount - registry.count
        registry.declarations = {}
        registry.count = 0
    end
    self._registry = nil
    self._sites = {}
    self._contextKeys = {}
    NoopLogger._liveHandles = NoopLogger._liveHandles - retired
end

--- Reports deliberate no-output availability without inspecting values or time.
--- @param _self SyncNoopLogSite Bound site, ignored.
--- @return boolean enabled Always false.
function NoopLogSite.isEnabled(_self)
    return false
end

--- Returns a shared filtered admission or an explicit retired-owner failure.
--- @param _values any? Ignored without traversal; defaults to none.
--- @return SyncResult result Immutable admission outcome, not delivery completion.
function NoopLogSite:emit(_values)
    if self._owner._disposed then return NoopLogger._closed end
    return NoopLogger._filtered
end

--- Binds an interned declaration to its dedicated logger owner.
--- @param options table Private owner and declaration references.
--- @return SyncNoopLogSite site Validated bound diagnostic port.
function NoopLogSite:new(options)
    return LogSite.validate(setmetatable({
        _owner = options.owner, _declaration = options.declaration,
    }, self))
end

return NoopLogger
