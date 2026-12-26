--- Encodes and stages one profile-bound client baseline entity record.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Schema = require("statesync.schema.Schema")
local Entity = require("statesync.world.Entity")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local AttributeCodec = require("statesync.replication.AttributeCodec")
local ReplicaStore = require("statesync.replication.ReplicaStore")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")

--- @class SyncBaselineRecordOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field schema SyncSchema Frozen source or reconstructed schema.
--- @field idBits integer Network id width from 1 through 32 bits.
--- @field idMaximum integer Maximum authorized network id.
--- @field generationBits integer Generation width from 1 through 32 bits.
--- @field generationMaximum integer Maximum authorized generation.
--- @field exposureBits integer Exposure width from 1 through 48 bits.
--- @field exposureMaximum integer Maximum authorized exposure revision.
--- @field classBits integer Class id width from 1 through 16 bits.
--- @field classMaximum integer Maximum authorized class id.

--- @class SyncBaselineRecord
--- @field private _schema SyncSchema? Retained frozen schema.
--- @field private _retained boolean Whether the schema dependency is held.
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _idBits integer Selected id width.
--- @field private _idMaximum integer Selected maximum id.
--- @field private _generationBits integer Selected generation width.
--- @field private _generationMaximum integer Selected maximum generation.
--- @field private _exposureBits integer Selected exposure width.
--- @field private _exposureMaximum integer Selected maximum exposure.
--- @field private _classBits integer Selected class width.
--- @field private _classMaximum integer Selected maximum class id.
--- @field private _closed boolean Whether codec use is fenced.
--- @field private _busy boolean Whether encoding, parsing or cleanup is active.
local BaselineRecord = Class.define("SyncBaselineRecord")

--- Checks a nonzero profile field and its inclusive maximum.
--- @param bits any Candidate width.
--- @param maximum any Candidate maximum.
--- @param limit integer Maximum supported width.
--- @return boolean valid Whether the profile field is valid.
function BaselineRecord._profile(bits, maximum, limit)
    return ReplicaStore._integer(bits, 1, limit)
        and ReplicaStore._integer(maximum, 1, 2 ^ bits - 1)
end

--- Creates a bounded codec for one frozen schema and selected identity profile.
--- @param options SyncBaselineRecordOptions Borrowed schema and finite profile.
--- @return SyncBaselineRecord codec Open record codec.
function BaselineRecord:new(options)
    assert(self == BaselineRecord and type(options) == "table" and getmetatable(options) == nil,
        "invalid_baseline_record_options")
    for key in next, options do
        assert(key == "budget" or key == "schema" or key == "idBits" or key == "idMaximum"
            or key == "generationBits" or key == "generationMaximum" or key == "exposureBits"
            or key == "exposureMaximum" or key == "classBits" or key == "classMaximum",
            "invalid_baseline_record_option")
    end
    local schema, budget = options.schema, options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_baseline_record_budget")
    assert(Class.isInstance(schema, Schema) and schema._frozen and not schema._closed,
        "invalid_baseline_record_schema")
    assert(BaselineRecord._profile(options.idBits, options.idMaximum, 32)
        and BaselineRecord._profile(options.generationBits, options.generationMaximum, 32)
        and BaselineRecord._profile(options.exposureBits, options.exposureMaximum, 48)
        and BaselineRecord._profile(options.classBits, options.classMaximum, 16)
        and schema:getEntityClassCount() <= options.classMaximum, "invalid_baseline_record_profile")
    local admitted = Budget.reserve(budget, { items = 9 + 4 * schema._maximumFields })
    assert(admitted.ok, "baseline_record_capacity_unavailable")
    local owner = setmetatable({
        _schema = schema, _retained = false, _reservation = admitted.value,
        _idBits = options.idBits, _idMaximum = options.idMaximum,
        _generationBits = options.generationBits, _generationMaximum = options.generationMaximum,
        _exposureBits = options.exposureBits, _exposureMaximum = options.exposureMaximum,
        _classBits = options.classBits, _classMaximum = options.classMaximum,
        _closed = false, _busy = false,
    }, BaselineRecord)
    local initialized = pcall(Schema._acquireBinding, schema)
    if not initialized then
        if not owner:dispose() then error(owner, 0) end
        error("baseline_record_initialization_failed", 2)
    end
    owner._retained = true
    return owner
end

--- Collects the complete recipient-visible resolved slots in declaration order.
--- @param entityClass SyncEntityClass Frozen source or reconstructed declaration.
--- @param audience "owner"|"other" Authorized recipient audience.
--- @return integer[] slots Complete ordered selection.
function BaselineRecord._slots(entityClass, audience)
    local slots = {}
    for slot = 1, entityClass:getResolvedAttributeCount() do
        local _, _, visible = entityClass:getResolvedAttribute(slot)
        if visible == "all" or (visible == "owner" and audience == "owner")
            or (visible == "others" and audience == "other") then
            slots[#slots + 1] = slot
        end
    end
    return slots
end

--- Encodes one complete authorized entity baseline record.
--- @param entity SyncEntity Live authoritative source.
--- @param id integer Authorized network id.
--- @param generation integer Authorized generation.
--- @param exposure integer Authorized exposure revision.
--- @param audience "owner"|"other" Recipient audience fixed by the caller.
--- @param writer SyncByteWriter Exclusively borrowed record writer.
--- @param valueWriter SyncByteWriter Distinct exclusively borrowed attribute writer.
--- @return string? bytes Exact record bytes, absent on failure.
--- @return string? reason Stable validation or encoding refusal.
function BaselineRecord:encode(entity, id, generation, exposure, audience, writer, valueWriter)
    if self._closed then return nil, "baseline_record_closed" end
    if self._busy then return nil, "baseline_record_in_use" end
    if not Class.isInstance(entity, Entity) or entity.class._schema ~= self._schema
        or not ReplicaStore._integer(id, 1, self._idMaximum)
        or not ReplicaStore._integer(generation, 1, self._generationMaximum)
        or not ReplicaStore._integer(exposure, 1, self._exposureMaximum)
        or (audience ~= "owner" and audience ~= "other")
        or not Class.isInstance(writer, Writer) or not Class.isInstance(valueWriter, Writer)
        or writer == valueWriter then return nil, "invalid_baseline_record" end
    self._busy = true
    local called, bytes, reason = pcall(BaselineRecord._encode, self, entity, id, generation,
        exposure, audience, writer, valueWriter)
    self._busy = false
    if not called then return nil, "baseline_record_encoding_failed" end
    return bytes, reason
end

--- Writes one source record after identity admission.
--- @param entity SyncEntity Live source.
--- @param id integer Authorized network id.
--- @param generation integer Authorized generation.
--- @param exposure integer Authorized exposure revision.
--- @param audience "owner"|"other" Selected recipient audience.
--- @param writer SyncByteWriter Borrowed output writer.
--- @param valueWriter SyncByteWriter Borrowed value writer.
--- @return string? bytes Complete record.
--- @return string? reason Stable encoding refusal.
function BaselineRecord:_encode(entity, id, generation, exposure, audience, writer, valueWriter)
    local classId = entity.class._index
    if not ReplicaStore._integer(classId, 1, self._classMaximum)
        or self._schema:getEntityClassAt(classId) ~= entity.class then
        return nil, "invalid_baseline_record_class"
    end
    local slots = BaselineRecord._slots(entity.class, audience)
    local payload, reason = AttributeCodec.encode(entity, slots, audience, "initial", valueWriter)
    if not payload then return nil, reason end
    local reset, resetReason = writer:reset()
    if not reset then return nil, resetReason end
    writer:writeBits(id, self._idBits)
    writer:writeBits(generation, self._generationBits)
    writer:writeBits(exposure, self._exposureBits)
    writer:writeBits(classId, self._classBits)
    writer:writeBytes(payload)
    return writer:finish()
end

--- Encodes the identity of an authorized entity leaving scope.
--- @param id integer Authorized network ID.
--- @param generation integer Current entity generation.
--- @param exposure integer Installed exposure revision.
--- @param writer SyncByteWriter Exclusively borrowed record writer.
--- @return string? bytes Exact despawn identity bytes.
--- @return string? reason Stable identity or encoding refusal.
function BaselineRecord:encodeDespawn(id, generation, exposure, writer)
    if self._closed then return nil, "baseline_record_closed" end
    if self._busy then return nil, "baseline_record_in_use" end
    if not ReplicaStore._integer(id, 1, self._idMaximum)
        or not ReplicaStore._integer(generation, 1, self._generationMaximum)
        or not ReplicaStore._integer(exposure, 1, self._exposureMaximum)
        or not Class.isInstance(writer, Writer) then return nil, "invalid_baseline_record" end
    self._busy = true
    local called, bytes, reason = pcall(BaselineRecord._encodeDespawn, self, id, generation, exposure, writer)
    self._busy = false
    if not called then return nil, "baseline_record_encoding_failed" end
    return bytes, reason
end

--- Writes one admitted despawn identity using the selected profile.
--- @param id integer Authorized network ID.
--- @param generation integer Current generation.
--- @param exposure integer Installed exposure revision.
--- @param writer SyncByteWriter Borrowed output writer.
--- @return string? bytes Complete identity record.
--- @return string? reason Stable writer refusal.
function BaselineRecord:_encodeDespawn(id, generation, exposure, writer)
    local reset, reason = writer:reset()
    if not reset then return nil, reason end
    writer:writeBits(id, self._idBits)
    writer:writeBits(generation, self._generationBits)
    writer:writeBits(exposure, self._exposureBits)
    return writer:finish()
end

--- Stages one caller-authenticated record and rejects the whole baseline on malformed input.
--- The caller must authorize the sender, recipient audience, schema, profile and baseline boundary.
--- @param receiver SyncBaselineReceiver Staging receiver for this codec's schema.
--- @param audience "owner"|"other" Authorized recipient audience.
--- @param bytes string Exact complete entity record.
--- @param reader SyncByteReader Exclusively borrowed record reader.
--- @param valueReader SyncByteReader Distinct exclusively borrowed value reader.
--- @return boolean staged Whether the entity was staged.
--- @return string? reason Stable parsing, lifecycle or staging refusal.
function BaselineRecord:stage(receiver, audience, bytes, reader, valueReader)
    if self._closed then return false, "baseline_record_closed" end
    if self._busy then return false, "baseline_record_in_use" end
    if not Class.isInstance(receiver, BaselineReceiver) or receiver._schema ~= self._schema
        or (audience ~= "owner" and audience ~= "other") or type(bytes) ~= "string"
        or not Class.isInstance(reader, Reader) or not Class.isInstance(valueReader, Reader)
        or reader == valueReader then return false, "invalid_baseline_record" end
    if receiver._busy then return false, "baseline_in_use" end
    if receiver._state == "failed" then return false, receiver._failure end
    if receiver._state ~= "staging" then return false, "baseline_not_staging" end
    self._busy, receiver._busy = true, true
    local called, record, reason = pcall(BaselineRecord._parse, self, audience, bytes, reader)
    receiver._busy = false
    if not called or not record then
        local rejected, rejectReason = BaselineReceiver.reject(receiver)
        self._busy = false
        if not rejected then return false, rejectReason end
        return false, called and reason or "baseline_record_decoding_failed"
    end
    local stagedCall, staged, stageReason = pcall(BaselineReceiver.add, receiver,
        record.id, record.generation, record.exposure, record.class, audience, record.slots, valueReader, record.bytes)
    self._busy = false
    if not stagedCall then
        local rejected, rejectReason = BaselineReceiver.reject(receiver)
        if not rejected then return false, rejectReason end
        return false, "baseline_record_staging_failed"
    end
    return staged, stageReason
end

--- Fences a published receiver after an ordered lifecycle record fails.
--- @param receiver SyncBaselineReceiver Target of the failed record.
--- @param reason string Failure to report to the caller.
--- @return string reason Original failure or explicit rejection failure.
function BaselineRecord:_rejectLive(receiver, reason)
    if receiver._state == "closed" or receiver._state == "failed" then return reason end
    local called, rejected, failure = pcall(BaselineReceiver.reject, receiver)
    if called and rejected then return reason end
    receiver._state, receiver._failure = "failed", failure or "baseline_record_reject_failed"
    if receiver._store then receiver._store._failed = true end
    return receiver._failure
end

--- Applies one caller-authenticated ordered spawn record to a published baseline.
--- The caller authorizes its sender, audience, tick and position in the lifecycle stream.
--- @param receiver SyncBaselineReceiver Published receiver for this codec's schema.
--- @param tick integer Authoritative spawn tick.
--- @param audience "owner"|"other" Authorized recipient audience.
--- @param bytes string Exact complete entity record.
--- @param reader SyncByteReader Exclusively borrowed record reader.
--- @param valueReader SyncByteReader Distinct exclusively borrowed value reader.
--- @return boolean applied Whether the complete replica became visible.
--- @return string? reason Stable parsing, lifecycle or application refusal.
function BaselineRecord:applySpawn(receiver, tick, audience, bytes, reader, valueReader)
    if self._closed then return false, "baseline_record_closed" end
    if self._busy then return false, "baseline_record_in_use" end
    if not Class.isInstance(receiver, BaselineReceiver) or receiver._schema ~= self._schema
        or (audience ~= "owner" and audience ~= "other") or type(bytes) ~= "string"
        or not Class.isInstance(reader, Reader) or not Class.isInstance(valueReader, Reader)
        or reader == valueReader then return false, "invalid_baseline_record" end
    if receiver._busy then return false, "baseline_in_use" end
    if receiver._state == "failed" then return false, receiver._failure end
    if receiver._state ~= "ready" then return false, "baseline_pending" end
    self._busy, receiver._busy = true, true
    local called, record, reason = pcall(BaselineRecord._parse, self, audience, bytes, reader)
    receiver._busy = false
    if called and record then
        called, record, reason = pcall(BaselineReceiver.applySpawn, receiver, receiver._epoch,
            record.id, record.generation, record.exposure, tick, record.class, audience,
            record.slots, valueReader, record.bytes)
    end
    if not called or not record then
        local failure = called and reason or "baseline_record_spawn_failed"
        failure = self:_rejectLive(receiver, failure or "baseline_record_spawn_failed")
        self._busy = false
        return false, failure
    end
    self._busy = false
    return true
end

--- Applies one caller-authenticated ordered despawn identity to a published baseline.
--- The caller authorizes its sender, tick and position in the lifecycle stream.
--- @param receiver SyncBaselineReceiver Published receiver for this codec's schema.
--- @param tick integer Authoritative despawn tick.
--- @param bytes string Exact complete despawn identity record.
--- @param reader SyncByteReader Exclusively borrowed record reader.
--- @return boolean applied Whether the replica was removed.
--- @return string? reason Stable parsing, lifecycle or application refusal.
function BaselineRecord:applyDespawn(receiver, tick, bytes, reader)
    if self._closed then return false, "baseline_record_closed" end
    if self._busy then return false, "baseline_record_in_use" end
    if not Class.isInstance(receiver, BaselineReceiver) or receiver._schema ~= self._schema
        or type(bytes) ~= "string" or not Class.isInstance(reader, Reader) then
        return false, "invalid_baseline_record"
    end
    if receiver._busy then return false, "baseline_in_use" end
    if receiver._state == "failed" then return false, receiver._failure end
    if receiver._state ~= "ready" then return false, "baseline_pending" end
    self._busy, receiver._busy = true, true
    local called, identity, reason = pcall(BaselineRecord._parseDespawn, self, bytes, reader)
    receiver._busy = false
    if called and identity then
        called, identity, reason = pcall(BaselineReceiver.applyDespawn, receiver, receiver._epoch,
            identity.id, identity.generation, identity.exposure, tick)
    end
    if not called or not identity then
        local failure = called and reason or "baseline_record_despawn_failed"
        failure = self:_rejectLive(receiver, failure or "baseline_record_despawn_failed")
        self._busy = false
        return false, failure
    end
    self._busy = false
    return true
end

--- Parses an exact despawn identity and rejects noncanonical or trailing input.
--- @param bytes string Exact complete despawn identity record.
--- @param reader SyncByteReader Borrowed record reader.
--- @return table? identity Validated ID, generation and exposure.
--- @return string? reason Stable malformed-record refusal.
function BaselineRecord:_parseDespawn(bytes, reader)
    local reset, reason = reader:reset(bytes)
    if not reset then return nil, reason end
    local id = reader:readBits(self._idBits, self._idMaximum)
    local generation = reader:readBits(self._generationBits, self._generationMaximum)
    local exposure = reader:readBits(self._exposureBits, self._exposureMaximum)
    if not reader:ok() then return nil, reader:getError() end
    if not ReplicaStore._integer(id, 1, self._idMaximum)
        or not ReplicaStore._integer(generation, 1, self._generationMaximum)
        or not ReplicaStore._integer(exposure, 1, self._exposureMaximum) then
        return nil, "invalid_baseline_record_identity"
    end
    local finished = reader:finish()
    if not finished.ok then return nil, finished.error end
    return { id = id, generation = generation, exposure = exposure }
end

--- Parses one complete bounded record while baseline staging is fenced.
--- @param audience "owner"|"other" Authorized client audience.
--- @param bytes string Exact record bytes.
--- @param reader SyncByteReader Borrowed record reader.
--- @return table? record Validated metadata and payload.
--- @return string? reason Stable malformed-record refusal.
function BaselineRecord:_parse(audience, bytes, reader)
    local reset, reason = reader:reset(bytes)
    if not reset then return nil, reason end
    local id = reader:readBits(self._idBits, self._idMaximum)
    local generation = reader:readBits(self._generationBits, self._generationMaximum)
    local exposure = reader:readBits(self._exposureBits, self._exposureMaximum)
    local classId = reader:readBits(self._classBits, self._classMaximum)
    if not reader:ok() then return nil, reader:getError() end
    if not ReplicaStore._integer(id, 1, self._idMaximum)
        or not ReplicaStore._integer(generation, 1, self._generationMaximum)
        or not ReplicaStore._integer(exposure, 1, self._exposureMaximum)
        or not ReplicaStore._integer(classId, 1, self._classMaximum) then
        return nil, "invalid_baseline_record_identity"
    end
    local entityClass = self._schema:getEntityClassAt(classId)
    if not entityClass then return nil, "invalid_baseline_record_class" end
    if not reader:skipBytes(0) then return nil, reader:getError() end
    local payload = reader:readBytes(#bytes - reader:getPosition() + 1)
    if not payload then return nil, reader:getError() end
    local finished = reader:finish()
    if not finished.ok then return nil, finished.error end
    return { id = id, generation = generation, exposure = exposure, class = entityClass,
        slots = BaselineRecord._slots(entityClass, audience), bytes = payload }
end

--- Fences the codec and releases retained schema and metadata.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Retryable release failure.
function BaselineRecord:dispose()
    if self._busy then return false, "baseline_record_in_use" end
    self._closed, self._busy = true, true
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._busy = false
            return false, called and type(released) == "table" and released.error
                or "baseline_record_disposal_failed"
        end
        self._reservation = nil
    end
    if self._retained then Schema._releaseBinding(self._schema); self._retained = false end
    self._schema, self._busy = nil, false
    return true
end

return BaselineRecord
