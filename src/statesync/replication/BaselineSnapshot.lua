--- Captures caller-selected entity baselines at one copy-on-write world boundary.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ValueCopy = require("statesync.core.ValueCopy")
local Entity = require("statesync.world.Entity")
local World = require("statesync.world.World")
local Writer = require("statesync.codec.ByteWriter")
local WireType = require("statesync.codec.WireType")
local ArrayType = require("statesync.codec.ArrayType")
local StructType = require("statesync.codec.StructType")
local OptionalType = require("statesync.codec.OptionalType")
local FlagsType = require("statesync.codec.FlagsType")
local BaselineRecord = require("statesync.replication.BaselineRecord")
local ReplicaStore = require("statesync.replication.ReplicaStore")

--- @class SyncBaselineSnapshotOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field world SyncWorld Borrowed authoritative world.
--- @field codec SyncBaselineRecord Borrowed profile-bound record codec.
--- @field writer SyncByteWriter Exclusively borrowed record writer.
--- @field valueWriter SyncByteWriter Distinct exclusively borrowed value writer.
--- @field capacity integer Maximum selected entities.
--- @field maximumBytes integer Maximum retained complete record bytes and pinned values.
--- @field maximumValueItems integer? Maximum total pinned value-tree items; defaults to capacity times schema fields.
--- @field tick integer Caller-selected authoritative boundary tick.

--- @class SyncBaselineSnapshotEntry
--- @field entity SyncEntity Borrowed exact authoritative entity.
--- @field id integer Authorized network identity.
--- @field generation integer Authorized generation.
--- @field exposure integer Authorized exposure revision.
--- @field audience "owner"|"other" Caller-authorized recipient category.
--- @field values table<string, any>? Pinned owned value tree.
--- @field bytes string? Captured complete baseline record.

--- @class SyncBaselineSnapshot
--- @field private _reservation SyncReservation? Owned snapshot accounting.
--- @field private _world SyncWorld Borrowed authoritative world.
--- @field private _codec SyncBaselineRecord Borrowed exact record codec.
--- @field private _writer SyncByteWriter Borrowed output writer.
--- @field private _valueWriter SyncByteWriter Borrowed value writer.
--- @field private _capacity integer Maximum selected entity count.
--- @field private _maximumBytes integer Maximum total declared record sizes.
--- @field private _maximumValueItems integer Maximum total selected value-tree items.
--- @field private _valueItems integer Sum of selected value-tree maxima.
--- @field private _declaredBytes integer Sum of selected record maxima.
--- @field private _bytes integer Captured record bytes.
--- @field private _tick integer Caller-selected boundary tick.
--- @field private _entries SyncBaselineSnapshotEntry[] Selected records in transfer order.
--- @field private _entities table<integer, SyncBaselineSnapshotEntry> Selected world-local identities.
--- @field private _ids table<integer, boolean> Selected network identities.
--- @field private _next integer Next selected record to encode.
--- @field private _state "preparing"|"capturing"|"ready"|"failed"|"closed" Lifecycle state.
--- @field private _failure string? Sticky capture failure.
--- @field private _busy boolean Whether capture or cleanup is active.
local BaselineSnapshot = Class.define("SyncBaselineSnapshot")

--- Bounds caller-shaped values, including flag maps and explicit array counts.
--- @param wireType SyncWireType Qualified immutable declaration.
--- @return integer items Maximum retained value-tree items.
--- @return integer bytes Additional retained flag-name bytes.
function BaselineSnapshot._inputCost(wireType)
    local kind = getmetatable(wireType)
    if kind == FlagsType then
        local bytes = 0
        for index = 1, wireType._count do bytes = bytes + #wireType._names:getValue(index) end
        return 1 + wireType._count, bytes
    end
    if kind == ArrayType then
        local items, bytes = BaselineSnapshot._inputCost(wireType._inner)
        return 2 + wireType._maximum * items, wireType._maximum * bytes
    end
    if kind == StructType then
        local items, bytes = 1, 0
        for index = 1, wireType._format:getFieldCount() do
            local _, child = wireType._format:getField(index)
            local childItems, childBytes = BaselineSnapshot._inputCost(child)
            items, bytes = items + childItems, bytes + childBytes
        end
        return items, bytes
    end
    if kind == OptionalType or WireType.isNamed(wireType) then
        return BaselineSnapshot._inputCost(wireType._inner)
    end
    return wireType:getMaximumDecodedItems(), 0
end

--- Reserves capacity for pinned values and complete encoded records.
--- @param options SyncBaselineSnapshotOptions Explicit world, tick, profile and limits.
--- @return SyncBaselineSnapshot snapshot Empty preparing snapshot.
function BaselineSnapshot:new(options)
    assert(self == BaselineSnapshot and type(options) == "table" and getmetatable(options) == nil,
        "invalid_baseline_snapshot_options")
    for key in next, options do
        assert(key == "budget" or key == "world" or key == "codec" or key == "writer"
            or key == "valueWriter" or key == "capacity" or key == "maximumBytes"
            or key == "maximumValueItems" or key == "tick",
            "invalid_baseline_snapshot_option")
    end
    local budget, world, codec = options.budget, options.world, options.codec
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_baseline_snapshot_budget")
    assert(Class.isInstance(world, World) and not world._closed and not world._disposing,
        "invalid_baseline_snapshot_world")
    assert(Class.isInstance(codec, BaselineRecord) and not codec._closed and codec._schema == world.schema,
        "invalid_baseline_snapshot_codec")
    assert(Class.isInstance(options.writer, Writer) and not options.writer._disposed
        and Class.isInstance(options.valueWriter, Writer) and not options.valueWriter._disposed
        and options.writer ~= options.valueWriter, "invalid_baseline_snapshot_writers")
    assert(ReplicaStore._integer(options.capacity, 1, 256)
        and ReplicaStore._integer(options.maximumBytes, 1, Limits.bootstrap():get("codecBufferBytes"))
        and ReplicaStore._integer(options.tick, 0, Limits.bootstrap():get("sequenceValue")),
        "invalid_baseline_snapshot_capacity")
    local maximumValueItems = options.maximumValueItems
    if maximumValueItems == nil then
        maximumValueItems = math.min(Limits.bootstrap():get("codecDecodedItems"),
            options.capacity * math.max(1, world.schema._maximumFields))
    end
    assert(ReplicaStore._integer(maximumValueItems, 1, Limits.bootstrap():get("codecDecodedItems")),
        "invalid_baseline_snapshot_value_capacity")
    local items = 1 + options.capacity * (10 + world.schema._maximumFields) + 2 * maximumValueItems
    local admitted = Budget.reserve(budget, { items = items, bytes = 2 * options.maximumBytes })
    assert(admitted.ok, "baseline_snapshot_capacity_unavailable")
    return setmetatable({
        _reservation = admitted.value, _world = world, _codec = codec,
        _writer = options.writer, _valueWriter = options.valueWriter,
        _capacity = options.capacity, _maximumBytes = options.maximumBytes,
        _maximumValueItems = maximumValueItems, _valueItems = 0,
        _declaredBytes = 0, _bytes = 0, _tick = options.tick,
        _entries = {}, _entities = {}, _ids = {}, _next = 1, _state = "preparing", _busy = false,
    }, BaselineSnapshot)
end

--- Selects one authorized entity before the boundary is pinned.
--- @param entity SyncEntity Live entity belonging to the selected world and schema.
--- @param id integer Authorized network id.
--- @param generation integer Authorized entity generation.
--- @param exposure integer Authorized exposure revision.
--- @param audience "owner"|"other" Authorized recipient audience.
--- @return boolean added Whether the selection was admitted.
--- @return string? reason Stable identity, lifecycle or capacity refusal.
function BaselineSnapshot:add(entity, id, generation, exposure, audience)
    if self._state ~= "preparing" then return false, "baseline_snapshot_not_preparing" end
    if self._busy then return false, "baseline_snapshot_in_use" end
    local codec = self._codec
    if not Class.isInstance(entity, Entity) or not entity:isAlive() or entity.world ~= self._world
        or entity.class._schema ~= codec._schema
        or not ReplicaStore._integer(id, 1, codec._idMaximum)
        or not ReplicaStore._integer(generation, 1, codec._generationMaximum)
        or not ReplicaStore._integer(exposure, 1, codec._exposureMaximum)
        or (audience ~= "owner" and audience ~= "other") then
        return false, "invalid_baseline_snapshot_entity"
    end
    if self._entities[entity.id] or self._ids[id] then return false, "duplicate_baseline_snapshot_entity" end
    if #self._entries >= self._capacity then return false, "baseline_snapshot_full" end
    if self._world._baselineSnapshot and self._world._baselineSnapshot ~= self then
        return false, "world_baseline_snapshot_in_use"
    end
    local format = entity.class:getFormat()
    local valueItems, inputBytes = 0, 0
    for slot = 1, entity.class:getResolvedAttributeCount() do
        local _, wireType = entity.class:getResolvedAttribute(slot)
        local items, bytes = BaselineSnapshot._inputCost(wireType)
        valueItems, inputBytes = valueItems + items, inputBytes + bytes
    end
    if valueItems > self._maximumValueItems - self._valueItems then
        return false, "baseline_snapshot_values_full"
    end
    local _, maximum = format:getSizeBounds()
    local header = math.ceil((codec._idBits + codec._generationBits + codec._exposureBits + codec._classBits) / 8)
    local charge = maximum + header + inputBytes
    if charge > self._maximumBytes - self._declaredBytes then return false, "baseline_snapshot_bytes_full" end
    if not entity._valuesOwned then
        for slot = 1, entity.class:getResolvedAttributeCount() do
            local name, wireType = entity.class:getResolvedAttribute(slot)
            if not wireType:measure(entity._values[name], 0) then
                return false, "invalid_baseline_snapshot_value"
            end
        end
        if not entity._valueReservation then
            local admitted = Budget.reserve(self._world.entities._budget, { items = math.max(1, 2 * valueItems) })
            if not admitted.ok then return false, "baseline_snapshot_value_capacity_unavailable" end
            entity._valueReservation = admitted.value
        end
        local copied, values = pcall(ValueCopy.copy, entity._values)
        if not copied then return false, "baseline_snapshot_value_copy_failed" end
        entity._values, entity._valuesOwned = values, true
    end
    local entry = { entity = entity, id = id, generation = generation, exposure = exposure, audience = audience }
    self._entries[#self._entries + 1] = entry
    self._entities[entity.id], self._ids[id] = entry, true
    self._world._baselineSnapshot = self
    self._declaredBytes, self._valueItems = self._declaredBytes + charge, self._valueItems + valueItems
    return true
end

--- Pins the boundary without scanning or serializing the selected entities.
--- The caller must invoke this at the declared tick boundary and register catch-up views first.
--- @return boolean started Whether capture began.
--- @return string? reason World or snapshot ownership refusal.
function BaselineSnapshot:begin()
    if self._state ~= "preparing" then return false, "baseline_snapshot_not_preparing" end
    if self._busy then return false, "baseline_snapshot_in_use" end
    if self._world._closed or self._world._disposing then return false, "world_closed" end
    if self._world._baselineSnapshot and self._world._baselineSnapshot ~= self then
        return false, "world_baseline_snapshot_in_use"
    end
    self._world._baselineSnapshot, self._state = self, "capturing"
    return true
end

--- Preserves a selected value table before its first mutation or retirement.
--- @param entity SyncEntity Entity about to change.
--- @return nil
function BaselineSnapshot:_capture(entity)
    local entry = self._entities[entity.id]
    if self._state ~= "capturing" or not entry or entry.entity ~= entity or entry.bytes then return end
    if not entry.values then entry.values = entity._values end
    if entry.values == entity._values then
        local copied = {}
        for name, value in next, entity._values do copied[name] = value end
        entity._values = copied
    end
end

--- Encodes a bounded number of selected records from the pinned boundary.
--- Validated composite values are owned by the entity and copied on read and replacement.
--- @param maximumWork integer Maximum records to encode, from 1 through 256.
--- @return "pending"|"ready"|nil state Capture progress, absent on failure.
--- @return integer|string processed Number encoded or stable failure.
function BaselineSnapshot:step(maximumWork)
    if self._state == "failed" then return nil, self._failure end
    if self._state ~= "capturing" then return nil, "baseline_snapshot_not_capturing" end
    if self._busy then return nil, "baseline_snapshot_in_use" end
    if not ReplicaStore._integer(maximumWork, 1, 256) then return nil, "invalid_baseline_snapshot_work" end
    self._busy = true
    local called, processed, reason = pcall(BaselineSnapshot._step, self, maximumWork)
    if not called then reason = "baseline_snapshot_capture_failed" end
    if reason then
        self._failure, self._state, self._world._baselineSnapshot, self._busy = reason, "failed", nil, false
        return nil, reason
    end
    if self._next > #self._entries then
        self._state, self._world._baselineSnapshot, self._busy = "ready", nil, false
        return "ready", processed
    end
    self._busy = false
    return "pending", processed
end

--- Encodes selected records while the snapshot is fenced.
--- @param maximumWork integer Maximum records in this batch.
--- @return integer processed Number of complete encoded records.
--- @return string? reason Stable capture refusal.
function BaselineSnapshot:_step(maximumWork)
    local processed = 0
    while processed < maximumWork and self._next <= #self._entries do
        local entry = self._entries[self._next]
        if not entry.values then
            if not entry.entity:isAlive() then return processed, "baseline_snapshot_entity_gone" end
            entry.values = entry.entity._values
        end
        local source = Entity:new({ id = entry.entity.id, world = self._world,
            entityClass = entry.entity.class, owner = entry.entity.owner, values = entry.values })
        source._valuesOwned = true
        local bytes, reason = self._codec:encode(source, entry.id, entry.generation, entry.exposure,
            entry.audience, self._writer, self._valueWriter)
        if not bytes then return processed, reason or "baseline_snapshot_capture_failed" end
        if #bytes > self._maximumBytes - self._bytes then
            return processed, "baseline_snapshot_bytes_full"
        end
        entry.bytes, entry.values = bytes, nil
        self._bytes, self._next, processed = self._bytes + #bytes, self._next + 1, processed + 1
    end
    return processed
end

--- Reads one immutable captured record after complete snapshot publication.
--- @param index integer One-based selection order.
--- @return string? bytes Complete profile-bound baseline record.
--- @return string? reason Stable readiness or index refusal.
function BaselineSnapshot:get(index)
    if self._state ~= "ready" then return nil, "baseline_snapshot_not_ready" end
    if not ReplicaStore._integer(index, 1, #self._entries) then return nil, "invalid_baseline_snapshot_index" end
    return self._entries[index].bytes
end

--- Reads the caller-selected boundary tick.
--- @return integer tick Authoritative tick supplied at construction.
function BaselineSnapshot:getTick()
    return self._tick
end

--- Cancels capture or releases immutable records and accounting.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Busy or retryable accounting failure.
function BaselineSnapshot:dispose()
    if self._busy then return false, "baseline_snapshot_in_use" end
    self._busy = true
    if self._world._baselineSnapshot == self then self._world._baselineSnapshot = nil end
    self._state = "closed"
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._busy = false
            return false, (called and type(released) == "table" and released.error)
                or "baseline_snapshot_disposal_failed"
        end
        self._reservation = nil
    end
    self._entries, self._entities, self._ids, self._busy = {}, {}, {}, false
    return true
end

return BaselineSnapshot
