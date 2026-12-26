--- Dispatches typed service and entity operations with isolated handler failures.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")

--- @class SyncDispatcherOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field maximumHandlers integer? Maximum registrations.

--- @class SyncDispatcher
--- @field private _reservation SyncReservation? Owned handler accounting.
--- @field private _handlers table<string, table> Stable handler records.
--- @field private _count integer Registered handler count.
--- @field private _maximum integer Maximum handlers.
--- @field private _closed boolean Whether dispatch is fenced.
--- @field private _disposing boolean Whether disposal is already active.
--- @diagnostic disable-next-line: assign-type-mismatch
local Dispatcher = Class.define("SyncDispatcher")

--- Constructs one bounded dispatcher.
--- @param _self SyncDispatcher Unused receiver.
--- @param options SyncDispatcherOptions Dispatcher capacity.
--- @return SyncDispatcher dispatcher Open dispatcher.
function Dispatcher.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_dispatcher_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumHandlers", "invalid_dispatcher_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_dispatcher_budget")
    local maximum = options.maximumHandlers or 64
    assert(type(maximum) == "number" and maximum >= 1
        and maximum <= Limits.bootstrap():get("schemaMessages") and maximum % 1 == 0,
        "invalid_dispatcher_capacity")
    local owner = setmetatable({ _handlers = {}, _count = 0, _maximum = maximum, _closed = false,
        _disposing = false },
        Dispatcher)
    local admitted = Budget.reserve(options.budget, { items = maximum })
    assert(admitted.ok, "dispatcher_capacity_unavailable")
    owner._reservation = admitted.value
    return owner
end

--- Registers a class-owned handler for an exact operation declaration.
--- @param operation SyncOperation Declared operation.
--- @param owner any Handler owner.
--- @param method string Handler method name.
--- @return boolean registered Whether registration succeeded.
--- @return string? reason Stable registration reason.
function Dispatcher:register(operation, owner, method)
    if self._closed then return false, "dispatcher_closed" end
    if type(operation) ~= "table" or type(owner) ~= "table" or type(method) ~= "string"
        or type(owner[method]) ~= "function" then
        return false, "invalid_dispatch_handler"
    end
    local key = tostring(operation)
    if self._handlers[key] then return false, "duplicate_dispatch_handler" end
    if self._count >= self._maximum then return false, "dispatcher_capacity" end
    self._handlers[key] = { owner = owner, method = method }
    self._count = self._count + 1
    return true
end

--- Dispatches one operation and isolates exceptions.
--- @param operation SyncOperation Declared operation.
--- @param receiver any Operation receiver.
--- @param ... any Positional arguments.
--- @return boolean dispatched Whether the handler completed.
--- @return any result Handler result or stable reason.
function Dispatcher:dispatch(operation, receiver, ...)
    if self._closed then return false, "dispatcher_closed" end
    local record = self._handlers[tostring(operation)]
    if not record then return false, "dispatch_handler_not_found" end
    local called, first, second = pcall(record.owner[record.method], record.owner, receiver, ...)
    if not called then return false, "dispatch_handler_exception" end
    return true, first, second
end

--- Releases handler and accounting resources.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function Dispatcher:dispose()
    if self._disposing then return false, "dispatcher_in_use" end
    self._disposing = true
    self._closed = true
    self._handlers = {}
    if self._reservation then
        local released = pcall(function() assert(self._reservation:release().ok) end)
        if not released then
            self._disposing = false
            return false, "dispatcher_disposal_failed"
        end
        self._reservation = nil
    end
    self._disposing = false
    return true
end

return Dispatcher
