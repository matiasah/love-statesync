--- Aggregates a bounded set of local metric series for explicit in-process inspection.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local Meter = require("statesync.telemetry.Meter")
local Instrument = require("statesync.telemetry.MetricInstrument")
local NoopMeter = require("statesync.telemetry.NoopMeter")
local limits = Limits.bootstrap()

--- @class SyncMemoryMeterOptions
--- @field budget SyncBudget Borrowed accounting scope with items and bytes.
--- @field name string Static instrumentation scope.
--- @field logger SyncLogger? Diagnostic parent; defaults to the budget logger.
--- @field maximumInstruments integer? Declaration ceiling; defaults to 32.
--- @field maximumSeries integer? Series ceiling; defaults to 128.

--- @class SyncMemoryMetricSnapshot
--- @field name string Metric name.
--- @field kind "counter"|"gauge"|"histogram" Observation kind.
--- @field unit string Captured unit.
--- @field description string Captured description.
--- @field attributes table<string, string> Caller-owned label copy.
--- @field value number? Counter total or most recent gauge observation.
--- @field count integer Histogram observation count.
--- @field sum number Histogram finite observation sum.
--- @field minimum number? Lowest histogram observation.
--- @field maximum number? Highest histogram observation.
--- @field boundaries number[]? Copied finite inclusive bucket upper bounds.
--- @field bucketCounts integer[]? Copied disjoint counts, including the final unbounded bucket.

--- @class SyncMemoryMetricSeries
--- @field name string Metric name.
--- @field kind "counter"|"gauge"|"histogram" Observation kind.
--- @field unit string Captured unit.
--- @field description string Captured description.
--- @field attributes table<string, string> Private copied static labels.
--- @field instrument SyncMemoryMetricInstrument Bound capability.
--- @field value number? Counter total or most recent gauge observation.
--- @field count integer Histogram observation count.
--- @field sum number Histogram finite observation sum.
--- @field minimum number? Lowest histogram observation.
--- @field maximum number? Highest histogram observation.
--- @field boundaries number[]? Private immutable declaration boundaries.
--- @field bucketCounts integer[]? Mutable disjoint bucket counts.

--- @class SyncMemoryMetricInstrumentState
--- @field owner SyncMemoryMeter? Owning meter until retirement.
--- @field series SyncMemoryMetricSeries? Bound series until retirement.
--- @field kind "counter"|"gauge"|"histogram" Stable semantic kind.

--- @class SyncMemoryMetricInstrument:SyncMetricInstrument
--- @field private _states table<SyncMemoryMetricInstrument, SyncMemoryMetricInstrumentState> Weak-key private capability state.
--- @field private _accepted SyncResult Shared recorded outcome.
--- @field private _invalid SyncResult Shared invalid observation outcome.
--- @field private _operation SyncResult Shared wrong-kind outcome.
--- @field private _closed SyncResult Shared retired-owner outcome.
--- @field private _busy SyncResult Shared reentrancy refusal.
--- @field private _overflow SyncResult Shared arithmetic exhaustion outcome.
--- @diagnostic disable-next-line: assign-type-mismatch
local MemoryInstrument = Class.define("SyncMemoryMetricInstrument", Instrument)
MemoryInstrument._states = setmetatable({}, { __mode = "k" })
MemoryInstrument._accepted = Result.success("recorded")
MemoryInstrument._invalid = Result.failure("invalid_metric_value")
MemoryInstrument._operation = Result.failure("invalid_metric_operation")
MemoryInstrument._closed = Result.failure("meter_closed")
MemoryInstrument._busy = Result.failure("meter_in_use")
MemoryInstrument._overflow = Result.failure("metric_overflow")

--- @class SyncMemoryMetricDefinition
--- @field name string Metric name.
--- @field kind "counter"|"gauge"|"histogram" Observation kind.
--- @field unit string Captured unit.
--- @field description string Captured description.
--- @field series table<string, SyncMemoryMetricSeries> Canonical label signature index.
--- @field default SyncMemoryMetricInstrument Default unlabelled capability.
--- @field boundaries number[]? Private immutable histogram boundaries.

--- @class SyncMemoryMeter:SyncMeter
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _scope string Static instrumentation scope.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _maximumInstruments integer Declaration ceiling.
--- @field private _maximumSeries integer Aggregate label-set ceiling.
--- @field private _definitions table<string, SyncMemoryMetricDefinition> Declared metrics by name.
--- @field private _definitionCount integer Number of declared metrics.
--- @field private _series SyncMemoryMetricSeries[] Series in admission order.
--- @field private _busy boolean Whether bounded declaration, snapshot or cleanup is active.
--- @field private _closing boolean Whether cleanup has fenced declarations and observations.
--- @field private _disposed boolean Whether retirement succeeded.
--- @field private _lifecycle table? Exact identity protecting a borrowed source lifetime.
--- @field private _done SyncResult Shared successful retirement.
--- @field private _inUse SyncResult Shared recursive-retirement refusal.
--- @field private _cleanup SyncResult Shared retryable cleanup failure.
--- @field private _closed SyncResult Shared retired-owner refusal.
--- @field private _snapshotFailed SyncResult Shared inspection failure.
--- @diagnostic disable-next-line: assign-type-mismatch
local MemoryMeter = Class.define("SyncMemoryMeter", Meter)
MemoryMeter._done = Result.success()
MemoryMeter._inUse = Result.failure("meter_in_use")
MemoryMeter._cleanup = Result.failure("meter_disposal_failed")
MemoryMeter._closed = Result.failure("meter_closed")
MemoryMeter._snapshotFailed = Result.failure("metric_snapshot_failed")
MemoryMeter._lifecycleClaimed = Result.failure("meter_lifecycle_claimed")
MemoryMeter._lifecycleMismatch = Result.failure("meter_lifecycle_mismatch")
MemoryMeter._invalidLifecycle = Result.failure("invalid_meter_lifecycle")

--- Rejects mutation of a bound capability.
--- @param _self SyncMemoryMetricInstrument Target capability, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function MemoryInstrument.__newindex(_self, _key, _value)
    error("metric_instrument_is_immutable", 2)
end

--- Validates one configurable positive integer ceiling.
--- @param value any Candidate bound.
--- @param maximum integer Bootstrap ceiling.
--- @return boolean valid Whether the value is within the ceiling.
function MemoryMeter._validLimit(value, maximum)
    return type(value) == "number" and value >= 1 and value <= maximum and value % 1 == 0
end

--- Reserves bounded cold declaration and series storage before acquiring diagnostics.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncMemoryMeterOptions Budget and name, optional logger and instrument/series ceilings.
--- @return SyncMemoryMeter meter Open local aggregation owner.
function MemoryMeter:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_meter_options")
    for key in next, options do
        assert(key == "budget" or key == "name" or key == "logger" or key == "maximumInstruments"
            or key == "maximumSeries", "invalid_meter_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget), "invalid_meter_budget")
    local scope = NoopMeter._name(options.name)
    local maximumInstruments = options.maximumInstruments
    local maximumSeries = options.maximumSeries
    if maximumInstruments == nil then maximumInstruments = 32 end
    if maximumSeries == nil then maximumSeries = 128 end
    assert(MemoryMeter._validLimit(maximumInstruments, limits:get("metricInstruments")), "invalid_metric_instrument_limit")
    assert(MemoryMeter._validLimit(maximumSeries, limits:get("metricSeries")), "invalid_metric_series_limit")
    assert(maximumInstruments <= maximumSeries, "invalid_metric_series_limit")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _scope = scope, _maximumInstruments = maximumInstruments, _maximumSeries = maximumSeries,
        _definitions = {}, _definitionCount = 0, _series = {}, _busy = false,
        _closing = false, _disposed = false,
    }, self)
    assert(Class.isInstance(owner, MemoryMeter), "invalid_meter_class")
    Meter.validate(owner)
    local descriptorBytes = limits:get("metricNameBytes") + limits:get("metricUnitBytes")
        + limits:get("metricDescriptionBytes")
    local nameBytes, valueBytes = limits:get("metricNameBytes"), limits:get("metricAttributeBytes")
    local labelBytes = limits:get("metricAttributes")
        * (2 * (nameBytes + valueBytes) + #tostring(nameBytes) + #tostring(valueBytes) + 2)
    local boundaryCount = limits:get("metricHistogramBoundaries")
    local admission = budget:reserve({
        items = 1 + maximumInstruments + maximumSeries,
        bytes = nameBytes + maximumInstruments * (descriptorBytes + 8 * boundaryCount)
            + maximumSeries * (labelBytes + 8 * (boundaryCount + 1)),
    })
    assert(admission.ok, "meter_capacity_unavailable")
    owner._reservation = admission.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "MemoryMeter")
    if not initialized then
        owner._closing, owner._busy = true, true
        local retired = pcall(MemoryMeter._retire, owner)
        owner._busy = false
        if not retired then error(owner, 0) end
        error("meter_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Copies bounded semantic labels and builds an unambiguous canonical signature.
--- @param attributes table? Caller labels; defaults to an empty label set.
--- @return table<string, string> copied Independent validated labels.
--- @return string signature Stable length-delimited label identity.
function MemoryMeter._captureAttributes(attributes)
    NoopMeter._attributes(attributes)
    local copied, count = {}, 0
    if attributes then
        for key, value in next, attributes do
            count = count + 1
            assert(count <= limits:get("metricAttributes"), "metric_attribute_limit")
            copied[key] = value
        end
    end
    NoopMeter._attributes(copied)
    local names = {}
    for key in next, copied do names[#names + 1] = key end
    table.sort(names)
    local parts = {}
    for index, name in ipairs(names) do
        local value = copied[name]
        parts[index] = #name .. ":" .. name .. #value .. ":" .. value
    end
    return copied, table.concat(parts)
end

--- Copies a bounded numeric array without exposing its private storage.
--- @generic T
--- @param values T[]? Source values; nil means the feature is not configured.
--- @return T[]? copied Independent array, or nil.
function MemoryMeter._copyArray(values)
    if values == nil then return nil end
    local copied = {}
    for index = 1, #values do copied[index] = values[index] end
    return copied
end

--- Compares optional histogram boundaries without conflating nil and an empty array.
--- @param left number[]? Existing private boundaries.
--- @param right number[]? Candidate copied boundaries.
--- @return boolean same Whether both declarations use identical boundaries.
function MemoryMeter._sameBoundaries(left, right)
    if left == nil or right == nil then return left == nil and right == nil end
    if #left ~= #right then return false end
    for index = 1, #left do
        if left[index] ~= right[index] then return false end
    end
    return true
end

--- Creates one immutable capability and its bounded aggregate series.
--- @param definition SyncMemoryMetricDefinition Captured declaration.
--- @param attributes table<string, string> Owned validated label values.
--- @param signature string Canonical label signature.
--- @return SyncMemoryMetricInstrument instrument Bound live capability.
function MemoryMeter:_addSeries(definition, attributes, signature)
    assert(#self._series < self._maximumSeries, "metric_series_capacity")
    local series = {
        name = definition.name, kind = definition.kind, unit = definition.unit,
        description = definition.description, attributes = attributes, count = 0, sum = 0,
        boundaries = definition.boundaries,
    }
    if definition.kind == "counter" then series.value = 0 end
    if definition.boundaries then
        series.bucketCounts = {}
        for index = 1, #definition.boundaries + 1 do series.bucketCounts[index] = 0 end
    end
    local instrument = setmetatable({}, MemoryInstrument)
    MemoryInstrument._states[instrument] = { owner = self, series = series, kind = definition.kind }
    series.instrument = Instrument.validate(instrument)
    definition.series[signature] = series
    self._series[#self._series + 1] = series
    return instrument
end

--- Admits a declaration and its default unlabelled series or reuses the same declaration.
--- @param name string Static metric name.
--- @param options table? Unit, description and optional histogram boundaries; defaults to none.
--- @param kind "counter"|"gauge"|"histogram" Requested observation kind.
--- @return SyncMemoryMetricInstrument instrument Unlabelled bound capability.
function MemoryMeter:_create(name, options, kind)
    assert(not self._closing, "meter_closed")
    assert(not self._busy, "meter_in_use")
    self._busy = true
    local ok, result = pcall(MemoryMeter._createOwned, self, name, options, kind)
    self._busy = false
    if not ok then error(result, 0) end
    return result
end

--- Validates and publishes one declaration while reentrant operations are fenced.
--- @param name string Candidate metric name.
--- @param options table? Unit, description and optional histogram boundaries; defaults to none.
--- @param kind "counter"|"gauge"|"histogram" Requested observation kind.
--- @return SyncMemoryMetricInstrument instrument Default unlabelled capability.
function MemoryMeter:_createOwned(name, options, kind)
    NoopMeter._name(name)
    NoopMeter._metadata(options, kind)
    local unit = options and rawget(options, "unit")
    local description = options and rawget(options, "description")
    local boundaries = options and rawget(options, "boundaries")
    if boundaries ~= nil then
        local count = NoopMeter._boundaries(boundaries)
        local copied = {}
        for index = 1, count do copied[index] = rawget(boundaries, index) end
        NoopMeter._boundaries(copied)
        boundaries = copied
    end
    if unit == nil then unit = "" end
    if description == nil then description = "" end
    NoopMeter._metadata({ unit = unit, description = description })
    local definition = self._definitions[name]
    if definition then
        assert(definition.kind == kind and definition.unit == unit
            and definition.description == description
            and MemoryMeter._sameBoundaries(definition.boundaries, boundaries), "metric_declaration_conflict")
        return definition.default
    end
    assert(self._definitionCount < self._maximumInstruments, "metric_instrument_capacity")
    assert(#self._series < self._maximumSeries, "metric_series_capacity")
    definition = {
        name = name, kind = kind, unit = unit, description = description,
        boundaries = boundaries, series = {},
    }
    definition.default = MemoryMeter._addSeries(self, definition, {}, "")
    self._definitions[name] = definition
    self._definitionCount = self._definitionCount + 1
    return definition.default
end

--- Declares or reuses a local nonnegative additive counter.
--- @param name string Static metric name.
--- @param options table? Unit and description; defaults to none.
--- @return SyncMemoryMetricInstrument instrument Default unlabelled capability.
function MemoryMeter:createCounter(name, options)
    return self:_create(name, options, "counter")
end

--- Declares or reuses a local latest-value gauge.
--- @param name string Static metric name.
--- @param options table? Unit and description; defaults to none.
--- @return SyncMemoryMetricInstrument instrument Default unlabelled capability.
function MemoryMeter:createGauge(name, options)
    return self:_create(name, options, "gauge")
end

--- Declares or reuses a local count/sum/min/max distribution summary.
--- @param name string Static metric name.
--- @param options table? Unit, description and optional histogram boundaries; defaults to none.
--- @return SyncMemoryMetricInstrument instrument Default unlabelled capability.
function MemoryMeter:createHistogram(name, options)
    return self:_create(name, options, "histogram")
end

--- Reads the static instrumentation scope without sampling.
--- @return string scope Original instrumentation name.
function MemoryMeter:getScope()
    return self._scope
end

--- Claims the source lifetime without taking ownership of recordings or instruments.
--- @param identity table Opaque borrower identity.
--- @return SyncResult result Claim success or explicit lifecycle/ownership refusal.
function MemoryMeter:claimLifecycle(identity)
    if self._closing then return MemoryMeter._closed end
    if self._busy then return MemoryMeter._inUse end
    if type(identity) ~= "table" then return MemoryMeter._invalidLifecycle end
    if self._lifecycle and not rawequal(self._lifecycle, identity) then return MemoryMeter._lifecycleClaimed end
    self._lifecycle = identity
    return MemoryMeter._done
end

--- Releases an idle exact lifecycle claim without retiring this meter.
--- @param identity table Exact current borrower identity.
--- @return SyncResult result Release success or explicit lifecycle/ownership refusal.
function MemoryMeter:releaseLifecycle(identity)
    if self._closing then return MemoryMeter._closed end
    if self._busy then return MemoryMeter._inUse end
    if not self._lifecycle or not rawequal(self._lifecycle, identity) then return MemoryMeter._lifecycleMismatch end
    self._lifecycle = nil
    return MemoryMeter._done
end

--- Copies currently admitted aggregate values without sampling time or advancing work.
--- @return SyncResult result Independent mutable snapshots or explicit lifecycle failure.
function MemoryMeter:snapshot()
    if self._closing then return MemoryMeter._closed end
    if self._busy then return MemoryMeter._inUse end
    self._busy = true
    local ok, result = pcall(MemoryMeter._snapshotOwned, self)
    self._busy = false
    if not ok then return MemoryMeter._snapshotFailed end
    return Result.success(result)
end

--- Copies bounded series and labels for a caller-owned inspection result.
--- @return SyncMemoryMetricSnapshot[] series Independent aggregate snapshots.
function MemoryMeter:_snapshotOwned()
    local result = {}
    for index, series in ipairs(self._series) do
        local attributes = {}
        for key, value in next, series.attributes do attributes[key] = value end
        result[index] = {
            name = series.name, kind = series.kind, unit = series.unit, description = series.description,
            attributes = attributes, value = series.value, count = series.count, sum = series.sum,
            minimum = series.minimum, maximum = series.maximum,
            boundaries = MemoryMeter._copyArray(series.boundaries),
            bucketCounts = MemoryMeter._copyArray(series.bucketCounts),
        }
    end
    return result
end

--- Retires all capability references and owned diagnostics before releasing accounting.
--- @return nil
function MemoryMeter:_retire()
    for _, series in ipairs(self._series) do
        local state = MemoryInstrument._states[series.instrument]
        if state then state.owner, state.series = nil, nil end
    end
    self._definitions, self._series = {}, {}
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then assert(self._reservation:release().ok, "meter_reservation_release_failed") end
    self._reservation, self._disposed = nil, true
end

--- Fences recording and retains unsuccessful cleanup for explicit retry.
--- @return SyncResult result Success or retained/reentrant cleanup refusal.
function MemoryMeter:dispose()
    if self._disposed then return MemoryMeter._done end
    if self._busy then return MemoryMeter._inUse end
    if self._lifecycle then return MemoryMeter._lifecycleClaimed end
    self._closing, self._busy = true, true
    local retired = pcall(MemoryMeter._retire, self)
    self._busy = false
    if not retired then return MemoryMeter._cleanup end
    return MemoryMeter._done
end

--- Selects or admits a bounded semantic label set for the same metric declaration.
--- @param attributes table? Plain static semantic labels; defaults to none.
--- @return SyncMemoryMetricInstrument instrument Existing or newly admitted capability.
function MemoryInstrument:bind(attributes)
    local state = MemoryInstrument._states[self]
    local owner = state and state.owner
    assert(owner and not owner._closing, "meter_closed")
    assert(not owner._busy, "meter_in_use")
    owner._busy = true
    local ok, result = pcall(MemoryInstrument._bindOwned, self, attributes)
    owner._busy = false
    if not ok then error(result, 0) end
    return result
end

--- Captures one label set while the owning meter is guarded against reentrancy.
--- @param attributes table? Caller labels; defaults to none.
--- @return SyncMemoryMetricInstrument instrument Existing or new bounded capability.
function MemoryInstrument:_bindOwned(attributes)
    local state = MemoryInstrument._states[self]
    local owner, series = state.owner, state.series
    local copied, signature = MemoryMeter._captureAttributes(attributes)
    local definition = owner._definitions[series.name]
    local existing = definition.series[signature]
    if existing then return existing.instrument end
    return MemoryMeter._addSeries(owner, definition, copied, signature)
end

--- Adds a finite nonnegative counter quantity without allocating an observation.
--- @param value any Candidate additive quantity.
--- @return SyncResult result Recorded, overflow, closed, busy or malformed outcome.
function MemoryInstrument:add(value)
    local state = MemoryInstrument._states[self]
    if state.kind ~= "counter" then return MemoryInstrument._operation end
    if type(value) ~= "number" or value < 0 or value >= math.huge or value ~= value then
        return MemoryInstrument._invalid
    end
    local owner, series = state.owner, state.series
    if not owner or owner._closing then return MemoryInstrument._closed end
    if owner._busy then return MemoryInstrument._busy end
    local total = series.value + value
    if total >= math.huge then return MemoryInstrument._overflow end
    series.value = total
    return MemoryInstrument._accepted
end

--- Records a finite gauge or count/sum/min/max histogram observation.
--- @param value any Candidate finite observation.
--- @return SyncResult result Recorded, overflow, closed, busy or malformed outcome.
function MemoryInstrument:record(value)
    local state = MemoryInstrument._states[self]
    if state.kind == "counter" then return MemoryInstrument._operation end
    if type(value) ~= "number" or value <= -math.huge or value >= math.huge or value ~= value then
        return MemoryInstrument._invalid
    end
    local owner, series = state.owner, state.series
    if not owner or owner._closing then return MemoryInstrument._closed end
    if owner._busy then return MemoryInstrument._busy end
    if state.kind == "gauge" then
        series.value = value
    else
        local sum = series.sum + value
        if series.count >= limits:get("sequenceValue") or sum <= -math.huge or sum >= math.huge then
            return MemoryInstrument._overflow
        end
        if series.boundaries then
            local index = 1
            while index <= #series.boundaries and value > series.boundaries[index] do index = index + 1 end
            series.bucketCounts[index] = series.bucketCounts[index] + 1
        end
        series.count, series.sum = series.count + 1, sum
        if series.minimum == nil or value < series.minimum then series.minimum = value end
        if series.maximum == nil or value > series.maximum then series.maximum = value end
    end
    return MemoryInstrument._accepted
end

--- Reads the immutable observation kind after retirement as well as while live.
--- @return "counter"|"gauge"|"histogram" kind Declared metric kind.
function MemoryInstrument:getKind()
    return MemoryInstrument._states[self].kind
end

--- Reports whether the owning meter can currently accept observations.
--- @return boolean enabled Whether the meter is live and not performing guarded work.
function MemoryInstrument:isEnabled()
    local owner = MemoryInstrument._states[self].owner
    return owner ~= nil and not owner._closing and not owner._busy
end

return MemoryMeter
