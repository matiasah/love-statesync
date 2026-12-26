--- Stages a bounded client baseline before publishing its isolated replica store.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local EntityClass = require("statesync.schema.EntityClass")
local Reader = require("statesync.codec.ByteReader")
local ReplicaStore = require("statesync.replication.ReplicaStore")
local StateRecord = require("statesync.replication.StateRecord")

--- @class SyncBaselineReceiverOptions
--- @field budget SyncBudget Parent accounting scope with items and bytes limits.
--- @field schema SyncSchema Frozen schema used to decode replica classes.
--- @field capacity integer Largest accepted network id.
--- @field worldEpoch integer Authorized world incarnation.
--- @field tick integer Authoritative baseline tick.
--- @field expectedEntities integer Exact number of entities in the baseline.
--- @field maximumLiveEntities integer? Maximum live replicas including catch-up; defaults to expectedEntities.
--- @field maximumCatchupChanges integer? Maximum buffered records; defaults to zero.
--- @field maximumCatchupBytes integer? Maximum retained payload bytes; defaults to zero.

--- @class SyncBaselineChange
--- @field kind "change"|"spawn"|"despawn"|"stateRecord" Record kind.
--- @field id integer? Authorized network id for decoded changes and lifecycle records.
--- @field generation integer? Entity generation for decoded changes and lifecycle records.
--- @field exposure integer? Exposure revision for decoded changes and lifecycle records.
--- @field tick integer Authoritative record tick.
--- @field slots integer[]? Independent ordered attribute slots.
--- @field bytes string? Immutable encoded values.
--- @field class SyncEntityClass? Schema-local class for a spawn.
--- @field audience "owner"|"other"|nil Authorized client audience for a spawn.
--- @field codec SyncStateRecord? Borrowed codec for an encoded state record.

--- @class SyncBaselineReceiver
--- @field private _schema SyncSchema? Retained frozen schema.
--- @field private _schemaRetained boolean Whether the schema dependency is held.
--- @field private _reservation SyncReservation? Parent peak-memory admission.
--- @field private _budget SyncBudget? Private prepaid replica accounting.
--- @field private _store SyncReplicaStore? Staged or published replica store.
--- @field private _parentSlots table<integer, SyncReservation> Parent reservation-count admissions.
--- @field private _slots table<integer, SyncReservation> Pre-admitted entity reservation handles.
--- @field private _expected integer Required complete entity count.
--- @field private _count integer Number of successfully staged entities.
--- @field private _live integer Number of live staged replicas.
--- @field private _maximumLive integer Maximum simultaneously live replicas.
--- @field private _slotNext integer Next unused pre-admitted replica handle.
--- @field private _lifecycleTicks table<integer, integer> Latest installed lifecycle tick per id.
--- @field private _epoch integer Authorized world incarnation.
--- @field private _tick integer Baseline tick.
--- @field private _capacity integer Largest accepted network id.
--- @field private _maximumSlots integer Largest possible attribute selection.
--- @field private _maximumChanges integer Admitted buffered change count.
--- @field private _maximumBytes integer Admitted buffered payload bytes.
--- @field private _catchup SyncBaselineChange[] Buffered changes awaiting publication.
--- @field private _catchupCount integer Number of currently queued changes.
--- @field private _catchupBytes integer Retained queued payload bytes.
--- @field private _catchupNext integer One-based next unapplied change.
--- @field private _stateRecordPending integer Number of queued encoded state records.
--- @field private _state "staging"|"catchup"|"ready"|"failed"|"closed" Lifecycle state.
--- @field private _failure string? Sticky staging failure.
--- @field private _busy boolean Whether staging, catch-up or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local BaselineReceiver = Class.define("SyncBaselineReceiver")

--- Computes conservative per-entity replica charges across all client audiences.
--- @param schema SyncSchema Frozen schema.
--- @return integer items Largest possible record item reservation.
--- @return integer bytes Largest client-visible encoded record.
function BaselineReceiver._maximumRecordCost(schema)
    local maximum, maximumBytes = 4, 0
    for index = 1, schema:getEntityClassCount() do
        local entityClass = assert(schema:getEntityClassAt(index))
        local owner, other = 4, 4
        for slot = 1, entityClass:getResolvedAttributeCount() do
            local _, wireType, audience = entityClass:getResolvedAttribute(slot)
            local items = 4 + 2 * wireType:getMaximumDecodedItems()
            if audience == "all" or audience == "owner" then owner = owner + items end
            if audience == "all" or audience == "others" then other = other + items end
        end
        maximum = math.max(maximum, owner, other)
        local _, bytes = entityClass:getClientFormat():getSizeBounds()
        maximumBytes = math.max(maximumBytes, bytes)
    end
    return maximum, maximumBytes
end

--- Creates a baseline owner or reports finite resource exhaustion.
--- @param options SyncBaselineReceiverOptions Authorized baseline and capacity bounds.
--- @return SyncBaselineReceiver? receiver Empty staging receiver.
--- @return string? reason Stable resource or initialization failure.
function BaselineReceiver:tryNew(options)
    assert(self == BaselineReceiver, "invalid_baseline_receiver_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_baseline_options")
    for key in next, options do
        assert(key == "budget" or key == "schema" or key == "capacity" or key == "worldEpoch"
            or key == "tick" or key == "expectedEntities" or key == "maximumCatchupChanges"
            or key == "maximumCatchupBytes" or key == "maximumLiveEntities", "invalid_baseline_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed
        and options.budget:getLimits():has("items") and options.budget:getLimits():has("bytes"),
        "invalid_baseline_budget")
    local schema = options.schema
    assert(Class.isInstance(schema, Schema) and schema._frozen and not schema._closed,
        "invalid_baseline_schema")
    assert(ReplicaStore._integer(options.capacity, 1, Limits.bootstrap():get("poolItems") / 3),
        "invalid_baseline_capacity")
    assert(ReplicaStore._integer(options.expectedEntities, 0, options.capacity),
        "invalid_baseline_count")
    local maximumLive = options.maximumLiveEntities
    if maximumLive == nil then maximumLive = options.expectedEntities end
    assert(ReplicaStore._integer(maximumLive, options.expectedEntities, options.capacity),
        "invalid_baseline_live_capacity")
    assert(ReplicaStore._integer(options.worldEpoch, 1, Limits.bootstrap():get("sequenceValue")),
        "invalid_baseline_epoch")
    assert(ReplicaStore._integer(options.tick, 0, Limits.bootstrap():get("sequenceValue")),
        "invalid_baseline_tick")
    local maximumChanges = options.maximumCatchupChanges
    local maximumBytes = options.maximumCatchupBytes
    if maximumChanges == nil then maximumChanges = 0 end
    if maximumBytes == nil then maximumBytes = 0 end
    assert(ReplicaStore._integer(maximumChanges, 0, Limits.bootstrap():get("packetSendWindow")),
        "invalid_baseline_catchup_capacity")
    assert(ReplicaStore._integer(maximumBytes, 0, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_baseline_catchup_bytes")
    local maximumSlots = schema._maximumFields
    local recordItems, recordBytes = BaselineReceiver._maximumRecordCost(schema)
    local items = 3 * options.capacity + maximumLive * recordItems
    local admitted = options.budget:reserve({
        items = items + options.capacity + maximumLive + 1 + maximumChanges * (11 + maximumSlots),
        bytes = 2 * maximumLive * recordBytes + maximumBytes,
    })
    if not admitted.ok then return nil, admitted.error end
    local owner = setmetatable({
        _schema = schema, _schemaRetained = false, _reservation = admitted.value,
        _slots = {}, _parentSlots = {}, _expected = options.expectedEntities, _count = 0,
        _live = 0, _maximumLive = maximumLive, _slotNext = 1, _lifecycleTicks = {},
        _epoch = options.worldEpoch, _tick = options.tick, _capacity = options.capacity,
        _maximumSlots = maximumSlots, _maximumChanges = maximumChanges, _maximumBytes = maximumBytes,
        _catchup = {}, _catchupCount = 0, _catchupBytes = 0, _catchupNext = 1, _stateRecordPending = 0,
        _state = "staging", _busy = false,
    }, BaselineReceiver)
    local initialized, reason = pcall(
        BaselineReceiver._initialize, owner, options.budget, items, options.capacity)
    if not initialized or reason then
        local disposed = owner:dispose()
        if not disposed then error(owner, 0) end
        return nil, initialized and reason or "baseline_initialization_failed"
    end
    return owner
end

--- Copies a bounded dense ordered slot list for a queued record.
--- @param slots any Candidate selection.
--- @param allowEmpty boolean Whether an empty selection is permitted.
--- @return integer[]? copied Independent slot selection.
--- @return string? reason Stable validation refusal.
function BaselineReceiver:_copySlots(slots, allowEmpty)
    if type(slots) ~= "table" or getmetatable(slots) ~= nil then
        return nil, "invalid_attribute_slots"
    end
    local count = 0
    for key in next, slots do
        count = count + 1
        if count > self._maximumSlots or not ReplicaStore._integer(key, 1, self._maximumSlots) then
            return nil, "invalid_attribute_slots"
        end
    end
    if count == 0 and not allowEmpty then return nil, "invalid_attribute_slots" end
    local copied, last = {}, 0
    for index = 1, count do
        local slot = rawget(slots, index)
        if not ReplicaStore._integer(slot, last + 1, self._maximumSlots) then
            return nil, "invalid_attribute_slots"
        end
        copied[index], last = slot, slot
    end
    return copied
end

--- Retains a fully validated catch-up record within the admitted limits.
--- @param record SyncBaselineChange Validated owned record.
--- @return boolean queued Whether the record was retained.
--- @return string? reason Sticky capacity failure.
function BaselineReceiver:_enqueue(record)
    local length = record.bytes and #record.bytes or 0
    if self._catchupCount >= self._maximumChanges or length > self._maximumBytes - self._catchupBytes then
        self._state, self._failure = "failed", "baseline_catchup_capacity"
        return false, self._failure
    end
    local tail = (self._catchupNext + self._catchupCount - 1) % self._maximumChanges + 1
    self._catchupCount = self._catchupCount + 1
    self._catchupBytes = self._catchupBytes + length
    self._catchup[tail] = record
    return true
end

--- Queues a caller-authorized post-baseline change without exposing partial state.
--- @param epoch integer World incarnation from the authorized message.
--- @param id integer Bounded network id.
--- @param generation integer Entity generation.
--- @param exposure integer Visibility revision.
--- @param tick integer Authoritative change tick.
--- @param slots integer[] Strictly increasing resolved attribute slots.
--- @param bytes string Complete encoded attribute payload.
--- @return boolean queued Whether the change was retained.
--- @return string? reason Stable refusal; invalid input or overflow fences publication.
function BaselineReceiver:enqueueChange(epoch, id, generation, exposure, tick, slots, bytes)
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state ~= "staging" then return false, "baseline_catchup_sealed" end
    local maximum = Limits.bootstrap():get("sequenceValue")
    if epoch ~= self._epoch or not ReplicaStore._integer(id, 1, self._capacity)
        or not ReplicaStore._integer(generation, 1, maximum)
        or not ReplicaStore._integer(exposure, 1, maximum)
        or not ReplicaStore._integer(tick, 0, maximum)
        or type(slots) ~= "table" or getmetatable(slots) ~= nil or type(bytes) ~= "string" then
        self._state, self._failure = "failed", "invalid_baseline_change"
        return false, self._failure
    end
    local copied, reason = self:_copySlots(slots, false)
    if not copied then
        self._state, self._failure = "failed", reason
        return false, reason
    end
    return self:_enqueue({
        kind = "change", id = id, generation = generation, exposure = exposure, tick = tick,
        slots = copied, bytes = bytes,
    })
end

--- Queues a caller-authenticated encoded state record during staging or catch-up.
--- The caller retains the codec until catch-up completes or the baseline is disposed.
--- @param codec SyncStateRecord Profile-bound codec for this receiver's schema.
--- @param epoch integer Authorized world incarnation.
--- @param tick integer Authenticated authoritative tick.
--- @param bytes string Exact bounded state record.
--- @return boolean queued Whether the record was retained.
--- @return string? reason Stable refusal; invalid input or overflow fences publication.
function BaselineReceiver:enqueueStateRecord(codec, epoch, tick, bytes)
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state ~= "staging" and self._state ~= "catchup" then return false, "baseline_catchup_sealed" end
    if not Class.isInstance(codec, StateRecord) or codec._schema ~= self._schema
        or codec._closed or codec._busy or epoch ~= self._epoch
        or not ReplicaStore._integer(tick, 0, Limits.bootstrap():get("sequenceValue"))
        or type(bytes) ~= "string" then
        self._state, self._failure = "failed", "invalid_baseline_state_record"
        return false, self._failure
    end
    local queued, reason = self:_enqueue({ kind = "stateRecord", tick = tick, bytes = bytes, codec = codec })
    if queued then self._stateRecordPending = self._stateRecordPending + 1 end
    return queued, reason
end

--- Queues a caller-authorized ordered spawn after the baseline tick.
--- @param epoch integer Authorized world incarnation.
--- @param id integer Bounded network id.
--- @param generation integer New entity generation.
--- @param exposure integer Authorized visibility revision.
--- @param tick integer Authoritative spawn tick, later than the baseline.
--- @param entityClass SyncEntityClass Frozen class in this receiver's schema.
--- @param audience "owner"|"other" Authorized client audience.
--- @param slots integer[] Complete audience-visible slots.
--- @param bytes string Complete encoded initial values.
--- @return boolean queued Whether the spawn was retained.
--- @return string? reason Stable refusal; malformed input fences publication.
function BaselineReceiver:enqueueSpawn(epoch, id, generation, exposure, tick, entityClass, audience, slots, bytes)
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state ~= "staging" then return false, "baseline_catchup_sealed" end
    local maximum = Limits.bootstrap():get("sequenceValue")
    if epoch ~= self._epoch or not ReplicaStore._integer(id, 1, self._capacity)
        or not ReplicaStore._integer(generation, 1, maximum)
        or not ReplicaStore._integer(exposure, 1, maximum)
        or not ReplicaStore._integer(tick, self._tick + 1, maximum)
        or not Class.isInstance(entityClass, EntityClass) or entityClass._schema ~= self._schema
        or (audience ~= "owner" and audience ~= "other") or type(bytes) ~= "string" then
        self._state, self._failure = "failed", "invalid_baseline_spawn"
        return false, self._failure
    end
    local copied, reason = self:_copySlots(slots, true)
    if not copied then
        self._state, self._failure = "failed", reason
        return false, reason
    end
    return self:_enqueue({
        kind = "spawn", id = id, generation = generation, exposure = exposure, tick = tick,
        class = entityClass, audience = audience, slots = copied, bytes = bytes,
    })
end

--- Queues a caller-authorized ordered despawn after the baseline tick.
--- @param epoch integer Authorized world incarnation.
--- @param id integer Bounded network id.
--- @param generation integer Current entity generation.
--- @param exposure integer Installed visibility revision.
--- @param tick integer Authoritative despawn tick, later than the baseline.
--- @return boolean queued Whether the despawn was retained.
--- @return string? reason Stable refusal; malformed input fences publication.
function BaselineReceiver:enqueueDespawn(epoch, id, generation, exposure, tick)
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state ~= "staging" then return false, "baseline_catchup_sealed" end
    local maximum = Limits.bootstrap():get("sequenceValue")
    if epoch ~= self._epoch or not ReplicaStore._integer(id, 1, self._capacity)
        or not ReplicaStore._integer(generation, 1, maximum)
        or not ReplicaStore._integer(exposure, 1, maximum)
        or not ReplicaStore._integer(tick, self._tick + 1, maximum) then
        self._state, self._failure = "failed", "invalid_baseline_despawn"
        return false, self._failure
    end
    return self:_enqueue({
        kind = "despawn", id = id, generation = generation, exposure = exposure, tick = tick,
    })
end

--- Releases one unused pre-admitted replica handle before a spawn.
--- @return boolean released Whether a handle is available.
--- @return string? reason Retryable accounting failure.
function BaselineReceiver:_releaseSlot()
    local index = self._slotNext
    local slot = self._slots[index]
    if not slot then return true end
    local called, released = pcall(slot.release, slot)
    if not called or type(released) ~= "table" or not released.ok then
        return false, called and type(released) == "table" and released.error or "baseline_release_failed"
    end
    self._slots[index], self._slotNext = nil, index + 1
    return true
end

--- Retains the schema and pre-admits every entity reservation handle.
--- @param parent SyncBudget Parent accounting scope.
--- @param items integer Prepaid replica-store item capacity.
--- @param capacity integer Largest accepted network id.
--- @return string? reason Stable capacity failure.
function BaselineReceiver:_initialize(parent, items, capacity)
    self._schema:_acquireBinding()
    self._schemaRetained = true
    for index = 1, self._maximumLive + 1 do
        local admitted = parent:reserve({ items = 0 })
        if not admitted.ok then return admitted.error end
        self._parentSlots[index] = admitted.value
    end
    self._budget = Budget:new({
        limits = Limits:new({ items = items }),
        maximumReservations = self._maximumLive + 1,
    })
    local store, reason = ReplicaStore:tryNew({
        budget = self._budget, schema = self._schema, capacity = capacity, worldEpoch = self._epoch,
    })
    if not store then return reason end
    self._store = store
    for index = 1, self._maximumLive do
        local admitted = self._budget:reserve({ items = 0 })
        if not admitted.ok then return admitted.error end
        self._slots[index] = admitted.value
    end
end

--- Stages one complete authorized entity without exposing its values.
--- @param id integer Bounded network id.
--- @param generation integer Entity generation.
--- @param exposure integer Installed visibility revision.
--- @param entityClass SyncEntityClass Frozen class in the retained schema.
--- @param audience "owner"|"other" Caller-authorized client audience.
--- @param slots integer[] Complete audience-visible slots.
--- @param reader SyncByteReader Borrowed value decoder.
--- @param bytes string Complete encoded attribute payload.
--- @return boolean staged Whether the entity was staged.
--- @return string? reason Stable failure; a failed stage cannot be published.
function BaselineReceiver:add(id, generation, exposure, entityClass, audience, slots, reader, bytes)
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state == "catchup" then return false, "baseline_catchup_sealed" end
    if self._state ~= "staging" then return false, "baseline_already_ready" end
    if self._count >= self._expected then
        self._state, self._failure = "failed", "baseline_entity_count_exceeded"
        return false, self._failure
    end
    if audience ~= "owner" and audience ~= "other" then
        self._state, self._failure = "failed", "invalid_baseline_audience"
        return false, self._failure
    end
    local index = self._count + 1
    self._busy = true
    local released, releaseReason = self:_releaseSlot()
    if not released then
        self._state, self._failure, self._busy = "failed", releaseReason or "baseline_release_failed", false
        return false, self._failure
    end
    local stagedCall, staged, reason = pcall(ReplicaStore.spawn, self._store,
        self._epoch, id, generation, exposure, self._tick, entityClass, audience, slots, reader, bytes)
    if not stagedCall then staged, reason = false, "baseline_staging_failed" end
    if not staged then
        self._state, self._failure, self._busy = "failed", reason, false
        return false, reason
    end
    self._count = index
    self._live = self._live + 1
    self._lifecycleTicks[id] = self._tick
    self._busy = false
    return true
end

--- Permanently rejects a baseline after a caller detects invalid framed input.
--- @return boolean rejected Whether the baseline was fenced.
--- @return string? reason Stable lifecycle refusal.
function BaselineReceiver:reject()
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    self._state, self._failure = "failed", "baseline_rejected"
    if self._store then self._store._failed = true end
    return true
end

--- Seals a complete baseline and publishes it only after catch-up finishes.
--- @return boolean ready Whether the complete store is available.
--- @return string? reason Missing entities or an earlier failure.
function BaselineReceiver:finish()
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state == "ready" then return true end
    if self._state == "catchup" then return false, "baseline_catchup_pending" end
    if self._count ~= self._expected then return false, "baseline_incomplete" end
    if self._catchupCount > 0 or self._slotNext <= self._maximumLive then
        self._state = "catchup"
        return false, "baseline_catchup_pending"
    end
    self._state = "ready"
    return true
end

--- Applies one queued record, preserving identity and lifecycle order.
--- @param change SyncBaselineChange Retained authorized record.
--- @param reader SyncByteReader? Borrowed value decoder, unused for despawns.
--- @param valueReader SyncByteReader? Separate decoder for encoded records; defaults to nil.
--- @return boolean applied Whether the record was processed.
--- @return string? reason Stable identity, ordering or capacity failure.
function BaselineReceiver:_applyRecord(change, reader, valueReader)
    if change.kind == "stateRecord" then
        local applied, reason = StateRecord.apply(change.codec, self._store, self._epoch,
            change.tick, change.bytes, reader, valueReader)
        return applied ~= nil, reason
    end
    if change.kind == "change" then
        local applied, reason = ReplicaStore.apply(self._store, self._epoch, change.id,
            change.generation, change.exposure, change.tick, change.slots, reader, change.bytes)
        return applied ~= nil, reason
    end
    if change.tick < (self._lifecycleTicks[change.id] or self._tick) then
        return false, "baseline_lifecycle_out_of_order"
    end
    if change.kind == "spawn" then
        if self._live >= self._maximumLive then return false, "baseline_entity_capacity" end
        local released, releaseReason = self:_releaseSlot()
        if not released then return false, releaseReason end
        local spawned, reason = ReplicaStore.spawn(self._store, self._epoch, change.id,
            change.generation, change.exposure, change.tick, change.class,
            change.audience, change.slots, reader, change.bytes)
        if not spawned then return false, reason end
        self._live = self._live + 1
    else
        local removed, reason = ReplicaStore.despawn(self._store, self._epoch,
            change.id, change.generation, change.exposure)
        if not removed then return false, reason end
        self._live = self._live - 1
    end
    self._lifecycleTicks[change.id] = change.tick
    return true
end

--- Applies one authorized lifecycle record to an already published baseline.
--- @param change SyncBaselineChange Validated spawn or despawn.
--- @param reader SyncByteReader? Borrowed value decoder for a spawn.
--- @return boolean applied Whether the replica lifecycle changed.
--- @return string? reason Stable identity, ordering, capacity or cleanup failure.
function BaselineReceiver:_applyLiveLifecycle(change, reader)
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state ~= "ready" then return false, "baseline_pending" end
    self._busy = true
    local called, applied, reason = pcall(BaselineReceiver._applyRecord, self, change, reader)
    if not called or self._store._failed then
        self._state = "failed"
        self._failure = called and reason or "baseline_live_lifecycle_failed"
        if not self._failure then self._failure = "baseline_live_lifecycle_failed" end
        self._store._failed = true
        self._busy = false
        return false, self._failure
    end
    self._busy = false
    return applied, reason
end

--- Applies an authorized ordered spawn to a published baseline.
--- The caller authorizes the sender, epoch, audience, identity and lifecycle order.
--- @param epoch integer Authorized world incarnation.
--- @param id integer Bounded network ID.
--- @param generation integer New entity generation.
--- @param exposure integer Authorized exposure revision.
--- @param tick integer Authoritative spawn tick, later than the baseline.
--- @param entityClass SyncEntityClass Frozen class in this receiver's schema.
--- @param audience "owner"|"other" Authorized client audience.
--- @param slots integer[] Complete audience-visible slots.
--- @param reader SyncByteReader Borrowed value decoder.
--- @param bytes string Complete encoded initial values.
--- @return boolean applied Whether the spawn became visible.
--- @return string? reason Stable validation or lifecycle refusal.
function BaselineReceiver:applySpawn(epoch, id, generation, exposure, tick, entityClass, audience, slots, reader, bytes)
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state ~= "ready" then return false, "baseline_pending" end
    local maximum = Limits.bootstrap():get("sequenceValue")
    if epoch ~= self._epoch or not ReplicaStore._integer(id, 1, self._capacity)
        or not ReplicaStore._integer(generation, 1, maximum)
        or not ReplicaStore._integer(exposure, 1, maximum)
        or not ReplicaStore._integer(tick, self._tick + 1, maximum)
        or not Class.isInstance(entityClass, EntityClass) or entityClass._schema ~= self._schema
        or (audience ~= "owner" and audience ~= "other") or not Class.isInstance(reader, Reader)
        or type(bytes) ~= "string" then return false, "invalid_baseline_spawn" end
    local copied, reason = self:_copySlots(slots, true)
    if not copied then return false, reason end
    return self:_applyLiveLifecycle({
        kind = "spawn", id = id, generation = generation, exposure = exposure, tick = tick,
        class = entityClass, audience = audience, slots = copied, bytes = bytes,
    }, reader)
end

--- Applies an authorized ordered despawn to a published baseline.
--- @param epoch integer Authorized world incarnation.
--- @param id integer Bounded network ID.
--- @param generation integer Current entity generation.
--- @param exposure integer Installed exposure revision.
--- @param tick integer Authoritative despawn tick, later than the baseline.
--- @return boolean applied Whether the replica was removed.
--- @return string? reason Stable validation or lifecycle refusal.
function BaselineReceiver:applyDespawn(epoch, id, generation, exposure, tick)
    if self._state == "closed" then return false, "baseline_closed" end
    if self._busy then return false, "baseline_in_use" end
    if self._state == "failed" then return false, self._failure end
    if self._state ~= "ready" then return false, "baseline_pending" end
    local maximum = Limits.bootstrap():get("sequenceValue")
    if epoch ~= self._epoch or not ReplicaStore._integer(id, 1, self._capacity)
        or not ReplicaStore._integer(generation, 1, maximum)
        or not ReplicaStore._integer(exposure, 1, maximum)
        or not ReplicaStore._integer(tick, self._tick + 1, maximum) then
        return false, "invalid_baseline_despawn"
    end
    return self:_applyLiveLifecycle({
        kind = "despawn", id = id, generation = generation, exposure = exposure, tick = tick,
    })
end

--- Applies a bounded batch of sealed records before publishing the completed store.
--- @param reader SyncByteReader Borrowed record or value decoder.
--- @param maximumWork integer Maximum records or unused slots to process, from one through schemaBindWork.
--- @param valueReader SyncByteReader? Distinct value decoder required while encoded records remain; defaults to nil.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string processed Count applied or a stable failure reason.
function BaselineReceiver:step(reader, maximumWork, valueReader)
    if self._state == "closed" then return nil, "baseline_closed" end
    if self._busy then return nil, "baseline_in_use" end
    if self._state == "failed" then return nil, self._failure end
    if not Class.isInstance(reader, Reader) then return nil, "invalid_replication_reader" end
    if not ReplicaStore._integer(maximumWork, 1, Limits.bootstrap():get("schemaBindWork")) then
        return nil, "invalid_baseline_catchup_work"
    end
    if self._state == "ready" then return "ready", 0 end
    if self._state ~= "catchup" then return nil, "baseline_not_sealed" end
    if self._stateRecordPending > 0
        and (not Class.isInstance(valueReader, Reader) or valueReader == reader) then
        return nil, "invalid_baseline_record_reader"
    end
    self._busy = true
    local processed = 0
    while processed < maximumWork and self._catchupCount > 0 do
        local change = self._catchup[self._catchupNext]
        local called, applied, reason = pcall(BaselineReceiver._applyRecord, self, change, reader, valueReader)
        if not called or not applied then
            self._state = "failed"
            self._failure = called and reason or "baseline_catchup_failed"
            self._busy = false
            return nil, self._failure
        end
        self._catchupBytes = self._catchupBytes - (change.bytes and #change.bytes or 0)
        if change.kind == "stateRecord" then self._stateRecordPending = self._stateRecordPending - 1 end
        self._catchup[self._catchupNext] = nil
        self._catchupNext = self._catchupNext % self._maximumChanges + 1
        self._catchupCount = self._catchupCount - 1
        processed = processed + 1
    end
    while processed < maximumWork and self._catchupCount == 0
        and self._slotNext <= self._maximumLive do
        local released, reason = self:_releaseSlot()
        if not released then
            self._state, self._failure, self._busy = "failed", reason or "baseline_release_failed", false
            return nil, self._failure
        end
        processed = processed + 1
    end
    if self._catchupCount == 0 and self._slotNext > self._maximumLive then
        self._state = "ready"
    end
    self._busy = false
    return self._state == "ready" and "ready" or "pending", processed
end

--- Borrows the published store while this receiver remains open.
--- @return SyncReplicaStore? store Complete isolated store.
--- @return string? reason Pending, failed or closed refusal.
function BaselineReceiver:getStore()
    if self._state == "closed" then return nil, "baseline_closed" end
    if self._busy then return nil, "baseline_in_use" end
    if self._state == "failed" then return nil, self._failure end
    if self._state ~= "ready" then return nil, "baseline_pending" end
    return self._store
end

--- Releases retained resources while the receiver is fenced and busy.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Retryable release failure.
function BaselineReceiver:_disposeResources()
    if self._store then
        local disposed, reason = self._store:dispose()
        if not disposed then return false, reason end
        self._store = nil
    end
    for index, slot in next, self._slots do
        local released = slot:release()
        if not released.ok then return false, released.error end
        self._slots[index] = nil
    end
    if self._budget then
        local disposed = self._budget:dispose()
        if not disposed.ok then return false, disposed.error end
        self._budget = nil
    end
    if self._schemaRetained then
        self._schema:_releaseBinding()
        self._schemaRetained = false
    end
    self._schema = nil
    for index, slot in next, self._parentSlots do
        local released = slot:release()
        if not released.ok then return false, released.error end
        self._parentSlots[index] = nil
    end
    if self._reservation then
        local released = self._reservation:release()
        if not released.ok then return false, released.error end
        self._reservation = nil
    end
    return true
end

--- Fences the receiver and releases all staged and published resources.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Retryable release failure.
function BaselineReceiver:dispose()
    if self._busy then return false, "baseline_in_use" end
    self._busy = true
    self._state = "closed"
    self._catchup = {}
    self._catchupBytes, self._stateRecordPending = 0, 0
    local called, disposed, reason = pcall(BaselineReceiver._disposeResources, self)
    self._busy = false
    if not called then return false, "baseline_disposal_failed" end
    return disposed, reason
end

return BaselineReceiver
