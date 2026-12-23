--- Exercises explicitly selected component-owned local telemetry scopes.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local Result = require("statesync.core.Result")
local MemoryMeter = require("statesync.telemetry.MemoryMeter")
local MemoryTracer = require("statesync.telemetry.MemoryTracer")
local Logging = require("statesync.telemetry.logging.Logging")
local Telemetry = require("statesync.telemetry.Telemetry")

--- @class SyncTelemetryLocalTestClock:SyncClock
--- @field time number Controlled monotonic source value.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncTelemetryLocalTestClock", Clock)

--- Reads the deterministic source without advancing it.
--- @return number seconds Current fixture time.
function TestClock:now()
    return self.time
end

--- Registers local-signal scope and ownership tests.
--- @return nil
describe("Telemetry local scopes", function()
    local budget, clock, completions, host, driver, scopes, prior, derive, release, metricOptions, traceOptions

    --- Creates active explicitly bounded scopes under borrowed owners.
    --- @return nil
    before_each(function()
        prior = Logging._current
        Logging._current = Logging._capture({})
        budget = Budget:new({ limits = Limits:new({
            items = 1024, bytes = 1048576, handles = 16, observers = 16,
        }) })
        clock = Clock.new(TestClock)
        clock.time = 10
        completions = Completions:new({ budget = budget, maximumHandles = 8, maximumObservers = 8 })
        metricOptions = { mode = "memory", maximumInstruments = 2, maximumSeries = 2 }
        traceOptions = { mode = "memory", clock = clock, maximumActiveSpans = 1, maximumFinishedSpans = 2 }
        host = Telemetry:new({ budget = budget, completions = completions, metrics = metricOptions,
            tracing = traceOptions })
        driver, scopes = {}, {}
        derive, release = LoggerFactory.derive, Reservation.release
        assert.is_true(host:claimDriver(driver).ok)
        local started = assert(host:start(driver).value)
        assert.is_true(host:update(driver).ok)
        assert.is_true(started:result().ok)
        assert.is_true(started:dispose().ok)
    end)

    --- Retires caller-owned scopes, host and its independently borrowed sources.
    --- @return nil
    after_each(function()
        LoggerFactory.derive, Reservation.release = derive, release
        for _, owner in ipairs(scopes) do assert.is_true(owner:dispose().ok) end
        if host:status().state == "running" then
            local stopped = assert(host:stop(driver).value)
            assert.is_true(host:update(driver).ok)
            assert.is_true(stopped:dispose().ok)
        end
        if host:status().state ~= "disposed" then
            assert.is_true(host:releaseDriver(driver).ok)
            assert.is_true(host:dispose().ok)
        end
        assert.is_true(completions:dispose().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
        Logging._current = prior
    end)

    --- Records independent metric totals and completed spans through real scoped providers.
    --- @return nil
    it("creates independent bounded local signal scopes", function()
        assert.equals("memory", host:status().metrics)
        assert.equals("memory", host:status().tracing)
        local one, two = host:getMeter("scope.one"), host:getMeter("scope.two")
        local trace = host:getTracer("scope.one")
        scopes = { one, two, trace }
        assert.is_true(Class.isInstance(one, MemoryMeter))
        assert.is_true(Class.isInstance(trace, MemoryTracer))
        local count = one:createCounter("count")
        assert.is_true(count:isEnabled())
        assert.is_true(count:add(3).ok)
        assert.is_true(two:createCounter("count"):add(8).ok)
        assert.equals(3, one:snapshot().value[1].value)
        assert.equals(8, two:snapshot().value[1].value)
        local span = trace:startSpan("operation")
        assert.is_true(span:isRecording())
        clock.time = 11.5
        assert.is_true(span:finish().ok)
        assert.equals(1.5, trace:readPage().value.frames[1].duration)
    end)

    --- Demonstrates that enabling one signal does not enable another.
    --- @return nil
    it("selects metric and trace recording independently", function()
        local other = Telemetry:new({ budget = budget, completions = completions,
            metrics = { mode = "memory", maximumInstruments = 1, maximumSeries = 1 } })
        local token = {}
        assert.is_true(other:claimDriver(token).ok)
        local started = assert(other:start(token).value)
        assert.is_true(other:update(token).ok)
        assert.is_true(started:dispose().ok)
        local meter, tracer = other:getMeter("scope"), other:getTracer("scope")
        scopes[#scopes + 1], scopes[#scopes + 2] = meter, tracer
        assert.is_true(meter:createCounter("count"):isEnabled())
        assert.is_false(tracer:startSpan("operation"):isRecording())
        local stopped = assert(other:stop(token).value)
        assert.is_true(other:update(token).ok)
        assert.is_true(stopped:dispose().ok)
        assert.is_true(other:releaseDriver(token).ok)
        assert.is_true(other:dispose().ok)
    end)

    --- Ensures host copies its profile instead of accepting later provider changes.
    --- @return nil
    it("freezes its copied signal profiles and respects scope limits", function()
        metricOptions.mode, metricOptions.maximumInstruments = "disabled", 200
        traceOptions.clock, traceOptions.maximumActiveSpans = nil, 200
        local meter, tracer = host:getMeter("scope"), host:getTracer("scope")
        scopes = { meter, tracer }
        assert.is_true(Class.isInstance(meter, MemoryMeter))
        meter:createCounter("first")
        meter:createCounter("second")
        --- Attempts to exceed the configured instrument limit.
        --- @return nil
        assert.has_error(function() meter:createCounter("third") end)
        local span = tracer:startSpan("first")
        --- Attempts to exceed the configured active span limit.
        --- @return nil
        assert.has_error(function() tracer:startSpan("second") end)
        assert.is_true(span:finish().ok)
    end)

    --- Confirms host stop neither flushes nor retires caller-owned live scopes.
    --- @return nil
    it("keeps local scopes owned by their callers after host stop", function()
        local meter, tracer = host:getMeter("scope"), host:getTracer("scope")
        scopes = { meter, tracer }
        local counter, span = meter:createCounter("count"), tracer:startSpan("operation")
        local flushed = assert(host:flush(driver).value)
        assert.is_true(host:update(driver).ok)
        assert.is_true(flushed:result().ok)
        assert.is_true(flushed:dispose().ok)
        local stopped = assert(host:stop(driver).value)
        assert.is_true(host:update(driver).ok)
        assert.is_true(stopped:result().ok)
        assert.is_true(stopped:dispose().ok)
        assert.is_true(host:releaseDriver(driver).ok)
        assert.is_true(host:dispose().ok)
        assert.is_true(counter:add(1).ok)
        assert.is_true(span:finish().ok)
        assert.equals(1, meter:snapshot().value[1].value)
        assert.equals(1, #tracer:readPage().value.frames)
    end)

    --- A retained retired host must not retain its borrowed trace clock.
    --- @return nil
    it("releases the borrowed trace clock on retirement", function()
        local source = Clock.new(TestClock)
        local weak = setmetatable({ source }, { __mode = "v" })
        local other = Telemetry:new({ budget = budget, completions = completions,
            tracing = { mode = "memory", clock = source } })
        source:dispose()
        source = nil
        assert.is_nil(source)
        assert.is_true(other:dispose().ok)
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_nil(weak[1])
        assert.equals("memory", other:status().tracing)
    end)

    --- Rejects malformed or unavailable explicit selections before reserving host resources.
    --- @return nil
    it("rejects unsupported signal profiles and malformed limits without reservation", function()
        local count = budget:getActiveReservations()
        --- Rejects an unavailable metric provider.
        --- @return nil
        assert.has_error(function()
            Telemetry:new({ budget = budget, completions = completions, metrics = { mode = "otlp" } })
        end)
        --- Rejects a malformed metric limit.
        --- @return nil
        assert.has_error(function()
            Telemetry:new({ budget = budget, completions = completions,
                metrics = { mode = "memory", maximumInstruments = false } })
        end)
        --- Rejects recording traces without a clock.
        --- @return nil
        assert.has_error(function()
            Telemetry:new({ budget = budget, completions = completions, tracing = { mode = "memory" } })
        end)
        --- Rejects memory-only options for disabled tracing.
        --- @return nil
        assert.has_error(function()
            Telemetry:new({ budget = budget, completions = completions,
                tracing = { mode = "disabled", clock = clock } })
        end)
        assert.equals(count, budget:getActiveReservations())
    end)

    --- Propagates an independently recoverable provider after failed construction rollback.
    --- @return nil
    it("returns a failed partial scope for caller-owned cleanup", function()
        local before = budget:getActiveReservations()
        --- Fails only the memory meter's diagnostic acquisition.
        --- @param parent SyncLogger? Diagnostic parent.
        --- @param component string Requested child component.
        --- @param context table? Optional context.
        --- @return SyncLogger logger Existing derived child for other components.
        LoggerFactory.derive = function(parent, component, context)
            if component == "MemoryMeter" then error("injected") end
            return derive(parent, component, context)
        end
        --- Refuses rollback so the provider must remain recoverable.
        --- @param _reservation SyncReservation Provider reservation.
        --- @return SyncResult result Explicit transient failure.
        Reservation.release = function(_reservation) return Result.failure("injected") end
        local ok, failedOwner = pcall(host.getMeter, host, "scope")
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        assert.is_true(Class.isInstance(failedOwner, MemoryMeter))
        assert.equals(before + 1, budget:getActiveReservations())
        assert.is_true(failedOwner:dispose().ok)
        assert.equals(before, budget:getActiveReservations())
        local meter = host:getMeter("retry")
        scopes[#scopes + 1] = meter
        assert.is_true(meter:createCounter("count"):add(1).ok)
    end)

    --- Does not substitute a disabled tracer after the borrowed clock is retired.
    --- @return nil
    it("refuses a new recording tracer after its borrowed clock closes", function()
        local before = budget:getActiveReservations()
        clock:dispose()
        --- Refuses to borrow a retired recording clock.
        --- @return nil
        assert.has_error(function() host:getTracer("scope") end)
        assert.equals("memory", host:status().tracing)
        assert.equals(before, budget:getActiveReservations())
    end)

    --- Preserves the host after an active scope cannot reserve its bounded capacity.
    --- @return nil
    it("refuses and retries a memory scope without silently disabling it", function()
        local remaining = budget:getLimits():get("bytes") - budget:getUsage("bytes")
        local reservation = assert(budget:reserve({ bytes = remaining }).value)
        local ok = pcall(host.getMeter, host, "scope")
        assert.is_false(ok)
        assert.equals("memory", host:status().metrics)
        assert.is_true(reservation:release().ok)
        local meter = host:getMeter("scope")
        scopes[#scopes + 1] = meter
        assert.is_true(meter:createCounter("count"):isEnabled())
    end)

    --- Excludes lifecycle transitions while a scope constructor calls its diagnostic provider.
    --- @return nil
    it("rejects reentrant lifecycle operations during local scope construction", function()
        local nested
        --- Attempts host stop during the real meter diagnostic acquisition.
        --- @param parent SyncLogger? Diagnostic parent.
        --- @param component string Requested child component.
        --- @param context table? Optional context.
        --- @return SyncLogger logger Real derived child.
        LoggerFactory.derive = function(parent, component, context)
            if component == "MemoryMeter" then nested = host:stop(driver) end
            return derive(parent, component, context)
        end
        local meter = host:getMeter("scope")
        LoggerFactory.derive = derive
        scopes[#scopes + 1] = meter
        assert.equals("telemetry_in_use", nested.error)
        assert.equals("running", host:status().state)
    end)

    --- Ensures active tracing initialization failures retain their rollback owner.
    --- @return nil
    it("returns a partially initialized tracer when rollback also fails", function()
        local before = budget:getActiveReservations()
        --- Fails guarded clock construction after the tracer acquired its logger.
        --- @param parent SyncLogger? Diagnostic parent.
        --- @param component string Requested child component.
        --- @param context table? Optional context.
        --- @return SyncLogger logger Existing derived child for other components.
        LoggerFactory.derive = function(parent, component, context)
            if component == "SyncGuardedClock" then error("injected") end
            return derive(parent, component, context)
        end
        --- Refuses rollback so the tracer remains recoverable.
        --- @param _reservation SyncReservation Provider reservation.
        --- @return SyncResult result Explicit transient failure.
        Reservation.release = function(_reservation) return Result.failure("injected") end
        local ok, failedOwner = pcall(host.getTracer, host, "scope")
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        assert.is_true(Class.isInstance(failedOwner, MemoryTracer))
        assert.equals(before + 1, budget:getActiveReservations())
        assert.is_true(failedOwner:dispose().ok)
        assert.equals(before, budget:getActiveReservations())
        local tracer = host:getTracer("retry")
        scopes[#scopes + 1] = tracer
        assert.is_true(tracer:startSpan("operation"):finish().ok)
    end)
end)
