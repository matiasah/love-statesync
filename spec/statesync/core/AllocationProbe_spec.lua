--- Checks fixed probe work distribution and explicit nil/object exception failure.

local AllocationProbe = require("spec.support.AllocationProbe")

--- Registers the shared acceptance helper's introduced batching/error contracts.
--- @return nil
describe("AllocationProbe", function()
    --- Long loops alone do not exercise loop termination enough to warm exit traces.
    --- @return nil
    it("warms 100 termination edges without increasing the 30000-operation warm workload", function()
        local calls, total, valid = 0, 0, true
        --- Records bounded batch shape without standing in for a real allocation acceptance loop.
        --- @param count integer Requested operation iterations.
        --- @return nil
        local function operation(count)
            calls, total = calls + 1, total + count
            if count ~= (calls <= 100 and 300 or 10000) then valid = false end
        end
        local completed, growth = AllocationProbe.measure(operation, 10000)
        assert.is_true(completed)
        assert.is_true(valid)
        assert.equals(101, calls)
        assert.equals(40000, total)
        assert.equals("number", type(growth))
    end)

    --- A pre-warm trace-cache reset must not disable JIT or change the operation workload.
    --- @return nil
    it("keeps the operation JIT enabled after resetting the cache before warm-up", function()
        if not jit then return end
        assert.is_true(jit.status())
        local total, valid, resets = 0, true, 0
        local original = jit.flush
        --- Observes the one pre-warm cache reset without disabling or replacing real execution.
        --- @return nil
        local function reset()
            resets = resets + 1
            original()
        end
        --- Executes the requested loop without changing the VM or sampler configuration.
        --- @param count integer Requested operation iterations.
        --- @return nil
        local function operation(count)
            if not jit.status() or resets ~= 1 then valid = false end
            for _ = 1, count do total = total + 1 end
        end
        jit.flush = reset
        local ran, completed = pcall(AllocationProbe.measure, operation, 10000)
        jit.flush = original
        assert.is_true(ran)
        assert.is_true(completed)
        assert.equals(1, resets)
        assert.equals(40000, total)
        assert.is_true(valid)
        assert.is_true(jit.status())
    end)

    --- A nil exception must not be confused with successful completion or retried away.
    --- @return nil
    it("reports an opaque operation failure and stops immediately without retrying", function()
        for _, opaque in ipairs({ false, {} }) do
            local calls = 0
            --- Throws nil or an unformatted object at one known warm-up boundary.
            --- @param _count integer Requested iterations, unused by this failure fixture.
            --- @return nil
            local function operation(_count)
                calls = calls + 1
                if calls == 7 then
                    if opaque == false then error(nil) end
                    error(opaque)
                end
            end
            local completed, growth = AllocationProbe.measure(operation, 10000)
            assert.is_false(completed)
            assert.equals(7, calls)
            assert.equals("number", type(growth))
        end
    end)

    --- Neither a failed last warm batch nor a failed measurement may be retried away.
    --- @return nil
    it("fails immediately at the last warm or measured boundary", function()
        for _, boundary in ipairs({ 100, 101 }) do
            local calls = 0
            --- Raises a nil exception at one predetermined boundary.
            --- @param _count integer Requested iterations, ignored by the fault fixture.
            --- @return nil
            local function operation(_count)
                calls = calls + 1
                if calls == boundary then error(nil) end
            end
            assert.is_false(AllocationProbe.measure(operation, 10000))
            assert.equals(boundary, calls)
        end
    end)
end)
