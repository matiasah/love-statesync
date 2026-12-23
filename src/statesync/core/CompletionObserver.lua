--- Defines class-owned deferred completion observers with explicit local lifetime.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncCompletionObserver
--- @field protected logger SyncLogger Dedicated observer diagnostic handle.
--- @field protected _disposed boolean Whether future invocations are unavailable.
--- @field private _required string[] Required class-owned notification operation.
local CompletionObserver = Class.define("SyncCompletionObserver")
CompletionObserver._required = { "onComplete" }

--- Initializes a concrete subclass without registering or invoking it.
--- @param options table? Optional parent logger; defaults to a dedicated no-output handle.
--- @return SyncCompletionObserver observer Dedicated open observer.
function CompletionObserver:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_observer_options")
    for key in next, options do assert(key == "logger", "invalid_observer_option") end
    local observer = setmetatable({ _disposed = false }, self)
    Class.assertRole(observer, CompletionObserver, CompletionObserver._required)
    observer.logger = LoggerFactory.derive(options.logger, self.__type)
    return observer
end

--- Validates an open borrowed observer without calling its methods.
--- @param object any Candidate class-based observer.
--- @return SyncCompletionObserver observer Validated open observer.
function CompletionObserver.validate(object)
    Class.assertRole(object, CompletionObserver, CompletionObserver._required)
    assert(rawget(object, "_disposed") == false, "observer_closed")
    Logger.validate(rawget(object, "logger"))
    return object
end

--- Requires owner-update delivery rather than constructor or registration callbacks.
--- @param _self SyncCompletionObserver Abstract receiver, ignored.
--- @param _handle SyncHandle Completed operation, ignored by the role.
--- @param _result SyncResult Terminal outcome, ignored by the role.
--- @return nil
function CompletionObserver.onComplete(_self, _handle, _result)
    error("abstract_completion_observer", 2)
end

--- Revokes future invocations without disposing borrowed queues or handles.
--- @return nil
function CompletionObserver:dispose()
    if self._disposed then return end
    self.logger:dispose()
    self._disposed = true
end

return CompletionObserver
