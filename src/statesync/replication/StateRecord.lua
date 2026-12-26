--- Encodes one bounded, profile-selected replica state record without performing authentication.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Schema = require("statesync.schema.Schema")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Entity = require("statesync.world.Entity")
local ReplicaStore = require("statesync.replication.ReplicaStore")
local AttributeCodec = require("statesync.replication.AttributeCodec")

--- @class SyncStateRecordOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field schema SyncSchema Frozen schema.
--- @field idBits integer Network id width from 1 through 32 bits.
--- @field idMaximum integer Maximum authorized network id for this profile.
--- @field generationBits integer Generation width from 1 through 32 bits.
--- @field generationMaximum integer Maximum generation for this profile.
--- @field exposureBits integer Exposure revision width from 1 through 48 bits.
--- @field exposureMaximum integer Maximum exposure revision for this profile.

--- @class SyncStateRecord
--- @field private _schema SyncSchema? Retained frozen schema.
--- @field private _retained boolean Whether the schema dependency is held.
--- @field private _reservation SyncReservation? Owned metadata reservation.
--- @field private _idBits integer Selected network id width.
--- @field private _idMaximum integer Selected maximum network id.
--- @field private _generationBits integer Selected generation width.
--- @field private _generationMaximum integer Selected maximum generation.
--- @field private _exposureBits integer Selected exposure revision width.
--- @field private _exposureMaximum integer Selected maximum exposure revision.
--- @field private _closed boolean Whether codec use is fenced.
--- @field private _busy boolean Whether encoding, application or cleanup is active.
local StateRecord = Class.define("SyncStateRecord")

--- Checks a profile width and its nonzero semantic maximum.
--- @param bits any Candidate width.
--- @param maximum any Candidate maximum.
--- @param limit integer Maximum supported width.
--- @return boolean valid Whether both values form a valid profile field.
function StateRecord._profile(bits, maximum, limit)
    return ReplicaStore._integer(bits, 1, limit)
        and ReplicaStore._integer(maximum, 1, 2 ^ bits - 1)
end

--- Creates a codec for one schema and one selected identity profile.
--- @param options SyncStateRecordOptions Profile and borrowed budget.
--- @return SyncStateRecord codec Open record codec.
function StateRecord:new(options)
    assert(self == StateRecord and type(options) == "table" and getmetatable(options) == nil,
        "invalid_state_record_options")
    for key in next, options do
        assert(key == "budget" or key == "schema" or key == "idBits" or key == "idMaximum"
            or key == "generationBits" or key == "generationMaximum"
            or key == "exposureBits" or key == "exposureMaximum", "invalid_state_record_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_state_record_budget")
    assert(Class.isInstance(options.schema, Schema) and options.schema._frozen and not options.schema._closed,
        "invalid_state_record_schema")
    assert(StateRecord._profile(options.idBits, options.idMaximum, 32)
        and StateRecord._profile(options.generationBits, options.generationMaximum, 32)
        and StateRecord._profile(options.exposureBits, options.exposureMaximum, 48),
        "invalid_state_record_profile")
    local admitted = options.budget:reserve({ items = 1 + 5 * options.schema._maximumFields })
    assert(admitted.ok, "state_record_capacity_unavailable")
    local owner = setmetatable({
        _schema = options.schema, _retained = false, _reservation = admitted.value,
        _idBits = options.idBits, _idMaximum = options.idMaximum,
        _generationBits = options.generationBits, _generationMaximum = options.generationMaximum,
        _exposureBits = options.exposureBits, _exposureMaximum = options.exposureMaximum,
        _closed = false, _busy = false,
    }, StateRecord)
    local called = pcall(options.schema._acquireBinding, options.schema)
    if not called then
        local retired = owner:dispose()
        if not retired then error(owner, 0) end
        error("state_record_initialization_failed", 2)
    end
    owner._retained = true
    return owner
end

--- Encodes one already authorized change into an exact standalone record.
--- @param entity SyncEntity Live authoritative entity from the retained schema.
--- @param id integer Authorized network id.
--- @param generation integer Authorized entity generation.
--- @param exposure integer Authorized exposure revision.
--- @param slots integer[] Ordered changed attribute slots.
--- @param audience "owner"|"other" Authorized client audience.
--- @param writer SyncByteWriter Exclusively borrowed record writer, reset by this call.
--- @param valueWriter SyncByteWriter Distinct exclusively borrowed attribute writer.
--- @return string? bytes Complete record or nil on failure.
--- @return string? reason Stable validation or encoding refusal.
function StateRecord:encode(entity, id, generation, exposure, slots, audience, writer, valueWriter)
    if self._closed then return nil, "state_record_closed" end
    if self._busy then return nil, "state_record_in_use" end
    if not Class.isInstance(entity, Entity) or entity.class._schema ~= self._schema
        or not ReplicaStore._integer(id, 1, self._idMaximum)
        or not ReplicaStore._integer(generation, 1, self._generationMaximum)
        or not ReplicaStore._integer(exposure, 1, self._exposureMaximum)
        or (audience ~= "owner" and audience ~= "other")
        or not Class.isInstance(writer, Writer) or not Class.isInstance(valueWriter, Writer)
        or writer == valueWriter then return nil, "invalid_state_record" end
    local fields, reason = AttributeCodec._select(entity.class, slots, audience, "change")
    if not fields then return nil, reason end
    local selected = {}
    for index = 1, #fields do selected[index] = slots[index] end
    self._busy = true
    local called, bytes, failure = pcall(StateRecord._encode, self, entity, id, generation,
        exposure, selected, audience, writer, valueWriter)
    self._busy = false
    if not called then return nil, "state_record_encoding_failed" end
    return bytes, failure
end

--- Builds one record after all identity and slot selection checks.
--- @param entity SyncEntity Authorized source.
--- @param id integer Profile-valid network id.
--- @param generation integer Profile-valid generation.
--- @param exposure integer Profile-valid exposure revision.
--- @param slots integer[] Independent ordered slot selection.
--- @param audience "owner"|"other" Authorized client audience.
--- @param writer SyncByteWriter Borrowed output writer.
--- @param valueWriter SyncByteWriter Borrowed value writer.
--- @return string? bytes Complete record.
--- @return string? reason Stable encoding failure.
function StateRecord:_encode(entity, id, generation, exposure, slots, audience, writer, valueWriter)
    local payload, reason = AttributeCodec.encode(entity, slots, audience, "change", valueWriter)
    if not payload then return nil, reason end
    local reset, resetReason = writer:reset()
    if not reset then return nil, resetReason end
    writer:writeBits(id, self._idBits)
    writer:writeBits(generation, self._generationBits)
    writer:writeBits(exposure, self._exposureBits)
    local nextSlot = 1
    for slot = 1, entity.class:getResolvedAttributeCount() do
        local _, _, audience = entity.class:getResolvedAttribute(slot)
        if audience ~= "server" then
            local selected = slots[nextSlot] == slot
            writer:writeBool(selected)
            if selected then nextSlot = nextSlot + 1 end
        end
    end
    writer:writeBytes(payload)
    return writer:finish()
end

--- Parses and applies one caller-authenticated complete state record.
--- The caller must authorize the sender, world and packet tick before invoking this method.
--- @param store SyncReplicaStore Existing isolated replica store.
--- @param epoch integer Authorized world incarnation.
--- @param tick integer Authenticated packet tick.
--- @param bytes string Exact record bytes without a following record.
--- @param reader SyncByteReader Exclusively borrowed record reader.
--- @param valueReader SyncByteReader Distinct exclusively borrowed attribute reader.
--- @return integer? applied Number of newer attributes applied, absent on failure.
--- @return string? reason Stable validation, identity or decoding refusal.
function StateRecord:apply(store, epoch, tick, bytes, reader, valueReader)
    if self._closed then return nil, "state_record_closed" end
    if self._busy then return nil, "state_record_in_use" end
    if not Class.isInstance(store, ReplicaStore) or store._schema ~= self._schema
        or type(bytes) ~= "string" or not Class.isInstance(reader, Reader)
        or not Class.isInstance(valueReader, Reader) or reader == valueReader then
        return nil, "invalid_state_record"
    end
    self._busy = true
    local called, applied, reason = pcall(StateRecord._apply, self, store, epoch, tick, bytes, reader, valueReader)
    self._busy = false
    if not called then return nil, "state_record_decoding_failed" end
    return applied, reason
end

--- Parses one complete record before committing a checked replica update.
--- @param store SyncReplicaStore Target replica store.
--- @param epoch integer Authorized world incarnation.
--- @param tick integer Authenticated packet tick.
--- @param bytes string Exact record bytes.
--- @param reader SyncByteReader Borrowed record reader.
--- @param valueReader SyncByteReader Borrowed attribute reader.
--- @return integer? applied Number of attributes applied.
--- @return string? reason Stable parsing or replica refusal.
function StateRecord:_apply(store, epoch, tick, bytes, reader, valueReader)
    local reset, reason = reader:reset(bytes)
    if not reset then return nil, reason end
    local id = reader:readBits(self._idBits, self._idMaximum)
    local generation = reader:readBits(self._generationBits, self._generationMaximum)
    local exposure = reader:readBits(self._exposureBits, self._exposureMaximum)
    if not reader:ok() then return nil, reader:getError() end
    local valid, identityReason = store:_identity(epoch, id, generation, exposure, tick)
    if not valid then return nil, identityReason end
    local record = store._records[id]
    if not record or record.generation ~= generation then return nil, "replica_not_found" end
    if record.exposure ~= exposure then return nil, "replica_exposure_mismatch" end
    local slots = {}
    for slot = 1, record.class:getResolvedAttributeCount() do
        local _, _, audience = record.class:getResolvedAttribute(slot)
        if audience ~= "server" then
            local selected = reader:readBool()
            if not reader:ok() then return nil, reader:getError() end
            if selected then slots[#slots + 1] = slot end
        end
    end
    if not reader:skipBytes(0) then return nil, reader:getError() end
    local payload = reader:readBytes(#bytes - reader:getPosition() + 1)
    if not payload then return nil, reader:getError() end
    local finished = reader:finish()
    if not finished.ok then return nil, finished.error end
    return ReplicaStore.apply(store, epoch, id, generation, exposure, tick, slots, valueReader, payload)
end

--- Fences the codec and releases retained schema and metadata.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Retryable release failure.
function StateRecord:dispose()
    if self._busy then return false, "state_record_in_use" end
    self._closed, self._busy = true, true
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._busy = false
            return false, called and type(released) == "table" and released.error
                or "state_record_disposal_failed"
        end
        self._reservation = nil
    end
    if self._retained then Schema._releaseBinding(self._schema); self._retained = false end
    self._schema, self._busy = nil, false
    return true
end

return StateRecord
