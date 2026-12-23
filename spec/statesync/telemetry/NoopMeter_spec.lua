--- Qualifies disabled metrics without mistaking filtered observations for aggregation/export.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local Meter = require("statesync.telemetry.Meter")
local Instrument = require("statesync.telemetry.MetricInstrument")
local NoopMeter = require("statesync.telemetry.NoopMeter")
local AllocationProbe = require("spec.support.AllocationProbe")

--- @class SyncMeterFaultLogger:SyncNoopLogger
--- @field remaining integer Injected cleanup faults.
--- @field target SyncNoopMeter? Borrowed reentrancy fixture.
--- @field nested SyncResult? Nested retirement result.
local FaultLogger = Class.define("SyncMeterFaultLogger", NoopLogger)

--- Attempts recursive cleanup and an opaque error before retiring normally on retry.
--- @return nil
function FaultLogger:dispose()
    if self.target then
        local target = self.target
        self.target = nil
        self.nested = target:dispose()
    end
    if self.remaining > 0 then
        self.remaining = self.remaining - 1
        error(nil)
    end
    NoopLogger.dispose(self)
end

--- @class SyncMeterColdFaultLogger:SyncNoopLogger
local ColdFaultLogger = Class.define("SyncMeterColdFaultLogger", NoopLogger)

--- Rejects child acquisition without returning a resource.
--- @param _self SyncMeterColdFaultLogger Parent, ignored.
--- @param _name string Scope, ignored.
--- @param _context table? Context; defaults to none, ignored.
--- @return SyncLogger logger Never returned.
function ColdFaultLogger.child(_self, _name, _context)
    error(nil)
end

--- @class SyncInvalidNoopMeter:SyncNoopMeter
--- @field createCounter boolean Invalid class override, rejected before resource admission.
local InvalidMeter = Class.define("SyncInvalidNoopMeter", NoopMeter)
InvalidMeter.createCounter = false

--- Registers bounded declarations, passive filtered calls and lifecycle ownership.
--- @return nil
describe("NoopMeter", function()
    local budget, meters, loggers

    --- Creates and tracks an independent metric factory.
    --- @param name string? Instrumentation scope; defaults to statesync.probe.
    --- @return SyncNoopMeter meter Open tracked factory.
    local function create(name)
        local meter = NoopMeter:new({ budget = budget, name = name or "statesync.probe" })
        meters[#meters + 1] = meter
        return meter
    end

    --- Supplies three finite diagnostic-owner slots without enabling any signal.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 3 }) })
        meters, loggers = {}, {}
    end)

    --- Retires only fixture-owned logging and budget obligations.
    --- @return nil
    after_each(function()
        for _, meter in ipairs(meters) do assert.is_true(meter:dispose().ok) end
        for _, logger in ipairs(loggers) do logger:dispose() end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Kind-wide capabilities are immutable and contain no binding/declaration/owner history.
    --- @return nil
    it("shares disabled instruments while preserving independent scoped diagnostic owners", function()
        local first, second = create("game.first"), create("game.second")
        assert.equals(first, Meter.validate(first))
        assert.equals("game.first", first:getScope())
        assert.is_not.equal(first.logger, second.logger)
        local counter = first:createCounter("game.bytes", { unit = "By", description = "Accepted bytes" })
        assert.equals(counter, Instrument.validate(counter))
        assert.equals(counter, second:createCounter("other.quantity"))
        assert.equals(counter, counter:bind({ class = "Player", direction = "in" }))
        assert.equals("counter", counter:getKind())
        assert.is_false(counter:isEnabled())
        local gauge, histogram = first:createGauge("game.queue"), first:createHistogram("game.duration")
        assert.equals("gauge", gauge:getKind())
        assert.equals("histogram", histogram:getKind())
        assert.is_not.equal(counter, gauge)
        assert.is_not.equal(gauge, histogram)
        local filtered = counter:add(0.5)
        assert.is_true(filtered.ok)
        assert.equals("filtered", filtered.value)
        assert.equals(filtered, counter:add(0))
        assert.equals(filtered, gauge:record(-12.5))
        assert.equals(filtered, histogram:record(-1))
        --- A shared capability must not acquire caller-controlled mutable state.
        --- @return nil
        assert.has_error(function() counter._kind = "gauge" end, "metric_instrument_is_immutable")
        assert.equals(2, budget:getUsage("items"))
    end)

    --- Filtered recording still explicitly rejects malformed observations and wrong operations.
    --- @return nil
    it("rejects malformed or wrong-kind observations without conversion or allocation", function()
        local meter = create()
        local counter = meter:createCounter("probe.counter")
        local gauge = meter:createGauge("probe.gauge")
        local histogram = meter:createHistogram("probe.histogram")
        for _, value in ipairs({ math.huge, -math.huge, 0 / 0, "1", false, {}, setmetatable({}, {
            __tostring = error, __lt = error, __le = error,
        }) }) do
            assert.equals("invalid_metric_value", counter:add(value).error)
            assert.equals("invalid_metric_value", gauge:record(value).error)
            assert.equals("invalid_metric_value", histogram:record(value).error)
        end
        assert.equals("invalid_metric_value", counter:add(-1).error)
        assert.equals("invalid_metric_value", counter:add().error)
        assert.equals("invalid_metric_value", gauge:record().error)
        assert.equals("invalid_metric_operation", counter:record(1).error)
        assert.equals("invalid_metric_operation", gauge:add(1).error)
        assert.equals("invalid_metric_operation", histogram:add(1).error)
        assert.equals("filtered", counter:add(1.7976931348623157e308).value)
        assert.equals("filtered", gauge:record(-1.7976931348623157e308).value)
    end)

    --- Declarations are cold bounded input even when no metric consumer exists.
    --- @return nil
    it("rejects malformed names and unbounded unit or description metadata", function()
        local meter = create()
        for _, name in ipairs({ "", "1bad", "white space", "bad\nname", "\255", string.rep("a", 129), {} }) do
            --- Attempts malformed static metric metadata without publishing a series.
            --- @return nil
            assert.has_error(function() meter:createCounter(name) end, "invalid_metric_name")
        end
        for _, options in ipairs({
            false, setmetatable({}, {}), { unexpected = true }, { unit = "\n" },
            { unit = string.rep("x", 33) }, { unit = false }, { description = "\255" },
            { description = string.rep("a", 1025) },
        }) do
            --- Rejects unsupported or over-limit metadata before returning a capability.
            --- @return nil
            assert.has_error(function() meter:createHistogram("valid.metric", options) end)
        end
        assert.is_not_nil(meter:createGauge(string.rep("a", 128), {
            unit = string.rep("x", 32), description = string.rep("a", 1024),
        }))
        assert.is_not_nil(meter:createHistogram("valid.unit", { unit = "{packet}/s", description = "" }))
        assert.equals(1, budget:getActiveReservations())
    end)

    --- Labels are semantic bounded strings, never raw identities, addresses or record quantities.
    --- @return nil
    it("rejects identity keys and enforces exact label count and UTF8 byte ceilings", function()
        local counter = create():createCounter("valid.labels")
        for _, attributes in ipairs({
            false, setmetatable({}, {}), { address = "127.0.0.1" }, { accountid = "one" },
            { sessionid = "one" }, { connection = "one" }, { payload = "hidden" },
            { class = "" }, { class = "\255" }, { class = string.rep("x", 65) },
            { class = 1 }, { class = false }, { class = {} },
        }) do
            --- Rejects malformed or disallowed cold labels rather than exporting arbitrary data.
            --- @return nil
            assert.has_error(function() counter:bind(attributes) end)
        end
        local attributes = {}
        local keys = {
            "class", "operation", "event", "type", "direction", "endpoint", "delivery", "profile",
            "outcome", "reason", "kind", "phase", "state", "status", "signal", "route",
        }
        for _, key in ipairs(keys) do attributes[key] = string.rep("x", 64) end
        assert.equals(counter, counter:bind(attributes))
        attributes.result = "overflow"
        --- Attempts the seventeenth separately valid label under the finite count ceiling.
        --- @return nil
        assert.has_error(function() counter:bind(attributes) end, "metric_attribute_limit")
        assert.equals(counter, counter:bind({ class = "\226\130\172" }))
        assert.equals(counter, counter:bind())
    end)

    --- Validate role implementation before admission so invalid overrides cannot orphan a logger.
    --- @return nil
    it("rejects abstract unrelated and callback-based roles before allocating owned resources", function()
        --- Attempts construction of the abstract metric factory.
        --- @return nil
        assert.has_error(function() Meter:new({}) end, "abstract_meter")
        --- Attempts construction of the abstract metric capability.
        --- @return nil
        assert.has_error(function() Instrument:new({}) end, "abstract_metric_instrument")
        --- A same-name foreign class is not the actual role.
        --- @return nil
        assert.has_error(function() Meter.validate(setmetatable({}, Class.define("SyncMeter"))) end)
        local handles = NoopLogger._liveHandles
        --- Invalid inherited factory methods must fail before diagnostic acquisition.
        --- @return nil
        assert.has_error(function()
            InvalidMeter:new({ budget = budget, name = "invalid.override" })
        end)
        assert.equals(handles, NoopLogger._liveHandles)
        assert.equals(0, budget:getActiveReservations())
        local meter = create()
        meter.createCounter = meter.createCounter
        --- Even an otherwise genuine owner cannot replace a role method with an instance callback.
        --- @return nil
        assert.has_error(function() Meter.validate(meter) end)
        meter.createCounter = nil
    end)

    --- Metadata admission and failed logger acquisition must not leak items or diagnostic handles.
    --- @return nil
    it("rolls back cold logger failures and refuses over-budget factories unchanged", function()
        local logger = setmetatable(NoopLogger:new({ component = "MetricColdFault" }), ColdFaultLogger)
        loggers[#loggers + 1] = logger
        local handles = NoopLogger._liveHandles
        --- Fails after admission without transferring a child diagnostic resource.
        --- @return nil
        assert.has_error(function()
            NoopMeter:new({ budget = budget, name = "cold.failed", logger = logger })
        end, "meter_initialization_failed")
        assert.equals(handles, NoopLogger._liveHandles)
        assert.equals(0, budget:getActiveReservations())
        create("first")
        create("second")
        create("third")
        --- Attempts a fourth owner under the three-item shared budget.
        --- @return nil
        assert.has_error(function() create("fourth") end, "meter_capacity_unavailable")
        assert.equals(3, budget:getActiveReservations())
    end)

    --- Failed retirement closes declarations and preserves ownership, not a false successful shutdown.
    --- @return nil
    it("fences failed cleanup for retry and rejects recursive disposal", function()
        local meter = create()
        local counter = meter:createCounter("retained.counter")
        meter.logger = setmetatable(meter.logger, FaultLogger)
        meter.logger.remaining, meter.logger.target = 1, meter
        assert.equals("meter_disposal_failed", meter:dispose().error)
        assert.equals("meter_in_use", meter.logger.nested.error)
        assert.equals(1, budget:getActiveReservations())
        --- Closed factories cannot create fresh declarations during a cleanup retry.
        --- @return nil
        assert.has_error(function() meter:createCounter("late") end, "meter_closed")
        assert.is_true(meter:dispose().ok)
        assert.is_true(meter:dispose().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals("statesync.probe", meter:getScope())
        assert.equals("filtered", counter:add(1).value)
    end)

    --- Shared disabled capabilities must not retain old factories or caller declaration/binding graphs.
    --- @return nil
    it("discards cold metadata and lets retired owner graphs be collected", function()
        --- Returns only a shared capability and weak references to all former inputs/owners.
        --- @return SyncMetricInstrument counter Shared stateless capability.
        --- @return table references Weak original-object references.
        local function retired()
            local meter = create()
            local metadata = { unit = "s", description = "Not retained" }
            local attributes = { class = "Player" }
            local counter = meter:createCounter("retired.quantity", metadata):bind(attributes)
            local references = setmetatable({ meter, meter.logger, metadata, attributes }, { __mode = "v" })
            assert.is_true(meter:dispose().ok)
            meters[#meters] = nil
            return counter, references
        end
        local counter, references = retired()
        collectgarbage("collect")
        collectgarbage("collect")
        for index = 1, 4 do assert.is_nil(references[index]) end
        assert.equals("filtered", counter:add(1).value)
    end)

    --- The actual disabled bound recording methods must not allocate a signal/result per observation.
    --- @return nil
    it("keeps 10000 warmed bound counter gauge histogram cycles below 4 KiB", function()
        local meter = create()
        local counter = meter:createCounter("probe.count"):bind({ class = "Player" })
        local gauge = meter:createGauge("probe.queue"):bind({ direction = "in" })
        local histogram = meter:createHistogram("probe.duration", { unit = "ms" })
        local filtered = counter:add(1)
        --- Records through all real shared instrument methods without making attribute/result tables.
        --- @param count integer Fixed complete recording iterations.
        --- @return nil
        local function record(count)
            for _ = 1, count do
                if counter:isEnabled() or counter:add(1) ~= filtered or gauge:record(-2) ~= filtered
                    or histogram:record(0.5) ~= filtered then error("disabled_metric_changed") end
            end
        end
        local completed, growth = AllocationProbe.measure(record, 10000)
        assert.is_true(completed)
        assert.is_true(growth <= 4, ("disabled metric recording grew %.3f KiB; limit 4 KiB"):format(growth))
        assert.equals(1, budget:getUsage("items"))
        print(("Disabled metrics: 10000 bound three-instrument cycles; %.3f KiB Lua heap; limit 4 KiB"):format(growth))
    end)
end)
