--- Retains bounded read-only replicas with per-attribute update ordering.

local Class = require("statesync.core.Class")
local ValueCopy = require("statesync.core.ValueCopy")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local EntityClass = require("statesync.schema.EntityClass")
local AttributeCodec = require("statesync.replication.AttributeCodec")

--- @class SyncReplicaStoreOptions
--- @field budget SyncBudget Borrowed resource budget.
--- @field schema SyncSchema Frozen local schema.
--- @field capacity integer Maximum network id and concurrent replicas.
--- @field worldEpoch integer Identity of the world incarnation.

--- @class SyncReplicaRecord
--- @field generation integer Entity generation.
--- @field exposure integer Installed visibility revision.
--- @field audience "owner"|"other"|"server" Recipient category.
--- @field class SyncEntityClass Borrowed frozen declaration.
--- @field values table<integer, any> Decoded values by resolved slot.
--- @field ticks table<integer, integer> Latest installed tick by resolved slot.
--- @field names table<string, integer> Visible attribute names and slots.
--- @field reservation SyncReservation Owned value and staging accounting.

--- @class SyncReplicaStore
--- @field private _budget SyncBudget Borrowed resource budget.
--- @field private _schema SyncSchema Borrowed frozen schema.
--- @field private _capacity integer Largest admitted network id.
--- @field private _epoch integer World incarnation identity.
--- @field private _records table<integer, SyncReplicaRecord> Current replicas by network id.
--- @field private _generations table<integer, integer> Retired and live generation high-water marks.
--- @field private _reservation SyncReservation? Owned index reservation.
--- @field private _pending SyncReservation? Failed spawn reservation retained for cleanup.
--- @field private _closed boolean Whether operations are fenced.
--- @field private _failed boolean Whether failed spawn cleanup fenced the store.
--- @field private _busy boolean Whether decoding or cleanup is active.
local ReplicaStore = Class.define("SyncReplicaStore")

--- Checks a bounded integer without accepting non-finite values.
--- @param value any Candidate value.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether the value is a bounded integer.
function ReplicaStore._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Releases one retained reservation without losing it after a failed cleanup.
--- @param reservation SyncReservation Owned accounting handle.
--- @return boolean released Whether the reservation retired.
--- @return string? reason Stable cleanup failure.
function ReplicaStore._release(reservation)
    local called, result = pcall(reservation.release, reservation)
    if not called or type(result) ~= "table" then return false, "replica_release_failed" end
    if not result.ok then return false, result.error or "replica_release_failed" end
    return true
end

--- Creates a store for one world incarnation.
--- @param options SyncReplicaStoreOptions Schema, epoch and finite capacity.
--- @return SyncReplicaStore store Empty replica store.
function ReplicaStore:new(options)
    local store, reason = ReplicaStore.tryNew(self, options)
    assert(store, reason)
    return store
end

--- Attempts bounded store admission without throwing on exhausted resource capacity.
--- @param options SyncReplicaStoreOptions Schema, epoch and finite capacity.
--- @return SyncReplicaStore? store Empty store when admitted.
--- @return string? reason Stable resource admission failure.
function ReplicaStore:tryNew(options)
    assert(self == ReplicaStore, "invalid_replica_store_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_replica_store_options")
    for key in next, options do
        assert(key == "budget" or key == "schema" or key == "capacity" or key == "worldEpoch",
            "invalid_replica_store_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_replica_store_budget")
    assert(Class.isInstance(options.schema, Schema) and options.schema._frozen and not options.schema._closed,
        "invalid_replica_store_schema")
    assert(ReplicaStore._integer(options.capacity, 1, Limits.bootstrap():get("poolItems") / 3),
        "invalid_replica_store_capacity")
    assert(ReplicaStore._integer(options.worldEpoch, 1, Limits.bootstrap():get("sequenceValue")),
        "invalid_replica_world_epoch")
    local admitted = options.budget:reserve({ items = options.capacity * 3 })
    if not admitted.ok then return nil, admitted.error end
    return setmetatable({
        _budget = options.budget, _schema = options.schema, _capacity = options.capacity,
        _epoch = options.worldEpoch, _records = {}, _generations = {},
        _reservation = admitted.value, _closed = false, _failed = false, _busy = false,
    }, ReplicaStore)
end

--- Validates identity values against this store's incarnation and id range.
--- @param epoch any World incarnation from the message.
--- @param id any Network id.
--- @param generation any Entity generation.
--- @param exposure any Installed visibility revision.
--- @param tick any Authoritative state tick.
--- @return boolean valid Whether all identity values are in range.
--- @return string? reason Stable identity refusal.
function ReplicaStore:_identity(epoch, id, generation, exposure, tick)
    if self._closed then return false, "replica_store_closed" end
    if self._failed then return false, "replica_store_failed" end
    if self._busy then return false, "replica_store_in_use" end
    local maximum = Limits.bootstrap():get("sequenceValue")
    if epoch ~= self._epoch then return false, "replica_world_epoch_mismatch" end
    if not ReplicaStore._integer(id, 1, self._capacity)
        or not ReplicaStore._integer(generation, 1, maximum)
        or not ReplicaStore._integer(exposure, 1, maximum)
        or not ReplicaStore._integer(tick, 0, maximum) then
        return false, "invalid_replica_identity"
    end
    return true
end

--- Admits a complete authorized spawn without publishing partial decoded state.
--- @param epoch integer World incarnation.
--- @param id integer Bounded network id.
--- @param generation integer Never-reused generation for this id.
--- @param exposure integer Visibility revision.
--- @param tick integer Baseline or spawn tick.
--- @param entityClass SyncEntityClass Frozen class in this store's schema.
--- @param audience "owner"|"other"|"server" Recipient category fixed for this exposure.
--- @param slots integer[] Complete audience-visible attribute slots in schema order.
--- @param reader SyncByteReader Borrowed value decoder.
--- @param bytes string Complete encoded attribute payload.
--- @return boolean installed Whether the complete replica became visible.
--- @return string? reason Stable refusal or decoding failure.
function ReplicaStore:spawn(epoch, id, generation, exposure, tick, entityClass, audience, slots, reader, bytes)
    local valid, reason = self:_identity(epoch, id, generation, exposure, tick)
    if not valid then return false, reason end
    if self._records[id] then return false, "replica_already_exists" end
    if generation <= (self._generations[id] or 0) then return false, "stale_replica_generation" end
    if not Class.isInstance(entityClass, EntityClass) or entityClass._schema ~= self._schema then
        return false, "invalid_replica_class"
    end
    local fields, selectionReason = AttributeCodec._select(entityClass, slots, audience, "initial")
    if not fields then return false, selectionReason end
    local expected = 0
    local count = entityClass:getResolvedAttributeCount()
    for index = 1, count do
        local _, _, fieldAudience = entityClass:getResolvedAttribute(index)
        if audience == "server" or fieldAudience == "all"
            or (audience == "owner" and fieldAudience == "owner")
            or (audience == "other" and fieldAudience == "others") then
            expected = expected + 1
            if slots[expected] ~= index then return false, "incomplete_replica_spawn" end
        end
    end
    if expected ~= #fields then return false, "incomplete_replica_spawn" end
    local items = 4 + #fields * 4
    for _, field in ipairs(fields) do items = items + 2 * field.wireType:getMaximumDecodedItems() end
    local admitted = self._budget:reserve({ items = items })
    if not admitted.ok then return false, admitted.error end
    self._pending = admitted.value
    self._busy = true
    local selected = {}
    for index = 1, #fields do selected[index] = slots[index] end
    local called, values, decodeReason = pcall(
        AttributeCodec.decode, entityClass, selected, audience, "initial", reader, bytes)
    if not called then values, decodeReason = nil, "replica_decode_failed" end
    if not values then
        local released, releaseReason = ReplicaStore._release(self._pending)
        if not released then
            self._failed = true
            self._busy = false
            return false, releaseReason
        end
        self._pending = nil
        self._busy = false
        return false, decodeReason
    end
    local record = {
        generation = generation, exposure = exposure, audience = audience, class = entityClass,
        values = {}, ticks = {}, names = {}, reservation = admitted.value,
    }
    for index, field in ipairs(fields) do
        local slot = selected[index]
        record.values[slot], record.ticks[slot], record.names[field.name] = values[index], tick, slot
    end
    self._records[id], self._generations[id] = record, generation
    self._pending = nil
    self._busy = false
    return true
end

--- Applies newer selected attributes after decoding the whole payload.
--- @param epoch integer World incarnation.
--- @param id integer Network id.
--- @param generation integer Expected live generation.
--- @param exposure integer Expected installed visibility revision.
--- @param tick integer Authoritative state tick.
--- @param slots integer[] Changed attribute slots in schema order.
--- @param reader SyncByteReader Borrowed value decoder.
--- @param bytes string Complete encoded attribute payload.
--- @return integer? applied Number of attributes applied; absent on refusal.
--- @return string? reason Stable identity or decoding refusal.
function ReplicaStore:apply(epoch, id, generation, exposure, tick, slots, reader, bytes)
    local valid, reason = self:_identity(epoch, id, generation, exposure, tick)
    if not valid then return nil, reason end
    local record = self._records[id]
    if not record or record.generation ~= generation then return nil, "replica_not_found" end
    if record.exposure ~= exposure then return nil, "replica_exposure_mismatch" end
    local fields, selectionReason = AttributeCodec._select(record.class, slots, record.audience, "change")
    if not fields then return nil, selectionReason end
    local selected = {}
    for index = 1, #fields do selected[index] = slots[index] end
    self._busy = true
    local called, values, decodeReason = pcall(
        AttributeCodec.decode, record.class, selected, record.audience, "change", reader, bytes)
    if not called then values, decodeReason = nil, "replica_decode_failed" end
    if not values then
        self._busy = false
        return nil, decodeReason
    end
    local applied = 0
    for index = 1, values.n do
        local slot = selected[index]
        if tick > record.ticks[slot] then
            record.values[slot], record.ticks[slot] = values[index], tick
            applied = applied + 1
        end
    end
    self._busy = false
    return applied
end

--- Copies a decoded immutable-by-convention value before handing it to a caller.
--- @param value any Decoded scalar or bounded composite value.
--- @return any copy Independent composite or original scalar.
function ReplicaStore._copy(value)
    return ValueCopy.copy(value)
end

--- Reads one visible attribute without exposing retained composite tables.
--- @param epoch integer World incarnation.
--- @param id integer Network id.
--- @param generation integer Expected live generation.
--- @param name string Attribute name.
--- @return any? value Independent value, including nil for an optional attribute.
--- @return string? reason Stable identity or visibility refusal.
function ReplicaStore:get(epoch, id, generation, name)
    if self._closed then return nil, "replica_store_closed" end
    if self._failed then return nil, "replica_store_failed" end
    if self._busy then return nil, "replica_store_in_use" end
    if epoch ~= self._epoch then return nil, "replica_world_epoch_mismatch" end
    if not ReplicaStore._integer(id, 1, self._capacity)
        or not ReplicaStore._integer(generation, 1, Limits.bootstrap():get("sequenceValue")) then
        return nil, "invalid_replica_identity"
    end
    local record = self._records[id]
    if not record or record.generation ~= generation then return nil, "replica_not_found" end
    if type(name) ~= "string" or not record.names[name] then return nil, "replica_attribute_not_visible" end
    return ReplicaStore._copy(record.values[record.names[name]])
end

--- Retires an exact replica and its decoded-value reservation.
--- @param epoch integer World incarnation.
--- @param id integer Network id.
--- @param generation integer Expected live generation.
--- @param exposure integer Expected installed visibility revision.
--- @return boolean removed Whether the replica was removed.
--- @return string? reason Stable identity or cleanup refusal.
function ReplicaStore:despawn(epoch, id, generation, exposure)
    local valid, reason = self:_identity(epoch, id, generation, exposure, 0)
    if not valid then return false, reason end
    local record = self._records[id]
    if not record or record.generation ~= generation then return false, "replica_not_found" end
    if record.exposure ~= exposure then return false, "replica_exposure_mismatch" end
    self._busy = true
    local released, releaseReason = ReplicaStore._release(record.reservation)
    self._busy = false
    if not released then return false, releaseReason end
    self._records[id] = nil
    return true
end

--- Fences the store and releases all owned reservations.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Retryable resource-release failure.
function ReplicaStore:dispose()
    if self._busy then return false, "replica_store_in_use" end
    self._busy = true
    self._closed = true
    if self._pending then
        local released, reason = ReplicaStore._release(self._pending)
        if not released then self._busy = false; return false, reason end
        self._pending = nil
    end
    for id, record in next, self._records do
        local released, reason = ReplicaStore._release(record.reservation)
        if not released then self._busy = false; return false, reason end
        self._records[id] = nil
    end
    if self._reservation then
        local released, reason = ReplicaStore._release(self._reservation)
        if not released then self._busy = false; return false, reason end
        self._reservation = nil
    end
    self._generations = {}
    self._busy = false
    return true
end

return ReplicaStore
