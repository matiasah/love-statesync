--- Provides bounded deferred local events with ordered, independently disposable listeners.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local EventListener = require("statesync.core.EventListener")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local RingBuffer = require("statesync.core.RingBuffer")
local bootstrap = Limits.bootstrap()
local maximum = bootstrap:get("sequenceValue")

--- @class SyncLocalEvent
--- @field name string Captured ASCII event name.
--- @field first SyncEventRecord|false First retained registration in order.
--- @field last SyncEventRecord|false Last retained registration in order.

--- @class SyncLocalOccurrence
--- @field event SyncLocalEvent|false Captured event, cleared after delivery.
--- @field count integer Exact argument count.
--- @field a any First borrowed argument.
--- @field b any Second borrowed argument.
--- @field c any Third borrowed argument.
--- @field d any Fourth borrowed argument.

--- @class SyncEventRecord
--- @field owner SyncEventEmitter|false Accounting owner until reclamation.
--- @field event SyncLocalEvent|false Owning event list until reclamation.
--- @field listener SyncEventListener|false Borrowed listener until revocation.
--- @field method function|false Captured class-owned operation.
--- @field id integer Never-reused owner-local registration number.
--- @field once boolean Whether to revoke before first invocation.
--- @field active boolean Whether future invocation remains eligible.
--- @field previous SyncEventRecord|false Previous retained registration.
--- @field next SyncEventRecord|false Next retained registration.
--- @field reclaimNext SyncEventRecord|false Next dispatch-quarantined record.

--- @class SyncEventRegistration
--- @field private _record SyncEventRecord Unique record, never reassigned to another registration.
--- @field private _fieldMeta table Shared class-method lookup.
local Registration = Class.define("SyncEventRegistration")
Registration._fieldMeta = { __index = Registration }

--- @class SyncEventEmitter
--- @field protected logger SyncLogger? Dedicated handle, possibly absent on failed construction.
--- @field private _events table<string, SyncLocalEvent> Captured finite event registry.
--- @field private _occurrences SyncLocalOccurrence[] Cold reusable argument records.
--- @field private _queue SyncRingBuffer? Owned occurrence FIFO.
--- @field private _capacity SyncReservation? Cold listener/argument-record reservation.
--- @field private _queueCapacity integer Reserved occurrence count.
--- @field private _maximumListeners integer Reserved registration count.
--- @field private _perUpdate integer Maximum initial occurrences dispatched per update.
--- @field private _writeIndex integer Next argument record at the FIFO tail.
--- @field private _listenerCount integer Live plus dispatch-quarantined registrations.
--- @field private _nextId integer Next owner-local registration number.
--- @field private _updating boolean Whether dispatch currently borrows records.
--- @field private _quarantine SyncEventRecord|false Revoked records awaiting snapshot completion.
--- @field private _closing boolean Whether cleanup has fenced admission.
--- @field private _retiring boolean Whether owned cleanup is active.
--- @field private _disposed boolean Whether all ownership has retired.
--- @field private _callbackFailures integer Saturating callback fault count.
--- @field private _diagnosticFailures integer Saturating diagnostic-port fault count.
--- @field private _fault string|false Latched construction/cleanup failure, false when absent.
--- @field private _failureSite SyncLogSite? Bound diagnostic, absent before site construction.
--- @field private _failureFields table<string, string|integer> Reused safe scalar log input.
--- @field private _results table<string, SyncResult> Shared finite runtime outcomes.
local EventEmitter = Class.define("SyncEventEmitter")
EventEmitter._results = {
    accepted = Result.success(), closed = Result.failure("event_emitter_closed"),
    full = Result.failure("event_queue_full"), listeners = Result.failure("event_listener_capacity"),
    unknown = Result.failure("unknown_local_event"), arity = Result.failure("event_argument_limit"),
    reentrant = Result.failure("reentrant_update"), inUse = Result.failure("event_emitter_in_use"),
    counter = Result.failure("event_registration_exhausted"), failed = Result.failure("event_listener_failed"),
    cleanup = Result.failure("event_disposal_failed"),
}

--- Checks a positive exact count against a finite bootstrap ceiling.
--- @param value any Candidate count.
--- @param limit integer Supported maximum.
--- @return boolean valid Whether it is a supported count.
function EventEmitter._count(value, limit)
    return type(value) == "number" and value >= 1 and value <= limit and value % 1 == 0
end

--- Copies a dense registry without retaining caller-owned declaration tables.
--- @param names string[] One through the configured maximum unique ASCII names.
--- @return table<string, SyncLocalEvent> events Independent ordered-list owners.
function EventEmitter._capture(names)
    assert(type(names) == "table" and getmetatable(names) == nil, "invalid_local_events")
    local count, events = 0, {}
    for index in next, names do
        count = count + 1
        assert(EventEmitter._count(index, bootstrap:get("localEventNames")), "invalid_local_event_index")
    end
    assert(EventEmitter._count(count, bootstrap:get("localEventNames")), "invalid_local_event_count")
    for index = 1, count do
        local name = rawget(names, index)
        assert(type(name) == "string" and #name <= bootstrap:get("localEventNameBytes")
            and name:match("^[A-Za-z_][A-Za-z0-9_]*$"), "invalid_local_event_name")
        assert(events[name] == nil, "duplicate_local_event")
        events[name] = { name = name, first = false, last = false }
    end
    return events
end

--- Initializes preadmitted argument storage and owned diagnostic/FIFO resources.
--- @param owner SyncEventEmitter Cold owner.
--- @param budget SyncBudget Borrowed accounting scope.
--- @param parent SyncLogger Validated logging parent.
--- @return nil
function EventEmitter._initialize(owner, budget, parent)
    for index = 1, owner._queueCapacity do
        owner._occurrences[index] = { event = false, count = 0, a = false, b = false, c = false, d = false }
    end
    owner.logger = LoggerFactory.derive(parent, "EventEmitter")
    owner._failureSite = owner.logger:site({
        name = "local_event.listener_failed", level = "error", message = "Local event listener failed",
        fields = {
            event = { type = "string", maxBytes = bootstrap:get("localEventNameBytes") },
            registration = { type = "number" }, exceptionType = { type = "string", maxBytes = 16 },
        },
    })
    local ok, queue = pcall(RingBuffer.new, RingBuffer, {
        budget = budget, capacity = owner._queueCapacity, maximumBytes = 0, logger = owner.logger,
    })
    if not ok then
        if Class.isInstance(queue, RingBuffer) then owner._queue = queue end
        error("event_queue_initialization_failed", 2)
    end
    owner._queue = queue
end

--- Reserves all local notification storage before admitting events or listeners.
--- Failed rollback throws the fenced owner for explicit cleanup retry, never a successful return.
--- @param options table Budget, events, and optional logger/capacity/listener/update limits.
--- @return SyncEventEmitter emitter Empty dedicated lifecycle notification owner.
function EventEmitter:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_event_emitter_options")
    for key in next, options do
        assert(key == "budget" or key == "events" or key == "logger" or key == "capacity"
            or key == "maximumListeners" or key == "eventsPerUpdate", "invalid_event_emitter_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_event_emitter_budget")
    local events = EventEmitter._capture(options.events)
    local capacity = options.capacity
    if capacity == nil then capacity = bootstrap:get("localEventQueue") end
    local listeners = options.maximumListeners
    if listeners == nil then listeners = bootstrap:get("localEventListeners") end
    assert(EventEmitter._count(capacity, bootstrap:get("localEventQueue")), "invalid_event_queue_limit")
    assert(EventEmitter._count(listeners, bootstrap:get("localEventListeners")), "invalid_event_listener_limit")
    local perUpdate = options.eventsPerUpdate
    if perUpdate == nil then perUpdate = math.min(capacity, bootstrap:get("localEventDispatch")) end
    assert(EventEmitter._count(perUpdate, math.min(capacity, bootstrap:get("localEventDispatch"))),
        "invalid_event_dispatch_limit")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _events = events, _occurrences = {}, _queueCapacity = capacity, _maximumListeners = listeners,
        _perUpdate = perUpdate, _writeIndex = 1, _listenerCount = 0, _nextId = 1, _updating = false,
        _quarantine = false, _closing = false, _retiring = false, _disposed = false, _callbackFailures = 0,
        _diagnosticFailures = 0, _fault = false,
        _failureFields = { event = "", registration = 0, exceptionType = "" },
    }, self)
    assert(Class.isInstance(owner, EventEmitter), "invalid_event_emitter_class")
    local admission = options.budget:reserve({ items = capacity + 1, listeners = listeners })
    assert(admission.ok, "event_emitter_capacity_unavailable")
    owner._capacity = admission.value
    local initialized = pcall(EventEmitter._initialize, owner, options.budget, parent)
    if not initialized then
        owner._closing, owner._retiring, owner._fault = true, true, "event_emitter_initialization_failed"
        local retired = pcall(EventEmitter._retire, owner)
        owner._retiring = false
        if not retired then error(owner, 0) end
        error("event_emitter_initialization_failed", 2)
    end
    return owner
end

--- Registers an independent borrowed listener without invoking it.
--- @param name string Captured local event name.
--- @param listener SyncEventListener Open class-owned listener.
--- @param options table? Optional once boolean; defaults to repeated delivery.
--- @return SyncResult result Admission carrying an immutable registration, or explicit refusal.
function EventEmitter:on(name, listener, options)
    if self._closing then return EventEmitter._results.closed end
    local event = type(name) == "string" and self._events[name]
    if not event then return EventEmitter._results.unknown end
    if self._listenerCount == self._maximumListeners then return EventEmitter._results.listeners end
    if self._nextId > maximum then return EventEmitter._results.counter end
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_event_registration_options")
    for key in next, options do assert(key == "once", "invalid_event_registration_option") end
    assert(options.once == nil or type(options.once) == "boolean", "invalid_event_once")
    EventListener.validate(listener)
    local record = {
        owner = self, event = event, listener = listener, method = Class._lookup(getmetatable(listener), "onEvent"),
        id = self._nextId, once = options.once == true, active = true,
        previous = event.last, next = false, reclaimNext = false,
    }
    local admission = Result.success(Registration._create(record))
    if event.last then event.last.next = record else event.first = record end
    event.last = record
    self._listenerCount, self._nextId = self._listenerCount + 1, self._nextId + 1
    return admission
end

--- Admits borrowed argument references into a reusable record, never dispatching inline.
--- @param name string Captured local event name.
--- @param ... any Zero through four arguments; explicit nil arity is preserved.
--- @return SyncResult result Shared queue admission, not proof of listener completion.
function EventEmitter:emit(name, ...)
    if self._closing then return EventEmitter._results.closed end
    local event = type(name) == "string" and self._events[name]
    if not event then return EventEmitter._results.unknown end
    local count = select("#", ...)
    if count > 4 then return EventEmitter._results.arity end
    local occurrence = self._occurrences[self._writeIndex]
    if not self._queue:push(occurrence, 0).ok then return EventEmitter._results.full end
    occurrence.event, occurrence.count = event, count
    occurrence.a, occurrence.b, occurrence.c, occurrence.d = ...
    self._writeIndex = self._writeIndex % self._queueCapacity + 1
    return EventEmitter._results.accepted
end

--- Unlinks a revoked record only when no dispatch snapshot can traverse its links.
--- @param record SyncEventRecord Retained inactive record.
--- @return nil
function EventEmitter:_reclaim(record)
    local event = assert(record.event, "event_record_missing")
    if record.previous then record.previous.next = record.next else event.first = record.next end
    if record.next then record.next.previous = record.previous else event.last = record.previous end
    record.owner, record.event, record.previous, record.next, record.reclaimNext = false, false, false, false, false
    self._listenerCount = self._listenerCount - 1
end

--- Revokes immediately while preserving snapshot links/capacity until callback return.
--- @param record SyncEventRecord Unique current registration.
--- @return nil
function EventEmitter:_remove(record)
    if not record.active then return end
    record.active, record.listener, record.method = false, false, false
    if self._updating then
        record.reclaimNext, self._quarantine = self._quarantine, record
    else
        self:_reclaim(record)
    end
end

--- Invokes the captured class operation with exactly the admitted positional arity.
--- @param record SyncEventRecord Eligible registration borrowed through return.
--- @param occurrence SyncLocalOccurrence Oldest queued arguments.
--- @return boolean ok Whether the callback returned normally.
--- @return any failure Opaque error object on failure, never converted or retained.
function EventEmitter._invoke(record, occurrence)
    local method, listener = record.method, record.listener
    local event = assert(occurrence.event, "local_occurrence_missing")
    if record.once then record.owner:_remove(record) end
    local count = occurrence.count
    if count == 0 then return pcall(method, listener, event.name) end
    if count == 1 then return pcall(method, listener, event.name, occurrence.a) end
    if count == 2 then return pcall(method, listener, event.name, occurrence.a, occurrence.b) end
    if count == 3 then return pcall(method, listener, event.name, occurrence.a, occurrence.b, occurrence.c) end
    return pcall(method, listener, event.name, occurrence.a, occurrence.b, occurrence.c, occurrence.d)
end

--- Reports only declared safe origin scalars, isolating diagnostic-provider faults.
--- @param event string Captured event name.
--- @param record SyncEventRecord Failed registration.
--- @param kind string Lua type of the opaque error, not its contents.
--- @return nil
function EventEmitter:_report(event, record, kind)
    self._callbackFailures = math.min(maximum, self._callbackFailures + 1)
    local fields = self._failureFields
    fields.event, fields.registration, fields.exceptionType = event, record.id, kind
    local ok, result = pcall(self._failureSite.emit, self._failureSite, fields)
    if not ok or not Class.isInstance(result, Result) or not result.ok then
        self._diagnosticFailures = math.min(maximum, self._diagnosticFailures + 1)
    end
end

--- Delivers a bounded initial batch, isolating listener faults and rejecting recursion.
--- @return SyncResult result Success or event_listener_failed after all eligible attempts.
function EventEmitter:update()
    if self._closing then return EventEmitter._results.closed end
    if self._updating then return EventEmitter._results.reentrant end
    self._updating = true
    local failed = false
    local count = math.min(self._perUpdate, self._queue:getCount())
    for _ = 1, count do
        local occurrence = assert(self._queue:peek(), "event_queue_invariant")
        local event = assert(occurrence.event, "local_occurrence_missing")
        local record, last = event.first, event.last
        while record do
            if record.active then
                if record.listener._disposed then
                    self:_remove(record)
                else
                    local ok, failure = EventEmitter._invoke(record, occurrence)
                    if not ok then
                        failed = true
                        self:_report(event.name, record, type(failure))
                    end
                end
            end
            if record == last then break end
            record = record.next
        end
        while self._quarantine do
            local retired = self._quarantine
            self._quarantine = retired.reclaimNext
            self:_reclaim(retired)
        end
        assert(self._queue:pop() == occurrence, "event_queue_invariant")
        occurrence.event, occurrence.count = false, 0
        occurrence.a, occurrence.b, occurrence.c, occurrence.d = false, false, false, false
    end
    self._updating = false
    return failed and EventEmitter._results.failed or EventEmitter._results.accepted
end

--- Reads pending records, including any callback-borrowed head, without progress.
--- @return integer count Queued or currently borrowed occurrences.
function EventEmitter:getPendingCount()
    return self._queue and self._queue:getCount() or 0
end

--- Reads retained registration capacity, including dispatch-quarantined records.
--- @return integer count Charged registration slots.
function EventEmitter:getListenerCount()
    return self._listenerCount
end

--- Reads bounded listener fault accounting without formatting caught errors.
--- @return integer count Failed callback attempts.
--- @return boolean saturated Whether precision has reached its finite ceiling.
function EventEmitter:getCallbackFailures()
    return self._callbackFailures, self._callbackFailures == maximum
end

--- Reads bounded logging fault accounting without recursive diagnostic output.
--- @return integer count Rejected, invalid or raising diagnostic emissions.
--- @return boolean saturated Whether precision has reached its finite ceiling.
function EventEmitter:getDiagnosticFailures()
    return self._diagnosticFailures, self._diagnosticFailures == maximum
end

--- Reads the latched construction/cleanup code, never the caught exception object.
--- @return string? reason Stable fault code, absent when no lifecycle fault has occurred.
function EventEmitter:getFault()
    return self._fault or nil
end

--- Retires registrations and owned ports in retryable order after pending work drains.
--- @return nil
function EventEmitter:_retire()
    for _, event in next, self._events do
        while event.first do self:_remove(event.first) end
    end
    if self._queue then
        assert(self._queue:dispose().ok, "event_queue_disposal_invariant")
        self._queue = nil
    end
    if self.logger then self.logger:dispose(); self.logger = nil; self._failureSite = nil end
    if self._capacity then
        assert(self._capacity:release().ok, "event_reservation_release_failed")
        self._capacity = nil
    end
    self._events, self._occurrences, self._disposed = {}, {}, true
end

--- Fences cleanup failures for retry, never silently discarding admitted notifications.
--- @return SyncResult result Success or explicit busy/cleanup failure.
function EventEmitter:dispose()
    if self._disposed then return EventEmitter._results.accepted end
    if self._updating or self._retiring or self:getPendingCount() ~= 0 then return EventEmitter._results.inUse end
    self._closing, self._retiring = true, true
    local retired = pcall(EventEmitter._retire, self)
    self._retiring = false
    if not retired then
        if not self._fault then self._fault = "event_disposal_failed" end
        return EventEmitter._results.cleanup
    end
    return EventEmitter._results.accepted
end

--- Creates an immutable capability around one never-recycled registration record.
--- @param record SyncEventRecord Newly admitted private record.
--- @return SyncEventRegistration registration Independent revocation capability.
function Registration._create(record)
    local state = setmetatable({ _record = record }, Registration._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = Registration.__newindex, __metatable = Registration,
    })
end

--- Reads immediate listener eligibility without advancing dispatch.
--- @return boolean disposed Whether this registration has been revoked.
function Registration:isDisposed()
    return not self._record.active
end

--- Revokes this registration only; borrowed listeners and sibling handles remain open.
--- @return SyncResult result Idempotent successful revocation.
function Registration:dispose()
    local record = self._record
    if record.owner then record.owner:_remove(record) end
    return EventEmitter._results.accepted
end

--- Rejects assignment to registration capabilities.
--- @param _self SyncEventRegistration Target value, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Registration.__newindex(_self, _key, _value)
    error("event_registration_is_immutable", 2)
end

return EventEmitter
