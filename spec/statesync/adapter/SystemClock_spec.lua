--- Qualifies native monotime observation through the selected source and guard.

local SystemClock = require("statesync.adapter.system.SystemClock")
local GuardedClock = require("statesync.core.GuardedClock")
local system = require("system")

--- Registers the real optional LuaSystem provider smoke.
--- @return nil
describe("SystemClock native provider", function()
    --- Checks actual native values without sleeping or spinning for a time change.
    --- @return nil
    it("reads monotime within native observation bounds and retires locally", function()
        local source = SystemClock:new()
        local guarded = GuardedClock:new({ source = source })
        local before = system.monotime()
        local observed = assert(guarded:now())
        local after = system.monotime()
        guarded:dispose()
        source:dispose()
        assert.is_true(observed >= before and observed <= after)
        local value, reason = source:now()
        assert.is_nil(value)
        assert.equals("clock_closed", reason)
    end)
end)
