--- Estimates a bounded server/client tick offset from explicit observations.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")

--- @class SyncTimeSync
--- @field private _serverTime number Latest server monotonic time.
--- @field private _serverTick integer Latest server fixed tick.
--- @field private _clientTime number Latest client monotonic time.
--- @field private _offset number Estimated server-minus-client time offset.
--- @field private _rtt number? Estimated one-way or round-trip sample.
--- @field private _closed boolean Whether sampling is fenced.
--- @diagnostic disable-next-line: assign-type-mismatch
local TimeSync = Class.define("SyncTimeSync")

--- Constructs an empty explicit time synchronizer.
--- @param _self SyncTimeSync Unused receiver.
--- @param now number Initial client monotonic time.
--- @return SyncTimeSync timeSync Open time synchronizer.
function TimeSync.new(_self, now)
    assert(type(now) == "number" and now >= 0
        and now <= Limits.bootstrap():get("clockSeconds") and now % 1 == 0,
        "invalid_time_sync_time")
    return setmetatable({
        _serverTime = 0,
        _serverTick = 0,
        _clientTime = now,
        _offset = 0,
        _closed = false,
    }, TimeSync)
end

--- Samples server tick/time with the original client send and receive observations.
--- @param clientSent number Monotonic client send time.
--- @param serverTime number Monotonic server timestamp.
--- @param serverTick integer Server fixed tick.
--- @param clientReceived number Monotonic client receive time.
--- @return boolean sampled Whether the sample was accepted.
--- @return string? reason Stable validation refusal.
function TimeSync:observe(clientSent, serverTime, serverTick, clientReceived)
    if self._closed then return false, "time_sync_closed" end
    local maximum = Limits.bootstrap():get("clockSeconds")
    if type(clientSent) ~= "number" or type(serverTime) ~= "number"
        or type(serverTick) ~= "number" or type(clientReceived) ~= "number"
        or clientSent < 0 or serverTime < 0 or clientReceived < clientSent
        or clientReceived > maximum or serverTime > maximum
        or serverTick < 0 or serverTick > Limits.bootstrap():get("sequenceValue")
        or serverTick % 1 ~= 0 then
        return false, "invalid_time_sync_sample"
    end
    local rtt = clientReceived - clientSent
    local offset = serverTime - (clientSent + rtt / 2)
    self._rtt = self._rtt == nil and rtt or (self._rtt * 0.875 + rtt * 0.125)
    self._offset = self._offset * 0.875 + offset * 0.125
    self._serverTime = serverTime
    self._serverTick = serverTick
    self._clientTime = clientReceived
    return true
end

--- Returns an estimated server tick for an explicit client monotonic observation.
--- @param clientNow number Current client monotonic time.
--- @param tickRate number Positive ticks per second.
--- @return integer? tick Estimated server tick.
--- @return string? reason Stable validation refusal.
function TimeSync:getServerTick(clientNow, tickRate)
    if self._closed then return nil, "time_sync_closed" end
    if type(clientNow) ~= "number" or clientNow < self._clientTime
        or type(tickRate) ~= "number" or tickRate <= 0
        or tickRate > Limits.bootstrap():get("tokenBucketUnits") then
        return nil, "invalid_time_sync_time"
    end
    local estimatedServerTime = clientNow + self._offset
    local elapsedTicks = math.floor((estimatedServerTime - self._serverTime) * tickRate)
    local tick = self._serverTick + elapsedTicks
    if tick > Limits.bootstrap():get("sequenceValue") then tick = Limits.bootstrap():get("sequenceValue") end
    return tick
end

--- Returns time-synchronization measurements.
--- @return number offset Smoothed server-minus-client offset.
--- @return number? rtt Smoothed round-trip time.
--- @return integer serverTick Latest server tick.
function TimeSync:get()
    return self._offset, self._rtt, self._serverTick
end

--- Fences further samples.
--- @return boolean disposed Whether cleanup succeeded.
function TimeSync:dispose()
    if self._closed then return true end
    self._closed = true
    return true
end

return TimeSync
