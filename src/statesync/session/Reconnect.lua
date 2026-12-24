--- Owns bounded resume credentials and detached-session grace state.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")

--- @class SyncReconnect
--- @field private _identity string Resume credential.
--- @field private _now number Last explicit monotonic observation.
--- @field private _grace number Resume grace seconds.
--- @field private _expires number? Resume expiry observation.
--- @field private _detached boolean Whether the session is detached.
--- @field private _closed boolean Whether resume state is fenced.
--- @diagnostic disable-next-line: assign-type-mismatch
local Reconnect = Class.define("SyncReconnect")

--- Validates a bounded resume credential.
--- @param _self SyncReconnect Unused receiver.
--- @param credential string Resume token.
--- @param now number Initial monotonic observation.
--- @param grace number Resume grace seconds.
--- @return SyncReconnect reconnect Open resume state.
function Reconnect.new(_self, credential, now, grace)
    assert(type(credential) == "string" and #credential >= 16
        and #credential <= 256, "invalid_resume_credential")
    assert(type(now) == "number" and now >= 0
        and now <= Limits.bootstrap():get("clockSeconds"), "invalid_resume_time")
    assert(type(grace) == "number" and grace > 0
        and grace <= Limits.bootstrap():get("clockSeconds"), "invalid_resume_grace")
    return setmetatable({
        _identity = credential,
        _now = now,
        _grace = grace,
        _detached = false,
        _closed = false,
    }, Reconnect)
end

--- Detaches a live session and starts its grace deadline.
--- @param now number Explicit monotonic observation.
--- @return boolean detached Whether grace began.
--- @return string? reason Stable refusal.
function Reconnect:detach(now)
    if self._closed then return false, "reconnect_closed" end
    if type(now) ~= "number" or now < self._now
        or now > Limits.bootstrap():get("clockSeconds") then
        return false, "invalid_resume_time"
    end
    self._now = now
    self._expires = now + math.min(self._grace,
        Limits.bootstrap():get("clockSeconds") - now)
    self._detached = true
    return true
end

--- Resumes only with the exact credential before grace expiry.
--- @param credential string Candidate credential.
--- @param now number Explicit monotonic observation.
--- @return boolean resumed Whether the session may resume.
--- @return string? reason Stable refusal.
function Reconnect:resume(credential, now)
    if self._closed then return false, "reconnect_closed" end
    if not self._detached then return false, "session_not_detached" end
    if type(now) ~= "number" or now < self._now
        or now > Limits.bootstrap():get("clockSeconds") then
        return false, "invalid_resume_time"
    end
    if credential ~= self._identity then return false, "resume_credential_mismatch" end
    if now > self._expires then
        self._closed = true
        return false, "resume_expired"
    end
    self._now = now
    self._detached = false
    self._expires = nil
    return true
end

--- Returns whether resume grace remains live.
--- @param now number Explicit monotonic observation.
--- @return boolean usable Whether a resume can still be attempted.
function Reconnect:isUsable(now)
    return not self._closed and self._detached
        and type(now) == "number" and now <= self._expires
end

--- Fences resume state.
--- @return boolean disposed Whether cleanup succeeded.
function Reconnect:dispose()
    self._closed = true
    self._identity = nil
    return true
end

return Reconnect
