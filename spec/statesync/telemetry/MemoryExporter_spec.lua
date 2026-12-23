--- Exercises explicit bounded metric history sampling and inspection.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local MemoryMeter = require("statesync.telemetry.MemoryMeter")
local MemoryExporter = require("statesync.telemetry.exporter.MemoryExporter")

--- @class SyncMetricHistoryTestClock:SyncClock
--- @field time number Supplied local observation.
--- @field reads integer Number of source observations.
--- @field exporter SyncMemoryExporter? Borrowed reentrancy fixture.
--- @field nested SyncResult? Nested update refusal.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncMetricHistoryTestClock", Clock)

--- Creates a deterministic class-owned test source.
--- @return SyncMetricHistoryTestClock clock Open local source.
function TestClock:new()
    local clock = Clock.new(self)
    clock.time, clock.reads = 0, 0
    return clock
end

--- Samples only when explicitly driven and can attempt a nested update.
--- @return number seconds Current fixture observation.
function TestClock:now()
    self.reads = self.reads + 1
    if self.exporter then self.nested = self.exporter:update() end
    return self.time
end

--- @class SyncMetricHistoryFaultLogger:SyncNoopLogger
--- @field remaining integer Injected retirement failures.
--- @field exporter SyncMemoryExporter? Borrowed reentrancy fixture.
--- @field nested SyncResult? Nested retirement refusal.
--- @diagnostic disable-next-line: assign-type-mismatch
local FaultLogger = Class.define("SyncMetricHistoryFaultLogger", NoopLogger)

--- Attempts recursive cleanup and fails once before normal logger retirement.
--- @return nil
function FaultLogger:dispose()
    if self.exporter then
        local exporter = self.exporter
        self.exporter = nil
        self.nested = exporter:dispose()
    end
    if self.remaining > 0 then
        self.remaining = self.remaining - 1
        error("injected_logger_fault")
    end
    NoopLogger.dispose(self)
end

--- Registers focused history, deadline and ownership cases.
--- @return nil
describe("MemoryExporter", function()
    local budget, meter, clock, exporter

    --- Creates a small independent meter and two-frame history.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 100, bytes = 100000 }) })
        meter = MemoryMeter:new({
            budget = budget, name = "game.simulation", maximumInstruments = 2, maximumSeries = 3,
        })
        clock = TestClock:new()
        exporter = MemoryExporter:new({
            budget = budget, meter = meter, clock = clock, maximumFrames = 2, interval = 1,
        })
    end)

    --- Retires only fixture-owned objects and verifies all accounting is released.
    --- @return nil
    after_each(function()
        assert.is_true(exporter:dispose().ok)
        assert.is_true(meter:dispose().ok)
        clock:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- History snapshots are passive, separately owned, and expose an explicit eviction gap.
    --- @return nil
    it("samples one frame per due update and pages retained independent copies", function()
        local counter = meter:createCounter("game.bytes"):bind({ direction = "in" })
        assert.equals(0, clock.reads)
        assert.equals(0, exporter:status().frames)
        assert.equals(0, clock.reads)
        assert.is_true(counter:add(1).ok)
        assert.equals("captured", exporter:update().value)
        clock.time = 0.5
        assert.equals("waiting", exporter:update().value)
        assert.is_true(counter:add(2).ok)
        clock.time = 1
        assert.equals("captured", exporter:update().value)
        clock.time = 5
        assert.equals("captured", exporter:update().value)
        assert.equals(2, exporter:status().frames)
        local page = exporter:readPage({ after = 0, limit = 1 }).value
        assert.is_true(page.gap)
        assert.equals(1, #page.frames)
        assert.equals(2, page.frames[1].sequence)
        assert.equals(3, page.frames[1].series[2].value)
        assert.equals(2, page.cursor)
        page.frames[1].series[2].attributes.direction = "changed"
        page.frames[1].series[2].value = 100
        local again = exporter:readPage({ after = 1 }).value
        assert.equals("in", again.frames[1].series[2].attributes.direction)
        assert.equals(3, again.frames[1].series[2].value)
        assert.equals(3, again.frames[2].sequence)
        assert.equals(5, again.frames[2].time)
        assert.is_false(again.gap)
    end)

    --- Retained frames and returned pages each own independent histogram arrays.
    --- @return nil
    it("preserves histogram buckets independently across samples and pages", function()
        local histogram = meter:createHistogram("game.duration", { boundaries = { 0, 10 } })
        assert.is_true(histogram:record(0).ok)
        assert.is_true(exporter:update().ok)
        assert.is_true(histogram:record(11).ok)
        clock.time = 1
        assert.is_true(exporter:update().ok)
        local page = exporter:readPage().value
        assert.same({ 1, 0, 0 }, page.frames[1].series[1].bucketCounts)
        assert.same({ 1, 0, 1 }, page.frames[2].series[1].bucketCounts)
        page.frames[1].series[1].boundaries[1] = 99
        page.frames[2].series[1].bucketCounts[1] = 99
        local again = exporter:readPage().value
        assert.same({ 0, 10 }, again.frames[1].series[1].boundaries)
        assert.same({ 1, 0, 1 }, again.frames[2].series[1].bucketCounts)
    end)

    --- Clock regression and source retirement remain visible without corrupting retained samples.
    --- @return nil
    it("latches clock and source failures while preserving earlier history", function()
        meter:createGauge("game.queue"):record(2)
        assert.is_true(exporter:update().ok)
        clock.time = 1
        assert.is_true(exporter:update().ok)
        clock.time = 0.5
        assert.equals("clock_regressed", exporter:update().error)
        assert.equals("clock_regressed", exporter:status().fault)
        clock.time = 2
        assert.equals("clock_regressed", exporter:update().error)
        assert.equals(2, #exporter:readPage().value.frames)
    end)

    --- Retiring a borrowed source does not silently produce a successful empty sample.
    --- @return nil
    it("rejects a retired meter and fences nested source callbacks", function()
        clock.exporter = exporter
        assert.is_true(exporter:update().ok)
        assert.equals("metric_exporter_in_use", clock.nested.error)
        clock.exporter = nil
        assert.is_true(meter:dispose().ok)
        clock.time = 1
        assert.equals("metric_source_unavailable", exporter:update().error)
        assert.equals(1, #exporter:readPage().value.frames)
    end)

    --- A temporarily busy source must not permanently poison an otherwise live history.
    --- @return nil
    it("retries after source inspection is temporarily busy", function()
        meter._busy = true
        assert.equals("meter_in_use", exporter:update().error)
        assert.is_nil(exporter:status().fault)
        meter._busy = false
        assert.equals("captured", exporter:update().value)
        assert.equals(1, exporter:status().frames)
    end)

    --- A claimed exporter may be driven only by its exact owner and cannot be disposed until released.
    --- @return nil
    it("enforces exclusive driver ownership without changing unclaimed updates", function()
        local driver, other = {}, {}
        assert.equals("invalid_metric_exporter_driver", exporter:claimDriver(false).error)
        assert.is_true(exporter:claimDriver(driver).ok)
        assert.is_true(exporter:claimDriver(driver).ok)
        assert.equals("metric_exporter_driver_claimed", exporter:claimDriver(other).error)
        assert.equals("metric_exporter_driver_mismatch", exporter:update().error)
        assert.equals("metric_exporter_driver_mismatch", exporter:update(other).error)
        assert.equals("metric_exporter_driver_claimed", exporter:dispose().error)
        assert.equals(0, clock.reads)
        assert.is_true(exporter:status().driverClaimed)
        assert.equals("captured", exporter:update(driver).value)
        assert.equals("metric_exporter_driver_mismatch", exporter:releaseDriver(other).error)
        assert.is_true(exporter:releaseDriver(driver).ok)
        assert.is_false(exporter:status().driverClaimed)
        assert.equals("metric_exporter_driver_mismatch", exporter:update(driver).error)
        assert.equals("waiting", exporter:update().value)
    end)

    --- An immediate capture observes the current value and restarts the periodic interval.
    --- @return nil
    it("captures before the periodic deadline using the same exclusive driver", function()
        local counter = meter:createCounter("requests")
        local driver = {}
        assert.is_true(exporter:claimDriver(driver).ok)
        assert.is_true(counter:add(1).ok)
        assert.equals("captured", exporter:update(driver).value)
        clock.time = 0.5
        assert.is_true(counter:add(2).ok)
        assert.equals("metric_exporter_driver_mismatch", exporter:captureNow().error)
        assert.equals(1, clock.reads)
        assert.equals("captured", exporter:captureNow(driver).value)
        local page = exporter:readPage().value
        assert.equals(2, #page.frames)
        assert.equals(1, page.frames[1].series[1].value)
        assert.equals(3, page.frames[2].series[1].value)
        clock.time = 1
        assert.equals("waiting", exporter:update(driver).value)
        clock.time = 1.5
        assert.equals("captured", exporter:update(driver).value)
        assert.is_true(exporter:releaseDriver(driver).ok)
    end)

    --- An immediate capture cannot hide clock failures or publish a partial frame.
    --- @return nil
    it("preserves history and reports faults on immediate capture", function()
        clock.time = 1
        assert.is_true(exporter:update().ok)
        meter._busy = true
        assert.equals("meter_in_use", exporter:captureNow().error)
        meter._busy = false
        assert.equals(1, exporter:status().frames)
        clock.time = 0.5
        assert.equals("clock_regressed", exporter:captureNow().error)
        assert.equals(1, exporter:status().frames)
    end)

    --- Rejects malformed paging inputs and unrepresentable next deadlines.
    --- @return nil
    it("validates page cursors and finite clock deadlines", function()
        assert.equals("invalid_metric_history_cursor", exporter:readPage({ after = 1 }).error)
        assert.equals("invalid_metric_history_page_limit", exporter:readPage({ limit = 9 }).error)
        clock.time = 4294967296
        assert.equals("metric_history_time_exhausted", exporter:update().error)
        assert.equals(0, exporter:status().frames)
    end)

    --- Cleanup failure preserves accounting and excludes subsequent history mutation.
    --- @return nil
    it("fences failed and reentrant retirement until explicit retry", function()
        assert.is_true(exporter:update().ok)
        local logger = setmetatable(exporter.logger, FaultLogger)
        logger.remaining, logger.exporter = 1, exporter
        assert.equals("metric_exporter_disposal_failed", exporter:dispose().error)
        assert.equals("metric_exporter_in_use", logger.nested.error)
        assert.equals("metric_exporter_closed", exporter:update().error)
        assert.equals("metric_exporter_closed", exporter:readPage().error)
        assert.equals(2, budget:getActiveReservations())
        assert.is_true(exporter:dispose().ok)
    end)
end)
