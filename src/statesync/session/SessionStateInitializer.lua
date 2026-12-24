--- Defines the optional non-blocking game-owned initial session-state provider.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")

--- @class SyncSessionStateInitializer
--- @field private _required string[] Required initialize operation.
--- @diagnostic disable-next-line: assign-type-mismatch
local SessionStateInitializer = Class.define("SyncSessionStateInitializer")
SessionStateInitializer._required = { "initialize" }

--- Initializes a concrete session-state initializer subclass.
--- @param options table? Optional provider configuration.
--- @return SyncSessionStateInitializer initializer Fresh initializer.
function SessionStateInitializer:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_session_state_initializer_options")
    local owner = setmetatable({}, self)
    Class.assertRole(owner, SessionStateInitializer,
        SessionStateInitializer._required)
    return owner
end

--- Validates a concrete initializer role.
--- @param object any Candidate initializer.
--- @return SyncSessionStateInitializer initializer Validated role.
function SessionStateInitializer.validate(object)
    return Class.assertRole(object, SessionStateInitializer,
        SessionStateInitializer._required)
end

--- Requires a concrete bounded initialization method.
--- @param _self SyncSessionStateInitializer Abstract receiver.
--- @param _request table Bounded initialization request.
--- @return SyncResult result Accept/reject/defer result.
function SessionStateInitializer.initialize(_self, _request)
    return Result.failure("abstract_session_state_initializer")
end

return SessionStateInitializer
