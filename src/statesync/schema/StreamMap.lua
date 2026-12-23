--- Compiles a bounded canonical mapping of application stream names and entity-pool slots.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Identifier = require("statesync.schema.Identifier")

--- @class SyncStreamMapOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field names string[] Dense application stream names, excluding the reserved "entity" selector.
--- @field poolSize integer? Number of entity-pool slots; defaults to zero.
--- @field maxStreams integer? Total stream count including control; defaults to 4096.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncStreamMap
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned name-slot and name-byte reservation.
--- @field private _names string[]? Names in canonical byte order, absent after retirement begins.
--- @field private _count integer Number of named application streams.
--- @field private _poolSize integer Number of entity-pool slots.
--- @field private _maxStreams integer Configured total stream limit including control.
--- @field private _nameBytes integer Total admitted UTF-8 name bytes.
--- @field private _closed boolean Whether lookups have been fenced.
--- @field private _retiring boolean Whether cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local StreamMap = Class.define("SyncStreamMap")

--- Checks a nonempty bounded UTF-8 identifier without accepting Unicode control characters.
--- @param name any Candidate stream name.
--- @return boolean valid Whether it is a nonreserved valid identifier.
function StreamMap._validName(name)
    return name ~= "entity" and Identifier.valid(name, Limits.bootstrap():get("schemaStreamNameBytes"))
end

--- Compares UTF-8 byte sequences independently of the host locale.
--- @param left string Valid UTF-8 name.
--- @param right string Valid UTF-8 name.
--- @return boolean less Whether left precedes right in unsigned byte order.
function StreamMap._less(left, right)
    return Identifier.less(left, right)
end

--- Copies, orders and checks declarations before obtaining the diagnostic handle.
--- @param names string[] Validated dense caller-owned names.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function StreamMap:_initialize(names, parent)
    for index = 1, self._count do self._names[index] = names[index] end
    table.sort(self._names, StreamMap._less)
    for index = 2, self._count do
        if self._names[index] == self._names[index - 1] then error("duplicate_stream_name", 0) end
    end
    self.logger = LoggerFactory.derive(parent, "StreamMap")
end

--- Compiles an independent canonical map, reserving its complete retained name capacity first.
--- Constructor rollback failure throws the fenced owner for explicit cleanup retry.
--- @param options SyncStreamMapOptions Borrowed budget and finite declarations.
--- @return SyncStreamMap map Immutable mapping until disposal.
function StreamMap:new(options)
    assert(self == StreamMap, "invalid_stream_map_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_stream_map_options")
    for key in next, options do
        assert(key == "budget" or key == "names" or key == "poolSize"
            or key == "maxStreams" or key == "logger", "invalid_stream_map_option")
    end
    local budget, names = options.budget, options.names
    assert(Class.isInstance(budget, Budget), "invalid_stream_map_budget")
    assert(type(names) == "table" and getmetatable(names) == nil, "invalid_stream_names")
    local poolSize, maxStreams = options.poolSize, options.maxStreams
    if poolSize == nil then poolSize = 0 end
    if maxStreams == nil then maxStreams = 4096 end
    assert(type(maxStreams) == "number" and maxStreams >= 1 and maxStreams <= 16777216
        and maxStreams % 1 == 0, "invalid_stream_capacity")
    assert(type(poolSize) == "number" and poolSize >= 0 and poolSize < maxStreams
        and poolSize % 1 == 0, "invalid_stream_pool_size")
    local count, bytes = 0, 0
    for key, name in next, names do
        count = count + 1
        assert(count <= Limits.bootstrap():get("schemaNamedStreams")
            and type(key) == "number" and key >= 1
            and key <= Limits.bootstrap():get("schemaNamedStreams") and key % 1 == 0,
            "invalid_stream_names")
        assert(StreamMap._validName(name), "invalid_stream_name")
        bytes = bytes + #name
    end
    for index = 1, count do assert(rawget(names, index) ~= nil, "invalid_stream_names") end
    assert(1 + count + poolSize <= maxStreams, "stream_capacity_exceeded")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local map = setmetatable({
        _names = {}, _count = count, _poolSize = poolSize, _maxStreams = maxStreams,
        _nameBytes = bytes, _closed = false, _retiring = false,
    }, StreamMap)
    local admitted = Budget.reserve(budget, { items = count + 1, bytes = bytes })
    assert(admitted.ok, "stream_map_capacity_unavailable")
    map._reservation = admitted.value
    local initialized, reason = pcall(StreamMap._initialize, map, names, parent)
    if not initialized then
        local retired = pcall(StreamMap.dispose, map)
        if not retired then error(map, 0) end
        if reason == "duplicate_stream_name" then error(reason, 2) end
        error("stream_map_initialization_failed", 2)
    end
    return map
end

--- Finds a canonical application stream ID without allocating or changing the mapping.
--- @param name any Candidate UTF-8 stream name.
--- @return integer? id One-based application stream ID, absent on failure.
--- @return string? reason Stable invalid-name, missing-name or closed reason.
function StreamMap:getId(name)
    if self._closed then return nil, "stream_map_closed" end
    if not StreamMap._validName(name) then return nil, "invalid_stream_name" end
    local first, last = 1, self._count
    while first <= last do
        local middle = math.floor((first + last) / 2)
        local candidate = self._names[middle]
        if candidate == name then return middle end
        if StreamMap._less(candidate, name) then first = middle + 1 else last = middle - 1 end
    end
    return nil, "stream_name_not_found"
end

--- Finds a name by its assigned application stream ID.
--- @param id any One-based named stream ID.
--- @return string? name Canonical name, absent on invalid or closed lookup.
--- @return string? reason Stable invalid-id or closed reason.
function StreamMap:getName(id)
    if self._closed then return nil, "stream_map_closed" end
    if type(id) ~= "number" or id < 1 or id > self._count or id % 1 ~= 0 then
        return nil, "invalid_named_stream_id"
    end
    return self._names[id]
end

--- Resolves an entity-pool slot without hashing an entity identity.
--- @param index any Zero-based entity-pool slot index.
--- @return integer? id Assigned stream ID, absent on invalid or closed lookup.
--- @return string? reason Stable invalid-slot or closed reason.
function StreamMap:getPoolId(index)
    if self._closed then return nil, "stream_map_closed" end
    if type(index) ~= "number" or index < 0 or index >= self._poolSize or index % 1 ~= 0 then
        return nil, "invalid_stream_pool_slot"
    end
    return self._count + 1 + index
end

--- Inspects counts and byte admission without exposing mutable declaration storage.
--- @return integer? named Number of named streams, absent after retirement begins.
--- @return integer|string pool Number of entity-pool slots or a closed reason.
--- @return integer? total Number of streams including control.
--- @return integer? maximum Configured total-stream ceiling.
--- @return integer? bytes Admitted name bytes.
function StreamMap:getCounts()
    if self._closed then return nil, "stream_map_closed" end
    return self._count, self._poolSize, 1 + self._count + self._poolSize, self._maxStreams, self._nameBytes
end

--- Fences lookups and releases owned names, diagnostics and capacity with retryable cleanup.
--- @return nil
function StreamMap:dispose()
    if self._retiring then error("stream_map_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._retiring = true, true
    local retired = pcall(StreamMap._retire, self)
    self._retiring = false
    if not retired then error("stream_map_disposal_failed", 2) end
end

--- Releases retained names and owned capabilities without touching borrowed parents.
--- @return nil
function StreamMap:_retire()
    self._names = nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "stream_map_reservation_release_failed")
        self._reservation = nil
    end
end

return StreamMap
