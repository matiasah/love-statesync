--- Defines class-owned event listeners with dedicated diagnostics and explicit lifetime.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncEventListener
--- @field protected logger SyncLogger Dedicated listener diagnostic handle.
--- @field protected _disposed boolean Whether future invocations are unavailable.
--- @field private _required string[] Required class-owned event operation.
local EventListener = Class.define("SyncEventListener")
EventListener._required = { "onEvent" }

--- Initializes a concrete listener without registering or invoking it.
--- @param options table? Optional parent logger; defaults to a dedicated no-output handle.
--- @return SyncEventListener listener Open listener owning only its diagnostic handle.
function EventListener:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_listener_options")
    for key in next, options do assert(key == "logger", "invalid_listener_option") end
    local listener = setmetatable({ _disposed = false }, self)
    Class.assertRole(listener, EventListener, EventListener._required)
    listener.logger = LoggerFactory.derive(options.logger, self.__type)
    return listener
end

--- Validates an open borrowed listener without invoking its methods.
--- @param object any Candidate class-based listener.
--- @return SyncEventListener listener Validated original instance.
function EventListener.validate(object)
    Class.assertRole(object, EventListener, EventListener._required)
    assert(rawget(object, "_disposed") == false, "listener_closed")
    Logger.validate(rawget(object, "logger"))
    return object
end

--- Requires a concrete operation whose positional arguments are defined by the publisher.
--- @param _self SyncEventListener Abstract receiver, ignored.
--- @param ... any Event-specific arguments, ignored by the role.
--- @return nil
function EventListener.onEvent(_self)
    error("abstract_event_listener", 2)
end

--- Revokes future invocations without disposing borrowed emitters or registrations.
--- @return nil
function EventListener:dispose()
    if self._disposed then return end
    self.logger:dispose()
    self._disposed = true
end

return EventListener
