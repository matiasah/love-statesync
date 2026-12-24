--- Represents one revision-fenced server-issued entity control grant.

local Class = require("statesync.core.Class")

--- @class SyncControlGrant
--- @field readonly peer SyncPeer Controlled session peer.
--- @field readonly entity SyncEntity Controlled entity.
--- @field readonly revision integer Never-reused grant revision.
--- @field readonly operations table<string, boolean> Permitted operation names.
--- @field readonly attributes table<string, boolean> Permitted predicted attributes.
--- @field private _active boolean Whether the grant is live.
--- @diagnostic disable-next-line: assign-type-mismatch
local ControlGrant = Class.define("SyncControlGrant")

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
    return setmetatable({
        peer = peer,
        entity = entity,
        revision = revision,
        operations = operations,
        attributes = attributes,
        _active = true,
    }, ControlGrant)
end

--- Reports whether this grant remains live.
--- @return boolean active Live state.
function ControlGrant:isActive()
    return self._active and self.peer:isConnected() and self.entity:isAlive()
end

--- Revokes this exact grant.
--- @return nil
function ControlGrant:_revoke()
    self._active = false
end

--- Checks one operation name.
--- @param name string Operation name.
--- @return boolean allowed Whether the operation is permitted.
function ControlGrant:allowsOperation(name)
    return self:isActive() and self.operations[name] == true
end

--- Checks one predicted attribute name.
--- @param name string Attribute name.
--- @return boolean allowed Whether the attribute is permitted.
function ControlGrant:allowsAttribute(name)
    return self:isActive() and self.attributes[name] == true
end

return ControlGrant
