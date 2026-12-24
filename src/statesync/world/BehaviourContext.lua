--- Provides neutral activation eligibility and injected service access for behaviours.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")

--- @class SyncBehaviourContextOptions
--- @field entity SyncEntity Entity activation owner.
--- @field world SyncWorld World activation owner.
--- @field name string Attachment name.
--- @field role "authority"|"presentation" Execution role.
--- @field cause string Activation cause.
--- @field services table<string, table>? Borrowed service map.
--- @field session table? Optional local session.
--- @field logger table? Scoped logger handle.

--- @class SyncBehaviourContext
--- @field readonly entity SyncEntity Entity activation owner.
--- @field readonly world SyncWorld World activation owner.
--- @field readonly name string Attachment name.
--- @field readonly role "authority"|"presentation" Execution role.
--- @field readonly cause string Activation cause.
--- @field readonly logger table? Scoped logger handle.
--- @field private _services table<string, table> Borrowed service map.
--- @field private _session table? Optional local session.
--- @field private _active boolean Activation eligibility.
--- @field private _reason string? Invalidation reason.
--- @diagnostic disable-next-line: assign-type-mismatch
local BehaviourContext = Class.define("SyncBehaviourContext")

--- Constructs a neutral activation context.
--- @param _self SyncBehaviourContext Unused receiver.
--- @param options SyncBehaviourContextOptions Context identity and services.
--- @return SyncBehaviourContext context Open activation context.
function BehaviourContext.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_behaviour_context_options")
    for key in next, options do
        assert(key == "entity" or key == "world" or key == "name" or key == "role"
            or key == "cause" or key == "services" or key == "session" or key == "logger",
            "invalid_behaviour_context_option")
    end
    assert(type(options.name) == "string" and type(options.role) == "string",
        "invalid_behaviour_context")
    return setmetatable({
        entity = options.entity,
        world = options.world,
        name = options.name,
        role = options.role,
        cause = options.cause or "spawn",
        logger = options.logger,
        _services = options.services or {},
        _session = options.session,
        _active = true,
    }, BehaviourContext)
end

--- Reports activation eligibility.
--- @return boolean active Active state.
function BehaviourContext:isActive()
    return self._active and self.entity:isAlive()
end

--- Returns explicit activation eligibility as a Result.
--- @return SyncResult result Eligibility result.
function BehaviourContext:checkActive()
    if not self:isActive() then return Result.failure("behaviour_inactive") end
    return Result.success(true)
end

--- Reads one explicitly injected service.
--- @param name string Service name.
--- @return table? service Borrowed service.
--- @return string? reason Stable unavailable reason.
function BehaviourContext:getService(name)
    if type(name) ~= "string" or type(self._services[name]) ~= "table" then
        return nil, "service_unavailable"
    end
    return self._services[name]
end

--- Invalidates this exact activation.
--- @param reason string Stable reason.
--- @return nil
function BehaviourContext:_invalidate(reason)
    self._active = false
    self._reason = reason
end

return BehaviourContext
