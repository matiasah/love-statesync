--- Stages ordered established-message baseline records for one authorized client attempt.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Result = require("statesync.core.Result")
local Reader = require("statesync.codec.ByteReader")
local CompiledCodec = require("statesync.codec.CompiledCodec")
local MessageHeader = require("statesync.connection.MessageHeader")
local BaselineRecord = require("statesync.replication.BaselineRecord")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local Client = require("statesync.Client")

--- @class SyncReplicationBaselineReceiverOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field client SyncClient Borrowed connecting client.
--- @field baseline SyncBaselineReceiver Borrowed authorized staging baseline.
--- @field header SyncMessageHeader Borrowed selected message header.
--- @field typeId integer Selected ordered message type.
--- @field stream integer Selected ordered stream.
--- @field firstId integer First ordered message ID assigned to this baseline.
--- @field codec SyncCompiledCodec Borrowed single-record message codec.
--- @field recordCodec SyncBaselineRecord Borrowed profile-bound baseline codec.
--- @field audience "owner"|"other" Caller-authorized recipient audience.
--- @field bodyReader SyncByteReader Exclusively borrowed message reader.
--- @field recordReader SyncByteReader Exclusively borrowed record reader.
--- @field valueReader SyncByteReader Exclusively borrowed attribute reader.

--- @class SyncReplicationBaselineReceiver
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _client SyncClient Borrowed client.
--- @field private _connectionIdentity table Exact local connection attempt.
--- @field private _baseline SyncBaselineReceiver Borrowed staging baseline.
--- @field private _header SyncMessageHeader Borrowed message header.
--- @field private _typeId integer Selected ordered message type.
--- @field private _stream integer Selected ordered stream.
--- @field private _nextId integer Next expected ordered message ID.
--- @field private _codec SyncCompiledCodec Borrowed single-record message codec.
--- @field private _recordCodec SyncBaselineRecord Borrowed baseline record codec.
--- @field private _audience "owner"|"other" Authorized recipient audience.
--- @field private _bodyReader SyncByteReader Borrowed message reader.
--- @field private _recordReader SyncByteReader Borrowed record reader.
--- @field private _valueReader SyncByteReader Borrowed attribute reader.
--- @field private _failure string? Sticky failed transfer reason.
--- @field private _closed boolean Whether cleanup began.
--- @field private _busy boolean Whether staging or cleanup is active.
local ReplicationBaselineReceiver = Class.define("SyncReplicationBaselineReceiver")

--- Creates a bounded receiver for a caller-authorized ordered baseline stream.
--- @param options SyncReplicationBaselineReceiverOptions Selected baseline and borrowed owners.
--- @return SyncReplicationBaselineReceiver receiver Empty ordered receiver.
function ReplicationBaselineReceiver:new(options)
    assert(self == ReplicationBaselineReceiver and type(options) == "table" and getmetatable(options) == nil,
        "invalid_replication_baseline_receiver_options")
    for key in next, options do
        assert(key == "budget" or key == "client" or key == "baseline" or key == "header"
            or key == "typeId" or key == "stream" or key == "firstId" or key == "codec"
            or key == "recordCodec" or key == "audience" or key == "bodyReader"
            or key == "recordReader" or key == "valueReader", "invalid_replication_baseline_receiver_option")
    end
    local budget, client, baseline, header = options.budget, options.client, options.baseline, options.header
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_replication_baseline_receiver_budget")
    assert(Class.isInstance(client, Client) and not client._closed and not client._disposing
        and client._state == "connecting" and client._connectionIdentity and not client._baselineWorld
        and #client.sessions == 0, "invalid_replication_baseline_receiver_client")
    assert(Class.isInstance(baseline, BaselineReceiver) and baseline._state == "staging"
        and baseline._schema == client.schema, "invalid_replication_baseline_receiver_baseline")
    assert(Class.isInstance(header, MessageHeader) and not header._closed
        and MessageHeader._inRange(options.typeId, 0, header._typeMaximum)
        and MessageHeader._inRange(options.stream, 0, header._streamMaximum)
        and MessageHeader._inRange(options.firstId, 0, header._orderedMaximum),
        "invalid_replication_baseline_receiver_header")
    assert(Class.isInstance(options.codec, CompiledCodec) and not options.codec._disposed
        and options.codec._format:getFieldCount() == 1, "invalid_replication_baseline_receiver_codec")
    assert(Class.isInstance(options.recordCodec, BaselineRecord) and not options.recordCodec._closed
        and options.recordCodec._schema == client.schema, "invalid_replication_baseline_receiver_record_codec")
    assert(options.audience == "owner" or options.audience == "other",
        "invalid_replication_baseline_receiver_audience")
    local body, record, value = options.bodyReader, options.recordReader, options.valueReader
    assert(Class.isInstance(body, Reader) and not body._disposed
        and Class.isInstance(record, Reader) and not record._disposed
        and Class.isInstance(value, Reader) and not value._disposed
        and body ~= record and body ~= value and record ~= value, "invalid_replication_baseline_receiver_readers")
    local admitted = budget:reserve({ items = 1 })
    assert(admitted.ok, "replication_baseline_receiver_capacity_unavailable")
    return setmetatable({
        _reservation = admitted.value, _client = client, _connectionIdentity = client._connectionIdentity,
        _baseline = baseline, _header = header, _typeId = options.typeId, _stream = options.stream,
        _nextId = options.firstId, _codec = options.codec, _recordCodec = options.recordCodec,
        _audience = options.audience, _bodyReader = body, _recordReader = record, _valueReader = value,
        _closed = false, _busy = false,
    }, ReplicationBaselineReceiver)
end

--- Parses one complete frame already delivered in order by the authorized connection.
--- The caller retains and releases any transport delivery lease after this call.
--- @param frame string Exact ordered message frame.
--- @return SyncResult result Staged ordered ID or a sticky transfer failure.
function ReplicationBaselineReceiver:receive(frame)
    if self._closed then return Result.failure("replication_baseline_receiver_closed") end
    if self._busy then return Result.failure("replication_baseline_receiver_in_use") end
    if self._failure then return Result.failure(self._failure) end
    if self._baseline._busy then return Result.failure("baseline_in_use") end
    self._busy = true
    local called, result = pcall(ReplicationBaselineReceiver._receive, self, frame)
    if not called or not result.ok then
        local reason = called and result.error or "replication_baseline_receiver_failed"
        if self._baseline._state ~= "closed" and self._baseline._state ~= "failed" then
            local rejectCalled, rejected, failure = pcall(BaselineReceiver.reject, self._baseline)
            if not rejectCalled then reason = "replication_baseline_receiver_reject_failed"
            elseif not rejected then reason = failure or "replication_baseline_receiver_reject_failed" end
        end
        self._failure = reason
        self._busy = false
        return Result.failure(self._failure)
    end
    self._busy = false
    return result
end

--- Validates framing and connection identity before staging the entity record.
--- @param frame string Exact ordered message frame.
--- @return SyncResult result Staged ordered ID or a stable refusal.
function ReplicationBaselineReceiver:_receive(frame)
    local client = self._client
    if client._closed or client._disposing or client._state ~= "connecting"
        or client._connectionIdentity ~= self._connectionIdentity or client._baselineWorld
        or #client.sessions ~= 0 then return Result.failure("replication_baseline_receiver_world_changed") end
    if type(frame) ~= "string" then return Result.failure("invalid_replication_baseline_frame") end
    local reader = self._bodyReader
    local reset, reason = reader:reset(frame)
    if not reset then return Result.failure(reason) end
    local valid, typeId = self._header:readType(reader)
    if not valid then return Result.failure(typeId) end
    if typeId ~= self._typeId then return Result.failure("unexpected_replication_baseline_type") end
    local stream, id
    valid, stream, id = self._header:readDelivery(reader, "ordered")
    if not valid then return Result.failure(stream) end
    if stream ~= self._stream or id ~= self._nextId then
        return Result.failure("unexpected_replication_baseline_sequence")
    end
    local bytes = self._codec:read(reader)
    if not reader:ok() then return Result.failure(reader:getError()) end
    local finished = reader:finish()
    if not finished.ok then return finished end
    if type(bytes) ~= "string" then return Result.failure("invalid_replication_baseline_message") end
    if client._closed or client._disposing or client._state ~= "connecting"
        or client._connectionIdentity ~= self._connectionIdentity or client._baselineWorld
        or #client.sessions ~= 0 then return Result.failure("replication_baseline_receiver_world_changed") end
    client._disposing = true
    local called, staged, failure = pcall(BaselineRecord.stage, self._recordCodec, self._baseline,
        self._audience, bytes, self._recordReader, self._valueReader)
    client._disposing = false
    if not called then return Result.failure("replication_baseline_receiver_failed") end
    if not staged then return Result.failure(failure) end
    self._nextId = self._nextId + 1
    return Result.success(id)
end

--- Fences the receiver and releases accounting without closing borrowed owners.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Busy or retryable accounting failure.
function ReplicationBaselineReceiver:dispose()
    if self._busy then return false, "replication_baseline_receiver_in_use" end
    self._closed, self._busy = true, true
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._busy = false
            return false, (called and type(released) == "table" and released.error)
                or "replication_baseline_receiver_disposal_failed"
        end
        self._reservation = nil
    end
    self._busy = false
    return true
end

return ReplicationBaselineReceiver
