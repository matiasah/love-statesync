--- Defines class-owned asynchronous destination operations without installing a sink or format.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")

--- @class SyncLogAdapterDescriptor
--- @field inputKind "records"|"bytes" Canonical records or already library-formatted bytes.
--- @field maximumInFlight integer Finite concurrent write ceiling.
--- @field maximumBatchRecords integer Finite accepted record ceiling.
--- @field maximumBatchBytes integer Finite logical-record or encoded-byte ceiling for the declared input kind.
--- @field maximumRecordBytes integer? Individual logical-record ceiling for structured destinations.

--- @class SyncLogAdapter
--- @field protected logger SyncLogger Dedicated concrete destination diagnostic owner.
--- @field private _required string[] Class-owned operations required before pipeline admission.
local Adapter = Class.define("SyncLogAdapter")
Adapter._required = { "describe", "start", "writeBatch", "flush", "stop", "update", "status", "dispose" }

--- Checks class-owned roles and diagnostics, not provider nonblocking or delivery conformance.
--- @param candidate any Candidate concrete destination.
--- @return SyncLogAdapter adapter Structurally validated destination.
function Adapter.validate(candidate)
    Class.assertRole(candidate, Adapter, Adapter._required)
    Logger.validate(candidate.logger)
    return candidate
end

--- Rejects construction of the abstract destination role.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @return SyncLogAdapter adapter Never returned.
function Adapter.new(_self)
    error("abstract_log_adapter", 2)
end

--- Requires bounded input metadata without starting work.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @return SyncLogAdapterDescriptor descriptor Never returned.
function Adapter.describe(_self)
    error("abstract_log_adapter_describe", 2)
end

--- Requires deferred startup admission.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @param _options table? Deadline options; defaults are provider-defined.
--- @return SyncResult result Never returned.
function Adapter.start(_self, _options)
    error("abstract_log_adapter_start", 2)
end

--- Requires bounded immutable input retention until a proved terminal outcome.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @param _batch any Input matching the captured descriptor.
--- @param _options table? Deadline options; defaults are provider-defined.
--- @return SyncResult result Never returned.
function Adapter.writeBatch(_self, _batch, _options)
    error("abstract_log_adapter_write", 2)
end

--- Requires an admitted-watermark barrier independent of later writes.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @param _options table? Deadline options; defaults are provider-defined.
--- @return SyncResult result Never returned.
function Adapter.flush(_self, _options)
    error("abstract_log_adapter_flush", 2)
end

--- Requires immediate admission fencing and deferred bounded drain.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @param _options table? Deadline options; defaults are provider-defined.
--- @return SyncResult result Never returned.
function Adapter.stop(_self, _options)
    error("abstract_log_adapter_stop", 2)
end

--- Requires bounded owner-driven progress without pumping a borrowed completion owner.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @return SyncResult result Never returned.
function Adapter.update(_self)
    error("abstract_log_adapter_update", 2)
end

--- Requires nonprogressing bounded lifecycle and failure inspection.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @return table status Never returned.
function Adapter.status(_self)
    error("abstract_log_adapter_status", 2)
end

--- Requires explicit owned retirement without discarding live operations.
--- @param _self SyncLogAdapter Abstract receiver, ignored.
--- @return SyncResult result Never returned.
function Adapter.dispose(_self)
    error("abstract_log_adapter_dispose", 2)
end

return Adapter
