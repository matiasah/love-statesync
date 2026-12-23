--- Verifies FIFO capacity ownership, wraparound and warmed scalar-cycle allocation.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local Result = require("statesync.core.Result")
local RingBuffer = require("statesync.core.RingBuffer")

--- @class SyncFailingLogger:SyncNoopLogger
local FailingLogger = Class.define("SyncFailingLogger", NoopLogger)

--- Injects a constructor-boundary failure without allocating another handle.
--- @param _self SyncFailingLogger Fault fixture, ignored.
--- @param _component string Requested child, ignored.
--- @param _context table? Context; defaults to none, ignored.
--- @return SyncLogger logger Never returned.
function FailingLogger.child(_self, _component, _context)
    error("injected_logger_failure")
end

--- @class SyncRingCleanupLogger:SyncNoopLogger
--- @field private _owner SyncRingBuffer? Reentrant queue target.
--- @field private _nested SyncResult? Nested disposal result.
--- @diagnostic disable-next-line: assign-type-mismatch
local CleanupLogger = Class.define("SyncRingCleanupLogger", NoopLogger)

--- Derives an independent fixture logger retaining the same fault behavior.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncRingCleanupLogger logger Independently owned child.
function CleanupLogger:child(component, context)
    return setmetatable(NoopLogger.child(self, component, context), CleanupLogger)
end

--- Attempts nested cleanup while the outer owner guard is active.
--- @return nil
function CleanupLogger:dispose()
    if CleanupLogger._owner and self._scope:match("RingBuffer$") then
        CleanupLogger._nested = CleanupLogger._owner:dispose()
    end
    NoopLogger.dispose(self)
end

--- Registers bounded queue scenarios.
--- @return nil
describe("RingBuffer", function()
    local budget, queues, loggers, release

    --- Creates and tracks one capacity-reserved queue.
    --- @param capacity integer Slot capacity.
    --- @param maximumBytes integer Accounted payload capacity.
    --- @return SyncRingBuffer queue Tracked queue.
    local function create(capacity, maximumBytes)
        local queue = RingBuffer:new({ budget = budget, capacity = capacity, maximumBytes = maximumBytes })
        queues[#queues + 1] = queue
        return queue
    end

    --- Establishes a small finite shared capacity fixture.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 16, bytes = 128 }) })
        queues, loggers = {}, {}
        release = Budget._release
        CleanupLogger._owner, CleanupLogger._nested = nil, nil
    end)

    --- Drains only fixture-owned items before releasing cold queue capacities.
    --- @return nil
    after_each(function()
        Budget._release = release
        CleanupLogger._owner = nil
        for _, queue in ipairs(queues) do
            while queue:getCount() > 0 do queue:pop() end
            assert.is_true(queue:dispose().ok)
        end
        for _, logger in ipairs(loggers) do logger:dispose() end
        assert.is_true(budget:dispose().ok)
    end)

    --- Indexed reads must preserve FIFO order, costs and false-valued payloads across physical wraparound.
    --- @return nil
    it("peeks occupied relative slots without rotating or consuming them", function()
        local queue = create(2, 8)
        queue:push("a", 1)
        queue:push("b", 2)
        assert.equals("a", queue:pop())
        queue:push(false, 0)
        local first, firstCost = queue:peekAt(1)
        local second, secondCost = queue:peekAt(2)
        assert.equals("b", first)
        assert.equals(2, firstCost)
        assert.is_false(second)
        assert.equals(0, secondCost)
        for _, index in ipairs({ 0, 3, 0.5, 0 / 0, "1", {} }) do
            local value, bytes, reason = queue:peekAt(index)
            assert.is_nil(value)
            assert.is_nil(bytes)
            assert.equals("invalid_queue_index", reason)
        end
        assert.equals(2, queue:getCount())
        assert.equals(2, queue:getBytes())
        assert.equals("b", queue:pop())
        assert.is_false(queue:pop())
        assert.is_true(queue:dispose().ok)
        local _, _, reason = queue:peekAt(1)
        assert.equals("queue_closed", reason)
    end)

    --- Checks wraparound, false-valued payloads and non-eviction on full admission.
    --- @return nil
    it("preserves FIFO items across wraparound and rejects full pushes unchanged", function()
        local queue = create(2, 8)
        assert.is_true(queue:push("a", 1).ok)
        assert.is_true(queue:push("b", 1).ok)
        assert.equals("queue_full", queue:push("c", 1).error)
        assert.equals("a", queue:peek())
        assert.equals("a", queue:pop())
        assert.is_true(queue:push(false, 0).ok)
        assert.equals("b", queue:pop())
        local value, bytes = queue:pop()
        assert.is_false(value)
        assert.equals(0, bytes)
        assert.equals(0, queue:getCount())
        assert.is_nil(queue:pop())
        assert.equals(2, budget:getUsage("items"))
    end)

    --- Checks byte/slot independence and keeps payloads charged until explicit drain.
    --- @return nil
    it("retains admitted data on byte overflow and rejected disposal", function()
        local queue = create(3, 3)
        assert.is_true(queue:push("ab", 2).ok)
        assert.equals("queue_full", queue:push("cd", 2).error)
        assert.equals("invalid_queue_cost", queue:push("x", 0).error)
        assert.equals("queue_in_use", queue:dispose().error)
        assert.equals(1, queue:getCount())
        assert.equals(2, queue:getBytes())
        assert.equals("ab", queue:pop())
        assert.is_true(queue:dispose().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
        assert.equals("queue_closed", queue:push("a", 1).error)
    end)

    --- Verifies rollback when diagnostic construction fails after resource reservation.
    --- @return nil
    it("releases cold capacity if a child logger cannot be initialized", function()
        local logger = setmetatable(NoopLogger:new({ component = "Failure" }), FailingLogger)
        loggers[#loggers + 1] = logger
        --- Attempts construction with an explicitly failing diagnostic parent.
        --- @return nil
        local function failed()
            RingBuffer:new({ budget = budget, capacity = 2, maximumBytes = 8, logger = logger })
        end
        assert.has_error(failed)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
        assert.equals(0, budget:getActiveReservations())
    end)

    --- A failed accounting release leaves the queue fenced and retains its reservation for retry.
    --- @return nil
    it("does not claim disposal or lose admission when reservation release fails", function()
        local queue = create(2, 8)
        Budget._release = function(owner, id)
            if owner == budget then return Result.failure("invalid_reservation") end
            return release(owner, id)
        end
        assert.equals("queue_disposal_failed", queue:dispose().error)
        assert.equals("queue_closed", queue:push("x", 1).error)
        assert.equals(2, budget:getUsage("items"))
        assert.equals(8, budget:getUsage("bytes"))
        Budget._release = release
        assert.is_true(queue:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Constructor rollback failure transfers the fenced queue owner to its caller.
    --- @return nil
    it("retains a failed constructor owner when reservation rollback fails", function()
        local logger = setmetatable(NoopLogger:new({ component = "Failure" }), FailingLogger)
        loggers[#loggers + 1] = logger
        Budget._release = function(owner, id)
            if owner == budget then return Result.failure("invalid_reservation") end
            return release(owner, id)
        end
        local ok, queue = pcall(RingBuffer.new, RingBuffer, {
            budget = budget, capacity = 2, maximumBytes = 8, logger = logger,
        })
        assert.is_false(ok)
        assert.is_true(Class.isInstance(queue, RingBuffer))
        queues[#queues + 1] = queue
        assert.equals("queue_closed", queue:push("x", 1).error)
        assert.equals(2, budget:getUsage("items"))
        Budget._release = release
        assert.is_true(queue:dispose().ok)
    end)

    --- Recursive logger cleanup cannot enter the same queue retirement twice.
    --- @return nil
    it("rejects recursive cleanup without discarding the reservation", function()
        local logger = setmetatable(NoopLogger:new({ component = "Cleanup" }), CleanupLogger)
        loggers[#loggers + 1] = logger
        local queue = RingBuffer:new({ budget = budget, capacity = 2, maximumBytes = 8, logger = logger })
        queues[#queues + 1] = queue
        CleanupLogger._owner = queue
        assert.is_true(queue:dispose().ok)
        assert.equals("queue_in_use", CleanupLogger._nested.error)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Measures the same warmed path with a fixed 4 KiB Lua-heap growth ceiling.
    --- @return nil
    it("keeps 10000 warmed scalar cycles below 4 KiB of Lua-heap growth", function()
        local queue = create(8, 56)
        --- Exercises reused slots without creating values or receipts inside the loop.
        --- @param cycles integer Number of fixed push/pop cycles.
        --- @return nil
        local function cycle(cycles)
            for _ = 1, cycles do
                if not queue:push("payload", 7).ok then error("cycle_admission_failed") end
                local value, bytes = queue:pop()
                if value ~= "payload" or bytes ~= 7 then error("cycle_payload_mismatch") end
            end
        end
        assert.is_true(pcall(cycle, 2000))
        collectgarbage("collect")
        collectgarbage("stop")
        local before = collectgarbage("count")
        local ok = pcall(cycle, 10000)
        local growth = collectgarbage("count") - before
        collectgarbage("restart")
        assert.is_true(ok)
        assert.is_true(growth <= 4, "warmed scalar queue cycles exceeded 4 KiB Lua heap")
        print(("Ring scalar probe: 10000 cycles; %.3f KiB Lua-heap growth; limit 4 KiB"):format(growth))
    end)
end)
