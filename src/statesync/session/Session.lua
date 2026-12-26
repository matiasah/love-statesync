--- Represents one bounded server/client session relationship.

local Class = require("statesync.core.Class")
local SessionState = require("statesync.session.SessionState")
local Reconnect = require("statesync.session.Reconnect")

--- @class SyncSessionOptions
--- @field id integer Session identifier.
--- @field peer SyncPeer? Server peer handle.
--- @field world SyncWorld|SyncReplicaWorld|nil Active authority world or local mirror.
--- @field state table? Optional session-state declaration.

--- @class SyncSession
--- @field readonly id integer Session identifier.
--- @field peer SyncPeer? Server peer handle.
--- @field world SyncWorld|SyncReplicaWorld|nil Active authority world or local mirror.
--- @field private _open boolean Whether the session is open.
--- @field private _reconnect SyncReconnect? Resume owner.
--- @field private _attachmentIdentity table Identity of the current local attachment epoch.
--- @field readonly state SyncSessionState? Optional authority session-state record.
--- @diagnostic disable-next-line: assign-type-mismatch
local Session = Class.define("SyncSession")

--- Constructs a bounded session handle.
--- @param _self SyncSession Unused receiver.
--- @param options SyncSessionOptions Session identity and scope.
--- @return SyncSession session Open session.
function Session.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_session_options")
    for key in next, options do
        assert(key == "id" or key == "peer" or key == "world" or key == "state",
            "invalid_session_option")
    end
    assert(type(options.id) == "number" and options.id >= 1 and options.id % 1 == 0,
        "invalid_session_id")
    local state
    if options.state ~= nil then
        assert(type(options.state) == "table", "invalid_session_state")
        state = SessionState:new(options.state)
    end
    return setmetatable({ id = options.id, peer = options.peer,
        world = options.world, state = state, _open = true, _attachmentIdentity = {} }, Session)
end

--- Reports whether the session remains open.
--- @return boolean open Open state.
function Session:isOpen()
    return self._open
end

--- Closes this session and detaches its peer.
--- @return nil
function Session:close()
    if self._open then self._attachmentIdentity = {} end
    self._open = false
    if self.state then self.state:close() end
    if self._reconnect then self._reconnect:dispose() end
    if self.peer then self.peer:_detach() end
end

--- Enables bounded resume identity for a server/client relationship.
--- @param credential string Resume credential.
--- @param now number Explicit monotonic observation.
--- @param grace number Resume grace seconds.
--- @return boolean enabled Whether resume ownership was installed.
--- @return string? reason Stable validation refusal.
function Session:enableReconnect(credential, now, grace)
    if not self._open then return false, "session_closed" end
    local called, reconnect = pcall(Reconnect.new, Reconnect, credential, now, grace)
    if not called then return false, reconnect end
    self._reconnect = reconnect
    return true
end

--- Detaches this session from its connection.
--- @param now number Explicit monotonic observation.
--- @return boolean detached Whether grace began.
--- @return string? reason Stable refusal.
function Session:detach(now)
    if not self._reconnect then return false, "resume_disabled" end
    local detached, reason = self._reconnect:detach(now)
    if detached then self._attachmentIdentity = {} end
    return detached, reason
end

--- Resumes this session with an exact credential.
--- @param credential string Resume credential.
--- @param now number Explicit monotonic observation.
--- @return boolean resumed Whether the session was restored.
--- @return string? reason Stable refusal.
function Session:resume(credential, now)
    if not self._reconnect then return false, "resume_disabled" end
    local resumed, reason = self._reconnect:resume(credential, now)
    if resumed then self._open, self._attachmentIdentity = true, {} end
    return resumed, reason
end

return Session
