--- Provides bounded disabled metric declarations and shared immutable non-recording instruments.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local Utf8 = require("statesync.core.Utf8")
local Meter = require("statesync.telemetry.Meter")
local Instrument = require("statesync.telemetry.MetricInstrument")
local limits = Limits.bootstrap()

--- @class SyncNoopMetricInstrument:SyncMetricInstrument
--- @field private _kind "counter"|"gauge"|"histogram" Immutable semantic recording operation.
--- @field private _fieldMeta table Shared class-method lookup.
--- @field private _filtered SyncResult Shared explicit successful filtered outcome.
--- @field private _invalid SyncResult Shared malformed numeric observation failure.
--- @field private _operation SyncResult Shared wrong-kind recording failure.
local NoopInstrument = Class.define("SyncNoopMetricInstrument", Instrument)
NoopInstrument._fieldMeta = { __index = NoopInstrument }
NoopInstrument._filtered = Result.success("filtered")
NoopInstrument._invalid = Result.failure("invalid_metric_value")
NoopInstrument._operation = Result.failure("invalid_metric_operation")

--- @class SyncNoopMeter:SyncMeter
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _scope string Static instrumentation scope.
--- @field private _reservation SyncReservation? Owned cold item.
--- @field private _closing boolean Whether cleanup has fenced declarations.
--- @field private _retiring boolean Whether diagnostic cleanup is active.
--- @field private _disposed boolean Whether retirement succeeded.
--- @field private _labels table<string, boolean> Allowed low-cardinality semantic label keys.
--- @field private _instruments table<string, SyncNoopMetricInstrument> Three shared immutable capabilities.
--- @field private _accepted SyncResult Shared successful retirement.
--- @field private _busy SyncResult Shared recursive-retirement refusal.
--- @field private _cleanup SyncResult Shared retained diagnostic cleanup failure.
local NoopMeter = Class.define("SyncNoopMeter", Meter)
NoopMeter._labels = {
    class = true, operation = true, event = true, type = true, direction = true,
    endpoint = true, delivery = true, profile = true, outcome = true, reason = true,
    kind = true, phase = true, state = true, status = true, signal = true,
    route = true, result = true, resource = true, origin = true, mode = true, zone = true,
}
NoopMeter._accepted = Result.success()
NoopMeter._busy = Result.failure("meter_in_use")
NoopMeter._cleanup = Result.failure("meter_disposal_failed")

--- Validates bounded static names without converting arbitrary caller values.
--- @param name any Candidate instrumentation or metric name.
--- @return string name Validated original name.
function NoopMeter._name(name)
    assert(type(name) == "string" and #name <= limits:get("metricNameBytes")
        and name:match("^[A-Za-z][A-Za-z0-9_.%-]*$"), "invalid_metric_name")
    return name
end

--- Validates a dense bounded sequence of strictly increasing finite histogram boundaries.
--- @param boundaries any Candidate boundary sequence.
--- @return integer count Number of admitted boundaries.
function NoopMeter._boundaries(boundaries)
    assert(type(boundaries) == "table" and getmetatable(boundaries) == nil, "invalid_metric_boundaries")
    local count, maximumIndex = 0, 0
    for key in next, boundaries do
        count = count + 1
        assert(count <= limits:get("metricHistogramBoundaries"), "metric_boundary_limit")
        assert(type(key) == "number" and key >= 1 and key < math.huge and key % 1 == 0,
            "invalid_metric_boundaries")
        if key > maximumIndex then maximumIndex = key end
    end
    assert(maximumIndex == count, "invalid_metric_boundaries")
    local previous
    for index = 1, count do
        local value = rawget(boundaries, index)
        assert(type(value) == "number" and value > -math.huge and value < math.huge
            and value == value and (previous == nil or value > previous), "invalid_metric_boundaries")
        previous = value
    end
    return count
end

--- Validates optional cold unit, description and histogram boundaries without retaining them.
--- @param options table? Plain declaration options; defaults to none.
--- @param kind "counter"|"gauge"|"histogram"? Metric kind; defaults to non-histogram validation.
--- @return nil
function NoopMeter._metadata(options, kind)
    if options == nil then return end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_metric_options")
    for key in next, options do
        assert(key == "unit" or key == "description" or (key == "boundaries" and kind == "histogram"),
            "invalid_metric_option")
    end
    if options.unit ~= nil then
        assert(type(options.unit) == "string" and #options.unit <= limits:get("metricUnitBytes")
            and options.unit:match("^[A-Za-z0-9_{}%%./*%-]*$"), "invalid_metric_unit")
    end
    if options.description ~= nil then
        assert(Utf8.validate(options.description, limits:get("metricDescriptionBytes")), "invalid_metric_description")
    end
    if options.boundaries ~= nil then NoopMeter._boundaries(options.boundaries) end
end

--- Validates bounded semantic string labels without capturing values or interning series.
--- @param attributes table? Plain static semantic labels; defaults to none.
--- @return nil
function NoopMeter._attributes(attributes)
    if attributes == nil then return end
    assert(type(attributes) == "table" and getmetatable(attributes) == nil, "invalid_metric_attributes")
    local count = 0
    for key, value in next, attributes do
        count = count + 1
        assert(count <= limits:get("metricAttributes"), "metric_attribute_limit")
        assert(type(key) == "string" and NoopMeter._labels[key], "invalid_metric_attribute")
        assert(type(value) == "string" and #value > 0
            and Utf8.validate(value, limits:get("metricAttributeBytes")), "invalid_metric_attribute_value")
    end
end

--- Admits one diagnostic owner while leaving all metric aggregation disabled.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options table Budget, required static name and optional logging parent.
--- @return SyncNoopMeter meter Open independently owned factory.
function NoopMeter:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_meter_options")
    for key in next, options do
        assert(key == "budget" or key == "name" or key == "logger", "invalid_meter_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_meter_budget")
    local scope = NoopMeter._name(options.name)
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local meter = setmetatable({
        _scope = scope, _closing = false, _retiring = false, _disposed = false,
    }, self)
    assert(Class.isInstance(meter, NoopMeter), "invalid_meter_class")
    Meter.validate(meter)
    local admission = options.budget:reserve({ items = 1 })
    assert(admission.ok, "meter_capacity_unavailable")
    meter._reservation = admission.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "NoopMeter")
    if not initialized then
        meter._closing, meter._retiring = true, true
        local retired = pcall(NoopMeter._retire, meter)
        meter._retiring = false
        if not retired then error(meter, 0) end
        error("meter_initialization_failed", 2)
    end
    meter.logger = logger
    return meter
end

--- Checks a declaration before returning one of the shared immutable disabled capabilities.
--- @param name string Static metric name.
--- @param options table? Optional unit/description; defaults to none.
--- @param kind "counter"|"gauge"|"histogram" Internally selected operation.
--- @return SyncNoopMetricInstrument instrument Shared capability with no owner/metadata references.
function NoopMeter:_create(name, options, kind)
    assert(not self._closing, "meter_closed")
    NoopMeter._name(name)
    NoopMeter._metadata(options, kind)
    return NoopMeter._instruments[kind]
end

--- Declares a disabled nonnegative finite additive counter.
--- @param name string Static bounded metric name.
--- @param options table? Unit/description; defaults to none.
--- @return SyncNoopMetricInstrument counter Shared disabled counter capability.
function NoopMeter:createCounter(name, options)
    return self:_create(name, options, "counter")
end

--- Declares a disabled signed finite latest-value gauge.
--- @param name string Static bounded metric name.
--- @param options table? Unit/description; defaults to none.
--- @return SyncNoopMetricInstrument gauge Shared disabled gauge capability.
function NoopMeter:createGauge(name, options)
    return self:_create(name, options, "gauge")
end

--- Declares a disabled signed finite distribution observation.
--- @param name string Static bounded metric name.
--- @param options table? Unit, description and optional histogram boundaries; defaults to none.
--- @return SyncNoopMetricInstrument histogram Shared disabled histogram capability.
function NoopMeter:createHistogram(name, options)
    return self:_create(name, options, "histogram")
end

--- Reads the original scope without inspecting clocks, producers or exporters.
--- @return string scope Immutable construction-time instrumentation name.
function NoopMeter:getScope()
    return self._scope
end

--- Retires the diagnostic resource before releasing admitted metadata.
--- @return nil
function NoopMeter:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "meter_reservation_release_failed")
    end
    self._reservation, self._disposed = nil, true
end

--- Fences new declarations and retains failed diagnostic cleanup for explicit retry.
--- @return SyncResult result Success or retained/reentrant cleanup refusal.
function NoopMeter:dispose()
    if self._disposed then return NoopMeter._accepted end
    if self._retiring then return NoopMeter._busy end
    self._closing, self._retiring = true, true
    local retired = pcall(NoopMeter._retire, self)
    self._retiring = false
    if not retired then return NoopMeter._cleanup end
    return NoopMeter._accepted
end

--- Creates one immutable stateless capability per kind, once per module load.
--- @param kind "counter"|"gauge"|"histogram" Constant semantic operation.
--- @return SyncNoopMetricInstrument instrument Shared disabled capability.
function NoopInstrument._create(kind)
    local state = setmetatable({ _kind = kind }, NoopInstrument._fieldMeta)
    return Instrument.validate(setmetatable({}, {
        __index = state, __newindex = NoopInstrument.__newindex, __metatable = NoopInstrument,
    }))
end

--- Rejects mutation of shared instrument state.
--- @param _self SyncNoopMetricInstrument Target capability, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function NoopInstrument.__newindex(_self, _key, _value)
    error("metric_instrument_is_immutable", 2)
end

--- Validates cold semantic labels and discards them because no consumer is enabled.
--- @param attributes table? Static labels; defaults to none.
--- @return SyncNoopMetricInstrument instrument Same shared disabled capability.
function NoopInstrument:bind(attributes)
    NoopMeter._attributes(attributes)
    return self
end

--- Validates but deliberately does not aggregate a finite nonnegative counter quantity.
--- @param value any Candidate additive quantity.
--- @return SyncResult result Explicit filtered success or unchanged wrong-kind/value refusal.
function NoopInstrument:add(value)
    if self._kind ~= "counter" then return NoopInstrument._operation end
    if type(value) ~= "number" or value < 0 or value >= math.huge or value ~= value then
        return NoopInstrument._invalid
    end
    return NoopInstrument._filtered
end

--- Validates but deliberately does not aggregate a finite gauge or histogram observation.
--- @param value any Candidate signed observation.
--- @return SyncResult result Explicit filtered success or unchanged wrong-kind/value refusal.
function NoopInstrument:record(value)
    if self._kind == "counter" then return NoopInstrument._operation end
    if type(value) ~= "number" or value <= -math.huge or value >= math.huge or value ~= value then
        return NoopInstrument._invalid
    end
    return NoopInstrument._filtered
end

--- Reads the fixed semantic kind without recording.
--- @return "counter"|"gauge"|"histogram" kind Original operation.
function NoopInstrument:getKind()
    return self._kind
end

--- Reports deliberate consumer absence without creating a series, sample or diagnostic.
--- @param _self SyncNoopMetricInstrument Stateless receiver, ignored.
--- @return false enabled No metric consumer is installed.
function NoopInstrument.isEnabled(_self)
    return false
end

NoopMeter._instruments = {
    counter = NoopInstrument._create("counter"),
    gauge = NoopInstrument._create("gauge"),
    histogram = NoopInstrument._create("histogram"),
}

return NoopMeter
