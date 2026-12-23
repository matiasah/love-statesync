--- Exercises the telemetry host's borrowed active logging lifecycle and real route barriers.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Logging = require("statesync.telemetry.logging.Logging")
local Capture = require("statesync.telemetry.logging.LogCapture")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Pump = require("statesync.telemetry.logging.LogRoutePump")
local Telemetry = require("statesync.telemetry.Telemetry")
local Meter = require("statesync.telemetry.MemoryMeter")
local Exporter = require("statesync.telemetry.exporter.MemoryExporter")

--- @class SyncTelemetryLoggingTestClock:SyncClock
--- @field time number Deterministic source-domain time.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncTelemetryLoggingTestClock", Clock)

--- Reads the explicitly controlled source time.
--- @return number seconds Current source observation.
function TestClock:now()
    return self.time
end

--- Registers real-capture and real-adapter telemetry lifecycle cases.
--- @return nil
describe("Telemetry active logging", function()
    local budget, clock, completions, fanout, capture, pump, adapters, host, driver, handles, logger
    local prior, createHandle, fence, releaseDriver, claimDriver, pumpUpdate, metricUpdate, releaseCapture
    local metricMeter, metricExporter, secondMetricMeter, secondMetricExporter

    --- Creates an exclusively driven host with two independently owned memory destinations.
    --- @return nil
    before_each(function()
        prior = Logging._current
        Logging._current = Logging._capture({})
        budget = Budget:new({ limits = Limits:new({
            items = 8192, bytes = 2097152, handles = 32, observers = 32,
        }) })
        clock = Clock.new(TestClock)
        clock.time = 0
        completions = Completions:new({ budget = budget, maximumHandles = 16, maximumObservers = 16 })
        fanout = Fanout:new({
            budget = budget, streamId = "s1",
            routes = {
                { name = "first", maximumRecords = 8, maximumBytes = 8192, maximumBatchRecords = 1 },
                { name = "second", maximumRecords = 8, maximumBytes = 8192, maximumBatchRecords = 1 },
            },
        })
        capture = Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = fanout })
        adapters, handles = {}, {}
        for index = 1, 2 do
            local adapter = Memory:new({
                budget = budget, clock = clock, completions = completions, streamId = "s1",
                maximumRecords = 8, maximumBytes = 8192,
            })
            adapters[index] = adapter
            local started = assert(adapter:start().value)
            assert.is_true(adapter:update().ok)
            assert.is_true(started:result().ok)
            assert.is_true(started:dispose().ok)
        end
        pump = Pump:new({
            budget = budget, fanout = fanout, clock = clock, completions = completions,
            routes = {
                { name = "first", adapter = adapters[1] },
                { name = "second", adapter = adapters[2] },
            },
        })
        host = Telemetry:new({
            budget = budget, completions = completions, logging = { capture = capture, pump = pump },
        })
        driver = {}
        assert.is_true(host:claimDriver(driver).ok)
        createHandle, fence, releaseDriver, claimDriver =
            Completions.createHandle, Fanout.fenceAdmission, Pump.releaseDriver, Pump.claimDriver
        pumpUpdate = Pump.update
        metricUpdate = Exporter.update
        releaseCapture = Capture.releaseLifecycle
    end)

    --- Drives a caller-owned host handle until it has a terminal outcome.
    --- @param handle SyncHandle Pending completion returned by the host.
    --- @return SyncResult result Terminal completion outcome.
    local function finish(handle)
        for _ = 1, 96 do
            if handle:result() then return handle:result() end
            local progress = host:update(driver)
            assert.is_true(progress.ok, progress.error)
        end
        error("telemetry_logging_did_not_finish")
    end

    --- Starts the host and tracks its caller-owned handle.
    --- @return nil
    local function start()
        local admitted = host:start(driver)
        assert.is_true(admitted.ok)
        handles[#handles + 1] = admitted.value
        assert.is_true(finish(admitted.value).ok)
    end

    --- Retires all test owners in dependency order after each resolved case.
    --- @return nil
    after_each(function()
        Completions.createHandle, Fanout.fenceAdmission, Pump.releaseDriver, Pump.claimDriver =
            createHandle, fence, releaseDriver, claimDriver
        Pump.update = pumpUpdate
        Exporter.update = metricUpdate
        Capture.releaseLifecycle = releaseCapture
        if logger then logger:dispose(); logger = nil end
        if host:status().state == "running" then
            local admitted = host:stop(driver, { deadline = 10 })
            assert.is_true(admitted.ok)
            handles[#handles + 1] = admitted.value
            assert.is_true(finish(admitted.value).ok)
        end
        if host:status().state ~= "disposed" then
            if host:status().driverClaimed then assert.is_true(host:releaseDriver(driver).ok) end
            assert.is_true(host:dispose().ok)
        end
        if metricExporter then assert.is_true(metricExporter:dispose().ok); metricExporter = nil end
        if metricMeter then assert.is_true(metricMeter:dispose().ok); metricMeter = nil end
        if secondMetricExporter then assert.is_true(secondMetricExporter:dispose().ok); secondMetricExporter = nil end
        if secondMetricMeter then assert.is_true(secondMetricMeter:dispose().ok); secondMetricMeter = nil end
        assert.is_true(completions:update().ok)
        for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
        if pump:status().state ~= "disposed" then
            assert.is_true(pump:close().ok)
            for _ = 1, 16 do assert.is_true(pump:update().ok) end
            assert.is_true(pump:dispose().ok)
        end
        assert.is_true(capture:dispose().ok)
        for _, adapter in ipairs(adapters) do
            if adapter:status().state == "running" then
                local stopped = assert(adapter:stop().value)
                assert.is_true(adapter:update().ok)
                assert.is_true(stopped:dispose().ok)
            end
            assert.is_true(adapter:dispose().ok)
        end
        for _, route in ipairs(fanout:status().routes) do
            while route.records > 0 do
                local batch = assert(fanout:peekBatch(route.name).value)
                assert.is_true(fanout:releaseBatch(route.name, batch).ok)
                route.records = route.records - batch:getCount()
            end
            assert.is_true(fanout:abandonRoutePeeks(route.name).ok)
        end
        assert.is_true(fanout:dispose().ok)
        assert.is_true(completions:dispose().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
        Logging._current = prior
    end)

    --- Replaces the fixture host with a two-meter host borrowing the same active logging pipeline.
    --- @return nil
    local function selectMetricPair()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        metricMeter = Meter:new({ budget = budget, name = "game", maximumInstruments = 1, maximumSeries = 1 })
        metricExporter = Exporter:new({ budget = budget, meter = metricMeter, clock = clock, maximumFrames = 4 })
        secondMetricMeter = Meter:new({ budget = budget, name = "second", maximumInstruments = 1, maximumSeries = 1 })
        secondMetricExporter = Exporter:new({
            budget = budget, meter = secondMetricMeter, clock = clock, maximumFrames = 4,
        })
        host = Telemetry:new({
            budget = budget, completions = completions, logging = { capture = capture, pump = pump },
            metricExporters = { metricExporter, secondMetricExporter },
        })
        assert.is_true(host:claimDriver(driver).ok)
    end

    --- Flushes a captured prefix, then fences and drains later records without stopping destinations.
    --- @return nil
    it("drives active component logging with exact flush and nonclosing stop barriers", function()
        assert.equals("capture", host:status().logging)
        assert.equals("log_pump_driver_mismatch", pump:update().error)
        assert.equals("log_pump_driver_mismatch", pump:update(host).error)
        assert.equals("log_capture_lifecycle_owned", capture:close().error)
        assert.equals("log_capture_lifecycle_owned", capture:close(host).error)
        start()
        logger = host:getLogger("Server")
        local site = logger:site({
            name = "server.event", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } },
        })
        assert.is_true(site:emit({ value = "first" }).ok)
        local flushed = host:flush(driver, { deadline = 10 })
        assert.is_true(flushed.ok)
        handles[#handles + 1] = flushed.value
        assert.is_true(site:emit({ value = "second" }).ok)
        local evidence = finish(flushed.value)
        assert.is_true(evidence.ok)
        assert.equals(0, evidence.value.routes[1].watermark)
        assert.equals(2, fanout:status().records)
        local stopped = host:stop(driver, { deadline = 10 })
        assert.is_true(stopped.ok)
        handles[#handles + 1] = stopped.value
        assert.equals("cancellation_unavailable", stopped.value:cancel().error)
        assert.equals("logging_closed", site:emit({ value = "late" }).error)
        evidence = finish(stopped.value)
        assert.is_true(evidence.ok)
        assert.equals("stopped", host:status().state)
        assert.equals(0, fanout:status().records)
        for index, adapter in ipairs(adapters) do
            assert.equals("not_started", evidence.value.routes[index].adapter)
            assert.equals("running", adapter:status().state)
            assert.equals(2, adapter:status().history.records)
        end
    end)

    --- Logging and local metric export progress under one host without claiming a cross-signal barrier.
    --- @return nil
    it("drives claimed logging and metric history together", function()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        metricMeter = Meter:new({ budget = budget, name = "game", maximumInstruments = 1, maximumSeries = 1 })
        metricExporter = Exporter:new({ budget = budget, meter = metricMeter, clock = clock, maximumFrames = 1 })
        host = Telemetry:new({
            budget = budget, completions = completions, logging = { capture = capture, pump = pump },
            metricExporter = metricExporter,
        })
        assert.is_true(host:claimDriver(driver).ok)
        start()
        assert.is_true(metricMeter:createCounter("requests"):add(2).ok)
        logger = host:getLogger("Server")
        local site = logger:site({
            name = "server.event", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } },
        })
        assert.is_true(site:emit({ value = "both" }).ok)
        local flushed = assert(host:flush(driver, { deadline = 10 }).value)
        handles[#handles + 1] = flushed
        assert.is_true(finish(flushed).ok)
        assert.equals(2, metricExporter:readPage().value.frames[1].series[1].value)
        --- Injects a malformed update response.
        --- @return nil
        Pump.update = function() return nil end
        --- Injects a metric export failure.
        --- @return SyncResult result Injected failure.
        Exporter.update = function() return Result.failure("injected") end
        local failed = host:update(driver)
        assert.equals("telemetry_update_failed", failed.error)
        assert.is_true(failed.value.logPump)
        assert.is_true(failed.value.metricExporter)
        assert.equals(1, failed.value.metricIndex)
        assert.is_false(failed.value.publication)
    end)

    --- A selected signal flush captures one metric cut before admitting its independent log barrier.
    --- @return nil
    it("retains metric and log evidence across success, refusal, cancellation and uncertain admission", function()
        selectMetricPair()
        start()
        local counter = secondMetricMeter:createCounter("requests")
        assert.is_true(counter:add(1).ok)
        logger = host:getLogger("Server")
        local site = logger:site({
            name = "server.event", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } },
        })
        assert.is_true(site:emit({ value = "before" }).ok)
        assert.equals("telemetry_driver_mismatch", host:flushSignals({}, { deadline = 10 }).error)
        assert.equals("unsupported_telemetry_options", host:flushSignals(driver, { deadline = -1 }).error)
        assert.equals("invalid_telemetry_metric_export_index", host:flushSignals(driver, nil, 3).error)
        assert.equals(0, secondMetricExporter:status().frames)
        secondMetricMeter._busy = true
        local captureFailure = host:flushSignals(driver, { deadline = 10 }, 2)
        secondMetricMeter._busy = false
        assert.equals("telemetry_metric_export_failed", captureFailure.error)
        assert.equals("meter_in_use", captureFailure.value)
        assert.is_false(host:status().pending)
        assert.equals(0, secondMetricExporter:status().frames)
        local admitted = host:flushSignals(driver, { deadline = 10 }, 2)
        assert.is_true(admitted.ok)
        assert.equals(2, admitted.value.metricIndex)
        assert.equals(1, admitted.value.metricSequence)
        local handle = assert(admitted.value.logAdmission.value)
        handles[#handles + 1] = handle
        assert.equals("telemetry_in_use", host:flushSignals(driver, { deadline = 10 }).error)
        assert.equals(1, secondMetricExporter:status().frames)
        assert.is_true(counter:add(2).ok)
        assert.is_true(finish(handle).ok)
        assert.equals(1, secondMetricExporter:readPage().value.frames[1].series[1].value)

        local refused = host:flushSignals(driver, { deadline = 0 }, 2)
        assert.equals("telemetry_signal_flush_log_admission_failed", refused.error)
        assert.equals(2, refused.value.metricSequence)
        assert.equals("log_pump_flush_expired", refused.value.logAdmission.error)
        assert.equals(3, secondMetricExporter:readPage().value.frames[2].series[1].value)

        local cancelled = host:flushSignals(driver, { deadline = 10 }, 2)
        assert.is_true(cancelled.ok)
        handle = assert(cancelled.value.logAdmission.value)
        handles[#handles + 1] = handle
        assert.is_true(handle:cancel().ok)
        assert.equals("log_pump_flush_cancelled", finish(handle).error)
        assert.equals(3, cancelled.value.metricSequence)

        --- Interrupts after the real completion owner installed a pending handle.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @return SyncResult result Never returned.
        Completions.createHandle = function(queue)
            assert.is_true(createHandle(queue).ok)
            error("injected")
        end
        local uncertain = host:flushSignals(driver, { deadline = 10 }, 2)
        Completions.createHandle = createHandle
        assert.equals("telemetry_signal_flush_log_admission_failed", uncertain.error)
        assert.equals(4, uncertain.value.metricSequence)
        assert.equals("log_pump_flush_admission_unknown", uncertain.value.logAdmission.error)
        handle = assert(uncertain.value.logAdmission.value)
        handles[#handles + 1] = handle
        assert.equals("telemetry_log_pump_failed", host:update(driver).error)
        assert.equals("log_pump_flush_admission_unknown", handle:result().error)
    end)

    --- An all-selected flush reports partial captures and retains exact log-admission evidence.
    --- @return nil
    it("flushes all selected meters in order with explicit partial failure and cancellation", function()
        selectMetricPair()
        start()
        assert.is_true(metricMeter:createCounter("first"):add(1).ok)
        assert.is_true(secondMetricMeter:createCounter("second"):add(2).ok)
        secondMetricMeter._busy = true
        local partial = host:flushAllSignals(driver, { deadline = 10 })
        secondMetricMeter._busy = false
        assert.equals("telemetry_signal_flush_metric_capture_failed", partial.error)
        assert.same({ 1 }, partial.value.metricSequences)
        assert.equals(2, partial.value.failedIndex)
        assert.equals("meter_in_use", partial.value.captureFailure.value)
        assert.is_nil(partial.value.logAdmission)
        assert.is_false(host:status().pending)
        assert.equals(1, metricExporter:status().frames)
        assert.equals(0, secondMetricExporter:status().frames)

        local admitted = host:flushAllSignals(driver, { deadline = 10 })
        assert.is_true(admitted.ok)
        assert.same({ 2, 1 }, admitted.value.metricSequences)
        local handle = assert(admitted.value.logAdmission.value)
        handles[#handles + 1] = handle
        assert.is_true(finish(handle).ok)
        assert.equals(1, metricExporter:readPage().value.frames[2].series[1].value)
        assert.equals(2, secondMetricExporter:readPage().value.frames[1].series[1].value)

        local cancelled = host:flushAllSignals(driver, { deadline = 10 })
        assert.is_true(cancelled.ok)
        assert.same({ 3, 2 }, cancelled.value.metricSequences)
        handle = assert(cancelled.value.logAdmission.value)
        handles[#handles + 1] = handle
        assert.is_true(handle:cancel().ok)
        assert.equals("log_pump_flush_cancelled", finish(handle).error)

        --- Interrupts after the real completion owner installed a pending handle.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @return SyncResult result Never returned.
        Completions.createHandle = function(queue)
            assert.is_true(createHandle(queue).ok)
            error("injected")
        end
        local uncertain = host:flushAllSignals(driver, { deadline = 10 })
        Completions.createHandle = createHandle
        assert.equals("telemetry_signal_flush_log_admission_failed", uncertain.error)
        assert.same({ 4, 3 }, uncertain.value.metricSequences)
        assert.equals("log_pump_flush_admission_unknown", uncertain.value.logAdmission.error)
        handle = assert(uncertain.value.logAdmission.value)
        handles[#handles + 1] = handle
        assert.equals("telemetry_log_pump_failed", host:update(driver).error)
        assert.equals("log_pump_flush_admission_unknown", handle:result().error)
    end)

    --- Cancelling a flush leaves the host and capture open to further producers.
    --- @return nil
    it("preserves pump cancellation semantics for an active flush", function()
        start()
        local admitted = host:flush(driver)
        assert.is_true(admitted.ok)
        handles[#handles + 1] = admitted.value
        assert.is_true(admitted.value:cancel().ok)
        local outcome = finish(admitted.value)
        assert.equals("log_pump_flush_cancelled", outcome.error)
        assert.equals("running", host:status().state)
        logger = host:getLogger("Server")
        assert.equals("Server", logger:getScope())
    end)

    --- Does not treat a malformed pump progress response as successful host progress.
    --- @return nil
    it("reports an invalid pump update without closing the host", function()
        start()
        --- Simulates a broken provider that returns no Result.
        --- @param _owner SyncLogRoutePump Borrowed pump.
        --- @param _identity table Host driver identity.
        --- @return nil
        Pump.update = function(_owner, _identity) return nil end
        assert.equals("telemetry_log_pump_failed", host:update(driver).error)
        Pump.update = pumpUpdate
        assert.equals("running", host:status().state)
        assert.is_true(host:update(driver).ok)
    end)

    --- Invalid log barrier options cannot fence producer admission.
    --- @return nil
    it("rejects malformed log stop options before fencing producers", function()
        start()
        assert.equals("unsupported_telemetry_options", host:stop(driver, { stopAdapters = true }).error)
        assert.equals("invalid_log_pump_stop_deadline", host:stop(driver, { deadline = -1 }).error)
        assert.equals("running", host:status().state)
        logger = host:getLogger("Server")
        assert.equals("open", capture:status().state)
    end)

    --- Refuses a log barrier when shared completion capacity is exhausted.
    --- @return nil
    it("does not fence producers or retain a job after handle-capacity refusal", function()
        start()
        local occupied = {}
        for _ = 1, 15 do
            local admitted = completions:createHandle()
            assert.is_true(admitted.ok)
            occupied[#occupied + 1] = admitted.value
        end
        assert.equals("handle_capacity", host:stop(driver).error)
        assert.is_false(host:status().pending)
        assert.equals("running", host:status().state)
        assert.equals("open", capture:status().state)
        for _, handle in ipairs(occupied) do
            assert.is_true(completions:complete(handle, handle:getGeneration(), Result.failure("fixture_done")).ok)
            assert.is_true(handle:dispose().ok)
        end
    end)

    --- Keeps a pump handle when the shared completion admission is interrupted.
    --- @return nil
    it("retains the exact admitted flush handle after interrupted publication setup", function()
        start()
        --- Raises only after the actual completion owner installed a pending handle.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @return SyncResult result Never returned.
        Completions.createHandle = function(queue)
            assert.is_true(createHandle(queue).ok)
            error("injected")
        end
        local admitted = host:flush(driver)
        Completions.createHandle = createHandle
        assert.equals("log_pump_flush_admission_unknown", admitted.error)
        local handle = assert(admitted.value)
        handles[#handles + 1] = handle
        assert.is_true(host:status().pending)
        local progress = host:update(driver)
        assert.equals("telemetry_log_pump_failed", progress.error)
        assert.equals("log_pump_flush_admission_unknown", handle:result().error)
        assert.is_false(host:status().pending)
    end)

    --- Keeps the irreversible fence and caller handle if a stop fence is interrupted.
    --- @return nil
    it("does not reopen logging after an uncertain stop fence", function()
        start()
        logger = host:getLogger("Server")
        --- Commits the real fence before injecting an opaque interruption.
        --- @param routes SyncLogFanout Fixture route owner.
        --- @param consumer table Exact pump identity.
        --- @return SyncResult result Never returned.
        Fanout.fenceAdmission = function(routes, consumer)
            assert.is_true(fence(routes, consumer).ok)
            error("injected")
        end
        local admitted = host:stop(driver)
        Fanout.fenceAdmission = fence
        assert.equals("log_pump_stop_admission_unknown", admitted.error)
        local handle = assert(admitted.value)
        handles[#handles + 1] = handle
        assert.equals("stopping", host:status().state)
        local progress = host:update(driver)
        assert.equals("telemetry_log_pump_failed", progress.error)
        assert.equals("log_pump_stop_admission_unknown", handle:result().error)
        assert.equals("stopped", host:status().state)
        assert.has_error(function() host:getLogger("late") end)
    end)

    --- Preserves the host's ownership when borrowed pump detachment needs a retry.
    --- @return nil
    it("retries a failed pump driver release without discarding borrowed owners", function()
        assert.is_true(host:releaseDriver(driver).ok)
        --- Rejects one pump release without changing the existing claim.
        --- @param owner SyncLogRoutePump Borrowed pump.
        --- @param identity table Host identity.
        --- @return SyncResult result Injected retryable failure.
        Pump.releaseDriver = function(_owner, _identity)
            return Result.failure("injected_release_failure")
        end
        assert.equals("telemetry_disposal_failed", host:dispose().error)
        assert.is_true(pump:status().driverClaimed)
        assert.is_true(capture:status().lifecycleClaimed)
        Pump.releaseDriver = releaseDriver
        assert.is_true(host:dispose().ok)
        assert.is_false(pump:status().driverClaimed)
        assert.is_false(capture:status().lifecycleClaimed)
        assert.equals("capture", host:status().logging)
    end)

    --- A success-shaped release response is insufficient unless the capture claim is gone.
    --- @return nil
    it("retries when capture release reports success without detaching", function()
        assert.is_true(host:releaseDriver(driver).ok)
        --- Claims success without changing the exact retained identity.
        --- @param _owner SyncLogCapture Borrowed capture.
        --- @param _identity table Private logging identity.
        --- @return SyncResult result Misleading success.
        Capture.releaseLifecycle = function(_owner, _identity) return Result.success() end
        assert.equals("telemetry_disposal_failed", host:dispose().error)
        assert.is_false(pump:status().driverClaimed)
        assert.is_true(capture:status().lifecycleClaimed)
        Capture.releaseLifecycle = releaseCapture
        assert.is_true(host:dispose().ok)
        assert.is_false(capture:status().lifecycleClaimed)
    end)

    --- Rolls back both exact lifecycle claims when construction is interrupted after acquisition.
    --- @return nil
    it("releases both borrowed claims after an interrupted host construction", function()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        local baseline = budget:getUsage("items")
        --- Claims the actual pump before injecting a constructor interruption.
        --- @param owner SyncLogRoutePump Borrowed pump.
        --- @param identity table New host identity.
        --- @return SyncResult result Never returned.
        Pump.claimDriver = function(owner, identity)
            assert.is_true(claimDriver(owner, identity).ok)
            error("injected")
        end
        assert.has_error(function()
            Telemetry:new({
                budget = budget, completions = completions, logging = { capture = capture, pump = pump },
            })
        end)
        Pump.claimDriver = claimDriver
        assert.is_false(pump:status().driverClaimed)
        assert.is_false(capture:status().lifecycleClaimed)
        assert.equals(baseline, budget:getUsage("items"))
        host = Telemetry:new({
            budget = budget, completions = completions, logging = { capture = capture, pump = pump },
        })
        assert.is_true(host:claimDriver(driver).ok)
    end)

    --- Refuses an incompatible adapter clock or faulted route before acquiring either claim.
    --- @return nil
    it("validates adapter clocks and route health before claiming owners", function()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        local baseline = budget:getUsage("items")
        local source = adapters[1]._clock._source
        adapters[1]._clock._source = nil
        assert.has_error(function()
            Telemetry:new({
                budget = budget, completions = completions, logging = { capture = capture, pump = pump },
            })
        end)
        adapters[1]._clock._source = source
        pump._routes[1].fault = "fixture_fault"
        assert.has_error(function()
            Telemetry:new({
                budget = budget, completions = completions, logging = { capture = capture, pump = pump },
            })
        end)
        pump._routes[1].fault = nil
        assert.equals(baseline, budget:getUsage("items"))
        assert.is_false(pump:status().driverClaimed)
        assert.is_false(capture:status().lifecycleClaimed)
        host = Telemetry:new({
            budget = budget, completions = completions, logging = { capture = capture, pump = pump },
        })
        assert.is_true(host:claimDriver(driver).ok)
    end)

    --- Rechecks borrowed owner health after claim-time reentrant changes.
    --- @return nil
    it("rolls back claims when a pump closes during construction", function()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        local baseline = budget:getUsage("items")
        --- Claims and closes the actual pump during the construction boundary.
        --- @param owner SyncLogRoutePump Borrowed pump.
        --- @param identity table New private logging identity.
        --- @return SyncResult result Successful claim before the injected close.
        Pump.claimDriver = function(owner, identity)
            local result = claimDriver(owner, identity)
            assert.is_true(result.ok)
            assert.is_true(owner:close(identity).ok)
            return result
        end
        assert.has_error(function()
            Telemetry:new({
                budget = budget, completions = completions, logging = { capture = capture, pump = pump },
            })
        end)
        Pump.claimDriver = claimDriver
        assert.is_false(pump:status().driverClaimed)
        assert.is_false(capture:status().lifecycleClaimed)
        assert.equals(baseline, budget:getUsage("items"))
        assert.is_true(pump:dispose().ok)
        pump = Pump:new({
            budget = budget, fanout = fanout, clock = clock, completions = completions,
            routes = {
                { name = "first", adapter = adapters[1] },
                { name = "second", adapter = adapters[2] },
            },
        })
        host = Telemetry:new({
            budget = budget, completions = completions, logging = { capture = capture, pump = pump },
        })
        assert.is_true(host:claimDriver(driver).ok)
    end)

    --- Returns the actual fenced owner when construction rollback cannot release a claim.
    --- @return nil
    it("retains a failed construction owner when capture claim cleanup fails", function()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        local baseline = budget:getUsage("items")
        --- Claims the pump and then interrupts initialization.
        --- @param owner SyncLogRoutePump Borrowed pump.
        --- @param identity table New host identity.
        --- @return SyncResult result Never returned.
        Pump.claimDriver = function(owner, identity)
            assert.is_true(claimDriver(owner, identity).ok)
            error("injected")
        end
        --- Refuses capture-claim release without changing the owner.
        --- @param _owner SyncLogCapture Borrowed capture.
        --- @param _identity table Host identity.
        --- @return SyncResult result Injected retryable failure.
        Capture.releaseLifecycle = function(_owner, _identity)
            return Result.failure("injected_release_failure")
        end
        local ok, failedOwner = pcall(Telemetry.new, Telemetry, {
            budget = budget, completions = completions, logging = { capture = capture, pump = pump },
        })
        Pump.claimDriver, Capture.releaseLifecycle = claimDriver, releaseCapture
        assert.is_false(ok)
        assert.is_true(Class.isInstance(failedOwner, Telemetry))
        assert.is_false(pump:status().driverClaimed)
        assert.is_true(capture:status().lifecycleClaimed)
        assert.is_true(failedOwner:dispose().ok)
        assert.equals(baseline, budget:getUsage("items"))
        host = Telemetry:new({
            budget = budget, completions = completions, logging = { capture = capture, pump = pump },
        })
        assert.is_true(host:claimDriver(driver).ok)
    end)

    --- Refuses to detach a host driver while a stopped pump retains an in-flight write.
    --- @return nil
    it("keeps its driver until a timed-out drain's outstanding write retires", function()
        start()
        logger = host:getLogger("Server")
        local site = logger:site({
            name = "server.pending", level = "info", message = "Observed",
            fields = {},
        })
        assert.is_true(site:emit({}).ok)
        assert.is_true(host:update(driver).ok)
        local admitted = host:stop(driver, { deadline = 1 })
        assert.is_true(admitted.ok)
        handles[#handles + 1] = admitted.value
        clock.time = 1
        assert.is_true(host:update(driver).ok)
        assert.equals("log_pump_stop_timeout", admitted.value:result().error)
        assert.equals("stopped", host:status().state)
        assert.equals("telemetry_in_use", host:releaseDriver(driver).error)
        for _ = 1, 16 do assert.is_true(host:update(driver).ok) end
        assert.is_true(host:releaseDriver(driver).ok)
    end)
end)
