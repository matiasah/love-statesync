--- Owns bounded completion handles and generation-fenced owner-update notifications.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local CompletionObserver = require("statesync.core.CompletionObserver")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local RingBuffer = require("statesync.core.RingBuffer")
local bootstrap = Limits.bootstrap()

--- @alias SyncHandleState "pending"|"succeeded"|"failed"|"disposed"
--- @alias SyncCompletionState "pending"|"queued"|"dispatching"|"delivered"|"failed"|"cancelled"

--- @class SyncCompletionRecord
--- @field owner SyncCompletionQueue? Accounting owner, cleared on retirement.
--- @field handle SyncHandle? Borrowed operation, cleared on retirement.
--- @field observer SyncCompletionObserver? Borrowed observer, cleared on retirement/cancellation.
--- @field method function? Captured class-owned operation, cleared on retirement/cancellation.
--- @field previous SyncCompletionRecord|false Previous live registration.
--- @field next SyncCompletionRecord|false Next live registration.
--- @field state SyncCompletionState Current notification state.

--- @class SyncHandle
--- @field protected logger SyncLogger Dedicated operation diagnostic handle.
--- @field private _owner SyncCompletionQueue? Owner, absent after disposal.
--- @field private _id integer Never-reused owner-local identity.
--- @field private _generation integer Captured owner generation.
--- @field private _state SyncHandleState Current operation state.
--- @field private _result SyncResult? Retained terminal outcome, absent while pending/disposed.
--- @field private _cancelRequested boolean Whether cancellation was admitted.
--- @field private _sealed boolean Whether new cancellation is no longer eligible.
--- @field private _first SyncCompletionRecord|false First retained registration.
--- @field private _last SyncCompletionRecord|false Last retained registration.
--- @field private _observerCount integer Registrations awaiting retirement.
local Handle = Class.define("SyncHandle")

--- @class SyncCompletionRegistration
--- @field private _record SyncCompletionRecord Private live/retired notification state.
--- @field private _fieldMeta table Shared class-method lookup.
local Registration = Class.define("SyncCompletionRegistration")
Registration._fieldMeta = { __index = Registration }

--- @class SyncCompletionQueue
--- @field protected logger SyncLogger? Dedicated owner diagnostic handle until cleanup.
--- @field private _budget SyncBudget? Borrowed capacity scope, absent after disposal.
--- @field private _capacity SyncReservation? Cold handle/observer capacity, absent after disposal.
--- @field private _queue SyncRingBuffer? Reserved notification FIFO, absent after disposal.
--- @field private _handles table<integer, SyncHandle> Live admitted operations.
--- @field private _handleCount integer Live admitted operation count.
--- @field private _observerCount integer Retained pending/queued notifications.
--- @field private _maximumHandles integer Finite admitted operation ceiling.
--- @field private _maximumObservers integer Finite retained notification ceiling.
--- @field private _perHandle integer Per-operation retained notification ceiling.
--- @field private _perUpdate integer Maximum notification attempts per update.
--- @field private _generation integer Unique Lua-state owner generation.
--- @field private _nextId integer Next never-reused operation identity.
--- @field private _updating boolean Reentrancy guard.
--- @field private _publishing boolean Whether a guarded notification append is active.
--- @field private _creating boolean Whether handle initialization is active.
--- @field private _closing boolean Whether cleanup has permanently fenced operations.
--- @field private _disposed boolean Whether this owner has retired.
--- @field private _callbackFailures integer Saturating safe callback-failure count.
--- @field private _failuresSaturated boolean Whether diagnostic count precision is exhausted.
--- @field private _nextGeneration integer Shared next owner generation.
--- @field private _results table<string, SyncResult> Shared finite admission/failure results.
local CompletionQueue = Class.define("SyncCompletionQueue")
CompletionQueue._nextGeneration = 1
CompletionQueue._results = {
    accepted = Result.success(), closed = Result.failure("completion_closed"),
    handles = Result.failure("handle_capacity"), observers = Result.failure("observer_capacity"),
    stale = Result.failure("stale_completion"), invalid = Result.failure("invalid_completion"),
    pending = Result.failure("handle_pending"), inUse = Result.failure("completion_in_use"),
    sealed = Result.failure("cancellation_unavailable"), terminal = Result.failure("already_terminal"),
    cancelled = Result.failure("cancellation_pending"), reentrant = Result.failure("reentrant_update"),
    counter = Result.failure("counter_exhausted"), logger = Result.failure("handle_initialization_failed"),
    unavailable = Result.failure("completion_queue_unavailable"),
    cleanup = Result.failure("completion_disposal_failed"),
}

--- Validates one finite constructor count without coercion.
--- @param value any Candidate count.
--- @param maximum integer Maximum supported count.
--- @return boolean valid Whether it is a supported positive integer.
function CompletionQueue._count(value, maximum)
    return type(value) == "number" and value >= 1 and value <= maximum and value % 1 == 0
end

--- Initializes owned diagnostic/FIFO resources inside the constructor cleanup boundary.
--- @param owner SyncCompletionQueue Cold owner.
--- @param parent SyncLogger Validated logging parent.
--- @return nil
function CompletionQueue._initialize(owner, parent)
    owner.logger = LoggerFactory.derive(parent, "CompletionQueue")
    local ok, queue = pcall(RingBuffer.new, RingBuffer, {
        budget = owner._budget, capacity = owner._maximumObservers, maximumBytes = 0, logger = owner.logger,
    })
    if not ok then
        if Class.isInstance(queue, RingBuffer) then owner._queue = queue end
        error("completion_queue_initialization_failed", 2)
    end
    owner._queue = queue
end

--- Constructs a finite owner without completing operations or calling game code.
--- @param options table Budget and optional logger/count overrides.
--- @return SyncCompletionQueue owner Dedicated completion owner.
function CompletionQueue:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_completion_options")
    for key in next, options do
        assert(key == "budget" or key == "logger" or key == "maximumHandles" or key == "maximumObservers"
            or key == "maximumObserversPerHandle" or key == "callbacksPerUpdate", "invalid_completion_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_completion_budget")
    local maximumHandles = options.maximumHandles
    if maximumHandles == nil then maximumHandles = bootstrap:get("completionHandles") end
    local maximumObservers = options.maximumObservers
    if maximumObservers == nil then maximumObservers = bootstrap:get("completionObservers") end
    assert(CompletionQueue._count(maximumHandles, bootstrap:get("completionHandles")), "invalid_handle_limit")
    assert(CompletionQueue._count(maximumObservers, bootstrap:get("completionObservers")), "invalid_observer_limit")
    local perHandle = options.maximumObserversPerHandle
    if perHandle == nil then perHandle = math.min(maximumObservers, bootstrap:get("completionPerHandleObservers")) end
    local perUpdate = options.callbacksPerUpdate
    if perUpdate == nil then perUpdate = math.min(maximumObservers, bootstrap:get("completionCallbacks")) end
    assert(CompletionQueue._count(perHandle, math.min(maximumObservers,
        bootstrap:get("completionPerHandleObservers"))), "invalid_handle_observer_limit")
    assert(CompletionQueue._count(perUpdate, math.min(maximumObservers,
        bootstrap:get("completionCallbacks"))), "invalid_completion_update_limit")
    assert(CompletionQueue._nextGeneration <= 281474976710655, "completion_generation_exhausted")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local generation = CompletionQueue._nextGeneration
    CompletionQueue._nextGeneration = generation + 1
    local owner = setmetatable({
        _budget = options.budget, _handles = {}, _handleCount = 0, _observerCount = 0,
        _maximumHandles = maximumHandles, _maximumObservers = maximumObservers,
        _perHandle = perHandle, _perUpdate = perUpdate, _generation = generation,
        _nextId = 1, _updating = false, _publishing = false, _creating = false, _closing = false, _disposed = false,
        _callbackFailures = 0, _failuresSaturated = false,
    }, self)
    assert(Class.isInstance(owner, CompletionQueue), "invalid_completion_class")
    local capacity = options.budget:reserve({ handles = maximumHandles, observers = maximumObservers })
    assert(capacity.ok, "completion_capacity_unavailable")
    owner._capacity = capacity.value
    local initialized = pcall(CompletionQueue._initialize, owner, parent)
    if not initialized then
        owner._closing = true
        if not pcall(CompletionQueue._retireOwner, owner) then error(owner, 0) end
        error("completion_initialization_failed", 2)
    end
    return owner
end

--- Constructs one handle while recursive handle creation and owner disposal are fenced.
--- @return SyncResult result Admission carrying a Handle, or diagnostic initialization failure.
function CompletionQueue:_createHandle()
    local handle = setmetatable({
        _owner = self, _id = self._nextId, _generation = self._generation, _state = "pending",
        _cancelRequested = false, _sealed = false, _first = false, _last = false, _observerCount = 0,
    }, Handle)
    local result = Result.success(handle)
    local ok, logger = pcall(LoggerFactory.derive, self.logger, "Handle")
    if not ok then return CompletionQueue._results.logger end
    handle.logger = logger
    self._handles[handle._id] = handle
    self._handleCount, self._nextId = self._handleCount + 1, self._nextId + 1
    return result
end

--- Creates one pending operation inside pre-reserved handle capacity.
--- @return SyncResult result Admission carrying a Handle, or explicit failure.
function CompletionQueue:createHandle()
    if self._closing then return CompletionQueue._results.closed end
    if self._publishing or self._creating then return CompletionQueue._results.inUse end
    if self._handleCount >= self._maximumHandles then return CompletionQueue._results.handles end
    if self._nextId > 281474976710655 then return CompletionQueue._results.counter end
    self._creating = true
    local ok, result = pcall(CompletionQueue._createHandle, self)
    self._creating = false
    if not ok then error(result, 0) end
    return result
end

--- Checks exact instance ownership and its captured generation.
--- @param handle any Candidate handle.
--- @param generation integer Captured completion generation.
--- @return boolean valid Whether this is the current admitted operation.
function CompletionQueue:_owns(handle, generation)
    return Class.isInstance(handle, Handle) and handle._owner == self and generation == self._generation
        and self._handles[handle._id] == handle
end

--- Seals cancellation before a feature's irreversible action, never after cancellation.
--- @param handle SyncHandle Admitted pending operation.
--- @param generation integer Captured owner generation.
--- @return SyncResult result Eligibility outcome without performing the external action.
function CompletionQueue:makeIrreversible(handle, generation)
    if self._closing then return CompletionQueue._results.closed end
    if self._publishing then return CompletionQueue._results.inUse end
    if not self:_owns(handle, generation) then return CompletionQueue._results.stale end
    if handle._state ~= "pending" then return CompletionQueue._results.terminal end
    if handle._cancelRequested then return CompletionQueue._results.cancelled end
    handle._sealed = true
    return CompletionQueue._results.accepted
end

--- Stages one operation's existing registrations in order while publication is guarded.
--- @param queue SyncRingBuffer Exclusively borrowed notification FIFO.
--- @param handle SyncHandle Pending handle with fixed registrations.
--- @return nil
function CompletionQueue._stage(queue, handle)
    local record = handle._first
    while record do
        local pushed = queue:push(record, 0)
        assert(Class.isInstance(pushed, Result) and pushed.ok, "completion_queue_unavailable")
        record = record.next
    end
end

--- Stores a proved terminal outcome and stages notifications without invoking observers.
--- @param handle SyncHandle Admitted operation.
--- @param generation integer Generation captured when starting its work.
--- @param result SyncResult Feature-owned terminal outcome after cleanup/commit proof.
--- @return SyncResult admission Immediate completion admission, not observer delivery.
function CompletionQueue:complete(handle, generation, result)
    if self._closing then return CompletionQueue._results.closed end
    if self._publishing then return CompletionQueue._results.inUse end
    if not self:_owns(handle, generation) then return CompletionQueue._results.stale end
    if handle._state ~= "pending" then return CompletionQueue._results.terminal end
    if not Class.isInstance(result, Result) then return CompletionQueue._results.invalid end
    local success = result.ok
    if type(success) ~= "boolean" then return CompletionQueue._results.invalid end
    local queue = assert(self._queue, "completion_queue_missing")
    if queue:getCount() + handle._observerCount > self._maximumObservers then return CompletionQueue._results.unavailable end
    local tail, count, bytes = RingBuffer._appendCheckpoint(queue)
    self._publishing = true
    local staged = pcall(CompletionQueue._stage, queue, handle)
    if not staged then
        RingBuffer._rollbackAppends(queue, tail, count, bytes, handle._observerCount)
        local record = handle._first
        while record do
            record.state = "pending"
            record = record.next
        end
        self._publishing = false
        return CompletionQueue._results.unavailable
    end
    local record = handle._first
    while record do
        record.state = "queued"
        record = record.next
    end
    handle._result = result
    handle._state = success and "succeeded" or "failed"
    self._publishing = false
    return CompletionQueue._results.accepted
end

--- Appends one late registration while its owner excludes reentrant mutation.
--- @param queue SyncRingBuffer Exclusively borrowed notification FIFO.
--- @param record SyncCompletionRecord New registration not yet linked to its handle.
--- @return nil
function CompletionQueue._stageLate(queue, record)
    local pushed = queue:push(record, 0)
    assert(Class.isInstance(pushed, Result) and pushed.ok, "completion_queue_unavailable")
    record.state = "queued"
end

--- Registers bounded delivery capacity before linking a borrowed observer.
--- @param handle SyncHandle Current admitted operation.
--- @param observer SyncCompletionObserver Open class-owned observer.
--- @return SyncResult result Admission carrying an immutable registration.
function CompletionQueue:_register(handle, observer)
    if self._closing then return CompletionQueue._results.closed end
    if self._publishing then return CompletionQueue._results.inUse end
    if self._observerCount >= self._maximumObservers or handle._observerCount >= self._perHandle then
        return CompletionQueue._results.observers
    end
    CompletionObserver.validate(observer)
    local record = {
        owner = self, handle = handle, observer = observer,
        method = Class._lookup(getmetatable(observer), "onComplete"),
        previous = handle._last, next = false, state = "pending",
    }
    local registration = Registration._create(record)
    local result = Result.success(registration)
    if handle._state ~= "pending" then
        local queue = assert(self._queue, "completion_queue_missing")
        local tail, count, bytes = RingBuffer._appendCheckpoint(queue)
        self._publishing = true
        local staged = pcall(CompletionQueue._stageLate, queue, record)
        if not staged then RingBuffer._rollbackAppends(queue, tail, count, bytes, 1) end
        self._publishing = false
        if not staged then return CompletionQueue._results.unavailable end
    end
    if handle._last then handle._last.next = record else handle._first = record end
    handle._last = record
    handle._observerCount, self._observerCount = handle._observerCount + 1, self._observerCount + 1
    return result
end

--- Unlinks a retained registration and releases owner references without history growth.
--- @param record SyncCompletionRecord Owned retained record.
--- @param state SyncCompletionState Final or dispatching state.
--- @return nil
function CompletionQueue:_retire(record, state)
    local handle = assert(record.handle, "completion_handle_missing")
    if record.previous then record.previous.next = record.next else handle._first = record.next end
    if record.next then record.next.previous = record.previous else handle._last = record.previous end
    handle._observerCount, self._observerCount = handle._observerCount - 1, self._observerCount - 1
    record.owner, record.handle, record.observer, record.method = nil, nil, nil, nil
    record.previous, record.next, record.state = false, false, state
end

--- Cancels a notification without releasing a queued slot before it is reclaimed.
--- @param record SyncCompletionRecord Owned retained registration.
--- @return SyncResult result Logical cancellation admission.
function CompletionQueue:_cancelRegistration(record)
    if self._publishing then return CompletionQueue._results.inUse end
    if record.state == "pending" then
        self:_retire(record, "cancelled")
    else
        record.state, record.observer, record.method = "cancelled", nil, nil
    end
    return CompletionQueue._results.accepted
end

--- Dispatches only the initial bounded FIFO slice; callbacks added here wait for another update.
--- @return SyncResult result Update admission or explicit closed/reentrancy failure.
function CompletionQueue:update()
    if self._closing then return CompletionQueue._results.closed end
    if self._updating then return CompletionQueue._results.reentrant end
    if self._publishing then return CompletionQueue._results.inUse end
    self._updating = true
    local queue = assert(self._queue, "completion_queue_missing")
    local count = math.min(self._perUpdate, queue:getCount())
    for _ = 1, count do
        local record = assert(queue:pop(), "completion_queue_invariant")
        local observer, handle, method = record.observer, record.handle, record.method
        if record.state == "cancelled" or not observer or observer._disposed then
            self:_retire(record, "cancelled")
        else
            local terminal = assert(handle and handle._result, "completion_result_missing")
            record.state = "dispatching"
            local ok = pcall(method, observer, handle, terminal)
            self:_retire(record, ok and "delivered" or "failed")
            if not ok then
                if self._callbackFailures < 281474976710655 then
                    self._callbackFailures = self._callbackFailures + 1
                    if self._callbackFailures == 281474976710655 then self._failuresSaturated = true end
                end
            end
        end
    end
    self._updating = false
    return CompletionQueue._results.accepted
end

--- Retires one terminal unobserved handle without discarding pending job ownership.
--- @param handle SyncHandle Current admitted handle.
--- @return SyncResult result Success or explicit pending/in-use outcome.
function CompletionQueue:_disposeHandle(handle)
    if self._publishing then return CompletionQueue._results.inUse end
    if handle._state == "pending" then return CompletionQueue._results.pending end
    if handle._observerCount ~= 0 then return CompletionQueue._results.inUse end
    handle.logger:dispose()
    self._handles[handle._id] = nil
    self._handleCount = self._handleCount - 1
    handle._owner, handle._result, handle._state = nil, nil, "disposed"
    return CompletionQueue._results.accepted
end

--- Reads callback failure accounting without dispatching or formatting caught errors.
--- @return integer count Failed callback attempts.
--- @return boolean saturated Whether the count has reached its safe precision ceiling.
function CompletionQueue:getCallbackFailures()
    return self._callbackFailures, self._failuresSaturated
end

--- Releases already quiescent owned resources in retryable order.
--- @return nil
function CompletionQueue:_retireOwner()
    if self._queue then
        assert(self._queue:dispose().ok, "completion_queue_disposal_invariant")
        self._queue = nil
    end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._capacity then
        assert(self._capacity:release().ok, "completion_reservation_release_failed")
        self._capacity = nil
    end
    self._budget, self._disposed = nil, true
end

--- Retires only after operations and queued/borrowed notification ownership are reclaimed.
--- @return SyncResult result Success, in-use refusal or retryable cleanup failure.
function CompletionQueue:dispose()
    if self._disposed then return CompletionQueue._results.accepted end
    if self._updating or self._publishing or self._creating or self._handleCount ~= 0 or self._observerCount ~= 0 then
        return CompletionQueue._results.inUse
    end
    self._closing, self._updating = true, true
    local ok = pcall(CompletionQueue._retireOwner, self)
    self._updating = false
    if not ok then return CompletionQueue._results.cleanup end
    return CompletionQueue._results.accepted
end

--- Reads the immediate immutable operation-state snapshot.
--- @return SyncHandleState state Current lifecycle state.
function Handle:status()
    return self._state
end

--- Reads a retained terminal outcome without making progress.
--- @return SyncResult? result Terminal result, absent while pending/disposed.
--- @return string? reason handle_closed after disposal.
function Handle:result()
    if self._state == "disposed" then return nil, "handle_closed" end
    return self._result
end

--- Exposes the captured owner generation for qualified completion producers.
--- @return integer generation Captured non-wrapping generation.
function Handle:getGeneration()
    return self._generation
end

--- Registers deferred delivery without invoking the observer inline.
--- @param observer SyncCompletionObserver Borrowed open observer.
--- @return SyncResult result Registration admission or explicit closed/capacity failure.
function Handle:onComplete(observer)
    if self._state == "disposed" then return CompletionQueue._results.closed end
    return assert(self._owner, "completion_owner_missing"):_register(self, observer)
end

--- Requests cancellation without fabricating a terminal or undoing external effects.
--- @return SyncResult result Cancellation-request admission or eligibility failure.
function Handle:cancel()
    if self._state == "disposed" then return CompletionQueue._results.closed end
    if self._owner._publishing then return CompletionQueue._results.inUse end
    if self._state ~= "pending" then return CompletionQueue._results.terminal end
    if self._sealed then return CompletionQueue._results.sealed end
    self._cancelRequested = true
    return CompletionQueue._results.accepted
end

--- Reads admitted cancellation intent without completing the job.
--- @return boolean requested Whether cancellation has been requested.
function Handle:isCancellationRequested()
    return self._cancelRequested
end

--- Releases only terminal notification-free ownership.
--- @return SyncResult result Success or pending/in-use outcome.
function Handle:dispose()
    if self._state == "disposed" then return CompletionQueue._results.accepted end
    return assert(self._owner, "completion_owner_missing"):_disposeHandle(self)
end

--- Creates an immutable registration envelope without a global per-instance registry.
--- @param record SyncCompletionRecord Owner-managed record.
--- @return SyncCompletionRegistration registration Deferred delivery capability.
function Registration._create(record)
    local state = setmetatable({ _record = record }, Registration._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = Registration.__newindex, __metatable = Registration,
    })
end

--- Reads notification state without causing delivery.
--- @return SyncCompletionState state Pending, queued, dispatching or final state.
function Registration:status()
    return self._record.state
end

--- Revokes future delivery while retaining queued reclamation accounting until update.
--- @return SyncResult result Cancellation admission or in-progress outcome.
function Registration:dispose()
    local record = self._record
    if record.state == "dispatching" then return CompletionQueue._results.inUse end
    if not record.owner then return CompletionQueue._results.accepted end
    return record.owner:_cancelRegistration(record)
end

--- Rejects assignment to registration envelopes.
--- @param _self SyncCompletionRegistration Target value, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Registration.__newindex(_self, _key, _value)
    error("completion_registration_is_immutable", 2)
end

return CompletionQueue
