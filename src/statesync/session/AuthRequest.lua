--- Owns one bounded deferred authentication decision and deadline.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")
local Limits = require("statesync.core.Limits")

--- @class SyncAuthRequest
--- @field readonly credentials table Bounded credential data.
--- @field readonly members table? Requested group members.
--- @field private _deadline number Monotonic deadline.
--- @field private _now number Initial monotonic observation.
--- @field private _identity table? Pending verified identity.
--- @field private _decided boolean Whether exactly one decision was made.
--- @field private _result SyncResult? Terminal decision.
--- @diagnostic disable-next-line: assign-type-mismatch
local AuthRequest = Class.define("SyncAuthRequest")

--- Constructs a bounded authentication request.
--- @param _self SyncAuthRequest Unused receiver.
--- @param credentials table Bounded credential data.
--- @param deadline number Monotonic deadline.
--- @param now number Current monotonic observation.
--- @return SyncAuthRequest request Deferred request.
function AuthRequest.new(_self, credentials, deadline, now)
    assert(type(credentials) == "table" and getmetatable(credentials) == nil,
        "invalid_auth_credentials")
    assert(type(deadline) == "number" and deadline >= now
        and deadline <= Limits.bootstrap():get("clockSeconds"),
        "invalid_auth_deadline")
    return setmetatable({
        credentials = credentials,
        members = credentials.members,
        _deadline = deadline,
        _now = now,
        _decided = false,
    }, AuthRequest)
end

--- Accepts one verified data-only identity.
--- @param identity table Verified identity result.
--- @return SyncResult result Decision outcome.
function AuthRequest:accept(identity)
    if self._decided then return Result.failure("auth_decision_complete") end
    if type(identity) ~= "table" or getmetatable(identity) ~= nil then
        return Result.failure("invalid_auth_identity")
    end
    self._identity = {}
    for key, value in next, identity do
        local validKey = type(key) == "string"
            or (type(key) == "number" and key >= 1 and key % 1 == 0)
        if not validKey or type(value) == "function"
            or type(value) == "userdata" or type(value) == "thread" then
            return Result.failure("invalid_auth_identity")
        end
        self._identity[key] = value
    end
    self._decided = true
    self._result = Result.success(self._identity)
    return self._result
end

--- Rejects with a stable reason.
--- @param reason string Stable rejection reason.
--- @return SyncResult result Decision outcome.
function AuthRequest:reject(reason)
    if self._decided then return Result.failure("auth_decision_complete") end
    if type(reason) ~= "string" or not reason:match("^[a-z][a-z0-9_]*$")
        or #reason > 64 then
        return Result.failure("invalid_auth_rejection")
    end
    self._decided = true
    self._result = Result.failure(reason)
    return self._result
end

--- Defers the decision without completing it.
--- @return SyncResult result Deferred outcome.
function AuthRequest:defer()
    if self._decided then return Result.failure("auth_decision_complete") end
    return Result.success(nil)
end

--- Reads whether a terminal decision exists.
--- @param now number Explicit monotonic observation.
--- @return SyncResult? result Terminal result.
--- @return string? reason Pending or expired reason.
function AuthRequest:getResult(now)
    if self._decided then return self._result end
    if type(now) ~= "number" or now >= self._deadline then
        self._decided = true
        self._result = Result.failure("auth_timeout")
        return self._result
    end
    return nil, "auth_pending"
end

return AuthRequest
