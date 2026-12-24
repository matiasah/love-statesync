--- Defines the generic extensible STI world-root entity declaration contract.

local Class = require("statesync.core.Class")

--- @class SyncStiWorldEntity
--- @field readonly name string Generic root semantic name.
--- @diagnostic disable-next-line: assign-type-mismatch
local StiWorldEntity = Class.define("SyncStiWorldEntity")

--- Constructs the generic extensible STI root declaration value.
--- @param name string? Semantic root name.
--- @return SyncStiWorldEntity root Generic root declaration.
function StiWorldEntity:new(name)
    assert(name == nil or (type(name) == "string" and #name > 0),
        "invalid_sti_world_entity_name")
    return setmetatable({ name = name or "StiWorldEntity" }, StiWorldEntity)
end

--- Returns an empty default world-system contribution list.
--- @param _context table Provisioning context.
--- @return table<integer, table> Empty ordered contribution list.
function StiWorldEntity:createSystems(_context)
    return {}
end

return StiWorldEntity
