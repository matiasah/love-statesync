--- Defines a bounded schema-owned service and its direct operation declarations.

local Class = require("statesync.core.Class")
local Component = require("statesync.schema.Component")
local Operation = require("statesync.schema.Operation")

--- @class SyncService
--- @field private _schema SyncSchema Owning declaration registry.
--- @field private _reservation SyncReservation? Owned service admission.
--- @field private _name string? Semantic name until owner retirement.
--- @field private _kind "service" Distinguishes service operation rules.
--- @field private _operations table<integer, SyncOperation>? Direct operation declarations.
--- @field private _operationCount integer Number of direct operations.
--- @diagnostic disable-next-line: assign-type-mismatch
local Service = Class.define("SyncService")

--- Creates a service declaration before initializing its admitted operation index.
--- @param schema SyncSchema Owning registry.
--- @param name string Validated semantic name.
--- @return SyncService service Uninitialized declaration.
function Service._create(schema, name)
    return setmetatable({ _schema = schema, _name = name, _kind = "service", _operationCount = 0 }, Service)
end

--- Initializes the admitted operation index.
--- @return nil
function Service:_initialize()
    self._operations = {}
end

--- Declares a unique operation owned by this service.
--- @param name string Nonempty bounded UTF-8 operation name.
--- @return SyncOperation operation New service-local declaration.
function Service:operation(name)
    return Operation._declare(self, name)
end

--- Reads the exact semantic name while the owner remains live.
--- @return string? name Declared service name, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function Service:getName()
    if self._schema._closed then return nil, "schema_closed" end
    return self._name
end

--- Reads the number of directly declared operations.
--- @return integer? count Direct operations, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function Service:getOperationCount()
    return Component.getOperationCount(self)
end

--- Reads a direct operation by declaration position.
--- @param index any One-based direct operation position.
--- @return SyncOperation? operation Declared operation, absent on failure.
--- @return string? reason Closed or invalid position.
function Service:getOperation(index)
    return Component.getOperation(self, index)
end

--- Retires all direct operations and the service admission after schema fencing.
--- @return nil
function Service:_retire()
    if self._operations then
        for index = 1, self._operationCount do self._operations[index]:_retire() end
        self._operations = nil
    end
    self._name = nil
    if self._reservation then
        assert(self._reservation:release().ok, "service_reservation_release_failed")
        self._reservation = nil
    end
end

return Service
