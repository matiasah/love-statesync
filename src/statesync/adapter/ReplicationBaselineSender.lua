--- Enqueues authorized baseline entity records on an established ordered stream.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Writer = require("statesync.codec.ByteWriter")
local EstablishedConnection = require("statesync.connection.EstablishedConnection")
local BaselineRecord = require("statesync.replication.BaselineRecord")
local BaselineSnapshot = require("statesync.replication.BaselineSnapshot")

--- @class SyncReplicationBaselineSenderOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field connection SyncEstablishedConnection Borrowed established connection.
--- @field typeId integer Selected ordered message type.
--- @field recordCodec SyncBaselineRecord Borrowed profile-bound baseline codec.
--- @field recordWriter SyncByteWriter Exclusively borrowed record writer.
--- @field valueWriter SyncByteWriter Exclusively borrowed attribute writer.
--- @field bodyWriter SyncByteWriter Exclusively borrowed message-body writer.

--- @class SyncReplicationBaselineSender
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _connection SyncEstablishedConnection Borrowed established connection.
--- @field private _typeId integer Selected ordered message type.
--- @field private _recordCodec SyncBaselineRecord Borrowed baseline codec.
--- @field private _recordWriter SyncByteWriter Borrowed record writer.
--- @field private _valueWriter SyncByteWriter Borrowed value writer.
--- @field private _bodyWriter SyncByteWriter Borrowed body writer.
--- @field private _systemOwner table? Exclusive optional server-system driver.
--- @field private _failed boolean Whether an unexpected failure fenced further sends.
--- @field private _closed boolean Whether cleanup began.
--- @field private _busy boolean Whether encoding or cleanup is active.
local ReplicationBaselineSender = Class.define("SyncReplicationBaselineSender")

--- Creates a sender for a caller-authorized ordered single-record message.
--- @param options SyncReplicationBaselineSenderOptions Selected connection and borrowed owners.
--- @return SyncReplicationBaselineSender sender Open sender.
function ReplicationBaselineSender:new(options)
    assert(self == ReplicationBaselineSender and type(options) == "table" and getmetatable(options) == nil,
        "invalid_replication_baseline_sender_options")
    for key in next, options do
        assert(key == "budget" or key == "connection" or key == "typeId" or key == "recordCodec"
            or key == "recordWriter" or key == "valueWriter" or key == "bodyWriter",
            "invalid_replication_baseline_sender_option")
    end
    local budget, connection, recordCodec = options.budget, options.connection, options.recordCodec
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_replication_baseline_sender_budget")
    assert(Class.isInstance(connection, EstablishedConnection) and not connection._closed
        and not connection._failed and not connection._busy, "invalid_replication_baseline_sender_connection")
    local entry = connection._bindings[options.typeId]
    assert(entry and entry.mode == "ordered" and entry.codec._format:getFieldCount() == 1,
        "invalid_replication_baseline_sender_type")
    assert(Class.isInstance(recordCodec, BaselineRecord) and not recordCodec._closed,
        "invalid_replication_baseline_sender_codec")
    local record, value, body = options.recordWriter, options.valueWriter, options.bodyWriter
    assert(Class.isInstance(record, Writer) and not record._disposed
        and Class.isInstance(value, Writer) and not value._disposed
        and Class.isInstance(body, Writer) and not body._disposed
        and record ~= value and record ~= body and value ~= body
        and record ~= connection._writer and value ~= connection._writer and body ~= connection._writer,
        "invalid_replication_baseline_sender_writers")
    local admitted = budget:reserve({ items = 1 })
    assert(admitted.ok, "replication_baseline_sender_capacity_unavailable")
    return setmetatable({
        _reservation = admitted.value, _connection = connection, _typeId = options.typeId,
        _recordCodec = recordCodec, _recordWriter = record, _valueWriter = value, _bodyWriter = body,
        _failed = false, _closed = false, _busy = false,
    }, ReplicationBaselineSender)
end

--- Encodes and enqueues one entity selected and authorized by the caller.
--- Reliable delivery remains owned by the established connection after admission.
--- @param entity SyncEntity Authorized authoritative entity.
--- @param id integer Authorized network ID.
--- @param generation integer Authorized entity generation.
--- @param exposure integer Authorized exposure revision.
--- @param audience "owner"|"other" Authorized recipient audience.
--- @param now number Monotonic active-time observation.
--- @param deadline number Absolute active-time delivery deadline.
--- @param owner table? Exclusive driver identity, absent for direct use.
--- @return integer? id Admitted ordered message ID.
--- @return string? reason Stable validation or bounded admission refusal.
function ReplicationBaselineSender:send(entity, id, generation, exposure, audience, now, deadline, owner)
    if self._closed or self._failed then return nil, "replication_baseline_sender_closed" end
    if self._busy or (self._systemOwner and self._systemOwner ~= owner) then
        return nil, "replication_baseline_sender_in_use"
    end
    self._busy = true
    local called, messageId, reason = pcall(ReplicationBaselineSender._send, self,
        entity, id, generation, exposure, audience, now, deadline)
    self._busy = false
    if not called then self._failed = true; return nil, "replication_baseline_sender_failed" end
    return messageId, reason
end

--- Encodes a complete record and transfers its body to the ordered connection.
--- @param entity SyncEntity Authorized authoritative entity.
--- @param id integer Authorized network ID.
--- @param generation integer Authorized entity generation.
--- @param exposure integer Authorized exposure revision.
--- @param audience "owner"|"other" Authorized recipient audience.
--- @param now number Monotonic active-time observation.
--- @param deadline number Absolute active-time delivery deadline.
--- @return integer? id Admitted ordered message ID.
--- @return string? reason Stable encoding or admission refusal.
function ReplicationBaselineSender:_send(entity, id, generation, exposure, audience, now, deadline)
    if self._connection._closed or self._connection._failed then
        return nil, "established_connection_closed"
    end
    if self._connection._busy then return nil, "established_connection_in_use" end
    local bytes, reason = self._recordCodec:encode(entity, id, generation, exposure,
        audience, self._recordWriter, self._valueWriter)
    if not bytes then return nil, reason end
    return self:_enqueueRecord(bytes, now, deadline)
end

--- Enqueues one record from a fully captured snapshot using this sender's exact codec.
--- @param snapshot SyncBaselineSnapshot Ready caller-authorized snapshot.
--- @param index integer One-based snapshot selection order.
--- @param now number Monotonic active-time observation.
--- @param deadline number Absolute active-time delivery deadline.
--- @param owner table? Exclusive driver identity, absent for direct use.
--- @return integer? id Admitted ordered message ID.
--- @return string? reason Stable readiness or bounded admission refusal.
function ReplicationBaselineSender:sendSnapshot(snapshot, index, now, deadline, owner)
    if self._closed or self._failed then return nil, "replication_baseline_sender_closed" end
    if self._busy or (self._systemOwner and self._systemOwner ~= owner) then
        return nil, "replication_baseline_sender_in_use"
    end
    if not Class.isInstance(snapshot, BaselineSnapshot) or snapshot._codec ~= self._recordCodec then
        return nil, "invalid_replication_baseline_snapshot"
    end
    if self._recordCodec._closed then return nil, "baseline_record_closed" end
    local bytes, reason = BaselineSnapshot.get(snapshot, index)
    if not bytes then return nil, reason end
    self._busy = true
    local called, messageId, failure = pcall(ReplicationBaselineSender._enqueueRecord, self, bytes, now, deadline)
    self._busy = false
    if not called then self._failed = true; return nil, "replication_baseline_sender_failed" end
    return messageId, failure
end

--- Transfers one complete encoded record to the ordered connection.
--- @param bytes string Complete profile-bound baseline record.
--- @param now number Monotonic active-time observation.
--- @param deadline number Absolute active-time delivery deadline.
--- @return integer? id Admitted ordered message ID.
--- @return string? reason Stable encoding or admission refusal.
function ReplicationBaselineSender:_enqueueRecord(bytes, now, deadline)
    if self._connection._closed or self._connection._failed then
        return nil, "established_connection_closed"
    end
    if self._connection._busy then return nil, "established_connection_in_use" end
    local reset
    local reason
    reset, reason = self._bodyWriter:reset()
    if not reset then return nil, reason end
    local encoded
    encoded, reason = self._connection._bindings[self._typeId].codec:write(self._bodyWriter, bytes)
    if not encoded then return nil, reason end
    local body
    body, reason = self._bodyWriter:finish()
    if not body then return nil, reason end
    return self._connection:enqueue(self._typeId, body, now, deadline)
end

--- Fences the sender and releases accounting without closing borrowed owners.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Busy or retryable accounting failure.
function ReplicationBaselineSender:dispose()
    if self._busy or self._systemOwner then return false, "replication_baseline_sender_in_use" end
    self._closed, self._busy = true, true
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._busy = false
            return false, (called and type(released) == "table" and released.error)
                or "replication_baseline_sender_disposal_failed"
        end
        self._reservation = nil
    end
    self._busy = false
    return true
end

return ReplicationBaselineSender
