--- Represents one revision-fenced server-issued entity control grant.

local Class = require("statesync.core.Class")

--- @class SyncControlGrant
--- @field readonly peer SyncPeer Controlled session peer.
--- @field readonly entity SyncEntity Controlled entity.
--- @field readonly revision integer Never-reused grant revision.
--- @field readonly operations table<string, boolean> Independent snapshot of permitted operation names.
--- @field readonly attributes table<string, boolean> Independent snapshot of permitted predicted attributes.
--- @class SyncControlGrantState
--- @field peer SyncPeer Controlled session peer.
--- @field entity SyncEntity Controlled entity.
--- @field revision integer Never-reused grant revision.
--- @field operations table<string, boolean> Private permitted operation names.
--- @field attributes table<string, boolean> Private permitted predicted attributes.
--- @field active boolean Whether the grant is live.
--- @diagnostic disable-next-line: assign-type-mismatch
local ControlGrant = Class.define("SyncControlGrant")
local states = setmetatable({}, { __mode = "k" })

--- Reads immutable identity or a detached permission snapshot.
--- @param grant SyncControlGrant Exact grant.
--- @param key string Requested member.
--- @return any value Public value or class method.
function ControlGrant._read(grant, key)
    local state = states[grant]
    if key == "operations" or key == "attributes" then
        local copied = {}
        for name, value in next, state[key] do copied[name] = value end
        return copied
    end
    if key == "peer" or key == "entity" or key == "revision" then return state[key] end
    return ControlGrant[key]
end

--- Rejects changes to the public grant handle.
--- @param _self SyncControlGrant Attempted target.
--- @param _key any Attempted member.
--- @param _value any Attempted value.
--- @return nil
function ControlGrant._reject(_self, _key, _value)
    error("control_grant_read_only", 2)
end

local grantMetatable = {
    __index = ControlGrant._read, __newindex = ControlGrant._reject, __metatable = ControlGrant,
}

--- Constructs a live exclusive or shared control grant.
--- @param _self SyncControlGrant Unused receiver.
--- @param peer SyncPeer Controlled peer.
--- @param entity SyncEntity Controlled entity.
--- @param revision integer Fresh grant revision.
--- @param operations table<string, boolean> Permitted operation names.
--- @param attributes table<string, boolean> Permitted predicted attributes.
--- @return SyncControlGrant grant Live grant.
function ControlGrant.new(_self, peer, entity, revision, operations, attributes)
    assert(type(peer) == "table" and type(entity) == "table"
        and type(revision) == "number" and type(operations) == "table"
        and type(attributes) == "table", "invalid_control_grant")
    local grant = setmetatable({}, grantMetatable)
    local operationCopy, attributeCopy = {}, {}
    for name, allowed in next, operations do operationCopy[name] = allowed end
    for name, allowed in next, attributes do attributeCopy[name] = allowed end
    states[grant] = {
        peer = peer,
        entity = entity,
        revision = revision,
        operations = operationCopy,
        attributes = attributeCopy,
        active = true,
    }
    return grant
end

--- Reports whether this grant remains live.
--- @return boolean active Live state.
function ControlGrant:isActive()
    local state = states[self]
    return state.active and state.peer:isConnected() and state.entity:isAlive()
end

--- Revokes this exact grant.
--- @return nil
function ControlGrant:_revoke()
    states[self].active = false
end

--- Checks one operation name.
--- @param name string Operation name.
--- @return boolean allowed Whether the operation is permitted.
function ControlGrant:allowsOperation(name)
    return self:isActive() and states[self].operations[name] == true
end

--- Checks one predicted attribute name.
--- @param name string Attribute name.
--- @return boolean allowed Whether the attribute is permitted.
function ControlGrant:allowsAttribute(name)
    return self:isActive() and states[self].attributes[name] == true
end

return ControlGrant
