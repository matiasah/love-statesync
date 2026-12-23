--- Verifies deferred completion ownership, bounded observers and cancellation fences.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local NoopLogger = require("statesync.core.NoopLogger")
local RingBuffer = require("statesync.core.RingBuffer")
local CompletionObserver = require("statesync.core.CompletionObserver")
local CompletionQueue = require("statesync.core.CompletionQueue")

--- @class SyncCompletionQueueFaultLogger:SyncNoopLogger
--- @diagnostic disable-next-line: assign-type-mismatch
local FaultLogger = Class.define("SyncCompletionQueueFaultLogger", NoopLogger)

--- Fails ring diagnostic construction after its capacity has been reserved.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncLogger logger Independent fixture child.
function FaultLogger:child(component, context)
    if component == "RingBuffer" then error("injected_completion_ring_failure") end
    return setmetatable(NoopLogger.child(self, component, context), FaultLogger)
end

--- @class SyncProbeObserver:SyncCompletionObserver
--- @field calls table[] Captured handle/outcome pairs.
--- @field mode string Selected fixture behavior.
--- @field conversions integer Unexpected error-object conversions.
--- @field queue SyncCompletionQueue? Owner used for reentrancy probing.
--- @field late SyncProbeObserver? Observer registered during a callback.
--- @field registration SyncCompletionRegistration? Current dispatch registration.
--- @field recursive SyncResult? Nested update admission.
--- @field notificationDisposal SyncResult? In-flight registration disposal.
--- @field ownerDisposal SyncResult? In-flight owner disposal.
--- @field handleDisposal SyncResult? In-flight operation disposal.
--- @field lateAdmission SyncResult? Registration admitted from a callback.
local ProbeObserver = Class.define("SyncProbeObserver", CompletionObserver)

--- Creates a real class-owned test observer.
--- @param mode string? Behavior; defaults to recording only.
--- @return SyncProbeObserver observer Open owned fixture.
function ProbeObserver:new(mode)
    local observer = CompletionObserver.new(self)
    observer.calls, observer.mode, observer.conversions = {}, mode or "record", 0
    return observer
end

--- Records delivery and optionally exercises failure or nested admissions.
--- @param handle SyncHandle Completed operation.
--- @param result SyncResult Proved terminal outcome.
--- @return nil
function ProbeObserver:onComplete(handle, result)
    self.calls[#self.calls + 1] = { handle, result }
    if self.mode == "throw" then error(self) end
    if self.mode == "throw_nil" then error(nil) end
    if self.mode == "reentrant" then
        self.recursive = self.queue:update()
        self.notificationDisposal = self.registration:dispose()
        self.ownerDisposal = self.queue:dispose()
        self.handleDisposal = handle:dispose()
        self.lateAdmission = handle:onComplete(self.late)
    end
end

--- Detects forbidden conversion of a caught callback object.
--- @return string text Diagnostic sentinel, never expected to be called.
function ProbeObserver:__tostring()
    self.conversions = self.conversions + 1
    return "unexpected_callback_conversion"
end

--- Registers focused owner/observer lifecycle scenarios.
--- @return nil
describe("CompletionQueue", function()
    local budget, owners, handles, observers, loggers, release, push

    --- Creates and tracks one capacity-reserved completion owner.
    --- @param overrides table? Constructor overrides; defaults to a small owner.
    --- @return SyncCompletionQueue owner Open fixture owner.
    local function createOwner(overrides)
        local options = {
            budget = budget, maximumHandles = 2, maximumObservers = 4,
            maximumObserversPerHandle = 4, callbacksPerUpdate = 2,
        }
        for key, value in pairs(overrides or {}) do options[key] = value end
        local owner = CompletionQueue:new(options)
        owners[#owners + 1] = owner
        return owner
    end

    --- Creates and tracks one admitted pending handle.
    --- @param owner SyncCompletionQueue Completion owner.
    --- @return SyncHandle handle Pending operation.
    local function createHandle(owner)
        local admission = owner:createHandle()
        assert.is_true(admission.ok)
        handles[#handles + 1] = admission.value
        return admission.value
    end

    --- Creates and tracks one concrete borrowed observer.
    --- @param mode string? Fixture behavior; defaults to record.
    --- @return SyncProbeObserver observer Open diagnostic owner.
    local function createObserver(mode)
        local observer = ProbeObserver:new(mode)
        observers[#observers + 1] = observer
        return observer
    end

    --- Supplies independently bounded operation, observer and FIFO dimensions.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ handles = 4, observers = 8, items = 8, bytes = 0 }) })
        owners, handles, observers, loggers = {}, {}, {}, {}
        release, push = Budget._release, RingBuffer.push
    end)

    --- Reclaims only test-owned obligations, even if an earlier assertion fails.
    --- @return nil
    after_each(function()
        Budget._release = release
        RingBuffer.push = push
        for _, handle in ipairs(handles) do
            if handle:status() == "pending" then
                assert.is_true(handle._owner:complete(handle, handle:getGeneration(), Result.failure("fixture_cleanup")).ok)
            end
        end
        for _, owner in ipairs(owners) do
            if not owner._disposed then
                for _ = 1, 16 do assert.is_true(owner:update().ok) end
            end
        end
        for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
        for _, owner in ipairs(owners) do assert.is_true(owner:dispose().ok) end
        for _, observer in ipairs(observers) do observer:dispose() end
        for _, logger in ipairs(loggers) do logger:dispose() end
        assert.is_true(budget:dispose().ok)
    end)

    --- A failed FIFO reservation release keeps the complete owner fenced and retryable.
    --- @return nil
    it("retains a failed queue cleanup and fences new handles until disposal succeeds", function()
        local owner = createOwner()
        local queueId = owner._queue._reservation._id
        Budget._release = function(target, id)
            if target == budget and id == queueId then return Result.failure("invalid_reservation") end
            return release(target, id)
        end
        assert.equals("completion_disposal_failed", owner:dispose().error)
        assert.equals("completion_closed", owner:createHandle().error)
        assert.equals(2, budget:getActiveReservations())
        Budget._release = release
        assert.is_true(owner:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Failed nested construction returns the top-level fenced owner with all obligations retained.
    --- @return nil
    it("hands back the owner when nested queue initialization and rollback both fail", function()
        local logger = setmetatable(NoopLogger:new({ component = "Failure" }), FaultLogger)
        loggers[#loggers + 1] = logger
        Budget._release = function(target, id)
            local amounts = target._leases[id]
            if target == budget and amounts and amounts.items then return Result.failure("invalid_reservation") end
            return release(target, id)
        end
        local ok, owner = pcall(CompletionQueue.new, CompletionQueue, {
            budget = budget, maximumHandles = 2, maximumObservers = 4, logger = logger,
        })
        assert.is_false(ok)
        assert.is_true(Class.isInstance(owner, CompletionQueue))
        owners[#owners + 1] = owner
        assert.equals("completion_closed", owner:createHandle().error)
        assert.equals(2, budget:getActiveReservations())
        Budget._release = release
        assert.is_true(owner:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Distinguishes admission, terminal state and ordered deferred notifications.
    --- @return nil
    it("retains terminal results and delivers independent registrations only on bounded updates", function()
        local owner, observer, other = createOwner(), createObserver(), createObserver()
        local handle = createHandle(owner)
        assert.equals("pending", handle:status())
        assert.is_nil(handle:result())
        local first = handle:onComplete(observer).value
        local second = handle:onComplete(observer).value
        local third = handle:onComplete(other).value
        local terminal = Result.success({ answer = 42 })
        assert.is_true(owner:complete(handle, handle:getGeneration(), terminal).ok)
        assert.equals("succeeded", handle:status())
        assert.equals(terminal, handle:result())
        assert.equals("already_terminal", owner:complete(handle, handle:getGeneration(), terminal).error)
        assert.equals("completion_in_use", handle:dispose().error)
        assert.equals(0, #observer.calls)
        assert.equals("queued", first:status())
        assert.is_true(owner:update().ok)
        assert.equals(2, #observer.calls)
        assert.equals(terminal, observer.calls[1][2])
        assert.equals("delivered", first:status())
        assert.equals("delivered", second:status())
        assert.equals("queued", third:status())
        assert.equals(0, #other.calls)
        assert.is_true(owner:update().ok)
        assert.equals(1, #other.calls)
        assert.is_true(handle:dispose().ok)
        local result, reason = handle:result()
        assert.is_nil(result)
        assert.equals("handle_closed", reason)
    end)

    for _, mode in ipairs({ "before", "after", "after_nil", "refuse" }) do
        --- A failed grouped append restores every notification without disturbing older FIFO entries.
        --- @return nil
        it("rolls back interrupted publication " .. mode .. " mutation and permits an exact retry", function()
            local owner = createOwner({ callbacksPerUpdate = 1 })
            local first, later = createHandle(owner), createHandle(owner)
            local earlierObserver, observer = createObserver(), createObserver()
            assert.is_true(first:onComplete(earlierObserver).ok)
            assert.is_true(first:onComplete(earlierObserver).ok)
            assert.is_true(owner:complete(first, first:getGeneration(), Result.success()).ok)
            assert.is_true(owner:update().ok)
            assert.is_true(owner:update().ok)
            assert.is_true(first:onComplete(earlierObserver).ok)
            local a, b = later:onComplete(observer).value, later:onComplete(observer).value
            local attempts, terminal = 0, Result.success({ value = 7 })
            --- Interrupts the second enqueue before mutation, after mutation, or by refusal.
            --- @param queue SyncRingBuffer Notification FIFO.
            --- @param value any Registration being staged.
            --- @param bytes integer Accounted bytes.
            --- @return SyncResult result Successful enqueue or injected refusal.
            RingBuffer.push = function(queue, value, bytes)
                if queue ~= owner._queue then return push(queue, value, bytes) end
                attempts = attempts + 1
                if attempts == 2 and mode == "before" then error("injected_before_append") end
                if attempts == 2 and mode == "refuse" then return Result.failure("injected_refusal") end
                local result = push(queue, value, bytes)
                if attempts == 2 and mode == "after" then error("injected_after_append") end
                if attempts == 2 and mode == "after_nil" then error(nil, 0) end
                return result
            end
            assert.equals("completion_queue_unavailable", owner:complete(later, later:getGeneration(), terminal).error)
            RingBuffer.push = push
            assert.equals("pending", later:status())
            assert.is_nil(later:result())
            assert.equals("pending", a:status())
            assert.equals("pending", b:status())
            assert.equals(1, owner._queue:getCount())
            assert.is_true(owner:update().ok)
            assert.equals(3, #earlierObserver.calls)
            assert.equals(0, #observer.calls)
            assert.is_true(owner:complete(later, later:getGeneration(), terminal).ok)
            assert.equals("succeeded", later:status())
            assert.is_true(owner:update().ok)
            assert.equals(1, #observer.calls)
            assert.equals("queued", b:status())
            assert.is_true(owner:update().ok)
            assert.equals(2, #observer.calls)
            assert.equals(terminal, observer.calls[1][2])
            assert.equals(terminal, observer.calls[2][2])
        end)
    end

    --- A late registration whose enqueue throws must not leave an orphaned queued record.
    --- @return nil
    it("rolls back an interrupted late registration after queue mutation", function()
        local owner, observer = createOwner(), createObserver()
        local handle = createHandle(owner)
        assert.is_true(owner:complete(handle, handle:getGeneration(), Result.success()).ok)
        --- Commits the actual enqueue then interrupts before registration admission returns.
        --- @param queue SyncRingBuffer Notification FIFO.
        --- @param value any Registration being staged.
        --- @param bytes integer Accounted bytes.
        --- @return SyncResult result Not returned for the tested queue.
        RingBuffer.push = function(queue, value, bytes)
            local result = push(queue, value, bytes)
            if queue == owner._queue then error("injected_after_append") end
            return result
        end
        assert.equals("completion_queue_unavailable", handle:onComplete(observer).error)
        RingBuffer.push = push
        assert.equals(0, owner._queue:getCount())
        assert.equals(0, owner._observerCount)
        local registered = handle:onComplete(observer)
        assert.is_true(registered.ok)
        assert.is_true(owner:update().ok)
        assert.equals(1, #observer.calls)
        assert.equals("delivered", registered.value:status())
    end)

    for _, interrupt in ipairs({ false, true }) do
        --- Publication excludes reentrant owners and cancellation even if staging aborts.
        --- @return nil
        it("rejects reentrant mutation during publication, interruption=" .. tostring(interrupt), function()
            local owner, observer = createOwner(), createObserver()
            local handle = createHandle(owner)
            local registration = handle:onComplete(observer).value
            local terminal, nested = Result.success(), {}
            --- Attempts all relevant owner mutations inside the guarded enqueue.
            --- @param queue SyncRingBuffer Notification FIFO.
            --- @param value any Registration being staged.
            --- @param bytes integer Accounted bytes.
            --- @return SyncResult result Actual enqueue result.
            RingBuffer.push = function(queue, value, bytes)
                if queue == owner._queue then
                    nested.state = handle:status()
                    nested.update = owner:update()
                    nested.complete = owner:complete(handle, handle:getGeneration(), terminal)
                    nested.register = handle:onComplete(observer)
                    nested.cancelRegistration = registration:dispose()
                    nested.cancel = handle:cancel()
                    nested.seal = owner:makeIrreversible(handle, handle:getGeneration())
                    nested.handleDispose = handle:dispose()
                    nested.ownerDispose = owner:dispose()
                    nested.create = owner:createHandle()
                end
                local result = push(queue, value, bytes)
                if interrupt and queue == owner._queue then error("injected_after_reentrancy") end
                return result
            end
            local completed = owner:complete(handle, handle:getGeneration(), terminal)
            RingBuffer.push = push
            if interrupt then
                assert.equals("completion_queue_unavailable", completed.error)
                assert.equals("pending", handle:status())
                assert.equals("pending", registration:status())
                assert.is_true(owner:complete(handle, handle:getGeneration(), terminal).ok)
            else
                assert.is_true(completed.ok)
            end
            assert.equals("pending", nested.state)
            for key, result in pairs(nested) do
                if key ~= "state" then assert.equals("completion_in_use", result.error) end
            end
            assert.equals("queued", registration:status())
            assert.is_true(owner:update().ok)
            assert.equals(1, #observer.calls)
            assert.equals("delivered", registration:status())
        end)
    end

    --- Prevents recursion and same-update expansion of the initial notification slice.
    --- @return nil
    it("defers late observers registered inside a callback and rejects reentrant teardown", function()
        local owner, first, late = createOwner(), createObserver("reentrant"), createObserver()
        local handle = createHandle(owner)
        assert.is_true(owner:complete(handle, handle:getGeneration(), Result.success()).ok)
        first.queue, first.late = owner, late
        first.registration = handle:onComplete(first).value
        assert.equals(0, #first.calls)
        assert.is_true(owner:update().ok)
        assert.equals("reentrant_update", first.recursive.error)
        assert.equals("completion_in_use", first.notificationDisposal.error)
        assert.equals("completion_in_use", first.ownerDisposal.error)
        assert.equals("completion_in_use", first.handleDisposal.error)
        assert.is_true(first.lateAdmission.ok)
        assert.equals(0, #late.calls)
        assert.equals("queued", first.lateAdmission.value:status())
        assert.is_true(owner:update().ok)
        assert.equals(1, #late.calls)
    end)

    --- Keeps cancellation separate from terminal cleanup and irreversible actions.
    --- @return nil
    it("records cancellation intent without releasing jobs or crossing the irreversible fence", function()
        local owner = createOwner()
        local cancelled, sealed = createHandle(owner), createHandle(owner)
        assert.is_true(cancelled:cancel().ok)
        assert.is_true(cancelled:cancel().ok)
        assert.is_true(cancelled:isCancellationRequested())
        assert.equals("pending", cancelled:status())
        assert.is_nil(cancelled:result())
        assert.equals("handle_pending", cancelled:dispose().error)
        assert.equals("cancellation_pending", owner:makeIrreversible(cancelled, cancelled:getGeneration()).error)
        assert.is_true(owner:makeIrreversible(sealed, sealed:getGeneration()).ok)
        assert.equals("cancellation_unavailable", sealed:cancel().error)
        assert.is_false(sealed:isCancellationRequested())
        assert.equals("completion_in_use", owner:dispose().error)
        assert.is_true(owner:complete(cancelled, cancelled:getGeneration(), Result.failure("cancelled")).ok)
        assert.equals("failed", cancelled:status())
        assert.equals("cancelled", cancelled:result().error)
        assert.equals("already_terminal", cancelled:cancel().error)
    end)

    --- Rejects foreign/stale work without mutating the admitted operation.
    --- @return nil
    it("fences both owner identity and generation before accepting terminal state", function()
        local owner, foreign = createOwner(), createOwner()
        local handle = createHandle(owner)
        local generation = handle:getGeneration()
        assert.equals("stale_completion", foreign:complete(handle, generation, Result.success()).error)
        assert.equals("stale_completion", owner:complete(handle, generation + 1, Result.success()).error)
        assert.equals("stale_completion", owner:makeIrreversible(handle, generation + 1).error)
        assert.equals("invalid_completion", owner:complete(handle, generation, { ok = true }).error)
        assert.equals("pending", handle:status())
        assert.is_true(owner:complete(handle, generation, Result.success()).ok)
        assert.is_true(handle:dispose().ok)
        assert.equals("stale_completion", owner:complete(handle, generation, Result.success()).error)
        local nextHandle = createHandle(foreign)
        assert.not_equals(generation, nextHandle:getGeneration())
    end)

    --- Prevents cancelled queued tombstones from falsely freeing delivery capacity.
    --- @return nil
    it("holds queued cancellation capacity until reclamation while pending disposal frees it immediately", function()
        local owner = createOwner({ maximumObservers = 2, maximumObserversPerHandle = 2, callbacksPerUpdate = 1 })
        local handle, observer = createHandle(owner), createObserver()
        local first, second = handle:onComplete(observer).value, handle:onComplete(observer).value
        assert.equals("observer_capacity", handle:onComplete(observer).error)
        assert.is_true(first:dispose().ok)
        assert.equals("cancelled", first:status())
        local third = handle:onComplete(observer).value
        assert.is_true(owner:complete(handle, handle:getGeneration(), Result.success()).ok)
        assert.is_true(second:dispose().ok)
        assert.equals("observer_capacity", handle:onComplete(observer).error)
        assert.is_true(owner:update().ok)
        assert.equals(0, #observer.calls)
        local fourth = handle:onComplete(observer).value
        assert.is_true(owner:update().ok)
        assert.equals("delivered", third:status())
        assert.equals("queued", fourth:status())
        assert.is_true(owner:update().ok)
        assert.equals(2, #observer.calls)
    end)

    --- Isolates errors including nil errors and skips revoked borrowed observers.
    --- @return nil
    it("reports failed callback attempts without converting errors or stopping other notifications", function()
        local owner = createOwner({ callbacksPerUpdate = 4 })
        local handle = createHandle(owner)
        local throwing, nilThrowing, closed, healthy =
            createObserver("throw"), createObserver("throw_nil"), createObserver(), createObserver()
        local failed, nilFailed = handle:onComplete(throwing).value, handle:onComplete(nilThrowing).value
        local skipped, delivered = handle:onComplete(closed).value, handle:onComplete(healthy).value
        assert.is_true(owner:complete(handle, handle:getGeneration(), Result.failure("operation_failed")).ok)
        closed:dispose()
        assert.is_true(owner:update().ok)
        assert.equals("failed", failed:status())
        assert.equals("failed", nilFailed:status())
        assert.equals("cancelled", skipped:status())
        assert.equals("delivered", delivered:status())
        assert.equals(0, #closed.calls)
        assert.equals(1, #healthy.calls)
        assert.equals(0, throwing.conversions)
        local failures, saturated = owner:getCallbackFailures()
        assert.equals(2, failures)
        assert.is_false(saturated)
    end)

    --- Retains admission charges until terminal handles are explicitly released.
    --- @return nil
    it("bounds handles independently of terminal state and notifications", function()
        local owner = createOwner({ maximumHandles = 1 })
        local handle = createHandle(owner)
        assert.equals("handle_capacity", owner:createHandle().error)
        assert.is_true(owner:complete(handle, handle:getGeneration(), Result.success()).ok)
        assert.equals("handle_capacity", owner:createHandle().error)
        assert.is_true(handle:dispose().ok)
        local replacement = createHandle(owner)
        assert.equals("pending", replacement:status())
        assert.equals(1, budget:getUsage("handles"))
        assert.equals("budget_in_use", budget:dispose().error)
        assert.equals("completion_in_use", owner:dispose().error)
    end)

    --- Verifies partial-construction cleanup before a FIFO can reserve its capacity.
    --- @return nil
    it("rolls back cold ownership when the underlying queue cannot be admitted", function()
        local child = Budget:new({
            parent = budget, limits = Limits:new({ handles = 2, observers = 4, items = 0, bytes = 0 }),
        })
        --- Attempts initialization against a deliberately undersized FIFO scope.
        --- @return nil
        local function failed()
            CompletionQueue:new({
                budget = child, maximumHandles = 2, maximumObservers = 4,
                maximumObserversPerHandle = 4, callbacksPerUpdate = 2,
            })
        end
        local ok = pcall(failed)
        assert.equals(0, child:getActiveReservations())
        assert.equals(0, child:getUsage("handles"))
        assert.equals(0, child:getUsage("observers"))
        assert.is_true(child:dispose().ok)
        assert.is_false(ok)
    end)

    --- Ensures capabilities cannot retain historical owners after explicit retirement.
    --- @return nil
    it("retires listener and owner references even when cancelled registration tokens are retained", function()
        --- Leaves no strong fixture/stack references outside the retained capability.
        --- @return SyncCompletionRegistration registration Retired notification capability.
        --- @return table weak Weak references to the retired owner and observer.
        local function retire()
            local owner, observer = createOwner(), createObserver()
            local handle = createHandle(owner)
            local registration = handle:onComplete(observer).value
            local weak = setmetatable({ owner, observer }, { __mode = "v" })
            assert.is_true(registration:dispose().ok)
            observer:dispose()
            assert.is_true(owner:complete(handle, handle:getGeneration(), Result.success()).ok)
            assert.is_true(handle:dispose().ok)
            assert.is_true(owner:dispose().ok)
            owners[1], handles[1], observers[1] = nil, nil, nil
            return registration, weak
        end
        local registration, weak = retire()
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_nil(weak[1])
        assert.is_nil(weak[2])
        assert.equals("cancelled", registration:status())
        assert.is_true(registration:dispose().ok)
    end)

    --- Rejects programmer-contract violations rather than accepting callback-shaped tables.
    --- @return nil
    it("requires an open class-owned observer and rejects mutation of registration envelopes", function()
        local owner, observer = createOwner(), createObserver()
        local handle = createHandle(owner)
        --- Attempts a bare callback-shaped extension.
        --- @return nil
        local function unrelated()
            handle:onComplete({})
        end
        assert.has_error(unrelated)
        local registration = handle:onComplete(observer).value
        --- Attempts unsupported registration assignment.
        --- @return nil
        local function mutate()
            registration.status = false
        end
        assert.has_error(mutate)
        assert.is_true(registration:dispose().ok)
        observer:dispose()
        --- Attempts reuse of a revoked observer.
        --- @return nil
        local function closed()
            handle:onComplete(observer)
        end
        assert.has_error(closed)
    end)
end)
