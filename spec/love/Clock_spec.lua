--- Qualifies native LÖVE timer observations separately from platform-neutral units.

local LoveClock = require("statesync.adapter.love.LoveClock")
local GuardedClock = require("statesync.core.GuardedClock")

--- Registers the real explicitly selected LÖVE provider smoke.
--- @return nil
describe("LoveClock native provider", function()
    --- Checks native observation boundaries and independence from host timer ownership.
    --- @return nil
    it("reads getTime without changing the last frame delta or closing the timer", function()
        local delta = love.timer.getDelta()
        local source = LoveClock:new()
        local guarded = GuardedClock:new({ source = source })
        local before = love.timer.getTime()
        local observed = assert(guarded:now())
        local after = love.timer.getTime()
        guarded:dispose()
        source:dispose()
        assert.is_true(observed >= before and observed <= after)
        assert.equals(delta, love.timer.getDelta())
        assert.is_number(love.timer.getTime())
    end)
end)
