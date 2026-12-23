--- Verifies slot identity, captured loan generations, cold ownership and bounded reuse.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local Pool = require("statesync.core.Pool")
local AllocationProbe = require("spec.support.AllocationProbe")

--- @class SyncPoolFaultLogger:SyncNoopLogger
--- @field remaining integer Injected retirement faults remaining.
--- @field target SyncPool? Borrowed reentrancy fixture.
--- @field nested SyncResult? Nested retirement outcome.
local FaultLogger = Class.define("SyncPoolFaultLogger", NoopLogger)

--- Exercises cleanup reentrancy and a retryable opaque failure.
--- @return nil
function FaultLogger:dispose()
    if self.target then
        local target = self.target
        self.target = nil
        self.nested = target:dispose()
    end
    if self.remaining > 0 then
        self.remaining = self.remaining - 1
        error(nil)
    end
    NoopLogger.dispose(self)
end

--- @class SyncPoolColdFaultLogger:SyncNoopLogger
local ColdFaultLogger = Class.define("SyncPoolColdFaultLogger", NoopLogger)

--- Rejects initialization before returning any independently owned child.
--- @param _self SyncPoolColdFaultLogger Parent, ignored.
--- @param _component string Requested component, ignored.
--- @param _context table? Optional context; defaults to none, ignored.
--- @return SyncLogger logger Never returned.
function ColdFaultLogger.child(_self, _component, _context)
    error(nil)
end

--- @class SyncPoolInputTrap
--- @field calls integer Forbidden input conversions/lookups.
local Trap = Class.define("SyncPoolInputTrap")
Trap.calls = 0

--- Detects invoking a forged capability's lookup behavior.
--- @param _self any Spoofed value, ignored.
--- @param _key any Requested key, ignored.
--- @return nil
function Trap.lookup(_self, _key)
    Trap.calls = Trap.calls + 1
    error("forbidden_pool_input_lookup")
end

--- Detects converting malformed return input to text.
--- @param _self any Spoofed value, ignored.
--- @return string text Never returned.
function Trap.text(_self)
    Trap.calls = Trap.calls + 1
    error("forbidden_pool_input_conversion")
end

--- Registers focused logical-slot and lifetime qualification.
--- @return nil
describe("Pool", function()
    local budget, pools, loggers

    --- Creates and tracks one capacity-admitted local owner.
    --- @param capacity integer Reserved slot count.
    --- @return SyncPool pool Open reusable fixture.
    local function create(capacity)
        local pool = Pool:new({ budget = budget, capacity = capacity })
        pools[#pools + 1] = pool
        return pool
    end

    --- Supplies a finite shared cold-metadata budget.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 16 }) })
        pools, loggers, Trap.calls = {}, {}, 0
    end)

    --- Returns only fixture-owned loans before retiring each owner.
    --- @return nil
    after_each(function()
        for _, pool in ipairs(pools) do
            for slot, record in next, pool._records do
                if record.borrowed then assert.is_true(pool:release(slot, record.generation).ok) end
            end
            assert.is_true(pool:dispose().ok)
        end
        for _, logger in ipairs(loggers) do logger:dispose() end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Distinguishes reused slots from unique loan identities without hot reservations.
    --- @return nil
    it("reserves capacity once and rejects full or busy ownership unchanged", function()
        local pool = create(2)
        assert.equals(3, budget:getUsage("items"))
        assert.equals(1, budget:getActiveReservations())
        local first, one = pool:acquire()
        local second, two = pool:acquire()
        assert.equals(1, first:getIndex())
        assert.equals(2, second:getIndex())
        assert.equals(1, one)
        assert.equals(2, two)
        assert.is_true(first:isBorrowed(one))
        assert.equals(2, pool:getInUse())
        assert.equals(0, pool:getAvailable())
        local unavailable, generation, reason = pool:acquire()
        assert.is_nil(unavailable)
        assert.is_nil(generation)
        assert.equals("pool_exhausted", reason)
        assert.equals("pool_in_use", pool:dispose().error)
        assert.is_true(first:isBorrowed(one))
        assert.is_true(pool:release(first, one).ok)
        local reused, three = pool:acquire()
        assert.equals(first, reused)
        assert.equals(3, three)
        assert.is_false(first:isBorrowed(one))
        assert.is_true(reused:isBorrowed(three))
        assert.equals("stale_pool_lease", pool:release(first, one).error)
        assert.equals(2, pool:getInUse())
        assert.is_true(pool:release(second, two).ok)
        assert.is_true(pool:release(reused, three).ok)
        assert.equals(2, pool:getAvailable())
        assert.equals(3, budget:getUsage("items"))
        assert.equals(1, budget:getActiveReservations())
    end)

    --- Equal indices/generations in another owner never authorize returning this owner's slot.
    --- @return nil
    it("rejects foreign and forged capabilities without inspecting their metamethods", function()
        local first, second = create(1), create(1)
        local left, leftGeneration = first:acquire()
        local right, rightGeneration = second:acquire()
        assert.equals(left:getIndex(), right:getIndex())
        assert.equals(leftGeneration, rightGeneration)
        assert.equals("invalid_pool_slot", first:release(right, rightGeneration).error)
        local forged = setmetatable({}, {
            __index = Trap.lookup, __tostring = Trap.text, __metatable = getmetatable(left),
        })
        for _, value in ipairs({ forged, {}, "slot", false, 1 }) do
            assert.equals("invalid_pool_slot", first:release(value, leftGeneration).error)
        end
        assert.equals("invalid_pool_slot", first:release(nil, leftGeneration).error)
        assert.equals(0, Trap.calls)
        assert.equals(1, first:getInUse())
        assert.equals(1, second:getInUse())
        assert.is_true(left:isBorrowed(leftGeneration))
        assert.is_true(right:isBorrowed(rightGeneration))
    end)

    --- Neither malformed nor repeated returns can inflate free capacity or mutate a capability.
    --- @return nil
    it("rejects invalid generations and double returns without changing the live loan", function()
        local pool = create(1)
        local slot, generation = pool:acquire()
        for _, value in ipairs({ 0, -1, 0.5, 281474976710656, math.huge, 0 / 0, "1", false, {} }) do
            assert.equals("invalid_pool_generation", pool:release(slot, value).error)
            assert.is_true(slot:isBorrowed(generation))
            assert.equals(0, pool:getAvailable())
        end
        assert.equals("invalid_pool_generation", pool:release(slot).error)
        assert.equals("stale_pool_lease", pool:release(slot, generation + 1).error)
        --- Attempts mutation through the ordinary capability interface.
        --- @return nil
        assert.has_error(function() slot.index = 9 end, "pool_slot_is_immutable")
        local accepted = pool:release(slot, generation)
        assert.is_true(accepted.ok)
        assert.equals("stale_pool_lease", pool:release(slot, generation).error)
        assert.equals(1, pool:getAvailable())
        assert.equals(0, pool:getInUse())
        local again, nextGeneration = pool:acquire()
        assert.equals(slot, again)
        assert.equals(accepted, pool:release(again, nextGeneration))
    end)

    --- Cold metadata admission competes under the existing shared ancestor budget.
    --- @return nil
    it("does not partially reserve or invalidate existing owners on admission failure", function()
        local pool = create(15)
        --- Attempts admission beyond the shared ancestor's remaining capacity.
        --- @return nil
        assert.has_error(function() create(1) end, "pool_capacity_unavailable")
        assert.equals(16, budget:getUsage("items"))
        assert.equals(1, budget:getActiveReservations())
        assert.equals(15, pool:getAvailable())
    end)

    --- Constructor validation and failed diagnostic acquisition never publish owned resources.
    --- @return nil
    it("rolls back cold construction and rejects invalid declarations before admission", function()
        for _, capacity in ipairs({ 0, -1, 0.5, 65537, math.huge, 0 / 0, "1", false, {} }) do
            --- Attempts malformed cold slot capacity.
            --- @return nil
            assert.has_error(function() create(capacity) end, "invalid_pool_capacity")
            assert.equals(0, budget:getActiveReservations())
        end
        local logger = setmetatable(NoopLogger:new({ component = "PoolColdFault" }), ColdFaultLogger)
        loggers[#loggers + 1] = logger
        local handles = NoopLogger._liveHandles
        --- Fails after metadata admission without returning a diagnostic child.
        --- @return nil
        assert.has_error(function()
            Pool:new({ budget = budget, capacity = 2, logger = logger })
        end, "pool_initialization_failed")
        assert.equals(handles, NoopLogger._liveHandles)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Exact final generations remain distinct; exhaustion is permanent even when slots are free.
    --- @return nil
    it("fails closed at the full generation boundary without wrapping or consuming a free slot", function()
        local pool = create(1)
        pool._nextGeneration = 281474976710654
        local slot, first = pool:acquire()
        assert.equals(281474976710654, first)
        assert.is_true(pool:release(slot, first).ok)
        local lastSlot, last = pool:acquire()
        assert.equals(slot, lastSlot)
        assert.equals(281474976710655, last)
        assert.is_true(pool:release(slot, last).ok)
        local unavailable, generation, reason = pool:acquire()
        assert.is_nil(unavailable)
        assert.is_nil(generation)
        assert.equals("pool_generation_exhausted", reason)
        assert.equals(1, pool:getAvailable())
        assert.equals(0, pool:getInUse())
        assert.equals("stale_pool_lease", pool:release(slot, first).error)
    end)

    --- Cleanup failure preserves accounting and rejects reentrant retirement without reopening loans.
    --- @return nil
    it("retains cleanup ownership for retry and never retires outstanding loans", function()
        local pool = create(1)
        local slot, generation = pool:acquire()
        assert.equals("pool_in_use", pool:dispose().error)
        assert.is_true(pool:release(slot, generation).ok)
        pool.logger = setmetatable(pool.logger, FaultLogger)
        pool.logger.remaining, pool.logger.target = 1, pool
        assert.equals("pool_disposal_failed", pool:dispose().error)
        assert.equals("pool_in_use", pool.logger.nested.error)
        assert.equals(1, budget:getActiveReservations())
        local available, reason = pool:getAvailable()
        assert.is_nil(available)
        assert.equals("pool_closed", reason)
        local unavailable, nextGeneration
        unavailable, nextGeneration, reason = pool:acquire()
        assert.is_nil(unavailable)
        assert.is_nil(nextGeneration)
        assert.equals("pool_closed", reason)
        assert.equals("pool_closed", pool:release(slot, generation).error)
        assert.is_true(pool:dispose().ok)
        assert.is_true(pool:dispose().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, pool:getCapacity())
        assert.is_false(slot:isBorrowed(generation))
    end)

    --- A retained retired capability must not retain its former resource owner.
    --- @return nil
    it("severs owner references after retirement even when an old slot is retained", function()
        --- Retires one isolated graph before returning only a capability and weak references.
        --- @return SyncPoolSlot slot Retained original capability.
        --- @return table references Weak graph references.
        local function retired()
            local pool = create(1)
            local slot, generation = pool:acquire()
            assert.is_true(pool:release(slot, generation).ok)
            assert.is_true(pool:dispose().ok)
            pools[#pools] = nil
            return slot, setmetatable({ pool, pool.logger }, { __mode = "v" })
        end
        local slot, references = retired()
        collectgarbage("collect")
        collectgarbage("collect")
        assert.equals(1, slot:getIndex())
        assert.is_false(slot:isBorrowed(1))
        assert.is_nil(references[1])
        assert.is_nil(references[2])
    end)

    --- The microbenchmark exercises the real admission/identity/generation path with two concurrent loans.
    --- @return nil
    it("keeps 10000 warmed two-slot acquire/return cycles below 4 KiB Lua heap", function()
        local pool = create(2)
        --- Checks original indices and loan eligibility without allocating token tables or receipts.
        --- @param count integer Fixed complete loan cycles.
        --- @return nil
        local function cycle(count)
            for _ = 1, count do
                local first, a = pool:acquire()
                local second, b = pool:acquire()
                if not first or not second or first:getIndex() ~= 1 or second:getIndex() ~= 2
                    or not first:isBorrowed(a) or not second:isBorrowed(b) or b ~= a + 1 then
                    error("pool_loan_changed")
                end
                if not pool:release(second, b).ok or not pool:release(first, a).ok
                    or first:isBorrowed(a) or second:isBorrowed(b) then error("pool_return_failed") end
            end
        end
        local completed, growth = AllocationProbe.measure(cycle, 10000)
        assert.is_true(completed)
        assert.is_true(growth <= 4, ("warmed pool reuse grew %.3f KiB; limit 4 KiB"):format(growth))
        assert.equals(80001, pool._nextGeneration)
        assert.equals(1, budget:getActiveReservations())
        print(("Pool acquire/return: 10000 two-slot cycles; %.3f KiB Lua heap; limit 4 KiB"):format(growth))
    end)
end)
