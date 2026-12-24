--- Represents one generation-fenced scheduler registration handle.

local Class = require("statesync.core.Class")

--- @class SyncSystemRegistration
--- @field readonly owner table Scheduler owner.
--- @field readonly generation integer Registration generation.
--- @field readonly system table Registered system instance.
--- @field private _closed boolean Whether this handle is revoked.
--- @diagnostic disable-next-line: assign-type-mismatch
local SystemRegistration = Class.define("SyncSystemRegistration")

--- Creates a bounded registration handle.
--- @param _self SyncSystemRegistration Unused receiver.
--- @param owner table Scheduler owner.
--- @param generation integer Registration generation.
--- @param system table Registered system.
--- @return SyncSystemRegistration handle Generation-fenced handle.
function SystemRegistration.new(_self, owner, generation, system)
    assert(type(owner) == "table" and type(generation) == "number"
        and type(system) == "table", "invalid_system_registration")
    return setmetatable({
        owner = owner,
        generation = generation,
        system = system,
        _closed = false,
    }, SystemRegistration)
end

--- Reports whether this exact registration remains live.
--- @return boolean live Live registration state.
function SystemRegistration:isLive()
    return not self._closed
end

--- Revokes this handle only.
--- @return nil
function SystemRegistration:_close()
    self._closed = true
end

return SystemRegistration
