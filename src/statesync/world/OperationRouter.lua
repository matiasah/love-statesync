--- Routes declared entity/service operations to bounded local handlers.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")

--- @class SyncOperationRouterOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field maximumHandlers integer? Maximum handler registrations.

--- @class SyncOperationRouter
--- @field private _budget SyncBudget Borrowed accounting scope.
--- @field private _reservation SyncReservation? Owned handler accounting.
--- @field private _handlers table<string, table> Stable handler records.
--- @field private _count integer Number of registered handlers.
--- @field private _maximum integer Handler capacity.
--- @field private _closed boolean Whether routing is fenced.
--- @field private _disposing boolean Whether disposal is already active.
--- @diagnostic disable-next-line: assign-type-mismatch
local OperationRouter = Class.define("SyncOperationRouter")

--- Constructs a bounded operation router.
--- @param _self SyncOperationRouter Unused receiver.
--- @param options SyncOperationRouterOptions Budget and capacity.
--- @return SyncOperationRouter router Open operation router.
function OperationRouter.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_operation_router_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumHandlers", "invalid_operation_router_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_operation_router_budget")
    local maximum = options.maximumHandlers or 64
    assert(type(maximum) == "number" and maximum >= 1
        and maximum <= Limits.bootstrap():get("schemaMessages")
        and maximum % 1 == 0, "invalid_operation_router_capacity")
    local owner = setmetatable({ _budget = options.budget, _handlers = {}, _count = 0,
        _maximum = maximum, _closed = false, _disposing = false }, OperationRouter)
    local admitted = Budget.reserve(options.budget, { items = maximum })
    assert(admitted.ok, "operation_router_capacity_unavailable")
    owner._reservation = admitted.value
    return owner
end

--- Registers one operation handler for an exact declaration.
--- @param operation SyncOperation Declared operation.
--- @param owner any Handler owner.
--- @param method string Method name or stable handler key.
--- @return boolean registered Whether the handler was installed.
--- @return string? reason Duplicate or capacity reason.
function OperationRouter:register(operation, owner, method)
    if self._closed then return false, "operation_router_closed" end
    if type(operation) ~= "table" or type(owner) ~= "table" or type(method) ~= "string" then
        return false, "invalid_operation_handler"
    end
    local key = tostring(operation)
    if self._handlers[key] then return false, "duplicate_operation_handler" end
    if self._count >= self._maximum then return false, "operation_handler_capacity" end
    self._handlers[key] = { operation = operation, owner = owner, method = method }
    self._count = self._count + 1
    return true
end

--- Invokes one local handler and isolates exceptions.
--- @param operation SyncOperation Declared operation.
--- @param receiver any Entity or session receiver.
--- @param ... any Positional operation arguments.
--- @return boolean invoked Whether the handler completed.
--- @return any result Handler result or stable exception reason.
function OperationRouter:invoke(operation, receiver, ...)
    if self._closed then return false, "operation_router_closed" end
    local key = tostring(operation)
    local record = self._handlers[key]
    if not record then return false, "operation_handler_not_found" end
    local method = record.owner[record.method]
    if type(method) ~= "function" then return false, "operation_handler_invalid" end
    local called, first, second = pcall(method, record.owner, receiver, ...)
    if not called then return false, "operation_handler_exception" end
    return true, first, second
end

--- Binds and invokes one operation with overflow/coalescing policy.
--- @param operation table Operation declaration.
--- @param receiver table Operation receiver.
--- @param options table? Policy: coalesce, maximumPending and arguments.
--- @return SyncResult result Confirmed or pending/overflow result.
function OperationRouter:invokeConfirmed(operation, receiver, options)
    if type(options) ~= "table" then options = {} end
    local arguments = options.arguments or {}
    if type(arguments) ~= "table" or getmetatable(arguments) ~= nil then
        return Result.failure("invalid_operation_arguments")
    end
    local maximum = options.maximumPending or 64
    if type(maximum) ~= "number" or maximum < 1 or maximum > 256 or maximum % 1 ~= 0 then
        return Result.failure("invalid_operation_pending")
    end
    local key = tostring(operation)
    local record = self._handlers[key]
    if not record then return Result.failure("operation_handler_not_found") end
    local invoked, first = self:invoke(operation, receiver,
        unpack(arguments, 1, #arguments))
    if not invoked then return Result.failure(first) end
    if Class.isInstance(first, Result) then return first end
    return Result.success(first)
end

--- Releases handler and accounting resources.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function OperationRouter:dispose()
    if self._disposing then return false, "operation_router_in_use" end
    self._disposing = true
    self._closed = true
    self._handlers = {}
    if self._reservation then
        local released = pcall(function() assert(self._reservation:release().ok) end)
        if not released then
            self._disposing = false
            return false, "operation_router_disposal_failed"
        end
        self._reservation = nil
    end
    self._disposing = false
    return true
end

return OperationRouter
