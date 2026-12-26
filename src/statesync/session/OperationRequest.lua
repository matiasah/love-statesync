--- Admits and confirms bounded service/entity operation requests.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local OperationReceipt = require("statesync.session.OperationReceipt")

--- @class SyncOperationRequestOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field maximumRequests integer? Maximum pending requests and retained receipts; defaults to 256.
--- @field coalesce boolean? Whether identical keys coalesce.

--- @class SyncOperationRequest
--- @field private _reservation SyncReservation? Owned request accounting.
--- @field private _maximum integer Maximum pending requests and retained receipts.
--- @field private _count integer Number of pending requests and retained receipts.
--- @field private _coalesce boolean Whether coalescing is enabled.
--- @field private _nextId integer Never-reused request identity.
--- @field private _pending table<integer, table> Pending requests.
--- @field private _retained table<integer, SyncOperationReceipt> Final outcome retention.
--- @field private _closed boolean Whether admission is fenced.
--- @field private _disposing boolean Whether disposal is already active.
--- @diagnostic disable-next-line: assign-type-mismatch
local OperationRequest = Class.define("SyncOperationRequest")

--- Constructs bounded operation request retention.
--- @param _self SyncOperationRequest Unused receiver.
--- @param options SyncOperationRequestOptions Capacity and policy.
--- @return SyncOperationRequest requests Open request owner.
function OperationRequest.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_operation_request_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumRequests" or key == "coalesce",
            "invalid_operation_request_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_operation_request_budget")
    local maximum = options.maximumRequests or 256
    assert(type(maximum) == "number" and maximum >= 1
        and maximum <= Limits.bootstrap():get("packetSendWindow")
        and maximum % 1 == 0, "invalid_operation_request_capacity")
    local owner = setmetatable({
        _maximum = maximum,
        _count = 0,
        _coalesce = options.coalesce == true,
        _nextId = 1,
        _pending = {},
        _retained = {},
        _closed = false,
        _disposing = false,
    }, OperationRequest)
    local admitted = Budget.reserve(options.budget, { items = maximum })
    assert(admitted.ok, "operation_request_capacity_unavailable")
    owner._reservation = admitted.value
    return owner
end

--- Admits one operation request.
--- @param operation table Operation declaration.
--- @param receiver table Operation receiver.
--- @param arguments table<integer, any> Dense argument snapshot.
--- @return SyncResult result Admission result carrying request id.
function OperationRequest:submit(operation, receiver, arguments)
    if self._closed then return Result.failure("operation_request_closed") end
    if type(operation) ~= "table" or type(receiver) ~= "table"
        or type(arguments) ~= "table" or getmetatable(arguments) ~= nil then
        return Result.failure("invalid_operation_request")
    end
    if self._coalesce then
        for id, pending in next, self._pending do
            if pending.operation == operation and pending.receiver == receiver
                and #pending.arguments == #arguments then
                local same = true
                for index = 1, #arguments do
                    if pending.arguments[index] ~= arguments[index] then same = false; break end
                end
                if same then return Result.success(id) end
            end
        end
        if self._count >= self._maximum then return Result.failure("operation_request_overflow") end
        if self._nextId > Limits.bootstrap():get("sequenceValue") then
            return Result.failure("operation_request_id_exhausted")
        end
    end
    local id = self._nextId
    self._nextId = id + 1
    local copied = {}
    for index = 1, #arguments do copied[index] = arguments[index] end
    self._pending[id] = { operation = operation, receiver = receiver, arguments = copied }
    self._count = self._count + 1
    return Result.success(id)
end

--- Confirms one pending request with an explicit terminal Result.
--- @param requestId integer Pending request identity.
--- @param terminal SyncResult Terminal result.
--- @return SyncResult result Confirmation admission.
function OperationRequest:confirm(requestId, terminal)
    if self._closed then return Result.failure("operation_request_closed") end
    if type(requestId) ~= "number" or not self._pending[requestId] then
        return Result.failure("operation_request_not_found")
    end
    if not Class.isInstance(terminal, Result) then
        return Result.failure("invalid_operation_result")
    end
    self._pending[requestId] = nil
    if self._retained[requestId] then return Result.failure("operation_request_confirmed") end
    self._retained[requestId] = OperationReceipt:new(requestId, terminal)
    return Result.success(self._retained[requestId])
end

--- Reads a terminal retained receipt.
--- @param requestId integer Request identity.
--- @return SyncOperationReceipt? receipt Retained receipt.
function OperationRequest:get(requestId)
    if type(requestId) ~= "number" then return nil end
    return self._retained[requestId]
end

--- Removes and returns a retained local receipt, freeing its request slot.
--- @param requestId integer Confirmed request identity.
--- @return SyncOperationReceipt? receipt Retained receipt, absent on failure.
--- @return string? reason Closed owner or unknown receipt.
function OperationRequest:take(requestId)
    if self._closed then return nil, "operation_request_closed" end
    if type(requestId) ~= "number" or not self._retained[requestId] then
        return nil, "operation_receipt_not_found"
    end
    local receipt = self._retained[requestId]
    self._retained[requestId] = nil
    self._count = self._count - 1
    return receipt
end

--- Fences and retires request accounting.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function OperationRequest:dispose()
    if self._disposing then return false, "operation_request_in_use" end
    self._disposing = true
    self._closed = true
    self._pending, self._retained = {}, {}
    self._count = 0
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._disposing = false
            return false, "operation_request_disposal_failed"
        end
        self._reservation = nil
    end
    self._disposing = false
    return true
end

return OperationRequest
