--- Provides an independently owned disabled tracer and shared non-recording span.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local NoopMeter = require("statesync.telemetry.NoopMeter")
local Tracer = require("statesync.telemetry.Tracer")
local Span = require("statesync.telemetry.Span")

--- @class SyncNoopSpan:SyncSpan
--- @field private _filtered SyncResult Shared explicit non-recording outcome.
--- @diagnostic disable-next-line: assign-type-mismatch
local NoopSpan = Class.define("SyncNoopSpan", Span)
NoopSpan._filtered = Result.success("filtered")

--- @class SyncNoopTracer:SyncTracer
--- @field protected logger SyncLogger? Dedicated diagnostic owner until cleanup.
--- @field private _scope string Static instrumentation scope.
--- @field private _reservation SyncReservation? Owned cold item.
--- @field private _closing boolean Whether cleanup has fenced declarations.
--- @field private _retiring boolean Whether diagnostic cleanup is active.
--- @field private _disposed boolean Whether retirement succeeded.
--- @field private _span SyncNoopSpan Shared owner-free disabled capability.
--- @field private _done SyncResult Shared successful retirement.
--- @field private _busy SyncResult Shared recursive-retirement refusal.
--- @field private _cleanup SyncResult Shared retained diagnostic cleanup failure.
--- @diagnostic disable-next-line: assign-type-mismatch
local NoopTracer = Class.define("SyncNoopTracer", Tracer)
NoopTracer._done = Result.success()
NoopTracer._busy = Result.failure("tracer_in_use")
NoopTracer._cleanup = Result.failure("tracer_disposal_failed")

--- Rejects ordinary mutation of the shared non-recording capability.
--- @param _self SyncNoopSpan Target span, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function NoopSpan.__newindex(_self, _key, _value)
    error("trace_span_is_immutable", 2)
end

--- Reports that this capability never samples or records a trace.
--- @param _self SyncNoopSpan Stateless receiver, ignored.
--- @return false recording No trace consumer is present.
function NoopSpan.isRecording(_self)
    return false
end

--- Returns explicit filtered completion without retaining an owner or sampling a clock.
--- @param _self SyncNoopSpan Stateless receiver, ignored.
--- @return SyncResult result Shared filtered outcome.
function NoopSpan.finish(_self)
    return NoopSpan._filtered
end

--- Creates a scoped disabled tracer, reserving its item before acquiring diagnostics.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options table Budget and name, plus optional diagnostic parent.
--- @return SyncNoopTracer tracer Open independently owned factory.
function NoopTracer:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_tracer_options")
    for key in next, options do
        assert(key == "budget" or key == "name" or key == "logger", "invalid_tracer_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget), "invalid_tracer_budget")
    local scope = NoopMeter._name(options.name)
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({ _scope = scope, _closing = false, _retiring = false, _disposed = false }, self)
    assert(Class.isInstance(owner, NoopTracer), "invalid_tracer_class")
    Tracer.validate(owner)
    local admission = budget:reserve({ items = 1 })
    assert(admission.ok, "tracer_capacity_unavailable")
    owner._reservation = admission.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "NoopTracer")
    if not initialized then
        owner._closing, owner._retiring = true, true
        local retired = pcall(NoopTracer._retire, owner)
        owner._retiring = false
        if not retired then error(owner, 0) end
        error("tracer_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Validates a static span name and returns the shared owner-free disabled capability.
--- @param name string Nonempty bounded canonical UTF-8 name without control bytes.
--- @param options table? Unsupported context/options; defaults to none and non-nil is rejected.
--- @return SyncNoopSpan span Shared capability which never samples or records.
function NoopTracer:startSpan(name, options)
    assert(not self._closing, "tracer_closed")
    assert(options == nil, "unsupported_span_options")
    Tracer.validateName(name)
    return NoopTracer._span
end

--- Reads the static instrumentation scope without sampling.
--- @return string scope Original instrumentation name.
function NoopTracer:getScope()
    return self._scope
end

--- Retires the diagnostic resource before releasing admitted metadata.
--- @return nil
function NoopTracer:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then assert(self._reservation:release().ok, "tracer_reservation_release_failed") end
    self._reservation, self._disposed = nil, true
end

--- Fences new spans and retains failed diagnostic cleanup for explicit retry.
--- @return SyncResult result Success or retained/reentrant cleanup refusal.
function NoopTracer:dispose()
    if self._disposed then return NoopTracer._done end
    if self._retiring then return NoopTracer._busy end
    self._closing, self._retiring = true, true
    local retired = pcall(NoopTracer._retire, self)
    self._retiring = false
    if not retired then return NoopTracer._cleanup end
    return NoopTracer._done
end

NoopTracer._span = Span.validate(setmetatable({}, NoopSpan))

return NoopTracer
