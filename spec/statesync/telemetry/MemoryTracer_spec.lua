--- Exercises bounded local trace recording, faults and retirement.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local MemoryTracer = require("statesync.telemetry.MemoryTracer")

--- @class SyncMemoryTraceTestClock:SyncClock
--- @field time number Supplied local observation.
--- @field reads integer Number of source observations.
--- @field span SyncSpan? Borrowed span for reentrancy testing.
--- @field nested SyncResult? Nested finish result.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncMemoryTraceTestClock", Clock)

--- Creates a deterministic class-owned test source.
--- @return SyncMemoryTraceTestClock clock Open local source.
function TestClock:new()
    local clock = Clock.new(self)
    clock.time, clock.reads = 0, 0
    return clock
end

--- Samples the fixture and optionally attempts recursive completion.
--- @return number seconds Current fixture observation.
function TestClock:now()
    self.reads = self.reads + 1
    if self.span then self.nested = self.span:finish() end
    return self.time
end

--- @class SyncMemoryTraceFaultLogger:SyncNoopLogger
--- @field remaining integer Injected retirement failures.
--- @diagnostic disable-next-line: assign-type-mismatch
local FaultLogger = Class.define("SyncMemoryTraceFaultLogger", NoopLogger)

--- Fails once before normal logger retirement.
--- @return nil
function FaultLogger:dispose()
    if self.remaining > 0 then
        self.remaining = self.remaining - 1
        error("injected_logger_fault")
    end
    NoopLogger.dispose(self)
end

--- Registers focused lifecycle and recording cases.
--- @return nil
describe("MemoryTracer", function()
    local budget, clock, tracer

    --- Creates an independent tracer with small bounded capacities.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 100, bytes = 100000 }) })
        clock = TestClock:new()
        tracer = MemoryTracer:new({
            budget = budget, clock = clock, name = "game.simulation",
            maximumActiveSpans = 2, maximumFinishedSpans = 2,
        })
    end)

    --- Verifies all owned reservations are eventually retired.
    --- @return nil
    after_each(function()
        assert.is_true(tracer:dispose().ok)
        clock:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Completion order, paging gaps and copies are independent of passive observation.
    --- @return nil
    it("records bounded durations and returns independent completion pages", function()
        assert.equals(0, clock.reads)
        local first = tracer:startSpan("first")
        clock.time = 1
        local second = tracer:startSpan("second")
        clock.time = 2
        assert.is_true(second:finish().ok)
        clock.time = 3
        assert.is_true(first:finish().ok)
        assert.equals("finished", first:finish().value)
        clock.time = 4
        local third = tracer:startSpan("third")
        clock.time = 5
        assert.is_true(third:finish().ok)
        local reads = clock.reads
        local page = tracer:readPage({ after = 0, limit = 1 }).value
        assert.is_true(page.gap)
        assert.equals(2, page.frames[1].sequence)
        assert.equals("first", page.frames[1].name)
        assert.equals(3, page.frames[1].duration)
        page.frames[1].name = "modified"
        local again = tracer:readPage({ after = 1 }).value
        assert.equals("first", again.frames[1].name)
        assert.equals("third", again.frames[2].name)
        assert.equals(3, again.cursor)
        assert.equals(reads, clock.reads)
    end)

    --- Admission and malformed inputs fail before changing ownership.
    --- @return nil
    it("bounds active spans and rejects invalid declarations and pages", function()
        local first = tracer:startSpan("first")
        local second = tracer:startSpan("second")
        --- Attempts admission past the active capacity.
        --- @return nil
        assert.has_error(function() tracer:startSpan("third") end, "trace_capacity_unavailable")
        assert.equals(2, tracer:status().active)
        assert.is_true(first:finish().ok)
        --- Rejects a span name containing a control character.
        --- @return nil
        assert.has_error(function() tracer:startSpan("bad\nname") end, "invalid_span_name")
        --- Rejects unsupported tracing context.
        --- @return nil
        assert.has_error(function() tracer:startSpan("valid", {}) end, "unsupported_span_options")
        assert.equals("invalid_trace_history_cursor", tracer:readPage({ after = 3 }).error)
        assert.equals("invalid_trace_history_page_limit", tracer:readPage({ limit = 9 }).error)
        assert.is_true(second:finish().ok)
    end)

    --- Clock regression latches a failure without fabricating a completion.
    --- @return nil
    it("retains history and fences recording after clock faults", function()
        clock.time = 2
        local span = tracer:startSpan("valid")
        clock.time = 3
        assert.is_true(span:finish().ok)
        local active = tracer:startSpan("unfinished")
        clock.time = 1
        assert.equals("clock_regressed", active:finish().error)
        assert.is_false(active:isRecording())
        assert.equals("clock_regressed", tracer:status().fault)
        assert.equals(1, #tracer:readPage().value.frames)
        --- Refuses admission after a latched clock fault.
        --- @return nil
        assert.has_error(function() tracer:startSpan("refused") end, "clock_regressed")
    end)

    --- Reentrant providers cannot finish the capability twice.
    --- @return nil
    it("fences reentrant finish and retires unfinished capabilities", function()
        local span = tracer:startSpan("operation")
        clock.span = span
        clock.time = 1
        assert.is_true(span:finish().ok)
        assert.equals("tracer_in_use", clock.nested.error)
        clock.span = nil
        local unfinished = tracer:startSpan("abandoned")
        assert.is_true(tracer:dispose().ok)
        assert.is_false(unfinished:isRecording())
        assert.equals("tracer_closed", unfinished:finish().error)
        assert.equals("finished", span:finish().value)
    end)

    --- Sequence exhaustion leaves the active capability and existing history intact.
    --- @return nil
    it("refuses sequence reuse without publishing a partial completion", function()
        local span = tracer:startSpan("operation")
        tracer._nextSequence = Limits.bootstrap():get("sequenceValue") + 1
        assert.equals("trace_history_exhausted", span:finish().error)
        assert.equals(1, tracer:status().active)
        assert.equals(0, tracer:status().frames)
        assert.is_false(span:isRecording())
        --- Refuses new work after the non-reusing history sequence is exhausted.
        --- @return nil
        assert.has_error(function() tracer:startSpan("later") end, "trace_history_exhausted")
    end)

    --- Failed diagnostic cleanup keeps ownership fenced and reserved for retry.
    --- @return nil
    it("retains accounting until failed cleanup succeeds", function()
        local span = tracer:startSpan("unfinished")
        local logger = setmetatable(tracer.logger, FaultLogger)
        logger.remaining = 1
        assert.equals("tracer_disposal_failed", tracer:dispose().error)
        assert.equals(1, budget:getActiveReservations())
        assert.equals("tracer_closed", span:finish().error)
        assert.is_true(tracer:dispose().ok)
    end)
end)
