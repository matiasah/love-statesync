--- Exercises bounded in-process metric aggregation, inspection and retirement.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local Meter = require("statesync.telemetry.Meter")
local Instrument = require("statesync.telemetry.MetricInstrument")
local MemoryMeter = require("statesync.telemetry.MemoryMeter")
local NoopMeter = require("statesync.telemetry.NoopMeter")
local AllocationProbe = require("spec.support.AllocationProbe")

--- @class SyncMemoryMeterFaultLogger:SyncNoopLogger
--- @field remaining integer Injected retirement failures.
--- @field target SyncMemoryMeter? Borrowed reentrancy fixture.
--- @field nested SyncResult? Nested retirement result.
--- @diagnostic disable-next-line: assign-type-mismatch
local FaultLogger = Class.define("SyncMemoryMeterFaultLogger", NoopLogger)

--- Attempts recursive cleanup and fails once before completing retirement.
--- @return nil
function FaultLogger:dispose()
    if self.target then
        local target = self.target
        self.target = nil
        self.nested = target:dispose()
    end
    if self.remaining > 0 then
        self.remaining = self.remaining - 1
        error("injected_logger_fault")
    end
    NoopLogger.dispose(self)
end

--- Registers focused active-memory metric behavior.
--- @return nil
describe("MemoryMeter", function()
    local budget, meter

    --- Reserves ample logical bytes for three declarations and five series.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 20, bytes = 100000 }) })
        meter = MemoryMeter:new({
            budget = budget, name = "game.simulation", maximumInstruments = 3, maximumSeries = 5,
        })
    end)

    --- Requires all test-owned metric and budget obligations to retire.
    --- @return nil
    after_each(function()
        assert.is_true(meter:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Checks three semantic kinds, independent labels and copied snapshot data.
    --- @return nil
    it("aggregates bound series and returns independent snapshots", function()
        assert.equals(meter, Meter.validate(meter))
        local counter = meter:createCounter("game.bytes", { unit = "By" })
        local labels = { direction = "in", phase = "simulation" }
        local bound = counter:bind(labels)
        labels.direction = "out"
        assert.equals(bound, counter:bind({ phase = "simulation", direction = "in" }))
        assert.equals(bound, Instrument.validate(bound))
        assert.is_true(bound:isEnabled())
        assert.equals("recorded", bound:add(1.5).value)
        assert.is_true(bound:add(2).ok)
        local gauge = meter:createGauge("game.queue")
        local histogram = meter:createHistogram("game.duration")
        assert.is_true(gauge:record(-4).ok)
        assert.is_true(histogram:record(3).ok)
        assert.is_true(histogram:record(-2).ok)
        local snapshot = meter:snapshot().value
        assert.equals(0, snapshot[1].value)
        assert.equals(3.5, snapshot[2].value)
        assert.equals("in", snapshot[2].attributes.direction)
        assert.equals(-4, snapshot[3].value)
        assert.equals(2, snapshot[4].count)
        assert.equals(1, snapshot[4].sum)
        assert.equals(-2, snapshot[4].minimum)
        assert.equals(3, snapshot[4].maximum)
        snapshot[2].attributes.direction = "changed"
        snapshot[2].value = 100
        local again = meter:snapshot().value
        assert.equals("in", again[2].attributes.direction)
        assert.equals(3.5, again[2].value)
        assert.equals("game.simulation", meter:getScope())
    end)

    --- A borrower can protect source lifetime without blocking ordinary metric observations.
    --- @return nil
    it("protects a claimed source until its exact lifecycle borrower releases it", function()
        local owner, other = {}, {}
        assert.equals("invalid_meter_lifecycle", meter:claimLifecycle(false).error)
        assert.is_true(meter:claimLifecycle(owner).ok)
        assert.is_true(meter:claimLifecycle(owner).ok)
        assert.equals("meter_lifecycle_claimed", meter:claimLifecycle(other).error)
        assert.equals("meter_lifecycle_claimed", meter:dispose().error)
        assert.is_true(meter:createCounter("requests"):add(2).ok)
        assert.equals(2, meter:snapshot().value[1].value)
        assert.equals("meter_lifecycle_mismatch", meter:releaseLifecycle(other).error)
        assert.is_true(meter:releaseLifecycle(owner).ok)
    end)

    --- Counts boundary-inclusive observations in independent disjoint buckets.
    --- @return nil
    it("captures bounded histogram boundaries and independent bucket snapshots", function()
        local boundaries = { -1, 0, 10 }
        local histogram = meter:createHistogram("game.duration", { boundaries = boundaries })
        boundaries[1] = -100
        assert.equals(histogram, meter:createHistogram("game.duration", { boundaries = { -1, 0, 10 } }))
        local labeled = histogram:bind({ phase = "simulation" })
        for _, value in ipairs({ -2, -1, 0, 5, 10, 20 }) do
            assert.is_true(histogram:record(value).ok)
        end
        assert.is_true(labeled:record(20).ok)
        local snapshot = meter:snapshot().value
        assert.same({ -1, 0, 10 }, snapshot[1].boundaries)
        assert.same({ 2, 1, 2, 1 }, snapshot[1].bucketCounts)
        assert.same({ 0, 0, 0, 1 }, snapshot[2].bucketCounts)
        assert.equals(6, snapshot[1].count)
        assert.equals(32, snapshot[1].sum)
        snapshot[1].boundaries[1], snapshot[1].bucketCounts[1] = -999, 999
        local again = meter:snapshot().value
        assert.same({ -1, 0, 10 }, again[1].boundaries)
        assert.same({ 2, 1, 2, 1 }, again[1].bucketCounts)
    end)

    --- Invalid boundaries are rejected consistently even when the meter is disabled.
    --- @return nil
    it("validates bucket declarations and preserves empty-boundary semantics", function()
        local disabled = NoopMeter:new({ budget = budget, name = "game.disabled" })
        for _, candidate in ipairs({
            { 1, 1 }, { 2, 1 }, { math.huge }, { 0 / 0 }, { [2] = 1 }, setmetatable({}, {}),
        }) do
            --- Attempts malformed boundaries on both live and disabled providers.
            --- @return nil
            local function invalid()
                meter:createHistogram("game.invalid", { boundaries = candidate })
            end
            assert.has_error(invalid, "invalid_metric_boundaries")
            --- Rejects the same malformed declaration without enabling recording.
            --- @return nil
            assert.has_error(function()
                disabled:createHistogram("game.invalid", { boundaries = candidate })
            end, "invalid_metric_boundaries")
        end
        local excess = {}
        for index = 1, Limits.bootstrap():get("metricHistogramBoundaries") + 1 do excess[index] = index end
        --- Refuses a boundary sequence above the bootstrap ceiling.
        --- @return nil
        assert.has_error(function()
            meter:createHistogram("game.invalid", { boundaries = excess })
        end, "metric_boundary_limit")
        table.remove(excess)
        assert.is_not_nil(disabled:createHistogram("game.maximum", { boundaries = excess }))
        --- Rejects histogram-only options on counters.
        --- @return nil
        assert.has_error(function()
            meter:createCounter("game.counter", { boundaries = {} })
        end, "invalid_metric_option")
        --- Disabled gauges enforce the same histogram-only option boundary.
        --- @return nil
        assert.has_error(function()
            disabled:createGauge("game.gauge", { boundaries = {} })
        end, "invalid_metric_option")
        local histogram = meter:createHistogram("game.empty", { boundaries = {} })
        assert.is_true(histogram:record(-4).ok)
        assert.same({ 1 }, meter:snapshot().value[1].bucketCounts)
        --- Missing buckets and an explicitly empty boundary list are different declarations.
        --- @return nil
        assert.has_error(function() meter:createHistogram("game.empty") end, "metric_declaration_conflict")
        assert.equals("filtered", disabled:createHistogram("game.empty", { boundaries = {} }):record(1).value)
        assert.is_true(disabled:dispose().ok)
    end)

    --- Refuses malformed input and arithmetic exhaustion without changing prior aggregates.
    --- @return nil
    it("rejects invalid observations and finite-sum overflow atomically", function()
        local counter = meter:createCounter("game.counter")
        local gauge = meter:createGauge("game.gauge")
        local histogram = meter:createHistogram("game.histogram", { boundaries = { 0 } })
        assert.equals("invalid_metric_value", counter:add(-1).error)
        assert.equals("invalid_metric_value", gauge:record(math.huge).error)
        assert.equals("invalid_metric_value", histogram:record(0 / 0).error)
        assert.equals("invalid_metric_operation", counter:record(1).error)
        assert.equals("invalid_metric_operation", gauge:add(1).error)
        local largest = 1.7976931348623157e308
        assert.is_true(counter:add(largest).ok)
        assert.equals("metric_overflow", counter:add(largest).error)
        assert.is_true(histogram:record(largest).ok)
        assert.equals("metric_overflow", histogram:record(largest).error)
        local snapshot = meter:snapshot().value
        assert.equals(largest, snapshot[1].value)
        assert.is_nil(snapshot[2].value)
        assert.equals(1, snapshot[3].count)
        assert.equals(largest, snapshot[3].sum)
        assert.same({ 0, 1 }, snapshot[3].bucketCounts)
    end)

    --- Enforces independent declaration and label-set admission without stealing existing series.
    --- @return nil
    it("bounds and interns declarations and static semantic label sets", function()
        local first = meter:createCounter("game.counter", { unit = "By" })
        assert.equals(first, meter:createCounter("game.counter", { unit = "By" }))
        --- Changes the meaning of an already declared name.
        --- @return nil
        assert.has_error(function() meter:createGauge("game.counter") end, "metric_declaration_conflict")
        --- Supplies a forbidden identity-like label.
        --- @return nil
        assert.has_error(function() first:bind({ address = "127.0.0.1" }) end, "invalid_metric_attribute")
        local labeled = first:bind({ class = "a1:b" })
        assert.is_not.equal(labeled, first:bind({ class = "a", phase = "b" }))
        meter:createGauge("game.gauge")
        meter:createHistogram("game.histogram")
        --- Attempts one more distinct label set than the reserved series ceiling.
        --- @return nil
        assert.has_error(function() first:bind({ class = "other" }) end, "metric_series_capacity")
        --- Attempts a fourth declared metric.
        --- @return nil
        assert.has_error(function() meter:createGauge("game.extra") end, "metric_instrument_capacity")
        assert.equals(5, #meter:snapshot().value)
    end)

    --- Invalid limits never silently become default capacities.
    --- @return nil
    it("rejects malformed or unavailable cold capacity", function()
        --- Attempts to substitute false for a numeric limit.
        --- @return nil
        assert.has_error(function()
            MemoryMeter:new({ budget = budget, name = "bad", maximumInstruments = false })
        end, "invalid_metric_instrument_limit")
        --- Attempts a reservation larger than the shared budget.
        --- @return nil
        assert.has_error(function()
            MemoryMeter:new({ budget = budget, name = "too.large", maximumInstruments = 3, maximumSeries = 10 })
        end, "meter_capacity_unavailable")
        assert.equals(1, budget:getActiveReservations())
    end)

    --- Charges for scope, descriptors, canonical labels and bounded histogram arrays.
    --- @return nil
    it("reserves metadata, canonical labels and histogram arrays for every series", function()
        local bounds = Limits.bootstrap()
        local nameBytes = bounds:get("metricNameBytes")
        local valueBytes = bounds:get("metricAttributeBytes")
        local descriptor = nameBytes + bounds:get("metricUnitBytes") + bounds:get("metricDescriptionBytes")
        local labelAndIdentity = 2 * (nameBytes + valueBytes)
            + #tostring(nameBytes) + #tostring(valueBytes) + 2
        local boundaries = bounds:get("metricHistogramBoundaries")
        local required = nameBytes + 3 * (descriptor + 8 * boundaries)
            + 5 * (bounds:get("metricAttributes") * labelAndIdentity + 8 * (boundaries + 1))
        assert.is_true(budget:getUsage("bytes") >= required)
    end)

    --- Failed cleanup fences capabilities and retains accounting until an explicit retry.
    --- @return nil
    it("fences observations through reentrant and failed disposal", function()
        local counter = meter:createCounter("game.counter")
        local logger = setmetatable(meter.logger, FaultLogger)
        logger.remaining, logger.target = 1, meter
        assert.equals("meter_disposal_failed", meter:dispose().error)
        assert.equals("meter_in_use", logger.nested.error)
        assert.equals("meter_closed", counter:add(1).error)
        assert.is_false(counter:isEnabled())
        assert.equals("counter", counter:getKind())
        assert.equals("meter_closed", meter:snapshot().error)
        assert.equals(1, budget:getActiveReservations())
        assert.is_true(meter:dispose().ok)
        assert.equals("meter_closed", counter:add(1).error)
        --- A retained capability cannot create a new live binding after owner retirement.
        --- @return nil
        assert.has_error(function() counter:bind() end, "meter_closed")
    end)

    --- A retained retired capability must not retain its former meter or diagnostic owner.
    --- @return nil
    it("releases the retired owner graph while capabilities remain referenced", function()
        local counter = meter:createCounter("game.counter"):bind({ class = "Probe" })
        local references = setmetatable({ meter, meter.logger }, { __mode = "v" })
        assert.is_true(meter:dispose().ok)
        meter = nil
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_nil(references[1])
        assert.is_nil(references[2])
        assert.equals("meter_closed", counter:add(1).error)
        meter = MemoryMeter:new({
            budget = budget, name = "game.replacement", maximumInstruments = 3, maximumSeries = 5,
        })
    end)

    --- Measures the actual bound methods without allocating per-observation metadata.
    --- @return nil
    it("keeps warmed active observations below the 4 KiB heap guard", function()
        local counter = meter:createCounter("game.counter"):bind({ direction = "in" })
        local gauge = meter:createGauge("game.gauge")
        local histogram = meter:createHistogram("game.histogram", { boundaries = { -1, 0, 1 } })
        local recorded = counter:add(0)
        --- Records through all three bound active capabilities.
        --- @param count integer Fixed complete recording iterations.
        --- @return nil
        local function record(count)
            for _ = 1, count do
                if counter:add(1) ~= recorded or gauge:record(-2) ~= recorded
                    or histogram:record(0.5) ~= recorded then error("active_metric_changed") end
            end
        end
        local completed, growth = AllocationProbe.measure(record, 10000)
        assert.is_true(completed)
        assert.is_true(growth <= 4, ("active metric recording grew %.3f KiB; limit 4 KiB"):format(growth))
    end)
end)
