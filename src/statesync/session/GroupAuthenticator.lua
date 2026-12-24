--- Defines the class-owned opt-in fixed multi-session authentication role.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")

--- @class SyncGroupAuthenticator
--- @field private _required string[] Required authentication operation.
--- @diagnostic disable-next-line: assign-type-mismatch
local GroupAuthenticator = Class.define("SyncGroupAuthenticator")
GroupAuthenticator._required = { "authenticate" }

--- Initializes a concrete group authenticator subclass.
--- @param options table? Optional provider configuration.
--- @return SyncGroupAuthenticator authenticator Fresh group authenticator.
function GroupAuthenticator:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_group_authenticator_options")
    local owner = setmetatable({}, self)
    Class.assertRole(owner, GroupAuthenticator, GroupAuthenticator._required)
    return owner
end

--- Validates a group authenticator role.
--- @param object any Candidate authenticator.
--- @return SyncGroupAuthenticator authenticator Validated role.
function GroupAuthenticator.validate(object)
    return Class.assertRole(object, GroupAuthenticator, GroupAuthenticator._required)
end

--- Requires a concrete atomic group admission method.
--- @param _self SyncGroupAuthenticator Abstract receiver.
--- @param request table Bounded group request.
--- @return SyncResult result Admission or rejection.
function GroupAuthenticator.authenticate(_self, request)
    local members = request.members
    if type(members) ~= "table" then return Result.failure("invalid_group_request") end
    return request:accept(members)
end

--- Requires or bridges the explicit whole-group decision.
--- @param _self SyncGroupAuthenticator Abstract receiver.
--- @param _request table Bounded group request.
--- @return SyncResult result Admission or rejection.
function GroupAuthenticator.authenticateGroup(_self, _request)
    return Result.failure("abstract_group_authenticator")
end

return GroupAuthenticator
