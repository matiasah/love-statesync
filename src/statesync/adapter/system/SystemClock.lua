--- Adapts the optional LuaSystem monotime API without wall-clock fallback.

local Class = require("statesync.core.Class")
local Clock = require("statesync.core.Clock")
local system = require("system")
assert(type(system.monotime) == "function", "monotonic_source_unavailable")

--- @class SyncSystemClock:SyncClock
local SystemClock = Class.define("SyncSystemClock", Clock)

--- Reads LuaSystem's native monotonic seconds without sleeping or driving work.
--- @return number? seconds Native monotonic observation.
--- @return string? reason clock_closed after local disposal.
function SystemClock:now()
    if self._disposed then return nil, "clock_closed" end
    return system.monotime()
end

return SystemClock
