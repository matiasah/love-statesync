--- Adapts the explicitly selected host timer without advancing the LÖVE frame clock.

local Class = require("statesync.core.Class")
local Clock = require("statesync.core.Clock")

--- @class SyncLoveTimer
--- @field getTime fun(): number Host observation API, not the frame-step operation.

--- @class SyncLoveClock:SyncClock
--- @field private _timer SyncLoveTimer? Borrowed host timer, absent after disposal.
local LoveClock = Class.define("SyncLoveClock", Clock)

--- Borrows an available host timer without reading it or initializing a host module.
--- @param options table? Optional parent logger; defaults to a dedicated no-output handle.
--- @return SyncLoveClock clock Dedicated native observation source.
function LoveClock:new(options)
    assert(type(love) == "table" and type(love.timer) == "table"
        and type(love.timer.getTime) == "function", "love_clock_unavailable")
    local clock = Clock.new(self, options)
    clock._timer = love.timer
    return clock
end

--- Reads native seconds without calling love.timer.step or any progress operation.
--- @return number? seconds Native monotonic observation.
--- @return string? reason clock_closed after local disposal.
function LoveClock:now()
    if self._disposed then return nil, "clock_closed" end
    local timer = assert(self._timer, "clock_source_missing")
    return timer.getTime()
end

--- Retires the handle without stopping or resetting the borrowed host timer.
--- @return nil
function LoveClock:dispose()
    Clock.dispose(self)
    self._timer = nil
end

return LoveClock
