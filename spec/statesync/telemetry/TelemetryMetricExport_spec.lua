--- Exercises host-driven local metric history with independently owned borrowed resources.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Meter = require("statesync.telemetry.MemoryMeter")
local Exporter = require("statesync.telemetry.exporter.MemoryExporter")
local Logging = require("statesync.telemetry.logging.Logging")
local Telemetry = require("statesync.telemetry.Telemetry")

--- @class SyncTelemetryMetricExportClock:SyncClock
--- @field time number Deterministic source-domain time.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncTelemetryMetricExportClock", Clock)

--- Reads controlled monotonic time.
--- @return number seconds Current fixture observation.
function TestClock:now()
    return self.time
end

--- Registers focused host/exporter/source ownership cases.
--- @return nil
describe("Telemetry metric export", function()
    local budget, clock, completions, meter, exporter, host, driver, prior, claim, release
    local extraMeter, extraExporter
    local additionalMeters, additionalExporters

    --- Creates independent owners and one constructed host with an exclusive driver.
    --- @return nil
    before_each(function()
        prior = Logging._current
        Logging._current = Logging._capture({})
        budget = Budget:new({ limits = Limits:new({
            items = 1024, bytes = 1048576, handles = 16, observers = 16,
        }) })
        clock = Clock.new(TestClock)
        clock.time = 0
        completions = Completions:new({ budget = budget, maximumHandles = 8, maximumObservers = 8 })
        meter = Meter:new({ budget = budget, name = "game", maximumInstruments = 2, maximumSeries = 2 })
        exporter = Exporter:new({ budget = budget, meter = meter, clock = clock, maximumFrames = 2 })
        host = Telemetry:new({ budget = budget, completions = completions, metricExporter = exporter })
        driver = {}
        assert.is_true(host:claimDriver(driver).ok)
        claim = Exporter.claimDriver
        release = Exporter.releaseDriver
        extraMeter, extraExporter = nil, nil
        additionalMeters, additionalExporters = {}, {}
    end)

    --- Starts the host and retires its caller-owned startup handle.
    --- @return nil
    local function start()
        local started = assert(host:start(driver).value)
        assert.is_true(host:update(driver).ok)
        assert.is_true(started:result().ok)
        assert.is_true(started:dispose().ok)
    end

    --- Retires host claims before its borrowed owners and restores injected methods.
    --- @return nil
    after_each(function()
        Exporter.claimDriver, Exporter.releaseDriver = claim, release
        if host:status().state == "running" then
            local stopped = assert(host:stop(driver).value)
            assert.is_true(host:update(driver).ok)
            assert.is_true(stopped:result().ok)
            assert.is_true(stopped:dispose().ok)
        end
        if host:status().state ~= "disposed" then
            if host:status().driverClaimed then assert.is_true(host:releaseDriver(driver).ok) end
            assert.is_true(host:dispose().ok)
        end
        if extraExporter then assert.is_true(extraExporter:dispose().ok) end
        if extraMeter then assert.is_true(extraMeter:dispose().ok) end
        for _, owner in ipairs(additionalExporters) do assert.is_true(owner:dispose().ok) end
        for _, owner in ipairs(additionalMeters) do assert.is_true(owner:dispose().ok) end
        assert.is_true(exporter:dispose().ok)
        assert.is_true(meter:dispose().ok)
        assert.is_true(completions:dispose().ok)
        clock:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
        Logging._current = prior
    end)

    --- The host drives one explicitly supplied source and preserves borrowed owners on stop.
    --- @return nil
    it("drives the claimed exporter without treating flush as a metric barrier", function()
        local counter = meter:createCounter("requests")
        assert.is_true(counter:add(1).ok)
        assert.equals("memory", host:status().metricExport)
        assert.equals("metric_exporter_driver_mismatch", exporter:update().error)
        assert.equals("metric_exporter_driver_claimed", exporter:dispose().error)
        assert.equals("meter_lifecycle_claimed", meter:dispose().error)
        start()
        assert.equals(0, exporter:status().frames)
        assert.is_true(host:update(driver).ok)
        assert.equals(1, exporter:readPage().value.frames[1].series[1].value)
        assert.is_true(counter:add(2).ok)
        local flushed = assert(host:flush(driver).value)
        assert.is_true(host:update(driver).ok)
        assert.is_true(flushed:result().ok)
        assert.is_true(flushed:dispose().ok)
        assert.equals(1, exporter:readPage().value.frames[1].series[1].value)
        clock.time = 1
        assert.is_true(host:update(driver).ok)
        assert.equals(3, exporter:readPage().value.frames[2].series[1].value)
    end)

    --- A fault surfaces through host update without preventing an already-admitted stop decision.
    --- @return nil
    it("surfaces exporter failure while allowing host shutdown", function()
        start()
        clock.time = 1
        assert.is_true(host:update(driver).ok)
        clock.time = 0
        local failure = host:update(driver)
        assert.equals("telemetry_metric_export_failed", failure.error)
        assert.equals("clock_regressed", failure.value)
        local stopped = assert(host:stop(driver).value)
        assert.equals("telemetry_metric_export_failed", host:update(driver).error)
        assert.is_true(stopped:result().ok)
        assert.is_true(stopped:dispose().ok)
        assert.equals("stopped", host:status().state)
        assert.is_true(host:update(driver).ok)
    end)

    --- The exact host driver can capture a local snapshot without waiting for its periodic interval.
    --- @return nil
    it("captures the selected meter immediately without making a log barrier", function()
        assert.equals("telemetry_driver_mismatch", host:captureMetrics({}).error)
        assert.equals("telemetry_invalid_state", host:captureMetrics(driver).error)
        local counter = meter:createCounter("requests")
        start()
        assert.is_true(counter:add(1).ok)
        assert.is_true(host:update(driver).ok)
        assert.is_true(counter:add(2).ok)
        meter._busy = true
        local failure = host:captureMetrics(driver)
        meter._busy = false
        assert.equals("telemetry_metric_export_failed", failure.error)
        assert.equals("meter_in_use", failure.value)
        assert.equals("captured", host:captureMetrics(driver).value)
        local page = exporter:readPage().value
        assert.equals(1, page.frames[1].series[1].value)
        assert.equals(3, page.frames[2].series[1].value)
        assert.is_true(host:update(driver).ok)
        assert.equals(2, exporter:status().frames)
    end)

    --- Creates a second independent source after releasing the fixture's single-exporter host.
    --- @return nil
    local function prepareMultiple()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        extraMeter = Meter:new({ budget = budget, name = "second", maximumInstruments = 1, maximumSeries = 1 })
        extraExporter = Exporter:new({ budget = budget, meter = extraMeter, clock = clock, maximumFrames = 2 })
    end

    --- Multiple exporters share bounded host driving while preserving independent source lifetimes.
    --- @return nil
    it("drives multiple independent meters fairly and captures a chosen index", function()
        prepareMultiple()
        local selection = { exporter, extraExporter }
        host = Telemetry:new({ budget = budget, completions = completions, metricExporters = selection })
        selection[1], selection[2] = extraExporter, exporter
        assert.is_true(host:claimDriver(driver).ok)
        assert.equals(2, host:status().metricExportCount)
        local first, second = meter:createCounter("first"), extraMeter:createCounter("second")
        assert.is_true(first:add(1).ok)
        assert.is_true(second:add(2).ok)
        start()
        assert.equals("metric_exporter_driver_claimed", extraExporter:dispose().error)
        assert.equals("meter_lifecycle_claimed", extraMeter:dispose().error)
        assert.is_true(host:update(driver).ok)
        assert.equals(1, exporter:status().frames)
        assert.equals(0, extraExporter:status().frames)
        assert.is_true(host:update(driver).ok)
        assert.equals(1, extraExporter:status().frames)
        assert.is_true(second:add(3).ok)
        for _, invalid in ipairs({ 0, 3, 1.5, math.huge, 0 / 0, false }) do
            assert.equals("invalid_telemetry_metric_export_index", host:captureMetrics(driver, invalid).error)
        end
        assert.equals("captured", host:captureMetrics(driver, 2).value)
        assert.equals(5, extraExporter:readPage().value.frames[2].series[1].value)
    end)

    --- A failed exporter does not starve the next selected exporter.
    --- @return nil
    it("reports the failing exporter index and continues round-robin driving", function()
        prepareMultiple()
        host = Telemetry:new({ budget = budget, completions = completions, metricExporters = { exporter, extraExporter } })
        assert.is_true(host:claimDriver(driver).ok)
        start()
        meter._busy = true
        local failed = host:update(driver)
        meter._busy = false
        assert.equals("telemetry_metric_export_failed", failed.error)
        assert.equals(1, failed.value.index)
        assert.equals("meter_in_use", failed.value.error)
        assert.is_true(host:update(driver).ok)
        assert.equals(1, extraExporter:status().frames)
    end)

    --- A rejected later acquisition must not leak the earlier source or exporter claims.
    --- @return nil
    it("rolls back earlier claims when a later exporter refuses acquisition", function()
        prepareMultiple()
        --- Refuses only the second exporter's claim.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Proposed driver.
        --- @return SyncResult result Injected refusal or normal claim.
        Exporter.claimDriver = function(owner, identity)
            if rawequal(owner, extraExporter) then return Result.failure("injected") end
            return claim(owner, identity)
        end
        local ok = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporters = { exporter, extraExporter },
        })
        Exporter.claimDriver = claim
        assert.is_false(ok)
        assert.is_false(exporter:status().driverClaimed)
        assert.is_false(extraExporter:status().driverClaimed)
        assert.is_nil(meter._lifecycle)
        assert.is_nil(extraMeter._lifecycle)
    end)

    --- A later claim cannot replace an earlier exporter's source after its initial validation.
    --- @return nil
    it("revalidates every source after all exporter claims are acquired", function()
        prepareMultiple()
        --- Changes the first exporter's source while acquiring the second claim.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Proposed driver.
        --- @return SyncResult result Normal claim result.
        Exporter.claimDriver = function(owner, identity)
            local result = claim(owner, identity)
            if rawequal(owner, extraExporter) then exporter._meter = extraMeter end
            return result
        end
        local ok = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporters = { exporter, extraExporter },
        })
        Exporter.claimDriver = claim
        exporter._meter = meter
        assert.is_false(ok)
        assert.is_false(exporter:status().driverClaimed)
        assert.is_false(extraExporter:status().driverClaimed)
        assert.is_nil(meter._lifecycle)
        assert.is_nil(extraMeter._lifecycle)
    end)

    --- The maximum-sized selection runs each exporter once per full round and rejects one more.
    --- @return nil
    it("enforces the eight-exporter bound without starving the final selection", function()
        prepareMultiple()
        local selection = { exporter, extraExporter }
        for index = 3, 9 do
            local source = Meter:new({
                budget = budget, name = "meter" .. index, maximumInstruments = 1, maximumSeries = 1,
            })
            local history = Exporter:new({ budget = budget, meter = source, clock = clock, maximumFrames = 1 })
            additionalMeters[#additionalMeters + 1] = source
            additionalExporters[#additionalExporters + 1] = history
            selection[index] = history
        end
        local rejected = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporters = selection,
        })
        assert.is_false(rejected)
        selection[9] = nil
        host = Telemetry:new({ budget = budget, completions = completions, metricExporters = selection })
        assert.is_true(host:claimDriver(driver).ok)
        assert.equals(8, host:status().metricExportCount)
        start()
        for _ = 1, 8 do assert.is_true(host:update(driver).ok) end
        for index = 1, 8 do assert.equals(1, selection[index]:status().frames) end
    end)

    --- Retirement preserves only the remaining claims when a later release fails.
    --- @return nil
    it("retries partial multi-exporter retirement without reclaiming prior releases", function()
        prepareMultiple()
        host = Telemetry:new({ budget = budget, completions = completions, metricExporters = { exporter, extraExporter } })
        assert.is_true(host:claimDriver(driver).ok)
        assert.is_true(host:releaseDriver(driver).ok)
        local failures = 1
        --- Refuses the second exporter's first release.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Exact driver.
        --- @return SyncResult result Injected refusal or normal release.
        Exporter.releaseDriver = function(owner, identity)
            if rawequal(owner, extraExporter) and failures > 0 then
                failures = failures - 1
                return Result.failure("injected")
            end
            return release(owner, identity)
        end
        assert.equals("telemetry_disposal_failed", host:dispose().error)
        assert.is_false(exporter:status().driverClaimed)
        assert.is_nil(meter._lifecycle)
        assert.is_true(extraExporter:status().driverClaimed)
        assert.equals("meter_lifecycle_claimed", extraMeter:dispose().error)
        assert.is_true(host:dispose().ok)
    end)

    --- Duplicate exporters, duplicate sources and malformed lists are rejected before claims.
    --- @return nil
    it("rejects ambiguous or unbounded exporter selections", function()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        extraExporter = Exporter:new({ budget = budget, meter = meter, clock = clock, maximumFrames = 1 })
        for _, selection in ipairs({
            {}, { exporter, exporter }, { exporter, extraExporter }, { [1] = exporter, [3] = extraExporter },
            { exporter, exporter, exporter, exporter, exporter, exporter, exporter, exporter, exporter },
        }) do
            local ok = pcall(Telemetry.new, Telemetry, {
                budget = budget, completions = completions, metricExporters = selection,
            })
            assert.is_false(ok)
        end
        local ok = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporter = exporter, metricExporters = { exporter },
        })
        assert.is_false(ok)
        assert.is_false(exporter:status().driverClaimed)
        assert.is_nil(meter._lifecycle)
    end)

    --- A failed exporter claim must roll back an already acquired source lifetime.
    --- @return nil
    it("rolls back the meter claim if exporter ownership cannot be acquired", function()
        local other = Meter:new({ budget = budget, name = "other", maximumInstruments = 1, maximumSeries = 1 })
        local history = Exporter:new({ budget = budget, meter = other, clock = clock, maximumFrames = 1 })
        local before = budget:getActiveReservations()
        --- Rejects only the independently constructed exporter's driver claim.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Proposed exact driver identity.
        --- @return SyncResult result Injected refusal or normal claim.
        Exporter.claimDriver = function(owner, identity)
            if rawequal(owner, history) then return Result.failure("injected_claim_failure") end
            return claim(owner, identity)
        end
        local ok = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporter = history,
        })
        Exporter.claimDriver = claim
        assert.is_false(ok)
        assert.is_nil(other._lifecycle)
        assert.is_false(history:status().driverClaimed)
        assert.equals(before, budget:getActiveReservations())
        assert.is_true(history:dispose().ok)
        assert.is_true(other:dispose().ok)
    end)

    --- Host retirement retries a failed exporter release before freeing the source claim.
    --- @return nil
    it("retains both claims until an interrupted release can be retried", function()
        assert.is_true(host:releaseDriver(driver).ok)
        local failures = 1
        --- Rejects the selected exporter's first driver release.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Exact driver identity.
        --- @return SyncResult result Injected refusal or normal release.
        Exporter.releaseDriver = function(owner, identity)
            if rawequal(owner, exporter) and failures > 0 then
                failures = failures - 1
                return Result.failure("injected_release_failure")
            end
            return release(owner, identity)
        end
        assert.equals("telemetry_disposal_failed", host:dispose().error)
        assert.is_true(exporter:status().driverClaimed)
        assert.equals("meter_lifecycle_claimed", meter:dispose().error)
        assert.is_true(host:dispose().ok)
        assert.is_false(exporter:status().driverClaimed)
    end)

    --- A changed source during claim cannot be mistaken for the originally claimed meter.
    --- @return nil
    it("rejects a source swapped while the exporter claim is acquired", function()
        local first = Meter:new({ budget = budget, name = "first", maximumInstruments = 1, maximumSeries = 1 })
        local second = Meter:new({ budget = budget, name = "second", maximumInstruments = 1, maximumSeries = 1 })
        local history = Exporter:new({ budget = budget, meter = first, clock = clock, maximumFrames = 1 })
        --- Swaps the source immediately after the exact exporter claim.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Proposed driver.
        --- @return SyncResult result Normal claim result.
        Exporter.claimDriver = function(owner, identity)
            local result = claim(owner, identity)
            if rawequal(owner, history) then owner._meter = second end
            return result
        end
        local ok = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporter = history,
        })
        Exporter.claimDriver = claim
        assert.is_false(ok)
        assert.is_nil(first._lifecycle)
        assert.is_nil(second._lifecycle)
        assert.is_false(history:status().driverClaimed)
        assert.is_true(history:dispose().ok)
        assert.is_true(first:dispose().ok)
        assert.is_true(second:dispose().ok)
    end)

    --- Selection must reject a live exporter whose budget is not the host's exact budget.
    --- @return nil
    it("rejects an exporter and source from a different budget", function()
        local foreign = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1048576 }) })
        local other = Meter:new({ budget = foreign, name = "other", maximumInstruments = 1, maximumSeries = 1 })
        local history = Exporter:new({ budget = foreign, meter = other, clock = clock, maximumFrames = 1 })
        local ok = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporter = history,
        })
        assert.is_false(ok)
        assert.is_nil(other._lifecycle)
        assert.is_false(history:status().driverClaimed)
        assert.is_true(history:dispose().ok)
        assert.is_true(other:dispose().ok)
        assert.is_true(foreign:dispose().ok)
    end)

    --- A changed clock source during claim cannot silently alter the selected sampling domain.
    --- @return nil
    it("rejects a clock source swapped while the exporter claim is acquired", function()
        local other = Meter:new({ budget = budget, name = "other", maximumInstruments = 1, maximumSeries = 1 })
        local history = Exporter:new({ budget = budget, meter = other, clock = clock, maximumFrames = 1 })
        local alternate = Clock.new(TestClock)
        alternate.time = 0
        --- Swaps the guarded clock source immediately after the exact exporter claim.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Proposed driver.
        --- @return SyncResult result Normal claim result.
        Exporter.claimDriver = function(owner, identity)
            local result = claim(owner, identity)
            if rawequal(owner, history) then owner._clock._source = alternate end
            return result
        end
        local ok = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporter = history,
        })
        Exporter.claimDriver = claim
        assert.is_false(ok)
        assert.is_nil(other._lifecycle)
        assert.is_false(history:status().driverClaimed)
        assert.is_true(history:dispose().ok)
        assert.is_true(other:dispose().ok)
        alternate:dispose()
    end)

    --- A constructor with an interrupted rollback returns the fenced cleanup owner.
    --- @return nil
    it("retains a failed constructor rollback for explicit cleanup", function()
        local other = Meter:new({ budget = budget, name = "other", maximumInstruments = 1, maximumSeries = 1 })
        local history = Exporter:new({ budget = budget, meter = other, clock = clock, maximumFrames = 1 })
        --- Acquires the claim, then interrupts the constructor before it can verify it.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Proposed driver.
        --- @return SyncResult result Normal claim result for other exporters.
        Exporter.claimDriver = function(owner, identity)
            local result = claim(owner, identity)
            if rawequal(owner, history) then error("injected claim interruption") end
            return result
        end
        --- Refuses the first attempted release of the interrupted claim.
        --- @param owner SyncMemoryExporter Candidate exporter.
        --- @param identity table Exact driver.
        --- @return SyncResult result Injected refusal or normal release.
        Exporter.releaseDriver = function(owner, identity)
            if rawequal(owner, history) then return Result.failure("injected_release_failure") end
            return release(owner, identity)
        end
        local ok, partial = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, metricExporter = history,
        })
        Exporter.claimDriver, Exporter.releaseDriver = claim, release
        assert.is_false(ok)
        assert.is_true(Class.isInstance(partial, Telemetry))
        assert.is_true(history:status().driverClaimed)
        assert.equals("meter_lifecycle_claimed", other:dispose().error)
        assert.is_true(partial:dispose().ok)
        assert.is_false(history:status().driverClaimed)
        assert.is_true(history:dispose().ok)
        assert.is_true(other:dispose().ok)
    end)
end)
