--- Represents an immutable confirmed service or entity operation outcome.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")

--- @class SyncOperationReceipt
--- @field readonly requestId integer Never-reused local request identity.
--- @field readonly result SyncResult Terminal operation outcome.
--- @diagnostic disable-next-line: assign-type-mismatch
local OperationReceipt = Class.define("SyncOperationReceipt")

--- Constructs an immutable operation receipt.
--- @param _self SyncOperationReceipt Unused receiver.
--- @param requestId integer Confirmed request identity.
--- @param result SyncResult Terminal result.
--- @return SyncOperationReceipt receipt Immutable receipt.
function OperationReceipt.new(_self, requestId, result)
    assert(type(requestId) == "number" and requestId >= 1
        and requestId % 1 == 0, "invalid_operation_request_id")
    assert(Class.isInstance(result, Result), "invalid_operation_result")
    local receipt = setmetatable({
        requestId = requestId,
        result = result,
    }, OperationReceipt)
    return receipt
end

return OperationReceipt
