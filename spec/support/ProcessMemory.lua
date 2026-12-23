--- Samples real process resident/high-water memory for tests, never library runtime I/O.

local ffi = require("ffi")
local Class = require("statesync.core.Class")

--- @class SyncTestProcessMemory
--- @field private _process ffi.cdata*? Borrowed Windows process pseudo-handle.
--- @field private _library ffi.namespace*? Borrowed Windows memory API module.
--- @field private _counters ffi.cdata*? Reused Windows memory-counter structure.
local ProcessMemory = Class.define("SyncTestProcessMemory")

--- Initializes the actual Windows counter API once outside all measured loops.
--- @return nil
function ProcessMemory._initializeWindows()
    ffi.cdef([[
        typedef struct {
            uint32_t cb;
            uint32_t PageFaultCount;
            size_t PeakWorkingSetSize;
            size_t WorkingSetSize;
            size_t QuotaPeakPagedPoolUsage;
            size_t QuotaPagedPoolUsage;
            size_t QuotaPeakNonPagedPoolUsage;
            size_t QuotaNonPagedPoolUsage;
            size_t PagefileUsage;
            size_t PeakPagefileUsage;
            size_t PrivateUsage;
        } statesync_test_process_memory_counters;
        void* __stdcall GetCurrentProcess(void);
        int __stdcall GetProcessMemoryInfo(
            void* process, statesync_test_process_memory_counters* counters, uint32_t bytes);
    ]])
    local kernel = ffi.load("kernel32")
    ProcessMemory._process = kernel.GetCurrentProcess()
    ProcessMemory._library = ffi.load("psapi")
    ProcessMemory._counters = ffi.new("statesync_test_process_memory_counters[1]")
    ProcessMemory._counters[0].cb = ffi.sizeof(ProcessMemory._counters[0])
end

--- Samples Windows counters without creating a new native structure on every read.
--- @return integer resident Current process working-set bytes.
--- @return integer peak Lifetime process peak working-set bytes.
function ProcessMemory._windows()
    local counters = ProcessMemory._counters
    local ok = ProcessMemory._library.GetProcessMemoryInfo(
        ProcessMemory._process, counters, ffi.sizeof(counters[0]))
    assert(ok ~= 0, "test_process_memory_query_failed")
    return tonumber(counters[0].WorkingSetSize), tonumber(counters[0].PeakWorkingSetSize)
end

--- Reads a bounded proc file, always closing it before inspecting returned contents.
--- @param path string Exact self-process proc path chosen by the test sampler.
--- @return string contents Bounded proc contents.
function ProcessMemory._readLinux(path)
    local file = assert(io.open(path, "rb"), "test_process_memory_open_failed")
    local contents = file:read(16384)
    local closed = file:close()
    assert(closed and type(contents) == "string", "test_process_memory_read_failed")
    return contents
end

--- Samples Linux rollup RSS and separately reported approximate high-water counters.
--- @return integer resident Smaps-rollup resident bytes.
--- @return integer peak Kernel-reported approximate high-water RSS bytes.
function ProcessMemory._linux()
    local rollup = ProcessMemory._readLinux("/proc/self/smaps_rollup")
    local status = ProcessMemory._readLinux("/proc/self/status")
    local resident = tonumber(rollup:match("\nRss:%s+(%d+)%s+kB"))
    local peak = tonumber(status:match("\nVmHWM:%s+(%d+)%s+kB"))
    assert(resident and peak, "test_process_memory_fields_missing")
    return resident * 1024, peak * 1024
end

--- Samples the selected actual host, failing explicitly rather than returning fake zeros.
--- @return integer resident Current process resident bytes.
--- @return integer peak Reported high-water bytes (approximate on Linux), not an interval-local maximum.
function ProcessMemory.sample()
    if ffi.os == "Windows" then return ProcessMemory._windows() end
    if ffi.os == "Linux" then return ProcessMemory._linux() end
    error("unsupported_test_process_memory_host", 2)
end

if ffi.os == "Windows" then ProcessMemory._initializeWindows() end

return ProcessMemory
