--- Defines the game-owned validation boundary for client-calculated attribute proposals.

local Class = require("statesync.core.Class")

--- @class SyncClientWritePolicy
local ClientWritePolicy = Class.define("SyncClientWritePolicy")

--- Validates a concrete class-owned proposal policy.
--- @param policy SyncClientWritePolicy Candidate game policy.
--- @return SyncClientWritePolicy policy Validated policy.
function ClientWritePolicy.validate(policy)
    return Class.assertRole(policy, ClientWritePolicy, { "accept" })
end

--- Checks a complete typed proposal before authoritative mutation.
--- @param _self SyncClientWritePolicy Policy receiver.
--- @param _entity SyncEntity Current authoritative entity.
--- @param _values table<string, any> Proposed values for the allowlisted attributes.
--- @param _elapsed number Time since this peer's previous accepted proposal.
--- @return boolean accepted Whether the complete proposal is allowed.
--- @return string? reason Stable game refusal.
function ClientWritePolicy.accept(_self, _entity, _values, _elapsed)
    return false, "client_write_denied"
end

return ClientWritePolicy
