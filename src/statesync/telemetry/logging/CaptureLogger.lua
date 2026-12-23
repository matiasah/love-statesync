--- Binds concrete scoped Logger and LogSite ports to one bounded active capture owner.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LogSite = require("statesync.core.LogSite")
local Declaration = require("statesync.core.LogDeclaration")
local Context = require("statesync.core.LogContext")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")

--- @class SyncCaptureLogSite:SyncLogSite
--- @field private _owner SyncCaptureLogger Bound port, not a component instance.
--- @field private _entry SyncCaptureEntry Immutable declaration and shared rate owner.
local Site = Class.define("SyncCaptureLogSite", LogSite)

--- @class SyncCaptureLogger:SyncLogger
--- @field private _capture SyncLogCapture? Borrowed capture owner, absent after retirement.
--- @field private _scope string Immutable component path.
--- @field private _context SyncLogContext? Flattened immutable context.
--- @field private _sites table<string, SyncCaptureLogSite> Owned bound ports.
--- @field private _capacity SyncReservation? Owned handle admission.
--- @field private _closed SyncResult Shared retired-port refusal.
local CaptureLogger = Class.define("SyncCaptureLogger", Logger)
CaptureLogger._closed = Result.failure("logging_closed")

--- Allocates a root or independent child under the capture's handle reservation.
--- @param capture SyncLogCapture Validated open capture owner.
--- @param scope string Complete validated component path.
--- @param context SyncLogContext Validated immutable context.
--- @return SyncCaptureLogger logger Dedicated concrete port.
function CaptureLogger._new(capture, scope, context)
    local logger = setmetatable({
        _capture = capture, _scope = scope, _context = context, _sites = {},
    }, CaptureLogger)
    local admission = capture._budget:reserve({
        items = 1 + Limits.bootstrap():get("logFamilyDescriptors"),
        bytes = #scope + context:getScalarBytes(),
    })
    assert(admission.ok, "log_handle_capacity")
    logger._capacity = admission.value
    capture._handles = capture._handles + 1
    return logger
end

--- Derives an independent port without retaining its parent.
--- @param component string Fixed ASCII component segment.
--- @param context table? Additional noncolliding scalars; defaults to none.
--- @return SyncCaptureLogger logger Independent scoped port.
function CaptureLogger:child(component, context)
    local capture, inherited, scope = self._capture, self._context, self._scope
    assert(capture, "logging_closed")
    Declaration.validateName(component, false)
    return capture:_logger(scope .. "." .. component, Context:new({
        parent = inherited, values = context,
    }))
end

--- Derives flattened context without changing this handle's scope.
--- @param context table Additional noncolliding scalars.
--- @return SyncCaptureLogger logger Independent context-bound port.
function CaptureLogger:withContext(context)
    local capture, inherited, scope = self._capture, self._context, self._scope
    assert(capture, "logging_closed")
    Declaration.plain(context)
    return capture:_logger(scope, inherited:with(context))
end

--- Interns metadata and binds one cached port with shared declaration rate state.
--- @param descriptor table Exact static name, level, message and typed fields.
--- @return SyncCaptureLogSite site Active bound diagnostic port.
function CaptureLogger:site(descriptor)
    local capture = self._capture
    assert(capture, "logging_closed")
    local entry = capture:_register(descriptor)
    if not self._sites[entry.declaration.name] then
        local site = setmetatable({ _owner = self, _entry = entry }, Site)
        assert(self._capture == capture and not capture._closing, "logging_closed")
        if not self._sites[entry.declaration.name] then self._sites[entry.declaration.name] = site end
    end
    return self._sites[entry.declaration.name]
end

--- Reads the fixed component path without sampling time.
--- @return string scope Immutable path.
function CaptureLogger:getScope()
    return self._scope
end

--- Retires this port without closing independent children or retained records.
--- @return nil
function CaptureLogger:dispose()
    if not self._capacity then return end
    assert(not self._capture._busy, "log_capture_in_use")
    self._capture._busy = true
    local ok, result = pcall(self._capacity.release, self._capacity)
    self._capture._busy = false
    assert(ok and result.ok, "log_handle_disposal_failed")
    self._capacity = nil
    self._capture._handles = self._capture._handles - 1
    self._capture, self._context = nil, nil
    self._sites = {}
end

--- Reads severity/admission availability without inspecting values or sampling time.
--- @return boolean enabled Advisory availability, never a delivery promise.
function Site:isEnabled()
    local capture = self._owner._capture
    return capture ~= nil and capture:_enabled(self._entry.declaration)
end

--- Captures declared scalars synchronously without formatting, callbacks or output.
--- @param values table? Declared values; defaults to none for all-optional sites.
--- @return SyncResult result Capture admission or explicit refusal, not delivery.
function Site:emit(values)
    local owner = self._owner
    if not owner._capture then return CaptureLogger._closed end
    return owner._capture:_emit(self._entry, owner._scope, owner._context, values)
end

return CaptureLogger
