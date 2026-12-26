--- Applies authorized established-message state records to an installed client baseline.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Result = require("statesync.core.Result")
local Reader = require("statesync.codec.ByteReader")
local CompiledCodec = require("statesync.codec.CompiledCodec")
local MessageHeader = require("statesync.connection.MessageHeader")
local StateRecord = require("statesync.replication.StateRecord")
local Client = require("statesync.Client")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local ReplicaWorld = require("statesync.replication.ReplicaWorld")

--- @class SyncReplicationStateReceiverOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field client SyncClient Borrowed connecting or baseline-joined client.
--- @field baseline SyncBaselineReceiver? Authorized staging baseline; defaults to an installed view.
--- @field header SyncMessageHeader Borrowed selected message header.
--- @field typeId integer Selected unreliable message type.
--- @field codec SyncCompiledCodec Borrowed tick-and-record message codec.
--- @field stateCodec SyncStateRecord Borrowed profile-bound record codec.
--- @field bodyReader SyncByteReader Exclusively borrowed message reader.
--- @field recordReader SyncByteReader Exclusively borrowed record reader.
--- @field valueReader SyncByteReader Exclusively borrowed attribute reader.

--- @class SyncReplicationStateReceiver
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _client SyncClient Borrowed installed client.
--- @field private _world SyncReplicaWorld? Borrowed exact installed baseline view.
--- @field private _baseline SyncBaselineReceiver? Borrowed staging baseline until activation.
--- @field private _connectionIdentity table? Exact local connection attempt during staging.
--- @field private _header SyncMessageHeader Borrowed selected header.
--- @field private _typeId integer Selected unreliable message type.
--- @field private _codec SyncCompiledCodec Borrowed message codec.
--- @field private _stateCodec SyncStateRecord Borrowed state codec.
--- @field private _bodyReader SyncByteReader Borrowed message reader.
--- @field private _recordReader SyncByteReader Borrowed record reader.
--- @field private _valueReader SyncByteReader Borrowed attribute reader.
--- @field private _closed boolean Whether cleanup began.
--- @field private _busy boolean Whether decoding or cleanup is active.
local ReplicationStateReceiver = Class.define("SyncReplicationStateReceiver")

--- Creates a receiver for a caller-authorized, already selected state message.
--- @param options SyncReplicationStateReceiverOptions Borrowed owners and selected message.
--- @return SyncReplicationStateReceiver receiver Open receiver.
function ReplicationStateReceiver:new(options)
    assert(self == ReplicationStateReceiver and type(options) == "table" and getmetatable(options) == nil,
        "invalid_replication_state_receiver_options")
    for key in next, options do
        assert(key == "budget" or key == "client" or key == "baseline" or key == "header" or key == "typeId"
            or key == "codec" or key == "stateCodec" or key == "bodyReader"
            or key == "recordReader" or key == "valueReader", "invalid_replication_state_receiver_option")
    end
    local budget, client, header, codec = options.budget, options.client, options.header, options.codec
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_replication_state_receiver_budget")
    assert(Class.isInstance(client, Client) and not client._closed and not client._disposing,
        "invalid_replication_state_receiver_client")
    if options.baseline ~= nil then
        assert(Class.isInstance(options.baseline, BaselineReceiver) and options.baseline._state == "staging"
            and options.baseline._schema == client.schema and client._state == "connecting"
            and client._connectionIdentity and not client._baselineWorld and #client.sessions == 0,
            "invalid_replication_state_receiver_baseline")
    else
        assert(client._state == "joined" and client._baselineWorld,
            "invalid_replication_state_receiver_client")
    end
    assert(Class.isInstance(header, MessageHeader) and not header._closed
        and MessageHeader._inRange(options.typeId, 0, header._typeMaximum),
        "invalid_replication_state_receiver_header")
    assert(Class.isInstance(codec, CompiledCodec) and not codec._disposed and codec._format:getFieldCount() == 2,
        "invalid_replication_state_receiver_codec")
    assert(Class.isInstance(options.stateCodec, StateRecord) and not options.stateCodec._closed
        and options.stateCodec._schema == client.schema, "invalid_replication_state_receiver_state_codec")
    local bodyReader, recordReader, valueReader = options.bodyReader, options.recordReader, options.valueReader
    assert(Class.isInstance(bodyReader, Reader) and not bodyReader._disposed
        and Class.isInstance(recordReader, Reader) and not recordReader._disposed
        and Class.isInstance(valueReader, Reader) and not valueReader._disposed
        and bodyReader ~= recordReader and bodyReader ~= valueReader and recordReader ~= valueReader,
        "invalid_replication_state_receiver_readers")
    local admitted = budget:reserve({ items = 1 })
    assert(admitted.ok, "replication_state_receiver_capacity_unavailable")
    return setmetatable({
        _reservation = admitted.value, _client = client, _world = client._baselineWorld,
        _baseline = options.baseline, _connectionIdentity = client._connectionIdentity,
        _header = header, _typeId = options.typeId,
        _codec = codec, _stateCodec = options.stateCodec, _bodyReader = bodyReader,
        _recordReader = recordReader, _valueReader = valueReader, _closed = false, _busy = false,
    }, ReplicationStateReceiver)
end

--- Switches a staging receiver to the exact baseline view installed by its client.
--- @return boolean activated Whether the installed view was accepted.
--- @return string? reason Stable lifecycle refusal.
function ReplicationStateReceiver:activate()
    if self._closed then return false, "replication_state_receiver_closed" end
    if self._busy then return false, "replication_state_receiver_in_use" end
    if not self._baseline then return false, "replication_state_receiver_not_staging" end
    local client, world = self._client, self._client._baselineWorld
    if client._disposing then return false, "client_in_use" end
    if client._closed or client._connectionIdentity ~= self._connectionIdentity
        or client._state ~= "joined" or not world
        or not ReplicaWorld.usesBaseline(world, self._baseline) then
        return false, "replication_state_receiver_world_changed"
    end
    self._world, self._baseline = world, nil
    return true
end

--- Validates the pinned connection and adopts its exact installed view when available.
--- @return boolean valid Whether the receiver still targets its authorized baseline.
--- @return string? reason Stable lifecycle refusal.
function ReplicationStateReceiver:_selectTarget()
    local client = self._client
    if client._disposing then return false, "client_in_use" end
    if not self._baseline then
        if client._baselineWorld ~= self._world then
            return false, "replication_state_receiver_world_changed"
        end
        return true
    end
    if client._closed or client._connectionIdentity ~= self._connectionIdentity then
        return false, "replication_state_receiver_world_changed"
    end
    if client._state == "connecting" and not client._baselineWorld and #client.sessions == 0 then return true end
    local world = client._baselineWorld
    if client._state ~= "joined" or not world or not ReplicaWorld.usesBaseline(world, self._baseline) then
        return false, "replication_state_receiver_world_changed"
    end
    self._world, self._baseline = world, nil
    return true
end

--- Validates and applies one complete caller-authorized unreliable message frame.
--- Authentication, sender identity and world/session authorization are caller obligations.
--- @param frame string Exact message frame emitted by the established receiver.
--- @return SyncResult result Applied count, "queued" during staging, or a stable refusal.
function ReplicationStateReceiver:receive(frame)
    if self._closed then return Result.failure("replication_state_receiver_closed") end
    if self._busy then return Result.failure("replication_state_receiver_in_use") end
    if self._baseline and self._baseline._busy then return Result.failure("baseline_in_use") end
    self._busy = true
    local called, result
    if type(frame) ~= "string" then
        called, result = true, Result.failure("invalid_replication_state_frame")
    else
        called, result = pcall(ReplicationStateReceiver._receive, self, frame)
    end
    if self._baseline and (not called or not result.ok)
        and self._baseline._state ~= "closed" and self._baseline._state ~= "failed" then
        local rejectCalled, rejected = pcall(BaselineReceiver.reject, self._baseline)
        if not rejectCalled or not rejected then
            self._busy = false
            return Result.failure("replication_state_receiver_reject_failed")
        end
    end
    self._busy = false
    if not called then return Result.failure("replication_state_receiver_failed") end
    return result
end

--- Decodes the complete frame before invoking the client's atomic state update.
--- @param frame string Exact authorized message frame.
--- @return SyncResult result Applied count or stable framing/replica refusal.
function ReplicationStateReceiver:_receive(frame)
    local selected, failure = self:_selectTarget()
    if not selected then return Result.failure(failure) end
    local reader = self._bodyReader
    local reset, reason = reader:reset(frame)
    if not reset then return Result.failure(reason) end
    local valid, typeId = self._header:readType(reader)
    if not valid then return Result.failure(typeId) end
    if typeId ~= self._typeId then return Result.failure("unexpected_replication_state_type") end
    valid, reason = self._header:readDelivery(reader, "unreliable")
    if not valid then return Result.failure(reason) end
    local tick, record = self._codec:read(reader)
    if not reader:ok() then return Result.failure(reader:getError()) end
    local finished = reader:finish()
    if not finished.ok then return finished end
    if type(tick) ~= "number" or type(record) ~= "string" then
        return Result.failure("invalid_replication_state_message")
    end
    selected, failure = self:_selectTarget()
    if not selected then return Result.failure(failure) end
    if self._baseline then
        if self._baseline._state == "ready" then
            local baseline = self._baseline
            local store, reason = baseline:getStore()
            if not store then return Result.failure(reason) end
            baseline._busy, self._client._disposing = true, true
            local called, applied, applyReason = pcall(StateRecord.apply, self._stateCodec, store,
                baseline._epoch, tick, record, self._recordReader, self._valueReader)
            baseline._busy, self._client._disposing = false, false
            if not called then return Result.failure("replication_state_receiver_failed") end
            if applied == nil then return Result.failure(applyReason) end
            return Result.success(applied)
        end
        local queued, failure = self._baseline:enqueueStateRecord(self._stateCodec, self._baseline._epoch, tick, record)
        if not queued then return Result.failure(failure) end
        return Result.success("queued")
    end
    return self._client:applyStateRecord(self._stateCodec, tick, record, self._recordReader, self._valueReader)
end

--- Fences the receiver and releases owned accounting without closing borrowed owners.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Busy or retryable accounting failure.
function ReplicationStateReceiver:dispose()
    if self._busy then return false, "replication_state_receiver_in_use" end
    self._closed, self._busy = true, true
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._busy = false
            return false, (called and type(released) == "table" and released.error)
                or "replication_state_receiver_disposal_failed"
        end
        self._reservation = nil
    end
    self._busy = false
    return true
end

return ReplicationStateReceiver
