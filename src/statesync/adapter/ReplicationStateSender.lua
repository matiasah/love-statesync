--- Connects authorized replica state records to observed established-packet outcomes.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Writer = require("statesync.codec.ByteWriter")
local EstablishedConnection = require("statesync.connection.EstablishedConnection")
local StateRecord = require("statesync.replication.StateRecord")
local PendingChanges = require("statesync.replication.PendingChanges")

--- @class SyncReplicationStateSenderOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field connection SyncEstablishedConnection Exclusively borrowed observed-packet connection.
--- @field typeId integer Selected unreliable message type.
--- @field recordWriter SyncByteWriter Exclusively borrowed record writer.
--- @field valueWriter SyncByteWriter Exclusively borrowed attribute writer.
--- @field bodyWriter SyncByteWriter Exclusively borrowed message-body writer.

--- @class SyncReplicationStateSender
--- @field private _reservation SyncReservation? Owned outcome-routing admission.
--- @field private _claimed boolean Whether the observed-packet channel is held.
--- @field private _connection SyncEstablishedConnection Borrowed observed-packet connection.
--- @field private _typeId integer Selected unreliable message type.
--- @field private _recordWriter SyncByteWriter Borrowed state-record writer.
--- @field private _valueWriter SyncByteWriter Borrowed attribute writer.
--- @field private _bodyWriter SyncByteWriter Borrowed message-body writer.
--- @field private _systemOwner table? Exclusive optional server-system driver.
--- @field private _capacity integer Maximum outstanding tracked packets.
--- @field private _count integer Number of outstanding tracked packets.
--- @field private _trackers table<integer, SyncPendingChanges> Borrowed trackers by packet sequence.
--- @field private _active SyncReplicationStateAttempt? Reserved tracker awaiting send settlement.
--- @field private _outcome string? Retained outcome awaiting tracker settlement.
--- @field private _outcomeSequence integer? Sequence for the retained outcome.
--- @field private _failed boolean Whether unexpected failure fenced new sends.
--- @field private _closed boolean Whether cleanup began.
--- @field private _busy boolean Whether an operation or cleanup is active.
local ReplicationStateSender = Class.define("SyncReplicationStateSender")

--- @class SyncReplicationStateAttempt
--- @field sequence integer Reserved packet sequence.
--- @field tracker SyncPendingChanges Borrowed per-view tracker.

--- Creates a bounded adapter for a preselected tick-and-record message.
--- The connection's observed sends and outcomes must be exclusively used by this adapter.
--- @param options SyncReplicationStateSenderOptions Borrowed owners and selected message.
--- @return SyncReplicationStateSender sender Empty state sender.
function ReplicationStateSender:new(options)
    assert(self == ReplicationStateSender and type(options) == "table" and getmetatable(options) == nil,
        "invalid_replication_state_sender_options")
    for key in next, options do
        assert(key == "budget" or key == "connection" or key == "typeId"
            or key == "recordWriter" or key == "valueWriter" or key == "bodyWriter",
            "invalid_replication_state_sender_option")
    end
    local budget, connection = options.budget, options.connection
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_replication_state_sender_budget")
    assert(Class.isInstance(connection, EstablishedConnection) and not connection._closed
        and not connection._failed and not connection._busy and connection._observedCapacity > 0
        and connection._observedCount == 0, "invalid_replication_state_sender_connection")
    local entry = connection._bindings[options.typeId]
    assert(entry and entry.mode == "unreliable", "invalid_replication_state_sender_type")
    local recordWriter, valueWriter, bodyWriter = options.recordWriter, options.valueWriter, options.bodyWriter
    assert(Class.isInstance(recordWriter, Writer) and not recordWriter._disposed
        and Class.isInstance(valueWriter, Writer) and not valueWriter._disposed
        and Class.isInstance(bodyWriter, Writer) and not bodyWriter._disposed
        and recordWriter ~= valueWriter and recordWriter ~= bodyWriter and valueWriter ~= bodyWriter
        and recordWriter ~= connection._writer and valueWriter ~= connection._writer
        and bodyWriter ~= connection._writer, "invalid_replication_state_sender_writers")
    local admitted = budget:reserve({ items = 4 + 2 * connection._observedCapacity })
    assert(admitted.ok, "replication_state_sender_capacity_unavailable")
    local owner = setmetatable({
        _reservation = admitted.value, _connection = connection, _typeId = options.typeId,
        _recordWriter = recordWriter, _valueWriter = valueWriter, _bodyWriter = bodyWriter,
        _capacity = connection._observedCapacity, _count = 0, _trackers = {},
        _claimed = false, _failed = false, _closed = false, _busy = false,
    }, ReplicationStateSender)
    local claimed, reason = connection:claimObserved(owner)
    if not claimed then
        local retired, disposed = pcall(ReplicationStateSender.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error(reason, 2)
    end
    owner._claimed = true
    return owner
end

--- Settles a reserved tracker after a definite refusal or uncertain internal failure.
--- @return boolean settled Whether the reservation was safely settled.
--- @return string? reason Stable tracker refusal.
function ReplicationStateSender:_settleActive()
    local active = self._active
    if not active then return true end
    local connection, sequence, tracker = self._connection, active.sequence, active.tracker
    if connection._observedIndex[sequence] then
        local committed, reason = tracker:commit(sequence)
        if not committed then return false, reason end
        self._trackers[sequence] = tracker
        self._count = self._count + 1
    else
        local candidate = connection:getNextPacketSequence()
        local canceled, reason
        if candidate == sequence then canceled, reason = tracker:cancelUnissued(sequence)
        else canceled, reason = tracker:cancel(sequence) end
        if not canceled then return false, reason end
    end
    self._active = nil
    return true
end

--- Reserves, encodes and sends one already authorized entity's selected changes.
--- The bound message codec must accept exactly the tick and complete binary state record.
--- @param entity SyncEntity Authorized authoritative entity.
--- @param codec SyncStateRecord Profile-bound state-record codec.
--- @param tracker SyncPendingChanges Per-view pending-change owner.
--- @param slots integer[] Ordered pending resolved attribute slots.
--- @param id integer Authorized network id.
--- @param generation integer Authorized generation.
--- @param exposure integer Authorized exposure revision.
--- @param audience "owner"|"other" Authorized recipient audience.
--- @param tick integer Authenticated authoritative state tick.
--- @param now number Monotonic active-time observation.
--- @param owner table? Exclusive driver identity, absent for direct use.
--- @return boolean accepted Whether the datagram was accepted.
--- @return integer|string sequence Packet sequence or stable refusal.
--- @return integer? uncertainSequence Sequence retained after uncertain submission.
function ReplicationStateSender:send(entity, codec, tracker, slots, id, generation, exposure, audience, tick, now, owner)
    if self._closed or self._failed then return false, "replication_state_sender_closed" end
    if self._busy or (self._systemOwner and self._systemOwner ~= owner) then
        return false, "replication_state_sender_in_use"
    end
    if self._count >= self._capacity then return false, "replication_state_sender_full" end
    if not Class.isInstance(codec, StateRecord) or not Class.isInstance(tracker, PendingChanges) then
        return false, "invalid_replication_state_sender_input"
    end
    self._busy = true
    local called, accepted, result, uncertain = pcall(ReplicationStateSender._send, self,
        entity, codec, tracker, slots, id, generation, exposure, audience, tick, now)
    if not called then
        self._failed = true
        local sequence = self._active and self._active.sequence
        local recovered, settled, reason = pcall(ReplicationStateSender._settleActive, self)
        self._busy = false
        if not recovered or not settled then
            return false, reason or "replication_state_sender_cleanup_failed", sequence
        end
        if sequence and self._trackers[sequence] then return false, "replication_state_sender_failed", sequence end
        return false, "replication_state_sender_failed"
    end
    self._busy = false
    return accepted, result, uncertain
end

--- Builds and submits a state message after reserving the pending-change snapshot.
--- @param entity SyncEntity Authorized authoritative entity.
--- @param codec SyncStateRecord Selected state-record codec.
--- @param tracker SyncPendingChanges Per-view tracker.
--- @param slots integer[] Ordered pending slots.
--- @param id integer Network id.
--- @param generation integer Entity generation.
--- @param exposure integer Visibility revision.
--- @param audience "owner"|"other" Authorized audience.
--- @param tick integer Authoritative tick.
--- @param now number Active-time observation.
--- @return boolean accepted Whether the datagram was accepted.
--- @return integer|string sequence Packet sequence or stable refusal.
--- @return integer? uncertainSequence Sequence retained after uncertain submission.
function ReplicationStateSender:_send(entity, codec, tracker, slots, id, generation, exposure, audience, tick, now)
    local sequence, reason = self._connection:getNextPacketSequence()
    if sequence == nil then return false, reason end
    local reserved
    reserved, reason = tracker:begin(sequence, slots)
    if not reserved then return false, reason end
    self._active = { sequence = sequence, tracker = tracker }
    local record
    record, reason = codec:encode(entity, id, generation, exposure, slots, audience,
        self._recordWriter, self._valueWriter)
    if record then
        local reset
        reset, reason = self._bodyWriter:reset()
        if reset then
            local encoded
            encoded, reason = self._connection._bindings[self._typeId].codec:write(self._bodyWriter, tick, record)
            if encoded then
                local body = self._bodyWriter:finish()
                local accepted, result, uncertain =
                    self._connection:sendObserved(self._typeId, body, now, sequence, self)
                local settled, failure = self:_settleActive()
                if not settled then
                    self._failed = true
                    if self._connection._observedIndex[sequence] then return false, failure, sequence end
                    return false, failure
                end
                return accepted, result, uncertain
            end
        end
    end
    local settled, failure = self:_settleActive()
    if not settled then self._failed = true; return false, failure end
    return false, reason or "replication_state_encoding_failed"
end

--- Retries settlement after an unexpected failure while retaining the fenced owner.
--- @param owner table? Exclusive driver identity, absent for direct use.
--- @return boolean recovered Whether the active reservation was settled.
--- @return string? reason Retryable tracker or internal failure.
function ReplicationStateSender:recover(owner)
    if self._closed then return false, "replication_state_sender_closed" end
    if self._busy or (self._systemOwner and self._systemOwner ~= owner) then
        return false, "replication_state_sender_in_use"
    end
    self._busy = true
    local called, settled, reason = pcall(ReplicationStateSender._settleActive, self)
    self._busy = false
    if not called then return false, "replication_state_sender_cleanup_failed" end
    return settled, reason
end

--- Routes one observed packet outcome to its original pending-change tracker.
--- @param owner table? Exclusive driver identity, absent for direct use.
--- @return "acked"|"lost"|nil outcome Terminal outcome, absent when unavailable.
--- @return integer|string sequence Original packet sequence or stable refusal.
function ReplicationStateSender:poll(owner)
    if self._closed then return nil, "replication_state_sender_closed" end
    if self._busy or (self._systemOwner and self._systemOwner ~= owner) then
        return nil, "replication_state_sender_in_use"
    end
    self._busy = true
    if not self._outcome then
        local outcome, sequence = self._connection:pollObserved(self)
        if not outcome then self._busy = false; return nil, sequence end
        self._outcome, self._outcomeSequence = outcome, sequence
    end
    local outcome, sequence = self._outcome, self._outcomeSequence
    local tracker = self._trackers[sequence]
    if not tracker then
        self._failed, self._busy = true, false
        return nil, "replication_state_sender_outcome_mismatch"
    end
    local called, resolved, reason = pcall(tracker.resolve, tracker, sequence, outcome)
    if not called or not resolved then
        self._busy = false
        return nil, called and reason or "replication_state_sender_resolution_failed"
    end
    self._trackers[sequence] = nil
    self._count = self._count - 1
    self._outcome, self._outcomeSequence, self._busy = nil, nil, false
    return outcome, sequence
end

--- Releases routing admission after every observed outcome has been consumed.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Outstanding work or retryable accounting refusal.
function ReplicationStateSender:dispose()
    if self._busy or self._systemOwner then return false, "replication_state_sender_in_use" end
    if self._active or self._count > 0 or self._outcome then return false, "replication_state_sender_in_use" end
    self._closed, self._busy = true, true
    if self._claimed then
        local released, reason = self._connection:releaseObserved(self)
        if not released then self._busy = false; return false, reason end
        self._claimed = false
    end
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._busy = false
            return false, (called and type(released) == "table" and released.error)
                or "replication_state_sender_disposal_failed"
        end
        self._reservation = nil
    end
    self._busy = false
    return true
end

return ReplicationStateSender
