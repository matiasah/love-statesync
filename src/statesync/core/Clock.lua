--- Defines class-based monotonic clock sources with dedicated diagnostic ownership.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncClock
--- @field protected logger SyncLogger Dedicated source/component diagnostic handle.
--- @field protected _disposed boolean Whether this clock owner has retired.
--- @field protected _closing boolean Whether observation is fenced for retirement.
--- @field private _retiring boolean Whether diagnostic retirement is in progress.
--- @field private _required string[] Required source observation operation.
local Clock = Class.define("SyncClock")
Clock._required = { "now" }

--- Initializes a concrete subclass without sampling its source or performing I/O.
--- @param options table? Optional parent logger; defaults to a dedicated no-output handle.
--- @return SyncClock clock Concrete initialized source.
function Clock:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_clock_options")
    for key in next, options do assert(key == "logger", "invalid_clock_option") end
    local clock = setmetatable({ _disposed = false, _closing = false, _retiring = false }, self)
    Class.assertRole(clock, Clock, Clock._required)
    clock.logger = LoggerFactory.derive(options.logger, self.__type)
    return clock
end

--- Validates an open clock role and its independently owned diagnostic port.
--- @param object any Candidate concrete clock.
--- @return SyncClock clock Validated open source.
function Clock.validate(object)
    Class.assertRole(object, Clock, Clock._required)
    assert(rawget(object, "_disposed") == false and rawget(object, "_closing") ~= true, "invalid_clock_state")
    Logger.validate(rawget(object, "logger"))
    return object
end

--- Requires a qualified nonblocking monotonic observation in seconds.
--- @param _self SyncClock Abstract receiver, ignored.
--- @return number? seconds Observation on success.
--- @return string? reason Stable failure code, absent on success.
function Clock.now(_self)
    error("abstract_clock_now", 2)
end

--- Fences observation and retries diagnostic retirement without closing borrowed host sources.
--- @return nil
function Clock:dispose()
    if self._disposed then return end
    if self._retiring then error("clock_in_use", 2) end
    self._closing, self._retiring = true, true
    local retired = pcall(self.logger.dispose, self.logger)
    self._retiring = false
    if not retired then error("clock_disposal_failed", 2) end
    self._disposed = true
end

return Clock
