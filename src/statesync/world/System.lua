--- Defines a class-owned bounded world system role.

local Class = require("statesync.core.Class")

--- @class SyncWorldSystem
--- @field private _required string[] Required system update operation.
--- @diagnostic disable-next-line: assign-type-mismatch
local System = Class.define("SyncWorldSystem")
System._required = { "update" }

--- Validates a concrete system role without invoking it.
--- @param object any Candidate system.
--- @return SyncWorldSystem system Validated system role.
function System.validate(object)
    return Class.assertRole(object, System, System._required)
end

--- Requires a concrete system update implementation.
--- @param _self SyncWorldSystem Abstract receiver.
--- @param _world SyncWorld Current authoritative world.
--- @param _dt number Explicit tick delta.
--- @return nil
function System.update(_self, _world, _dt)
    error("abstract_world_system_update", 2)
end

return System
