--- Verifies deferred completion ownership, bounded observers and cancellation fences.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local CompletionObserver = require("statesync.core.CompletionObserver")
local CompletionQueue = require("statesync.core.CompletionQueue")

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
    local budget, owners, handles, observers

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
        owners, handles, observers = {}, {}, {}
    end)

    --- Reclaims only test-owned obligations, even if an earlier assertion fails.
    --- @return nil
    after_each(function()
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
        assert.is_true(budget:dispose().ok)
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
