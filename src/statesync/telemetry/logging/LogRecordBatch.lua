--- Captures immutable bounded ordered canonical records for structured logging delivery.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local Record = require("statesync.telemetry.logging.LogRecord")
local limits = Limits.bootstrap()

--- @class SyncLogRecordBatch
--- @field streamId string Read-only shared stream generation.
--- @field firstSequence integer Read-only first local sequence.
--- @field lastSequence integer Read-only last local sequence.
--- @field private _records table<integer, SyncLogRecord> Read-only copied dense record references.
--- @field private _count integer One through64 immutable records.
--- @field private _bytes integer Complete retained logical canonical bytes, at most65536.
--- @field private _maximumRecordBytes integer Largest individual logical record size.
--- @field private _fieldMeta table Shared class-method lookup for immutable value state.
local Batch = Class.define("SyncLogRecordBatch")
Batch._fieldMeta = { __index = Batch }

--- Rejects normal writes to the batch and its copied private record index.
--- @param _self any Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function Batch.__newindex(_self, _key, _value)
    error("log_record_batch_is_immutable", 2)
end

--- Protects an owned record index without a global instance registry.
--- @param records table<integer, SyncLogRecord> Owned dense immutable references.
--- @return table<integer, SyncLogRecord> protected Read-only index.
function Batch._readonly(records)
    return setmetatable({}, { __index = records, __newindex = Batch.__newindex, __metatable = false })
end

--- Copies bounded input before validating its owned dense order, generation and complete logical bytes.
--- @param _self SyncLogRecordBatch Class receiver, ignored by the leaf value factory.
--- @param records SyncLogRecord[] Exact nonempty plain dense array of immutable canonical records.
--- @return SyncLogRecordBatch batch Immutable value; construction grants no route retention or delivery.
function Batch.new(_self, records)
    assert(type(records) == "table" and getmetatable(records) == nil, "invalid_log_record_batch")
    local copied, count = {}, 0
    for index, record in next, records do
        count = count + 1
        assert(count <= limits:get("logBatchRecords"), "log_batch_record_limit")
        assert(type(index) == "number" and index >= 1 and index <= limits:get("logBatchRecords")
            and index % 1 == 0, "invalid_log_batch_index")
        copied[index] = record
    end
    assert(count > 0, "empty_log_record_batch")
    local bytes, largest, stream, first, last = 0, 0
    for index = 1, count do
        local record = copied[index]
        assert(Class.isInstance(record, Record), "invalid_log_batch_record")
        if index == 1 then stream, first = record.streamId, record.sequence end
        assert(record.streamId == stream, "log_batch_stream")
        assert(last == nil or record.sequence > last, "log_batch_order")
        local cost = record:getScalarBytes()
        assert(cost <= limits:get("logBatchBytes") - bytes, "log_batch_byte_limit")
        bytes, largest, last = bytes + cost, math.max(largest, cost), record.sequence
    end
    local state = setmetatable({
        streamId = stream, firstSequence = first, lastSequence = last,
        _records = Batch._readonly(copied), _count = count, _bytes = bytes, _maximumRecordBytes = largest,
    }, Batch._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = Batch.__newindex, __metatable = Batch,
    })
end

--- Reads the captured record count without progressing any provider or queue.
--- @return integer count One through64 records.
function Batch:getCount()
    return self._count
end

--- Reads complete logical canonical bytes, excluding native/deep/encoded storage.
--- @return integer bytes Accounted immutable record bytes.
function Batch:getBytes()
    return self._bytes
end

--- Reads the largest single retained record for whole-batch destination compatibility preflight.
--- @return integer bytes Largest logical record size.
function Batch:getMaximumRecordBytes()
    return self._maximumRecordBytes
end

--- Reads an already immutable canonical record without exposing a mutable batch index.
--- @param index integer One-based captured record position.
--- @return SyncLogRecord record Borrowed immutable value; caller retention is independent.
function Batch:getRecord(index)
    assert(type(index) == "number" and index >= 1 and index <= self._count
        and index % 1 == 0, "invalid_log_batch_index")
    return self._records[index]
end

return Batch
