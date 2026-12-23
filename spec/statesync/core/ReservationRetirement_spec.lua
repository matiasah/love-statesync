--- Exercises retryable reservation-release failures across logging and event owners.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Result = require("statesync.core.Result")
local NoopLogger = require("statesync.core.NoopLogger")
local TokenBucket = require("statesync.core.TokenBucket")
local EventEmitter = require("statesync.core.EventEmitter")
local Pool = require("statesync.core.Pool")
local Sequence = require("statesync.core.Sequence")
local NoopMeter = require("statesync.telemetry.NoopMeter")
local MemoryMeter = require("statesync.telemetry.MemoryMeter")
local NoopTracer = require("statesync.telemetry.NoopTracer")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local History = require("statesync.telemetry.logging.LogHistory")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")

--- @class SyncReservationRetirementClock:SyncClock
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncReservationRetirementClock", Clock)

--- Returns a fixed deterministic observation.
--- @param _self SyncReservationRetirementClock Fixture receiver, ignored.
--- @return number seconds Controlled source-domain time.
function TestClock.now(_self)
    return 0
end

--- @class SyncReservationRetirementLogger:SyncNoopLogger
--- @field private target SyncEventEmitter? Owner used for a nested cleanup attempt.
--- @field private nested SyncResult? Nested cleanup result.
--- @field private failComponent string? Diagnostic child whose creation fails.
--- @diagnostic disable-next-line: assign-type-mismatch
local ReentrantLogger = Class.define("SyncReservationRetirementLogger", NoopLogger)

--- Derives independently owned fixture diagnostics.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncLogger logger Dedicated fixture child.
function ReentrantLogger:child(component, context)
    if ReentrantLogger.failComponent == component then error("injected_logger_creation") end
    return setmetatable(NoopLogger.child(self, component, context), ReentrantLogger)
end

--- Attempts nested retirement from the emitter's diagnostic cleanup.
--- @return nil
function ReentrantLogger:dispose()
    if self._scope:match("EventEmitter$") and ReentrantLogger.target then
        ReentrantLogger.nested = ReentrantLogger.target:dispose()
    end
    NoopLogger.dispose(self)
end

--- Registers focused cleanup ownership cases.
--- @return nil
describe("reservation retirement failure", function()
    local budget, clock, completions, owner, release, parent, compiler

    --- Creates independent accounting and borrowed time.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({
            items = 10000, bytes = 4000000, listeners = 8, handles = 8, observers = 8,
        }) })
        clock, owner, completions, release, parent, compiler = Clock.new(TestClock), nil, nil, Budget._release, nil, nil
        ReentrantLogger.target, ReentrantLogger.nested, ReentrantLogger.failComponent = nil, nil, nil
    end)

    --- Restores the injected boundary and verifies that every owner can be retired.
    --- @return nil
    after_each(function()
        Budget._release = release
        ReentrantLogger.target, ReentrantLogger.failComponent = nil, nil
        if owner then
            if Class.isInstance(owner, Sequence) then owner:dispose()
            else assert.is_true(owner:dispose().ok) end
        end
        if compiler then assert.is_true(compiler:dispose().ok) end
        if completions then assert.is_true(completions:dispose().ok) end
        if parent then parent:dispose() end
        clock:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Refuses exactly the enclosing owner's capability without affecting nested cleanup.
    --- @param reservation SyncReservation Selected still-live reservation.
    --- @param expected string Component-specific cleanup error.
    --- @return nil
    local function expectRetry(reservation, expected)
        local id = reservation._id
        --- Refuses just the selected owner-local accounting release.
        --- @param target SyncBudget Accounting scope.
        --- @param candidate integer Reservation identity.
        --- @return SyncResult result Explicit failure or normal release.
        Budget._release = function(target, candidate)
            if target == budget and candidate == id then return Result.failure("invalid_reservation") end
            return release(target, candidate)
        end
        assert.equals(expected, owner:dispose().error)
        assert.is_true(reservation:isActive())
        assert.equals(1, budget:getActiveReservations() - (completions and 2 or 0)
            - (compiler and compiler._cacheCount + 1 or 0))
        Budget._release = release
        assert.is_true(owner:dispose().ok)
        assert.is_false(reservation:isActive())
    end

    --- A rate gate retains its accounting while cleanup is fenced.
    --- @return nil
    it("retains a token bucket reservation", function()
        owner = TokenBucket:new({ budget = budget, clock = clock, capacity = 1, rate = 1 })
        expectRetry(owner._reservation, "token_bucket_dispose_failed")
    end)

    --- Pool capabilities remain owned and fenced until their reservation can be released.
    --- @return nil
    it("retains a pool reservation", function()
        owner = Pool:new({ budget = budget, capacity = 4 })
        expectRetry(owner._reservation, "pool_disposal_failed")
    end)

    --- Sequence admission remains fenced while its counter slot awaits release.
    --- @return nil
    it("retains a sequence reservation", function()
        owner = Sequence:new({ budget = budget })
        local reservation = owner._reservation
        --- Refuses the single counter capability before changing accounting.
        --- @param _target SyncBudget Accounting scope, ignored.
        --- @param _id integer Reservation identity, ignored.
        --- @return SyncResult result Explicit release failure.
        Budget._release = function(_target, _id) return Result.failure("invalid_reservation") end
        assert.has_error(function() owner:dispose() end, "sequence_disposal_failed")
        assert.is_true(reservation:isActive())
        local _, reason = owner:take()
        assert.equals("sequence_closed", reason)
        Budget._release = release
        owner:dispose()
        assert.is_false(reservation:isActive())
    end)

    --- Disabled metric factories cannot silently discard their charged metadata.
    --- @return nil
    it("retains a disabled meter reservation", function()
        owner = NoopMeter:new({ budget = budget, name = "test" })
        expectRetry(owner._reservation, "meter_disposal_failed")
    end)

    --- Active metric storage remains charged while its factory is fenced.
    --- @return nil
    it("retains an active meter reservation", function()
        owner = MemoryMeter:new({ budget = budget, name = "test", maximumInstruments = 2, maximumSeries = 2 })
        expectRetry(owner._reservation, "meter_disposal_failed")
    end)

    --- Disabled tracer metadata remains owned until accounting can retire.
    --- @return nil
    it("retains a disabled tracer reservation", function()
        owner = NoopTracer:new({ budget = budget, name = "test" })
        expectRetry(owner._reservation, "tracer_disposal_failed")
    end)

    --- A compiled plan remains fenced and charged after reservation cleanup refusal.
    --- @return nil
    it("retains a compiled codec reservation", function()
        compiler = Compiler:new({ budget = budget })
        owner = assert(compiler:compile(Format:new({})).value)
        expectRetry(owner._reservation, "codec_dispose_failed")
    end)

    --- A compiler also preserves its own capacity on a refused release.
    --- @return nil
    it("retains a compiler reservation", function()
        owner = Compiler:new({ budget = budget })
        expectRetry(owner._reservation, "compiler_dispose_failed")
    end)

    --- Event storage is retired once while its remaining accounting can be retried.
    --- @return nil
    it("retains an event emitter reservation", function()
        owner = EventEmitter:new({ budget = budget, events = { "event" }, capacity = 4, maximumListeners = 2 })
        expectRetry(owner._capacity, "event_disposal_failed")
        assert.is_nil(owner._failureSite)
    end)

    --- A diagnostic callback cannot recursively retire an owner mid-cleanup.
    --- @return nil
    it("refuses reentrant event emitter retirement", function()
        parent = setmetatable(NoopLogger:new({ component = "Test" }), ReentrantLogger)
        owner = EventEmitter:new({
            budget = budget, logger = parent, events = { "event" }, capacity = 4, maximumListeners = 2,
        })
        ReentrantLogger.target = owner
        assert.is_true(owner:dispose().ok)
        assert.equals("event_emitter_in_use", ReentrantLogger.nested.error)
    end)

    --- Completed history cannot claim retirement when its own capacity remains charged.
    --- @return nil
    it("retains a history reservation", function()
        owner = History:new({ budget = budget, streamId = "s1", maximumRecords = 4, maximumBytes = 4096 })
        expectRetry(owner._capacity, "log_history_disposal_failed")
    end)

    --- Adapter cleanup preserves its own capability after completed history retires.
    --- @return nil
    it("retains a memory adapter reservation", function()
        completions = Completions:new({ budget = budget, maximumHandles = 4, maximumObservers = 4 })
        owner = Memory:new({
            budget = budget, clock = clock, completions = completions, streamId = "s1",
            maximumRecords = 4, maximumBytes = 4096,
        })
        expectRetry(owner._capacity, "memory_log_disposal_failed")
    end)

    --- Forces construction and rollback failure and preserves the exact failed owner.
    --- @param class SyncClass Owner class being constructed.
    --- @param options table Constructor options excluding fixture budget and logger.
    --- @param component string Logger child selected to fail.
    --- @return nil
    local function expectRollback(class, options, component)
        parent = setmetatable(NoopLogger:new({ component = "Test" }), ReentrantLogger)
        options.budget, options.logger = budget, parent
        ReentrantLogger.failComponent = component
        --- Refuses rollback before changing accounting.
        --- @param _target SyncBudget Accounting scope, ignored.
        --- @param _id integer Reservation identity, ignored.
        --- @return SyncResult result Explicit release failure.
        Budget._release = function(_target, _id) return Result.failure("invalid_reservation") end
        local ok, failedOwner = pcall(class.new, class, options)
        assert.is_false(ok)
        assert.is_true(Class.isInstance(failedOwner, class))
        owner = failedOwner
        assert.equals(1, budget:getActiveReservations())
        Budget._release, ReentrantLogger.failComponent = release, nil
        if Class.isInstance(owner, Sequence) then owner:dispose()
        else assert.is_true(owner:dispose().ok) end
    end

    --- Pool constructor failure must preserve its own unreleased capability.
    --- @return nil
    it("retains a failed pool constructor owner", function()
        expectRollback(Pool, { capacity = 4 }, "Pool")
    end)

    --- Metric factory constructor failure must preserve its own unreleased capability.
    --- @return nil
    it("retains a failed disabled meter constructor owner", function()
        expectRollback(NoopMeter, { name = "test" }, "NoopMeter")
    end)

    --- Active metric construction preserves its reservation on rollback refusal.
    --- @return nil
    it("retains a failed active meter constructor owner", function()
        expectRollback(MemoryMeter, { name = "test", maximumInstruments = 2, maximumSeries = 2 }, "MemoryMeter")
    end)

    --- Disabled tracer construction preserves its reservation on rollback refusal.
    --- @return nil
    it("retains a failed tracer constructor owner", function()
        expectRollback(NoopTracer, { name = "test" }, "NoopTracer")
    end)

    --- Compiler construction must retain its admitted slot if rollback cannot release it.
    --- @return nil
    it("retains a failed compiler constructor owner", function()
        expectRollback(Compiler, {}, "FormatCompiler")
    end)

    --- Counter construction must preserve its reservation if rollback cannot release it.
    --- @return nil
    it("retains a failed sequence constructor owner", function()
        expectRollback(Sequence, {}, "Sequence")
    end)

    --- A failed compiled-plan rollback remains owned by a fenced compiler until cleanup succeeds.
    --- @return nil
    it("retains failed compiled-plan accounting inside its compiler", function()
        parent = setmetatable(NoopLogger:new({ component = "Test" }), ReentrantLogger)
        compiler = Compiler:new({ budget = budget, logger = parent })
        ReentrantLogger.failComponent = "FormatCodec"
        --- Refuses rollback before changing accounting.
        --- @param _target SyncBudget Accounting scope, ignored.
        --- @param _id integer Reservation identity, ignored.
        --- @return SyncResult result Explicit release failure.
        Budget._release = function(_target, _id) return Result.failure("invalid_reservation") end
        assert.equals("codec_rollback_failed", compiler:compile(Format:new({})).error)
        assert.equals(2, budget:getActiveReservations())
        assert.equals("compiler_closed", compiler:compile(Format:new({})).error)
        assert.equals("compiler_dispose_failed", compiler:dispose().error)
        Budget._release, ReentrantLogger.failComponent = release, nil
        assert.is_true(compiler:dispose().ok)
    end)
end)
