--- Defines class-based monotonic clock sources with dedicated diagnostic ownership.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncClock
--- @field protected logger SyncLogger Dedicated source/component diagnostic handle.
--- @field protected _disposed boolean Whether this clock owner has retired.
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
    local clock = setmetatable({ _disposed = false }, self)
    Class.assertRole(clock, Clock, Clock._required)
    clock.logger = LoggerFactory.derive(options.logger, self.__type)
    return clock
end

--- Validates an open clock role and its independently owned diagnostic port.
--- @param object any Candidate concrete clock.
--- @return SyncClock clock Validated open source.
function Clock.validate(object)
    Class.assertRole(object, Clock, Clock._required)
    assert(rawget(object, "_disposed") == false, "invalid_clock_state")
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

--- Retires the diagnostic handle without closing any borrowed host time source.
--- @return nil
function Clock:dispose()
    if self._disposed then return end
    self.logger:dispose()
    self._disposed = true
end

return Clock
