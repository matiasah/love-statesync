--- Verifies bounded local notification admission, snapshot lifetimes and exact deferred arity.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local LogSite = require("statesync.core.LogSite")
local NoopLogger = require("statesync.core.NoopLogger")
local EventListener = require("statesync.core.EventListener")
local EventEmitter = require("statesync.core.EventEmitter")
local AllocationProbe = require("spec.support.AllocationProbe")

--- @class SyncLocalProbeListener:SyncEventListener
--- @field mode string Selected fixture operation.
--- @field calls table[] Captured exact tuples outside allocation probes.
--- @field count integer Total invocations.
--- @field conversions integer Forbidden exception stringifications.
--- @field emitter SyncEventEmitter? Borrowed reentrancy fixture.
--- @field registration SyncEventRegistration? Own registration.
--- @field late SyncLocalProbeListener? Listener added during dispatch.
--- @field remove SyncEventRegistration[] Registrations removed during dispatch.
--- @field nested SyncResult? Nested update outcome.
--- @field disposal SyncResult? Borrowed owner-disposal attempt.
--- @field emitted SyncResult? First recursive publication.
--- @field overflow SyncResult? Second recursive publication.
--- @field added SyncResult? Late registration admission.
--- @field retained integer? Registration capacity seen inside callback.
--- @field pending integer? Borrowed occurrence count seen inside callback.
--- @field revoked boolean? Own revocation observed before callback work.
--- @field order string[]? Shared fixture invocation trace.
--- @field label string? Stable trace label.
local ProbeListener = Class.define("SyncLocalProbeListener", EventListener)

--- Creates a real class-owned listener with an independent diagnostic lifetime.
--- @param mode string? Behavior; defaults to tuple recording.
--- @return SyncLocalProbeListener listener Open test listener.
function ProbeListener:new(mode)
    local listener = EventListener.new(self)
    listener.mode, listener.calls, listener.count, listener.conversions = mode or "record", {}, 0, 0
    listener.remove = {}
    return listener
end

--- Records exact argument arity or exercises explicit reentrancy/failure boundaries.
--- @param name string Captured local event name.
--- @param ... any Zero through four borrowed arguments.
--- @return nil
function ProbeListener:onEvent(name, ...)
    self.count = self.count + 1
    if self.mode == "allocation" then
        local a, b, c, d = ...
        if name ~= "first" or select("#", ...) ~= 4 or a ~= false or b ~= nil or c ~= 23 or d ~= nil then
            error("local_event_tuple_changed")
        end
        return
    end
    if self.order then self.order[#self.order + 1] = self.label end
    self.calls[#self.calls + 1] = { name = name, count = select("#", ...), ... }
    if self.mode == "opaque" then error(self) end
    if self.mode == "nil" then error(nil) end
    if self.mode == "recursive" then
        self.revoked = self.registration:isDisposed()
        self.pending = self.emitter:getPendingCount()
        self.nested, self.disposal = self.emitter:update(), self.emitter:dispose()
        self.emitted, self.overflow = self.emitter:emit(name, 95), self.emitter:emit(name, 96)
        self.added = self.emitter:on(name, self.late)
    elseif self.mode == "remove" then
        self.mode = "record"
        for _, registration in ipairs(self.remove) do registration:dispose() end
        self.retained = self.emitter:getListenerCount()
        self.added = self.emitter:on(name, self.late)
    elseif self.mode == "self" then
        self.registration:dispose()
        self.retained = self.emitter:getListenerCount()
        self.added = self.emitter:on(name, self.late)
    end
end

--- Detects accidental conversion of an opaque callback exception.
--- @return string text Sentinel that must never be requested.
function ProbeListener:__tostring()
    self.conversions = self.conversions + 1
    return "forbidden_local_event_conversion"
end

--- @class SyncLocalFaultSite:SyncLogSite
--- @field mode string Selected port failure.
--- @field values table? Safe copied diagnostic scalars.
local FaultSite = Class.define("SyncLocalFaultSite", LogSite)

--- Advertises an enabled diagnostic test port.
--- @param _self SyncLocalFaultSite Unused port.
--- @return boolean enabled Always true.
function FaultSite.isEnabled(_self)
    return true
end

--- Captures only safe declared fields before simulating a diagnostic-port fault.
--- @param values table<string, string|integer> Declared scalar capture.
--- @return SyncResult result Explicit failure unless this selected port raises.
function FaultSite:emit(values)
    self.values = { event = values.event, registration = values.registration, exceptionType = values.exceptionType }
    if self.mode == "throw" then error(nil) end
    if self.mode == "invalid" then return nil end
    return Result.failure("fixture_log_rejected")
end

--- @class SyncLocalCleanupLogger:SyncNoopLogger
--- @field remaining integer Injected cleanup faults remaining.
local CleanupLogger = Class.define("SyncLocalCleanupLogger", NoopLogger)

--- Fails once before retirement so the owner must retain accounting and allow retry.
--- @return nil
function CleanupLogger:dispose()
    if self.remaining > 0 then
        self.remaining = self.remaining - 1
        error(nil)
    end
    NoopLogger.dispose(self)
end

--- @class SyncLocalConstructionLogger:SyncNoopLogger
local ConstructionLogger = Class.define("SyncLocalConstructionLogger", NoopLogger)

--- Supplies one recoverable cleanup fault on the emitter-owned handle.
--- @param component string Requested fixed component name.
--- @param context table? Optional copied context; defaults to none.
--- @return SyncLogger logger Independent handle with a one-shot cleanup fault.
function ConstructionLogger:child(component, context)
    local logger = setmetatable(NoopLogger.child(self, component, context), CleanupLogger)
    logger.remaining = 1
    return logger
end

--- Registers focused lifecycle, admission and ordinary allocation cases.
--- @return nil
describe("EventEmitter", function()
    local budget, owners, listeners

    --- Creates and tracks one finite local lifecycle owner.
    --- @param overrides table? Constructor replacements; defaults to a small two-event owner.
    --- @return SyncEventEmitter owner Open empty fixture.
    local function createOwner(overrides)
        local options = {
            budget = budget, events = { "first", "second" }, capacity = 4,
            maximumListeners = 5, eventsPerUpdate = 2,
        }
        for key, value in pairs(overrides or {}) do options[key] = value end
        local owner = EventEmitter:new(options)
        owners[#owners + 1] = owner
        return owner
    end

    --- Creates and tracks one borrowed listener.
    --- @param mode string? Fixture operation; defaults to record.
    --- @return SyncLocalProbeListener listener Open listener.
    local function createListener(mode)
        local listener = ProbeListener:new(mode)
        listeners[#listeners + 1] = listener
        return listener
    end

    --- Supplies separately bounded metadata, registration and borrowed-byte dimensions.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 128, listeners = 64, bytes = 0 }) })
        owners, listeners = {}, {}
    end)

    --- Reclaims only test-owned listeners, then drains revoked local notifications.
    --- @return nil
    after_each(function()
        for _, listener in ipairs(listeners) do listener:dispose() end
        for _, owner in ipairs(owners) do
            while owner:getPendingCount() > 0 do assert.is_true(owner:update().ok) end
            assert.is_true(owner:dispose().ok)
        end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Qualifies copied declarations and exact leading/middle/trailing nil arity.
    --- @return nil
    it("queues exact positional tuples without inline callbacks or declaration aliases", function()
        local names = { "first", "second" }
        local owner, listener = createOwner({ events = names, capacity = 5 }), createListener()
        names[1] = "changed"
        local registration = owner:on("first", listener).value
        assert.is_false(registration:isDisposed())
        assert.is_true(owner:emit("first").ok)
        assert.is_true(owner:emit("first", nil).ok)
        assert.is_true(owner:emit("first", nil, false).ok)
        assert.is_true(owner:emit("first", nil, false, 23).ok)
        assert.is_true(owner:emit("first", false, nil, 23, nil).ok)
        assert.equals(0, listener.count)
        assert.equals(5, owner:getPendingCount())
        assert.is_true(owner:update().ok)
        assert.equals(2, listener.count)
        assert.is_true(owner:update().ok)
        assert.equals(4, listener.count)
        assert.is_true(owner:update().ok)
        assert.equals(5, listener.count)
        assert.equals(0, listener.calls[1].count)
        assert.equals(1, listener.calls[2].count)
        assert.equals(2, listener.calls[3].count)
        assert.is_nil(listener.calls[3][1])
        assert.is_false(listener.calls[3][2])
        assert.equals(3, listener.calls[4].count)
        assert.is_nil(listener.calls[4][1])
        assert.is_false(listener.calls[4][2])
        assert.equals(23, listener.calls[4][3])
        assert.equals(4, listener.calls[5].count)
        assert.is_false(listener.calls[5][1])
        assert.is_nil(listener.calls[5][2])
        assert.equals(23, listener.calls[5][3])
        assert.is_nil(listener.calls[5][4])
        assert.equals("unknown_local_event", owner:emit("changed").error)
    end)

    --- Keeps full admission and rejected retirement from overwriting any queued record.
    --- @return nil
    it("charges cold capacities and rejects overflow or invalid arguments unchanged", function()
        local owner, listener = createOwner({ capacity = 2 }), createListener()
        local registration = owner:on("first", listener).value
        assert.equals(5, budget:getUsage("items"))
        assert.equals(5, budget:getUsage("listeners"))
        assert.equals("event_argument_limit", owner:emit("first", 1, 2, 3, 4, 5).error)
        assert.equals("unknown_local_event", owner:emit({}).error)
        assert.equals("unknown_local_event", owner:on("missing", listener).error)
        assert.equals(0, owner:getPendingCount())
        assert.is_true(owner:emit("first", 1).ok)
        assert.is_true(owner:emit("first", 2).ok)
        assert.equals("event_queue_full", owner:emit("first", 3).error)
        assert.equals("event_emitter_in_use", owner:dispose().error)
        assert.is_false(registration:isDisposed())
        assert.is_true(owner:update().ok)
        assert.equals(1, listener.calls[1][1])
        assert.equals(2, listener.calls[2][1])
        assert.is_true(owner:dispose().ok)
        assert.is_true(registration:isDisposed())
        assert.is_false(listener._disposed)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("listeners"))
        assert.equals("event_emitter_closed", owner:emit("first").error)
        assert.equals("event_emitter_closed", owner:on("first", listener).error)
        assert.equals("event_emitter_closed", owner:update().error)
    end)

    --- Pins the current queue head and snapshot while recursive work waits for a new update.
    --- @return nil
    it("revokes once before invocation and defers recursively emitted occurrences", function()
        local owner = createOwner({ capacity = 2 })
        local first, normal, late = createListener("recursive"), createListener(), createListener()
        first.emitter, first.late = owner, late
        first.registration = owner:on("first", first, { once = true }).value
        assert.is_true(owner:on("first", normal).ok)
        assert.is_true(owner:emit("first", 42).ok)
        assert.is_true(owner:update().ok)
        assert.is_true(first.revoked)
        assert.equals(1, first.pending)
        assert.equals("reentrant_update", first.nested.error)
        assert.equals("event_emitter_in_use", first.disposal.error)
        assert.is_true(first.emitted.ok)
        assert.equals("event_queue_full", first.overflow.error)
        assert.is_true(first.added.ok)
        assert.equals(1, first.count)
        assert.equals(42, normal.calls[1][1])
        assert.equals(0, late.count)
        assert.equals(1, owner:getPendingCount())
        assert.is_true(owner:update().ok)
        assert.equals(1, first.count)
        assert.equals(95, normal.calls[2][1])
        assert.equals(95, late.calls[1][1])
    end)

    --- Preserves successors and the original snapshot tail despite mutation during delivery.
    --- @return nil
    it("skips removed next and tail listeners without visiting newly appended listeners", function()
        local owner = createOwner()
        local first, second, third, tail, late =
            createListener("remove"), createListener(), createListener(), createListener(), createListener()
        first.emitter, first.late = owner, late
        owner:on("first", first)
        first.remove[1] = owner:on("first", second).value
        owner:on("first", third)
        first.remove[2] = owner:on("first", tail).value
        assert.is_true(owner:emit("first").ok)
        assert.is_true(owner:update().ok)
        assert.equals(4, first.retained)
        assert.is_true(first.added.ok)
        assert.equals(1, first.count)
        assert.equals(0, second.count)
        assert.equals(1, third.count)
        assert.equals(0, tail.count)
        assert.equals(0, late.count)
        assert.equals(3, owner:getListenerCount())
        assert.is_true(owner:emit("first").ok)
        assert.is_true(owner:update().ok)
        assert.equals(2, third.count)
        assert.equals(1, late.count)
    end)

    --- Proves removal cannot reclaim callback-borrowed slots or revive a stale capability.
    --- @return nil
    it("retains revoked slots through return and never recycles old registration identity", function()
        local owner = createOwner({ maximumListeners = 1 })
        local first, late = createListener("self"), createListener()
        first.emitter, first.late = owner, late
        local old = owner:on("first", first).value
        first.registration = old
        assert.is_true(owner:emit("first").ok)
        assert.is_true(owner:update().ok)
        assert.equals(1, first.retained)
        assert.equals("event_listener_capacity", first.added.error)
        assert.is_true(old:isDisposed())
        assert.equals(0, owner:getListenerCount())
        local current = owner:on("first", late).value
        assert.is_true(old:dispose().ok)
        assert.is_false(current:isDisposed())
        assert.has_error(function() old._record = {} end, "event_registration_is_immutable")
        assert.is_true(owner:emit("first").ok)
        assert.is_true(owner:update().ok)
        assert.equals(1, late.count)
    end)

    --- Keeps repeated registrations independent and event lists isolated.
    --- @return nil
    it("preserves registration order and event isolation for duplicate listener objects", function()
        local owner, listener, middle, other = createOwner(), createListener(), createListener(), createListener()
        local order = {}
        listener.order, listener.label = order, "shared"
        middle.order, middle.label = order, "middle"
        other.order, other.label = order, "other"
        local first = owner:on("first", listener).value
        owner:on("first", middle)
        owner:on("first", listener)
        owner:on("second", other)
        assert.is_true(owner:emit("first", "first").ok)
        assert.is_true(owner:emit("second", "second").ok)
        assert.is_true(owner:update().ok)
        assert.same({ "shared", "middle", "shared", "other" }, order)
        assert.is_true(first:dispose().ok)
        assert.is_true(owner:emit("first", "first").ok)
        assert.is_true(owner:emit("second", "second").ok)
        assert.is_true(owner:update().ok)
        assert.same({ "shared", "middle", "shared", "other", "middle", "shared", "other" }, order)
        assert.equals(3, listener.count)
        assert.equals(2, middle.count)
        assert.equals(2, other.count)
        assert.equals("first", listener.calls[1][1])
        assert.equals("second", other.calls[1][1])
        assert.is_false(listener._disposed)
    end)

    --- Keeps disposed capabilities from pinning former owners, listeners or queued payloads.
    --- @return nil
    it("releases historical owner and payload references despite a retained old handle", function()
        --- Builds and explicitly retires one isolated graph before returning only weak views.
        --- @return SyncEventRegistration registration Retained disposed capability.
        --- @return table references Weak references to the retired graph.
        local function retired()
            local owner, listener, payload = createOwner(), createListener(), {}
            local registration = owner:on("first", listener).value
            assert.is_true(owner:emit("first", payload).ok)
            assert.is_true(owner:update().ok)
            assert.is_true(owner:dispose().ok)
            listener:dispose()
            owners[#owners], listeners[#listeners] = nil, nil
            return registration, setmetatable({ owner, listener, payload }, { __mode = "v" })
        end
        local registration, references = retired()
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_true(registration:isDisposed())
        assert.is_nil(references[1])
        assert.is_nil(references[2])
        assert.is_nil(references[3])
        assert.is_true(registration:dispose().ok)
    end)

    --- Does not waive role identity or accept instance callback fields.
    --- @return nil
    it("rejects abstract, unrelated, per-instance and already disposed listeners", function()
        local owner, listener = createOwner(), createListener()
        assert.has_error(function() EventListener:new() end, "missing_role_override")
        assert.has_error(function() owner:on("first", {}) end, "invalid_role")
        assert.has_error(function() owner:on("first", ProbeListener.onEvent) end, "invalid_role")
        listener.onEvent = ProbeListener.onEvent
        assert.has_error(function() owner:on("first", listener) end, "missing_role_override")
        listener.onEvent = nil
        local registration = owner:on("first", listener).value
        listener:dispose()
        assert.has_error(function() owner:on("first", listener) end, "listener_closed")
        assert.is_true(owner:emit("first").ok)
        assert.is_true(owner:update().ok)
        assert.equals(0, listener.count)
        assert.is_true(registration:isDisposed())
        assert.equals(0, owner:getListenerCount())
    end)

    --- Treats nil as an error object, never as evidence of callback success.
    --- @return nil
    it("reports opaque and nil failures while continuing every other eligible listener", function()
        local owner = createOwner()
        local opaque, empty, good = createListener("opaque"), createListener("nil"), createListener()
        owner:on("first", opaque)
        owner:on("first", empty, { once = true })
        owner:on("first", good)
        assert.is_true(owner:emit("first").ok)
        assert.equals("event_listener_failed", owner:update().error)
        assert.equals(2, owner:getCallbackFailures())
        assert.equals(0, owner:getDiagnosticFailures())
        assert.equals(0, opaque.conversions)
        assert.equals(1, good.count)
        assert.equals(0, owner:getPendingCount())
        assert.is_true(owner:emit("first").ok)
        assert.equals("event_listener_failed", owner:update().error)
        assert.equals(3, owner:getCallbackFailures())
        assert.equals(1, empty.count)
        assert.equals(2, good.count)
    end)

    --- Isolates logging-provider faults without exporting exceptions or recursively logging.
    --- @return nil
    it("counts failed diagnostic emissions separately without blocking snapshot cleanup", function()
        local owner, listener, good = createOwner(), createListener("opaque"), createListener()
        local site = setmetatable({ mode = "throw" }, FaultSite)
        owner._failureSite = LogSite.validate(site)
        owner:on("first", listener)
        owner:on("first", good)
        for _, mode in ipairs({ "throw", "reject", "invalid" }) do
            site.mode = mode
            assert.is_true(owner:emit("first").ok)
            assert.equals("event_listener_failed", owner:update().error)
        end
        assert.equals(3, owner:getDiagnosticFailures())
        assert.equals(3, owner:getCallbackFailures())
        assert.equals(3, good.count)
        assert.same({ event = "first", registration = 1, exceptionType = "table" }, site.values)
        assert.equals(0, listener.conversions)
        assert.equals(0, owner:getPendingCount())
    end)

    --- Keeps an accepted local publication alive until explicit draining, even with no listeners.
    --- @return nil
    it("drains no-listener occurrences and exposes borrowed rather than copied local arguments", function()
        local owner, listener = createOwner(), createListener()
        local values = { state = 1 }
        assert.is_true(owner:emit("first", values).ok)
        owner:on("first", listener)
        values.state = 2
        assert.is_true(owner:update().ok)
        assert.equals(values, listener.calls[1][1])
        assert.equals(2, listener.calls[1][1].state)
        assert.is_true(owner:emit("second").ok)
        assert.equals("event_emitter_in_use", owner:dispose().error)
        assert.is_true(owner:update().ok)
        assert.is_true(owner:dispose().ok)
    end)

    --- Validates declarations and rolls back both metadata and failed FIFO admission.
    --- @return nil
    it("rejects malformed configuration and releases partial cold construction", function()
        for _, names in ipairs({ {}, { "first", "first" }, { [2] = "hole" }, { "bad-name" }, { true } }) do
            assert.has_error(function() createOwner({ events = names }) end)
        end
        assert.has_error(function() createOwner({ capacity = false }) end, "invalid_event_queue_limit")
        assert.has_error(function() createOwner({ maximumListeners = 0 }) end, "invalid_event_listener_limit")
        assert.has_error(function() createOwner({ eventsPerUpdate = 5 }) end, "invalid_event_dispatch_limit")
        local small = Budget:new({ limits = Limits:new({ items = 4, listeners = 2, bytes = 0 }) })
        local handles = NoopLogger._liveHandles
        assert.has_error(function()
            EventEmitter:new({ budget = small, events = { "first" }, capacity = 2, maximumListeners = 2 })
        end, "event_emitter_initialization_failed")
        assert.equals(0, small:getActiveReservations())
        assert.equals(0, small:getUsage("items"))
        assert.equals(handles, NoopLogger._liveHandles)
        assert.is_true(small:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Fences a failed retirement while retaining its explicit accounting for retry.
    --- @return nil
    it("retries cleanup without reopening admission or closing borrowed listeners", function()
        local owner, listener = createOwner(), createListener()
        local registration = owner:on("first", listener).value
        owner.logger = setmetatable(owner.logger, CleanupLogger)
        owner.logger.remaining = 1
        assert.equals("event_disposal_failed", owner:dispose().error)
        assert.equals("event_disposal_failed", owner:getFault())
        assert.is_true(registration:isDisposed())
        assert.is_false(listener._disposed)
        assert.equals(1, budget:getActiveReservations())
        assert.equals("event_emitter_closed", owner:emit("first").error)
        assert.equals("event_emitter_closed", owner:update().error)
        assert.equals("event_emitter_closed", owner:on("first", listener).error)
        assert.is_true(owner:dispose().ok)
        assert.is_true(owner:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Returns ownership through the thrown object rather than orphaning failed constructor cleanup.
    --- @return nil
    it("hands a fenced owner back when construction and rollback both fail", function()
        local small = Budget:new({ limits = Limits:new({ items = 4, listeners = 2, bytes = 0 }) })
        local parent = setmetatable(NoopLogger:new({ component = "Construction" }), ConstructionLogger)
        local ok, failed = pcall(EventEmitter.new, EventEmitter, {
            budget = small, logger = parent, events = { "first" }, capacity = 2, maximumListeners = 2,
        })
        assert.is_false(ok)
        assert.is_true(Class.isInstance(failed, EventEmitter))
        assert.equals("event_emitter_initialization_failed", failed:getFault())
        assert.equals(1, small:getActiveReservations())
        assert.equals("event_emitter_closed", failed:emit("first").error)
        assert.is_true(failed:dispose().ok)
        assert.equals(0, small:getActiveReservations())
        parent:dispose()
        assert.is_true(small:dispose().ok)
    end)

    --- Refuses exhausted local origin numbers without wrapping or replacing a registration.
    --- @return nil
    it("never wraps registration origin numbers", function()
        local owner, listener = createOwner(), createListener()
        owner._nextId = Limits.bootstrap():get("sequenceValue")
        local last = owner:on("first", listener)
        assert.is_true(last.ok)
        assert.equals("event_registration_exhausted", owner:on("first", listener).error)
        assert.equals(1, owner:getListenerCount())
        assert.is_true(owner:emit("first").ok)
        assert.is_true(owner:update().ok)
        assert.equals(1, listener.count)
    end)

    --- Measures the actual reusable deferred path rather than a proxy listener loop.
    --- @return nil
    it("keeps 10000 warmed exact-arity emit/update cycles below 4 KiB Lua heap", function()
        local owner, listener = createOwner({ capacity = 2 }), createListener("allocation")
        assert.is_true(owner:on("first", listener).ok)
        --- Exercises queue admission, captured dispatch and reference clearing at one fixed call site.
        --- @param cycles integer Fixed iteration count.
        --- @return nil
        local function cycle(cycles)
            for _ = 1, cycles do
                if not owner:emit("first", false, nil, 23, nil).ok or not owner:update().ok then
                    error("local_event_cycle_failed")
                end
            end
        end
        local ok, growth = AllocationProbe.measure(cycle, 10000)
        assert.is_true(ok)
        assert.equals(40000, listener.count)
        assert.is_true(growth <= 4, "warmed local event cycles exceeded 4 KiB Lua heap")
        print(("Local event emit/update: 10000 cycles; %.3f KiB Lua heap; limit 4 KiB"):format(growth))
    end)
end)
