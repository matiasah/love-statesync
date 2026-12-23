--- Measures fixed warmed operations at one call site without collecting between warm-up and measurement.

local Class = require("statesync.core.Class")
local ProcessMemory = require("spec.support.ProcessMemory")

--- @class SyncTestAllocationProbe
local AllocationProbe = Class.define("SyncTestAllocationProbe")

--- Warms loop bodies and termination edges with fixed short batches before one measured batch.
--- @param operation fun(count: integer) Test-boundary operation with a fixed iteration argument.
--- @param iterations integer Positive measured iterations; warm-up uses fixed shorter batches.
--- @param observeProcess boolean Whether to sample real OS counters outside the heap interval.
--- @return boolean completed Whether every operation batch completed without an exception.
--- @return number heapKiB Final operation's Lua-heap growth in KiB.
--- @return number residentBytes Final batch's process RSS delta, zero when not requested.
--- @return number highWaterBytes Final batch's raw reported high-water delta, zero when not requested.
function AllocationProbe._run(operation, iterations, observeProcess)
    local growth, residentDelta, peakDelta = 0, 0, 0
    local warmIterations = math.max(1, math.ceil(iterations * 3 / 100))
    for batch = 1, 101 do
        local count = batch <= 100 and warmIterations or iterations
        local residentBefore, peakBefore
        if observeProcess then residentBefore, peakBefore = ProcessMemory.sample() end
        local before = collectgarbage("count")
        local ok = pcall(operation, count)
        growth = collectgarbage("count") - before
        if observeProcess then
            local residentAfter, peakAfter = ProcessMemory.sample()
            residentDelta, peakDelta = residentAfter - residentBefore, peakAfter - peakBefore
        end
        if not ok then return false, growth, residentDelta, peakDelta end
    end
    return true, growth, residentDelta, peakDelta
end

--- Measures reusable operations, not allocating output workloads whose repeated strings may intern.
--- Clears prior test trace history before collection, then keeps GC stopped through warm/measurement.
--- @param operation fun(count: integer) Test operation; exceptions are reported without retaining error objects.
--- @param iterations integer Fixed positive measured iterations, at most 1000000.
--- @param observeProcess boolean? Whether real process deltas are required; defaults to false.
--- @return boolean completed Whether all 100 fixed warm-up batches and the measured batch completed.
--- @return number heapKiB Measured final-batch Lua-heap growth.
--- @return number residentBytes Measured RSS delta, zero only when sampling was not requested.
--- @return number highWaterBytes Measured raw reported high-water delta, zero when not requested.
function AllocationProbe.measure(operation, iterations, observeProcess)
    assert(type(operation) == "function", "invalid_probe_operation")
    assert(type(iterations) == "number" and iterations >= 1 and iterations <= 1000000
        and iterations % 1 == 0, "invalid_probe_iterations")
    if observeProcess == nil then observeProcess = false end
    assert(type(observeProcess) == "boolean", "invalid_probe_sampling")
    if jit then jit.flush() end
    if observeProcess then ProcessMemory.sample() end
    collectgarbage("collect")
    collectgarbage("stop")
    local ran, ok, growth, resident, peak = pcall(AllocationProbe._run, operation, iterations, observeProcess)
    collectgarbage("restart")
    if not ran then error("allocation_probe_failed", 2) end
    return ok, growth, resident, peak
end

-- Bookkeeping must not compile its own traces inside the operation's heap interval.
if jit then
    jit.off(AllocationProbe._run)
    jit.off(AllocationProbe.measure)
end

return AllocationProbe
