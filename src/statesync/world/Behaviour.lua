--- Defines the class-owned entity behaviour role and neutral activation contract.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")

--- @class SyncBehaviour
--- @field protected context SyncBehaviourContext? Current activation context.
--- @field protected config table Immutable attachment configuration.
--- @field protected logger table? Dedicated scoped diagnostic handle.
--- @field private _active boolean Whether this instance is active.
--- @field private _required string[] Required behaviour instance operation.
--- @diagnostic disable-next-line: assign-type-mismatch
local Behaviour = Class.define("SyncBehaviour")
Behaviour.requiredComponents = {}
Behaviour.version = "1"
Behaviour._required = {}

--- Initializes a fresh behaviour instance without I/O or activation.
--- @param options table Context and immutable configuration.
--- @return SyncBehaviour behaviour Fresh instance.
function Behaviour:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_behaviour_options")
    for key in next, options do
        assert(key == "context" or key == "config" or key == "logger",
            "invalid_behaviour_option")
    end
    local owner = setmetatable({
        context = options.context,
        config = options.config or {},
        logger = options.logger,
        _active = false,
    }, self)
    return owner
end

--- Validates a concrete behaviour class role.
--- @param object any Candidate behaviour instance or class.
--- @param role "authority"|"presentation" Execution role.
--- @return boolean valid Whether the instance matches the behaviour contract.
function Behaviour.validate(object, role)
    if type(role) ~= "string" or (role ~= "authority" and role ~= "presentation") then
        return false
    end
    return Class.isInstance(object, Behaviour)
end

--- Activates this fresh instance after binding.
--- @param context SyncBehaviourContext Activation context.
--- @return SyncResult result Activation result.
function Behaviour:onActivate(context)
    self.context = context
    self._active = true
    return Result.success(true)
end

--- Deactivates this instance with a stable reason.
--- @param reason string Stable deactivation reason.
--- @return SyncResult result Deactivation result.
function Behaviour:onDeactivate(reason)
    self._active = false
    return Result.success(reason)
end

--- Unbinds local resources.
--- @param _self SyncBehaviour Unused receiver.
--- @param reason string Stable unbind reason.
--- @return SyncResult result Unbind result.
function Behaviour.onUnbind(_self, reason)
    return Result.success(reason)
end

--- Reports whether this activation remains eligible.
--- @return boolean active Active state.
function Behaviour:isActive()
    return self._active
end

return Behaviour
