--- Defines the class-owned one-session authentication role.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")

--- @class SyncAuthenticator
--- @field private _required string[] Required authenticate operation.
--- @diagnostic disable-next-line: assign-type-mismatch
local Authenticator = Class.define("SyncAuthenticator")
Authenticator._required = { "authenticate" }

--- Initializes a concrete authenticator subclass.
--- @param options table? Optional provider configuration.
--- @return SyncAuthenticator authenticator Fresh authenticator.
function Authenticator:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_authenticator_options")
    local owner = setmetatable({}, self)
    Class.assertRole(owner, Authenticator, Authenticator._required)
    return owner
end

--- Validates a concrete authenticator role.
--- @param object any Candidate authenticator.
--- @return SyncAuthenticator authenticator Validated role.
function Authenticator.validate(object)
    return Class.assertRole(object, Authenticator, Authenticator._required)
end

--- Requires a concrete admission method.
--- @param _self SyncAuthenticator Abstract receiver.
--- @param _request table Bounded authentication request.
--- @return SyncResult result Admission or rejection.
function Authenticator.authenticate(_self, _request)
    return Result.failure("abstract_authenticator")
end

--- Creates a bounded accept-all authenticator for standalone development.
--- @param _self SyncAuthenticator Class receiver.
--- @param options table? Optional identity mapping.
--- @return SyncAuthenticator authenticator Concrete default.
function Authenticator.acceptAll(_self, options)
    assert(options == nil or (type(options) == "table" and getmetatable(options) == nil),
        "invalid_accept_all_options")
    local AuthenticatorInstance = Class.define("SyncAcceptAllAuthenticator", Authenticator)
    --- Accepts a development identity.
    --- @param _instance SyncAuthenticator Unused receiver.
    --- @param request SyncAuthRequest Authentication request.
    --- @return SyncResult result Admission decision.
    function AuthenticatorInstance.authenticate(_instance, request)
        local credentials = request.credentials or {}
        local identity = { name = credentials.name or "guest",
            identityKey = credentials.identityKey or tostring(request) }
        return request:accept(identity)
    end
    return AuthenticatorInstance:new()
end

return Authenticator
