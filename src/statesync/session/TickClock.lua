--- Advances the fixed session tick at explicit caller-driven steps.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")

--- @class SyncTickClockOptions
--- @field tickRate number Positive ticks per second.
--- @field tick integer? Initial tick.

--- @class SyncTickClock
--- @field private _step number Fixed seconds per tick.
--- @field private _accumulator number Fractional accumulated seconds.
--- @field private _tick integer Current tick.
--- @diagnostic disable-next-line: assign-type-mismatch
local TickClock = Class.define("SyncTickClock")

--- Constructs a fixed-step clock without reading time.
--- @param _self SyncTickClock Unused receiver.
--- @param options SyncTickClockOptions Tick rate and initial value.
--- @return SyncTickClock clock Open fixed-step clock.
function TickClock.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_tick_clock_options")
    for key in next, options do
        assert(key == "tickRate" or key == "tick", "invalid_tick_clock_option")
    end
    assert(type(options.tickRate) == "number" and options.tickRate > 0
        and options.tickRate <= Limits.bootstrap():get("tokenBucketUnits"),
        "invalid_tick_rate")
    local tick = options.tick or 0
    assert(type(tick) == "number" and tick >= 0
        and tick <= Limits.bootstrap():get("sequenceValue") and tick % 1 == 0,
        "invalid_tick")
    return setmetatable({ _step = 1 / options.tickRate, _accumulator = 0, _tick = tick }, TickClock)
end

--- Advances one explicit dt and reports fixed-step ticks.
--- @param dt number Nonnegative finite seconds.
--- @param maximumSteps integer Maximum ticks produced by this update.
--- @return integer[] ticks Ticks reached in this call.
--- @return string? reason Stable refusal.
function TickClock:update(dt, maximumSteps)
    if type(dt) ~= "number" or dt ~= dt or dt < 0
        or dt > Limits.bootstrap():get("clockSeconds") then
        return {}, "invalid_tick_delta"
    end
    if type(maximumSteps) ~= "number" or maximumSteps < 1 or maximumSteps > 256
        or maximumSteps % 1 ~= 0 then
        return {}, "invalid_tick_work"
    end
    self._accumulator = self._accumulator + dt
    local ticks = {}
    while self._accumulator >= self._step and #ticks < maximumSteps do
        self._accumulator = self._accumulator - self._step
        if self._tick >= Limits.bootstrap():get("sequenceValue") then
            return ticks, "tick_exhausted"
        end
        self._tick = self._tick + 1
        ticks[#ticks + 1] = self._tick
    end
    return ticks
end

--- Reads the current tick.
--- @return integer tick Current tick.
function TickClock:getTick()
    return self._tick
end

return TickClock
