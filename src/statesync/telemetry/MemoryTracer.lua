--- Records bounded local span durations without distributed trace propagation.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local NoopMeter = require("statesync.telemetry.NoopMeter")
local Tracer = require("statesync.telemetry.Tracer")
local Span = require("statesync.telemetry.Span")
local limits = Limits.bootstrap()

--- @class SyncMemorySpanState
--- @field owner SyncMemoryTracer? Owning tracer while active.
--- @field name string? Captured span name while active.
--- @field started number? Guarded monotonic start time while active.
--- @field finished boolean Whether this span completed successfully.

--- @class SyncMemorySpan:SyncSpan
--- @field private _states table<SyncMemorySpan, SyncMemorySpanState> Weak-key capability state.
--- @field private _finished SyncResult Shared completed outcome.
--- @field private _closed SyncResult Shared retired-owner refusal.
--- @field private _busy SyncResult Shared reentrant-operation refusal.
--- @diagnostic disable-next-line: assign-type-mismatch
local MemorySpan = Class.define("SyncMemorySpan", Span)
MemorySpan._states = setmetatable({}, { __mode = "k" })
MemorySpan._finished = Result.success("finished")
MemorySpan._closed = Result.failure("tracer_closed")
MemorySpan._busy = Result.failure("tracer_in_use")

--- @class SyncMemoryTraceFrame
--- @field sequence integer Non-reusing completion-order sequence.
--- @field name string Captured static span name.
--- @field started number Guarded monotonic start time in seconds.
--- @field finished number Guarded monotonic finish time in seconds.
--- @field duration number Nonnegative elapsed seconds.

--- @class SyncMemoryTracePage
--- @field frames SyncMemoryTraceFrame[] Independent oldest-first frame copies.
--- @field cursor integer Exclusive cursor after the returned frames.
--- @field gap boolean Whether an explicit cursor predates evicted history.

--- @class SyncMemoryTracerOptions
--- @field budget SyncBudget Borrowed items/bytes accounting scope.
--- @field clock SyncClock Borrowed monotonic source.
--- @field name string Static instrumentation scope.
--- @field logger SyncLogger? Diagnostic parent; defaults to the budget logger.
--- @field maximumActiveSpans integer? Concurrent span ceiling; defaults to 16.
--- @field maximumFinishedSpans integer? Retained completion ceiling; defaults to 128.

--- @class SyncMemoryTracer:SyncTracer
--- @field protected logger SyncLogger? Dedicated diagnostic owner until cleanup.
--- @field private _scope string Static instrumentation scope.
--- @field private _clock SyncGuardedClock? Owned wrapper over the borrowed source.
--- @field private _reservation SyncReservation? Owned fixed metadata/history capacity.
--- @field private _active table<SyncMemorySpan, boolean> Active capabilities owned by this tracer.
--- @field private _activeCount integer Number of unfinished spans.
--- @field private _maximumActive integer Concurrent span ceiling.
--- @field private _frames table<integer, SyncMemoryTraceFrame> Bounded completion-order ring.
--- @field private _maximumFinished integer Retained completion ceiling.
--- @field private _head integer Oldest ring position.
--- @field private _count integer Number of retained completions.
--- @field private _nextSequence integer Next non-reusing completion sequence.
--- @field private _fault string? Latched safe clock or unexpected-operation fault.
--- @field private _busy boolean Whether sampling, inspection or cleanup is active.
--- @field private _closing boolean Whether cleanup has fenced span operations.
--- @field private _disposed boolean Whether retirement succeeded.
--- @field private _done SyncResult Shared successful retirement.
--- @field private _busyResult SyncResult Shared reentrant-operation refusal.
--- @field private _closed SyncResult Shared retired-owner refusal.
--- @field private _cleanup SyncResult Shared retryable cleanup failure.
--- @field private _invalidPage SyncResult Shared invalid page options.
--- @field private _invalidCursor SyncResult Shared invalid cursor.
--- @field private _invalidLimit SyncResult Shared invalid page size.
--- @field private _readFailed SyncResult Shared inspection failure.
--- @field private _exhausted SyncResult Shared sequence exhaustion.
--- @diagnostic disable-next-line: assign-type-mismatch
local MemoryTracer = Class.define("SyncMemoryTracer", Tracer)
MemoryTracer._done = Result.success()
MemoryTracer._busyResult = Result.failure("tracer_in_use")
MemoryTracer._closed = Result.failure("tracer_closed")
MemoryTracer._cleanup = Result.failure("tracer_disposal_failed")
MemoryTracer._invalidPage = Result.failure("invalid_trace_history_options")
MemoryTracer._invalidCursor = Result.failure("invalid_trace_history_cursor")
MemoryTracer._invalidLimit = Result.failure("invalid_trace_history_page_limit")
MemoryTracer._readFailed = Result.failure("trace_history_read_failed")
MemoryTracer._exhausted = Result.failure("trace_history_exhausted")

--- Rejects ordinary mutation of an active or completed span capability.
--- @param _self SyncMemorySpan Target span, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function MemorySpan.__newindex(_self, _key, _value)
    error("trace_span_is_immutable", 2)
end

--- Validates one configurable positive integer ceiling.
--- @param value any Candidate bound.
--- @param maximum integer Bootstrap ceiling.
--- @return boolean valid Whether value is within the ceiling.
function MemoryTracer._validLimit(value, maximum)
    return type(value) == "number" and value >= 1 and value <= maximum and value % 1 == 0
end

--- Creates owned diagnostics and a guarded wrapper without sampling the borrowed clock.
--- @param source SyncClock Borrowed validated clock.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function MemoryTracer:_initialize(source, parent)
    self.logger = LoggerFactory.derive(parent, "MemoryTracer")
    self._clock = GuardedClock:new({ source = source, logger = self.logger })
end

--- Reserves all active slots, retained frames and one replacement before acquiring diagnostics.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncMemoryTracerOptions Budget, clock, scope and optional span ceilings.
--- @return SyncMemoryTracer tracer Open local recording tracer.
function MemoryTracer:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_tracer_options")
    for key in next, options do
        assert(key == "budget" or key == "clock" or key == "name" or key == "logger"
            or key == "maximumActiveSpans" or key == "maximumFinishedSpans", "invalid_tracer_option")
    end
    local budget, source = options.budget, options.clock
    assert(Class.isInstance(budget, Budget), "invalid_tracer_budget")
    Clock.validate(source)
    local scope = NoopMeter._name(options.name)
    local active, finished = options.maximumActiveSpans, options.maximumFinishedSpans
    if active == nil then active = 16 end
    if finished == nil then finished = 128 end
    assert(MemoryTracer._validLimit(active, limits:get("traceActiveSpans")), "invalid_trace_active_limit")
    assert(MemoryTracer._validLimit(finished, limits:get("traceHistorySpans")), "invalid_trace_history_limit")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _scope = scope, _active = {}, _activeCount = 0, _maximumActive = active,
        _frames = {}, _maximumFinished = finished, _head = 1, _count = 0, _nextSequence = 1,
        _busy = false, _closing = false, _disposed = false,
    }, self)
    assert(Class.isInstance(owner, MemoryTracer), "invalid_tracer_class")
    Tracer.validate(owner)
    local slots = active + finished + 1
    local admission = budget:reserve({
        items = 1 + slots, bytes = limits:get("metricNameBytes") * (1 + slots),
    })
    assert(admission.ok, "tracer_capacity_unavailable")
    owner._reservation = admission.value
    local initialized = pcall(MemoryTracer._initialize, owner, source, parent)
    if not initialized then
        owner._closing, owner._busy = true, true
        local retired = pcall(MemoryTracer._retire, owner)
        owner._busy = false
        if not retired then error(owner, 0) end
        error("tracer_initialization_failed", 2)
    end
    return owner
end

--- Samples a start and publishes one owned capability while the tracer guard is held.
--- @param name string Validated static span name.
--- @return SyncMemorySpan span Newly admitted recording capability.
function MemoryTracer:_start(name)
    local now, reason = self._clock:now()
    if now == nil then self._fault = reason; error(reason, 0) end
    local span = setmetatable({}, MemorySpan)
    MemorySpan._states[span] = { owner = self, name = name, started = now, finished = false }
    Span.validate(span)
    self._active[span] = true
    self._activeCount = self._activeCount + 1
    return span
end

--- Starts one bounded local timed span; distributed context options are not supported.
--- @param name string Nonempty bounded canonical UTF-8 name without control bytes.
--- @param options table? Unsupported context/options; defaults to none and non-nil is rejected.
--- @return SyncMemorySpan span Recording capability owned by this tracer until completion.
function MemoryTracer:startSpan(name, options)
    assert(not self._closing, "tracer_closed")
    assert(not self._busy, "tracer_in_use")
    assert(not self._fault, self._fault or "trace_failed")
    assert(options == nil, "unsupported_span_options")
    Tracer.validateName(name)
    assert(self._activeCount < self._maximumActive, "trace_capacity_unavailable")
    assert(self._nextSequence <= limits:get("sequenceValue"), "trace_history_exhausted")
    self._busy = true
    local ok, span = pcall(MemoryTracer._start, self, name)
    self._busy = false
    if not ok then
        if not self._fault then self._fault = "trace_start_failed" end
        error(self._fault, 2)
    end
    return span
end

--- Reads the static instrumentation scope without sampling.
--- @return string scope Original instrumentation name.
function MemoryTracer:getScope()
    return self._scope
end

--- Reports whether this capability can still record a local completion.
--- @return boolean recording Whether its owner remains active and unfaulted.
function MemorySpan:isRecording()
    local state = MemorySpan._states[self]
    local owner = state and state.owner
    return owner ~= nil and not owner._closing and not owner._fault
        and owner._nextSequence <= limits:get("sequenceValue")
end

--- Appends one completion only after a trusted finish time and sequence are available.
--- @param span SyncMemorySpan Exact active capability.
--- @param state SyncMemorySpanState Private active span state.
--- @return SyncResult result Completion or explicit clock/sequence failure.
function MemoryTracer:_finish(span, state)
    if self._nextSequence > limits:get("sequenceValue") then return MemoryTracer._exhausted end
    local now, reason = self._clock:now()
    if now == nil then self._fault = reason; return Result.failure(reason) end
    local frame = {
        sequence = self._nextSequence, name = state.name,
        started = state.started, finished = now, duration = now - state.started,
    }
    if self._count == self._maximumFinished then
        self._frames[self._head] = frame
        self._head = self._head % self._maximumFinished + 1
    else
        local position = (self._head + self._count - 1) % self._maximumFinished + 1
        self._frames[position] = frame
        self._count = self._count + 1
    end
    self._nextSequence = self._nextSequence + 1
    self._active[span] = nil
    self._activeCount = self._activeCount - 1
    state.owner, state.name, state.started, state.finished = nil, nil, nil, true
    return MemorySpan._finished
end

--- Completes one local span or retains it after an explicit clock/sequence failure.
--- @return SyncResult result Shared completion or explicit lifecycle/fault refusal.
function MemorySpan:finish()
    local state = MemorySpan._states[self]
    if state.finished then return MemorySpan._finished end
    local owner = state.owner
    if not owner or owner._closing then return MemorySpan._closed end
    if owner._busy then return MemorySpan._busy end
    if owner._fault then return Result.failure(owner._fault) end
    owner._busy = true
    local ok, result = pcall(MemoryTracer._finish, owner, self, state)
    owner._busy = false
    if not ok then
        owner._fault = "trace_finish_failed"
        return Result.failure(owner._fault)
    end
    return result
end

--- Copies a bounded completion page without advancing time or exposing retained frames.
--- @param options table? Plain `after` cursor and `limit`; defaults to retained floor and eight.
--- @return SyncResult result Independent page or explicit validation/lifecycle failure.
function MemoryTracer:readPage(options)
    if self._closing then return MemoryTracer._closed end
    if self._busy then return MemoryTracer._busyResult end
    if options == nil then options = {} end
    if type(options) ~= "table" or getmetatable(options) ~= nil then return MemoryTracer._invalidPage end
    for key in next, options do
        if key ~= "after" and key ~= "limit" then return MemoryTracer._invalidPage end
    end
    local after, maximum = options.after, options.limit
    if maximum == nil then maximum = 8 end
    if not MemoryTracer._validLimit(maximum, 8) then return MemoryTracer._invalidLimit end
    if after ~= nil and (type(after) ~= "number" or after < 0 or after >= self._nextSequence
        or after % 1 ~= 0) then return MemoryTracer._invalidCursor end
    self._busy = true
    local ok, page = pcall(MemoryTracer._readPage, self, after, maximum)
    self._busy = false
    if not ok then return MemoryTracer._readFailed end
    return Result.success(page)
end

--- Copies one bounded oldest-first page under the tracer guard.
--- @param after integer? Exclusive cursor; nil starts at the retained floor.
--- @param maximum integer Maximum number of returned frames.
--- @return SyncMemoryTracePage page Independent completion frames and retention evidence.
function MemoryTracer:_readPage(after, maximum)
    local oldest = self._count > 0 and self._frames[self._head].sequence or self._nextSequence
    local cursor = after == nil and oldest - 1 or after
    local gap = after ~= nil and after < oldest - 1
    local frames = {}
    for offset = 0, self._count - 1 do
        local position = (self._head + offset - 1) % self._maximumFinished + 1
        local frame = self._frames[position]
        if frame.sequence > cursor then
            frames[#frames + 1] = {
                sequence = frame.sequence, name = frame.name, started = frame.started,
                finished = frame.finished, duration = frame.duration,
            }
            cursor = frame.sequence
            if #frames == maximum then break end
        end
    end
    return { frames = frames, cursor = cursor, gap = gap }
end

--- Reports passive local ownership and fault state without sampling time.
--- @return table status Independent scalar lifecycle and retention snapshot.
function MemoryTracer:status()
    return {
        state = self._disposed and "disposed" or (self._closing and "closing" or "open"),
        active = self._activeCount, frames = self._count,
        oldest = self._count > 0 and self._frames[self._head].sequence or nil,
        newest = self._nextSequence - 1, fault = self._fault,
    }
end

--- Retires active capabilities, retained history and owned resources before accounting.
--- @return nil
function MemoryTracer:_retire()
    for span in next, self._active do
        local state = MemorySpan._states[span]
        if state then state.owner, state.name, state.started = nil, nil, nil end
    end
    self._active, self._activeCount, self._frames, self._count = {}, 0, {}, 0
    if self._clock then self._clock:dispose(); self._clock = nil end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then assert(self._reservation:release().ok, "tracer_reservation_release_failed") end
    self._reservation, self._disposed = nil, true
end

--- Fences new work, abandons unfinished spans and retains failed cleanup for retry.
--- @return SyncResult result Success or retained/reentrant cleanup refusal.
function MemoryTracer:dispose()
    if self._disposed then return MemoryTracer._done end
    if self._busy then return MemoryTracer._busyResult end
    self._closing, self._busy = true, true
    local retired = pcall(MemoryTracer._retire, self)
    self._busy = false
    if not retired then return MemoryTracer._cleanup end
    return MemoryTracer._done
end

return MemoryTracer
