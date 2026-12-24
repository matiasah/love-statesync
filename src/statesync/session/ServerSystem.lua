--- Defines a class-owned server-wide system role scheduled around world ticks.

local Class = require("statesync.core.Class")

--- @class SyncServerSystem
--- @field private _required string[] Required server-system update operation.
--- @diagnostic disable-next-line: assign-type-mismatch
local ServerSystem = Class.define("SyncServerSystem")
ServerSystem._required = { "update" }

--- Validates a concrete server-system role.
--- @param object any Candidate server-system instance.
--- @return SyncServerSystem system Validated server-system role.
function ServerSystem.validate(object)
    return Class.assertRole(object, ServerSystem, ServerSystem._required)
end

--- Requires a concrete server-system update implementation.
--- @param _self SyncServerSystem Abstract receiver.
--- @param _server SyncServer Current server composition root.
--- @param _dt number Explicit fixed tick delta.
--- @return nil
function ServerSystem.update(_self, _server, _dt)
    error("abstract_server_system_update", 2)
end

return ServerSystem
