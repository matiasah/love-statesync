--- Defines a class-owned typed-event listener role.

local Class = require("statesync.core.Class")

--- @class SyncEventListener
--- @field private _required string[] Required event callback.
--- @diagnostic disable-next-line: assign-type-mismatch
local EventListener = Class.define("SyncEventListener")
EventListener._required = { "onEvent" }

--- Initializes a concrete event listener instance.
--- @param options table? Optional listener options.
--- @return SyncEventListener listener Fresh listener instance.
function EventListener:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_event_listener_options")
    local owner = setmetatable({}, self)
    Class.assertRole(owner, EventListener, EventListener._required)
    return owner
end

--- Validates a concrete listener instance.
--- @param object any Candidate listener.
--- @return SyncEventListener listener Validated listener.
function EventListener.validate(object)
    return Class.assertRole(object, EventListener, EventListener._required)
end

--- Requires a concrete event callback.
--- @param _self SyncEventListener Abstract receiver.
--- @param _occurrence table Immutable occurrence.
--- @return nil
function EventListener.onEvent(_self, _occurrence)
    error("abstract_event_listener", 2)
end

return EventListener
