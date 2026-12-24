--- Provides the bundled empty basic STI world-root class.

local Class = require("statesync.core.Class")
local StiWorldEntity = require("statesync.world.StiWorldEntity")

--- @class SyncBasicStiWorldEntity:SyncStiWorldEntity
--- @field readonly name string Basic root semantic name.
--- @diagnostic disable-next-line: assign-type-mismatch
local BasicStiWorldEntity = Class.define("SyncBasicStiWorldEntity", StiWorldEntity)

--- Constructs the basic root declaration.
--- @param _self SyncBasicStiWorldEntity Class receiver.
--- @return SyncBasicStiWorldEntity root Basic root declaration.
function BasicStiWorldEntity:new(_self)
    assert(self == BasicStiWorldEntity, "invalid_basic_sti_world_entity_class")
    return setmetatable({ name = "BasicStiWorldEntity" }, BasicStiWorldEntity)
end

--- Returns no root-contributed systems.
--- @param _self SyncBasicStiWorldEntity Unused receiver.
--- @param _context table Provisioning context.
--- @return table<integer, table> Empty list.
function BasicStiWorldEntity.createSystems(_self, _context)
    return {}
end

return BasicStiWorldEntity
