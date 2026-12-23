--- Exercises disabled tracing without implying trace context or export.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local Tracer = require("statesync.telemetry.Tracer")
local Span = require("statesync.telemetry.Span")
local NoopTracer = require("statesync.telemetry.NoopTracer")

--- @class SyncTracerFaultLogger:SyncNoopLogger
--- @field remaining integer Injected retirement failures.
--- @field target SyncNoopTracer? Borrowed reentrancy fixture.
--- @field nested SyncResult? Nested retirement result.
--- @diagnostic disable-next-line: assign-type-mismatch
local FaultLogger = Class.define("SyncTracerFaultLogger", NoopLogger)

--- Attempts recursive cleanup and fails once before normal retirement.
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

--- Registers disabled tracer ownership and validation cases.
--- @return nil
describe("NoopTracer", function()
    local budget, tracer

    --- Reserves a single independently owned tracer.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 1 }) })
        tracer = NoopTracer:new({ budget = budget, name = "game.simulation" })
    end)

    --- Retires the fixture without disposing borrowed parents.
    --- @return nil
    after_each(function()
        assert.is_true(tracer:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Retained disabled spans are owner-free and remain inert after retirement.
    --- @return nil
    it("shares immutable non-recording spans without retaining the tracer", function()
        assert.equals(tracer, Tracer.validate(tracer))
        assert.equals("game.simulation", tracer:getScope())
        local span = tracer:startSpan("statesync.operation Player.move")
        assert.equals(span, Span.validate(span))
        assert.equals(span, tracer:startSpan("other.span"))
        assert.is_false(span:isRecording())
        assert.equals("filtered", span:finish().value)
        --- Ordinary assignment cannot make a shared span recording.
        --- @return nil
        assert.has_error(function() span.recording = true end, "trace_span_is_immutable")
        assert.is_true(tracer:dispose().ok)
        assert.is_false(span:isRecording())
        assert.equals("filtered", span:finish().value)
        --- No new span may be declared through the retired factory.
        --- @return nil
        assert.has_error(function() tracer:startSpan("after") end, "tracer_closed")
    end)

    --- No context or options may be silently dropped by the disabled implementation.
    --- @return nil
    it("rejects malformed names and unsupported propagation options", function()
        for _, name in ipairs({ "", "\255", "line\nbreak", string.rep("a", 129), false, {} }) do
            --- Attempts an invalid static span name.
            --- @return nil
            assert.has_error(function() tracer:startSpan(name) end, "invalid_span_name")
        end
        assert.is_not_nil(tracer:startSpan(string.rep("a", 128)))
        --- Rejects options instead of claiming context propagation.
        --- @return nil
        assert.has_error(function() tracer:startSpan("valid", {}) end, "unsupported_span_options")
        --- Refuses a second owner under the one-item budget.
        --- @return nil
        assert.has_error(function()
            NoopTracer:new({ budget = budget, name = "other" })
        end, "tracer_capacity_unavailable")
    end)

    --- The failed owner remains fenced and charged until retry.
    --- @return nil
    it("fences failed cleanup and rejects recursive retirement", function()
        local logger = setmetatable(tracer.logger, FaultLogger)
        logger.remaining, logger.target = 1, tracer
        assert.equals("tracer_disposal_failed", tracer:dispose().error)
        assert.equals("tracer_in_use", logger.nested.error)
        assert.equals(1, budget:getActiveReservations())
        --- Failed cleanup cannot reopen span admission.
        --- @return nil
        assert.has_error(function() tracer:startSpan("valid") end, "tracer_closed")
        assert.is_true(tracer:dispose().ok)
    end)
end)
