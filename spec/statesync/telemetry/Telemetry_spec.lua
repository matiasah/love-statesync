--- Exercises the bounded disabled-signal telemetry host and borrowed-owner lifecycle.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Completions = require("statesync.core.CompletionQueue")
local Observer = require("statesync.core.CompletionObserver")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Result = require("statesync.core.Result")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Logging = require("statesync.telemetry.logging.Logging")
local Telemetry = require("statesync.telemetry.Telemetry")

--- @class SyncTelemetryTestObserver:SyncCompletionObserver
--- @field calls integer Number of dispatched callbacks.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestObserver = Class.define("SyncTelemetryTestObserver", Observer)

--- Records deferred completion dispatch.
--- @param _handle SyncHandle Observed lifecycle handle.
--- @param _result SyncResult Terminal evidence.
--- @return nil
function TestObserver:onComplete(_handle, _result)
    self.calls = self.calls + 1
end

--- Registers focused lifecycle, ownership and interruption tests.
--- @return nil
describe("Telemetry disabled host", function()
    local budget, completions, host, driver, handles, scopes, observer, prior, create, complete, derive

    --- Creates borrowed owners and isolates the library-wide format fixture.
    --- @return nil
    before_each(function()
        prior = Logging._current
        Logging._current = Logging._capture({})
        budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 8192, handles = 16, observers = 16 }) })
        completions = Completions:new({ budget = budget, maximumHandles = 8, maximumObservers = 8 })
        driver, handles, scopes = {}, {}, {}
        create, complete, derive = Completions.createHandle, Completions.complete, LoggerFactory.derive
        host = Telemetry:new({ budget = budget, completions = completions })
        assert.is_true(host:claimDriver(driver).ok)
    end)

    --- Retires caller-owned scopes and handles before their borrowed accounting owners.
    --- @return nil
    after_each(function()
        Completions.createHandle, Completions.complete, LoggerFactory.derive = create, complete, derive
        for _, scope in ipairs(scopes) do
            local result = scope:dispose()
            if result then assert.is_true(result.ok) end
        end
        assert.is_true(completions:update().ok)
        for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
        if observer then observer:dispose(); observer = nil end
        if host:status().state == "running" then
            local stop = host:stop(driver)
            assert.is_true(stop.ok)
            assert.is_true(host:update(driver).ok)
            assert.is_true(stop.value:dispose().ok)
        end
        if host:status().state ~= "disposed" then
            if host:status().driverClaimed then assert.is_true(host:releaseDriver(driver).ok) end
            assert.is_true(host:dispose().ok)
        end
        assert.is_true(completions:dispose().ok)
        assert.is_true(budget:dispose().ok)
        Logging._current = prior
    end)

    --- Admits and remembers a lifecycle operation for fixture cleanup.
    --- @param kind "start"|"flush"|"stop" Requested lifecycle operation.
    --- @return SyncHandle handle Caller-owned pending completion.
    local function admit(kind)
        local result = host[kind](host, driver)
        assert.is_true(result.ok)
        handles[#handles + 1] = result.value
        return result.value
    end

    --- Starts the host using its explicitly claimed driver.
    --- @return nil
    local function start()
        local handle = admit("start")
        assert.is_true(host:update(driver).ok)
        assert.is_true(handle:result().ok)
    end

    --- Validates the shared format and independent disabled signal handles.
    --- @return nil
    it("freezes the library format and creates independently owned scoped signals", function()
        assert.equals("text", host:status().format.name)
        assert.is_true(host:status().format.frozen)
        assert.has_error(function() Logging:configure({ format = "jsonl" }) end)
        start()
        local first, second = host:getLogger("one"), host:getLogger("two")
        local meter, tracer = host:getMeter("scope.one"), host:getTracer("scope.two")
        scopes = { first, second, meter, tracer }
        assert.is_not.equal(first, second)
        assert.equals("one", first:getScope())
        assert.equals("scope.one", meter:getScope())
        assert.equals("scope.two", tracer:getScope())
        assert.is_false(meter:createCounter("count"):isEnabled())
        assert.is_false(tracer:startSpan("operation"):isRecording())
        first:dispose()
        assert.equals("two", second:getScope())
    end)

    --- A disabled exporter must not report a successful immediate capture.
    --- @return nil
    it("reports an unavailable metric capture when no exporter was selected", function()
        start()
        assert.equals("telemetry_metric_export_unavailable", host:captureMetrics(driver).error)
        assert.equals("telemetry_signal_flush_unavailable", host:flushSignals(driver).error)
        assert.equals("telemetry_signal_flush_unavailable", host:flushAllSignals(driver).error)
    end)

    --- Confirms an explicit profile selected before host construction remains authoritative.
    --- @return nil
    it("freezes an explicitly selected library-wide format", function()
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        Logging._current = Logging._capture({})
        Logging:configure({ format = "jsonl" })
        host = Telemetry:new({ budget = budget, completions = completions })
        assert.is_true(host:claimDriver(driver).ok)
        assert.equals("jsonl", host:status().format.name)
        assert.is_true(host:status().format.explicit)
    end)

    --- Confirms component-owned disabled handles remain independent of host retirement.
    --- @return nil
    it("does not retire component scopes when the host stops", function()
        start()
        local logger, meter, tracer = host:getLogger("component"), host:getMeter("scope"), host:getTracer("scope")
        scopes = { logger, meter, tracer }
        local stopped = admit("stop")
        assert.is_true(host:update(driver).ok)
        assert.is_true(stopped:result().ok)
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        assert.equals("component", logger:getScope())
        assert.is_true(meter:createCounter("count"):add(1).ok)
        assert.is_false(tracer:startSpan("operation"):isRecording())
    end)

    --- Checks exact driver identity, independent ownership and bounded one-slot admission.
    --- @return nil
    it("requires one exact driver and allows one lifecycle operation at a time", function()
        assert.equals("telemetry_driver_claimed", host:claimDriver({}).error)
        assert.equals("telemetry_driver_mismatch", host:start({}).error)
        local handle = admit("start")
        assert.equals("telemetry_in_use", host:releaseDriver(driver).error)
        assert.equals("telemetry_in_use", host:start(driver).error)
        assert.is_nil(handle:result())
        assert.is_true(host:update(driver).ok)
        assert.is_true(handle:result().ok)
        assert.is_true(host:releaseDriver(driver).ok)
        local replacement = {}
        assert.is_true(host:claimDriver(replacement).ok)
        assert.equals("telemetry_driver_mismatch", host:update(driver).error)
        assert.is_true(host:releaseDriver(replacement).ok)
        assert.is_true(host:claimDriver(driver).ok)
    end)

    --- Checks no-op flush and stop decisions, including cancellation before the update.
    --- @return nil
    it("drives flush and stop and fences scoped factories during pending stop", function()
        start()
        local flush = admit("flush")
        assert.is_true(host:update(driver).ok)
        assert.is_true(flush:result().ok)
        local cancelled = admit("stop")
        assert.has_error(function() host:getLogger("late") end)
        assert.is_true(cancelled:cancel().ok)
        assert.is_true(host:update(driver).ok)
        assert.equals("telemetry_cancelled", cancelled:result().error)
        local logger = host:getLogger("restored")
        scopes[#scopes + 1] = logger
        local stop = admit("stop")
        assert.is_true(host:update(driver).ok)
        assert.is_true(stop:result().ok)
        assert.equals("stopped", host:status().state)
        assert.has_error(function() host:getMeter("late") end)
    end)

    --- Checks that completion callbacks belong to the separate borrowed completion owner.
    --- @return nil
    it("does not dispatch completion observers inline", function()
        observer = Observer.new(TestObserver, {})
        observer.calls = 0
        local handle = admit("start")
        assert.is_true(handle:onComplete(observer).ok)
        assert.is_true(host:update(driver).ok)
        assert.equals(0, observer.calls)
        assert.is_true(completions:update().ok)
        assert.equals(1, observer.calls)
    end)

    --- Checks that cancellation leaves an unstarted host available for another admission.
    --- @return nil
    it("cancels a pending start without starting", function()
        local handle = admit("start")
        assert.is_true(handle:cancel().ok)
        assert.is_true(host:update(driver).ok)
        assert.equals("telemetry_cancelled", handle:result().error)
        assert.equals("constructed", host:status().state)
        start()
    end)

    --- Injects a completion admission interruption after the exact handle was installed.
    --- @return nil
    it("retains and reports a handle after interrupted admission", function()
        --- Raises after the real completion owner installed a pending handle.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @return SyncResult result Never returned.
        Completions.createHandle = function(queue)
            assert.is_true(create(queue).ok)
            error("injected")
        end
        local admission = host:start(driver)
        Completions.createHandle = create
        assert.equals("telemetry_admission_unknown", admission.error)
        local handle = assert(admission.value)
        handles[#handles + 1] = handle
        assert.equals("telemetry_in_use", host:dispose().error)
        assert.is_true(host:update(driver).ok)
        assert.equals("telemetry_admission_unknown", handle:result().error)
        assert.equals("constructed", host:status().state)
        start()
    end)

    --- Checks handle-capacity refusal does not consume the host's lifecycle slot.
    --- @return nil
    it("allows retry after completion handle capacity is exhausted", function()
        for _ = 1, 8 do
            local handle = assert(completions:createHandle().value)
            handles[#handles + 1] = handle
        end
        assert.equals("handle_capacity", host:start(driver).error)
        assert.is_false(host:status().pending)
        local handle = handles[1]
        assert.is_true(completions:complete(handle, handle:getGeneration(), Result.success()).ok)
        assert.is_true(handle:dispose().ok)
        start()
        for index = 2, 8 do
            handle = handles[index]
            assert.is_true(completions:complete(handle, handle:getGeneration(), Result.success()).ok)
        end
    end)

    --- Injects a transient publication failure after the logical decision was latched.
    --- @return nil
    it("retries failed publication without redoing the lifecycle decision", function()
        local handle = admit("start")
        --- Refuses publication without modifying the completion handle.
        --- @param _queue SyncCompletionQueue Fixture completion owner.
        --- @param _handle SyncHandle Pending completion.
        --- @param _generation integer Captured owner generation.
        --- @param _result SyncResult Latched decision.
        --- @return SyncResult result Explicit transient refusal.
        Completions.complete = function(_queue, _handle, _generation, _result)
            return Result.failure("completion_queue_unavailable")
        end
        assert.equals("telemetry_publication_failed", host:update(driver).error)
        assert.equals("running", host:status().state)
        assert.is_nil(handle:result())
        assert.equals("cancellation_unavailable", handle:cancel().error)
        assert.equals("telemetry_in_use", host:releaseDriver(driver).error)
        Completions.complete = complete
        assert.is_true(host:update(driver).ok)
        assert.is_true(handle:result().ok)
    end)

    --- Rejects a false success from completion publication without forgetting the pending handle.
    --- @return nil
    it("does not trust publication success without terminal handle evidence", function()
        local handle = admit("start")
        --- Claims success without changing the completion handle.
        --- @param _queue SyncCompletionQueue Fixture completion owner.
        --- @param _handle SyncHandle Pending completion.
        --- @param _generation integer Captured owner generation.
        --- @param _result SyncResult Latched decision.
        --- @return SyncResult result Misleading success.
        Completions.complete = function(_queue, _handle, _generation, _result)
            return Result.success()
        end
        assert.equals("telemetry_publication_failed", host:update(driver).error)
        assert.is_nil(handle:result())
        Completions.complete = complete
        assert.is_true(host:update(driver).ok)
        assert.is_true(handle:result().ok)
    end)

    --- Requires proof that cancellation was sealed before deciding an operation.
    --- @return nil
    it("does not decide on a false cancellation-seal success", function()
        local handle = admit("start")
        local seal = Completions.makeIrreversible
        --- Claims sealing without changing the handle.
        --- @param _queue SyncCompletionQueue Fixture completion owner.
        --- @param _handle SyncHandle Pending completion.
        --- @param _generation integer Captured owner generation.
        --- @return SyncResult result Misleading success.
        Completions.makeIrreversible = function(_queue, _handle, _generation)
            return Result.success()
        end
        local update = host:update(driver)
        Completions.makeIrreversible = seal
        assert.equals("telemetry_publication_failed", update.error)
        assert.equals("constructed", host:status().state)
        assert.is_true(handle:cancel().ok)
        assert.is_true(host:update(driver).ok)
        assert.equals("telemetry_cancelled", handle:result().error)
        start()
    end)

    --- Recovers a publication interrupted after the exact terminal result was installed.
    --- @return nil
    it("recognizes terminal evidence after interrupted publication", function()
        local handle = admit("start")
        --- Publishes the original decision, then simulates interruption before return.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @param pending SyncHandle Pending completion.
        --- @param generation integer Captured owner generation.
        --- @param result SyncResult Latched decision.
        --- @return SyncResult result Never returned.
        Completions.complete = function(queue, pending, generation, result)
            assert.is_true(complete(queue, pending, generation, result).ok)
            error("injected")
        end
        assert.equals("telemetry_publication_failed", host:update(driver).error)
        assert.is_true(handle:result().ok)
        assert.is_true(host:status().pending)
        Completions.complete = complete
        assert.is_true(host:update(driver).ok)
        assert.is_false(host:status().pending)
    end)

    --- Refuses reentrant lifecycle admission while creating a completion handle.
    --- @return nil
    it("rejects reentrant lifecycle operations during admission", function()
        local nested
        --- Attempts recursive start before creating the original handle.
        --- @param queue SyncCompletionQueue Fixture completion owner.
        --- @return SyncResult result Real completion admission.
        Completions.createHandle = function(queue)
            nested = host:start(driver)
            return create(queue)
        end
        local handle = admit("start")
        Completions.createHandle = create
        assert.equals("telemetry_in_use", nested.error)
        assert.is_true(host:update(driver).ok)
        assert.is_true(handle:result().ok)
    end)

    --- Retains a failed release for retry without reopening the host to another driver.
    --- @return nil
    it("fences driver claims during retryable cleanup", function()
        assert.is_true(host:releaseDriver(driver).ok)
        local release = Reservation.release
        --- Refuses the host reservation once without releasing it.
        --- @param _reservation SyncReservation Host reservation.
        --- @return SyncResult result Explicit transient failure.
        Reservation.release = function(_reservation) return Result.failure("injected") end
        local result = host:dispose()
        Reservation.release = release
        assert.equals("telemetry_disposal_failed", result.error)
        assert.equals("telemetry_closed", host:claimDriver(driver).error)
        assert.is_true(host:dispose().ok)
    end)

    --- Refuses unsupported integrations instead of silently selecting a no-op substitute.
    --- @return nil
    it("rejects exporter and per-host format options", function()
        assert.has_error(function()
            Telemetry:new({ budget = budget, completions = completions, exporters = {} })
        end)
        assert.has_error(function()
            Telemetry:new({ budget = budget, completions = completions, format = "jsonl" })
        end)
        assert.equals("unsupported_telemetry_options", host:start(driver, { deadline = 1 }).error)
        start()
        assert.equals("unsupported_telemetry_options", host:flush(driver, { deadline = 1 }).error)
        assert.equals("unsupported_telemetry_options", host:stop(driver, { deadline = 1 }).error)
        assert.has_error(function() host:getMeter("scope", { recording = true }) end)
        assert.has_error(function() host:getTracer("scope", { recording = true }) end)
    end)
end)
