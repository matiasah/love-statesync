--- Latches invalid monotonic observations instead of silently clamping authority time.

local Class = require("statesync.core.Class")
local Clock = require("statesync.core.Clock")
local Limits = require("statesync.core.Limits")
local maximumSeconds = Limits.bootstrap():get("clockSeconds")

--- @class SyncGuardedClock:SyncClock
--- @field private _source SyncClock? Borrowed source, released on disposal.
--- @field private _last number|false Last valid seconds or false before observation.
--- @field private _fault string|false Latched safe failure code or false.
local GuardedClock = Class.define("SyncGuardedClock", Clock)

--- Validates and borrows a source without reading or advancing it.
--- @param options table Source and optional parent logger.
--- @return SyncGuardedClock clock Dedicated guarded owner.
function GuardedClock:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_clock_options")
    for key in next, options do assert(key == "source" or key == "logger", "invalid_clock_option") end
    local source = Clock.validate(options.source)
    local clock = Clock.new(self, { logger = options.logger })
    clock._source, clock._last, clock._fault = source, false, false
    return clock
end

--- Latches a safe reason without retaining or stringifying provider errors.
--- @param reason string Library-owned stable failure code.
--- @return nil seconds No trusted observation.
--- @return string reason Latched safe failure code.
function GuardedClock:_fail(reason)
    self._fault = reason
    return nil, reason
end

--- Reads one source observation and permanently rejects a broken source generation.
--- @return number? seconds Finite nondecreasing observation in the qualified range.
--- @return string? reason Explicit failure, absent on success.
function GuardedClock:now()
    if self._disposed then return nil, "clock_closed" end
    if self._fault then return nil, self._fault end
    local source = assert(self._source, "clock_source_missing")
    local ok, value, reason = pcall(source.now, source)
    if not ok or reason ~= nil then return self:_fail("clock_source_failed") end
    if type(value) ~= "number" or value ~= value or value < 0 or value > maximumSeconds then
        return self:_fail("invalid_clock_value")
    end
    if self._last and value < self._last then return self:_fail("clock_regressed") end
    self._last = value
    return value
end

--- Reads cached failure status without sampling the borrowed source.
--- @return string? reason Latched safe code, or nil before a fault.
function GuardedClock:getFault()
    if self._fault then return self._fault end
end

--- Reads the last trusted observation without sampling or making progress.
--- @return number? seconds Last valid observation, or nil before the first.
function GuardedClock:getLastObservation()
    if self._last then return self._last end
end

--- Retires this wrapper while leaving the borrowed provider under its own owner.
--- @return nil
function GuardedClock:dispose()
    Clock.dispose(self)
    self._source = nil
end

return GuardedClock
