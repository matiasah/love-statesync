--- Verifies nested FIFO construction failures preserve the enclosing owner for cleanup retry.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Clock = require("statesync.core.Clock")
local NoopLogger = require("statesync.core.NoopLogger")
local EventEmitter = require("statesync.core.EventEmitter")
local Capture = require("statesync.telemetry.logging.LogCapture")
local History = require("statesync.telemetry.logging.LogHistory")
local Route = require("statesync.telemetry.logging.LogRouteQueue")

--- @class SyncRingOwnershipClock:SyncClock
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncRingOwnershipClock", Clock)

--- Returns a fixed unobserved source value.
--- @param _self SyncRingOwnershipClock Fixture receiver, ignored.
--- @return number seconds Controlled source-domain time.
function TestClock.now(_self)
    return 0
end

--- @class SyncRingOwnershipFault:SyncNoopLogger
--- @diagnostic disable-next-line: assign-type-mismatch
local Fault = Class.define("SyncRingOwnershipFault", NoopLogger)

--- Fails only after FIFO accounting is reserved.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncLogger logger Dedicated fixture child.
function Fault:child(component, context)
    if component == "RingBuffer" then error("injected_nested_ring_failure") end
    return setmetatable(NoopLogger.child(self, component, context), Fault)
end

--- Registers focused transitive constructor rollback cases.
--- @return nil
describe("Nested ring ownership", function()
    local budget, logger, clock, release, owner

    --- Creates finite shared capacity and injectable diagnostic ownership.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({
            items = 10000, bytes = 4000000, listeners = 8,
        }) })
        logger = setmetatable(NoopLogger:new({ component = "Failure" }), Fault)
        clock, release, owner = Clock.new(TestClock), Budget._release, nil
        Budget._release = function(target, id)
            local amounts = target._leases[id]
            if target == budget and amounts and amounts.items == 4 then
                return Result.failure("invalid_reservation")
            end
            return release(target, id)
        end
    end)

    --- Restores only fixture modifications and retires retained owners and borrowed parents.
    --- @return nil
    after_each(function()
        Budget._release = release
        if owner then assert.is_true(owner:dispose().ok) end
        clock:dispose()
        logger:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Exercises an enclosing owner whose FIFO admission survives failed rollback.
    --- @param class SyncClass Expected enclosing class.
    --- @param options table Constructor options supplied by the fixture.
    --- @return nil
    local function expectRetained(class, options)
        options.budget, options.logger = budget, logger
        local ok, failedOwner = pcall(class.new, class, options)
        assert.is_false(ok)
        assert.is_true(Class.isInstance(failedOwner, class))
        owner = failedOwner
        assert.is_not_nil(owner._queue)
        assert.is_true(owner._queue._closing)
        assert.is_true(budget:getActiveReservations() >= 1)
        Budget._release = release
        assert.is_true(owner:dispose().ok)
    end

    --- Event ownership must retain a fenced queue after nested construction failure.
    --- @return nil
    it("preserves event emitter ownership", function()
        expectRetained(EventEmitter, { events = { "event" }, capacity = 4, maximumListeners = 2 })
    end)

    --- Capture ownership must retain a fenced queue after nested construction failure.
    --- @return nil
    it("preserves active capture ownership", function()
        expectRetained(Capture, { clock = clock, streamId = "s1", maximumRecords = 4, maximumBytes = 4096 })
    end)

    --- History ownership must retain a fenced queue after nested construction failure.
    --- @return nil
    it("preserves log history ownership", function()
        expectRetained(History, { streamId = "s1", maximumRecords = 4, maximumBytes = 4096 })
    end)

    --- Route ownership must retain a fenced queue after nested construction failure.
    --- @return nil
    it("preserves route queue ownership", function()
        expectRetained(Route, { streamId = "s1", maximumRecords = 4, maximumBytes = 4096 })
    end)
end)
