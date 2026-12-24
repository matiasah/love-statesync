--- Exchanges bounded complete snapshots for one explicitly assigned authority range.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local EntityClass = require("statesync.schema.EntityClass")
local AttributeCodec = require("statesync.replication.AttributeCodec")
local ReplicaStore = require("statesync.replication.ReplicaStore")

--- @class SyncSnapshotRow
--- @field id integer Statically assigned network id.
--- @field generation integer Non-reused lifecycle generation.
--- @field entity SyncEntity Live authoritative source.

--- @class SyncSnapshotStreamOptions
--- @field budget SyncBudget Borrowed peak staging budget.
--- @field entityClass SyncEntityClass Frozen public entity declaration.
--- @field epoch integer Explicit shared world incarnation.
--- @field authority integer Explicit source authority identifier.
--- @field firstId integer First id assigned to the authority.
--- @field lastId integer Last id assigned to the authority, at most 256.
--- @field maximumBytes integer? Complete snapshot bound; defaults to 1200.

--- @class SyncSnapshotStream
--- @field private _budget SyncBudget Borrowed peak staging budget.
--- @field private _class SyncEntityClass Borrowed frozen declaration.
--- @field private _epoch integer Expected world incarnation.
--- @field private _authority integer Expected authority identity.
--- @field private _first integer First authorized id.
--- @field private _last integer Last authorized id.
--- @field private _maximum integer Complete frame byte bound.
--- @field private _contract string Exact class, field, send and type contract.
--- @field private _slots integer[] All public attribute slots.
--- @field private _reader SyncByteReader Owned frame reader.
--- @field private _writer SyncByteWriter Owned frame writer.
--- @field private _valueReader SyncByteReader Owned attribute reader.
--- @field private _valueWriter SyncByteWriter Owned attribute writer.
--- @field private _store SyncReplicaStore? Current complete snapshot.
--- @field private _retiring SyncReplicaStore? Previous store pending cleanup.
--- @field private _rows table<integer, integer> Current id-to-generation index.
--- @field private _generations table<integer, integer> Lifecycle generation high-water marks.
--- @field private _sequence integer Latest accepted snapshot sequence.
--- @field private _captured integer Latest locally encoded sequence.
--- @field private _closed boolean Whether operations are fenced.
local SnapshotStream = Class.define("SyncSnapshotStream")

--- Validates an unsigned bounded integer.
--- @param value any Candidate value.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether value belongs to the domain.
function SnapshotStream.integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Distinguishes local admission failures from rejected network input.
--- @param reason string? Stable failure code.
--- @return boolean localFailure Whether the host must handle local resource exhaustion.
function SnapshotStream.isResourceFailure(reason)
    return reason == "capacity_exhausted" or reason == "reservation_capacity"
        or reason == "counter_exhausted" or reason == "budget_closed"
end

--- Constructs a fixed-schema, fixed-ownership public snapshot stream.
--- @param options SyncSnapshotStreamOptions Finite profile and borrowed schema.
--- @return SyncSnapshotStream stream Empty stream.
function SnapshotStream:new(options)
    assert(self == SnapshotStream and type(options) == "table", "invalid_snapshot_options")
    for key in next, options do
        assert(key == "budget" or key == "entityClass" or key == "epoch" or key == "authority"
            or key == "firstId" or key == "lastId" or key == "maximumBytes", "invalid_snapshot_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_snapshot_budget")
    local declaration = options.entityClass
    assert(Class.isInstance(declaration, EntityClass), "invalid_snapshot_class")
    local count = assert(declaration:getResolvedAttributeCount())
    assert(SnapshotStream.integer(options.epoch, 1, 4294967295), "invalid_snapshot_epoch")
    assert(SnapshotStream.integer(options.authority, 1, 65535), "invalid_snapshot_authority")
    assert(SnapshotStream.integer(options.firstId, 1, 256)
        and SnapshotStream.integer(options.lastId, options.firstId, 256), "invalid_snapshot_range")
    local maximum = options.maximumBytes or 1200
    assert(SnapshotStream.integer(maximum, 64, 1200), "invalid_snapshot_bytes")
    local slots, parts = {}, { assert(declaration:getName()), "\0" }
    for index = 1, count do
        local name, wireType, audience, send = declaration:getResolvedAttribute(index)
        assert(audience == "all", "snapshot_requires_public_attributes")
        assert(wireType:getInteger64Requirement() ~= "cdata", "snapshot_requires_numeric_values")
        slots[index] = index
        parts[#parts + 1] = #name .. ":" .. name .. ":" .. send .. ":" .. wireType:getSignature()
    end
    local contract = table.concat(parts)
    assert(#contract <= 512 and #contract + 20 <= maximum, "snapshot_contract_capacity")
    local _, valueBytes = declaration:getFormat():getSizeBounds()
    assert(18 + #contract + (options.lastId - options.firstId + 1) * (8 + valueBytes) <= maximum,
        "snapshot_unit_capacity")
    local owner = setmetatable({
        _budget = options.budget, _class = declaration, _epoch = options.epoch,
        _authority = options.authority, _first = options.firstId, _last = options.lastId,
        _maximum = maximum, _contract = contract, _slots = slots, _rows = {}, _generations = {},
        _sequence = 0, _captured = 0, _closed = false,
    }, SnapshotStream)
    local ok, reason = pcall(SnapshotStream._initialize, owner)
    if not ok then
        local disposed = owner:dispose()
        if not disposed then error(owner, 0) end
        error(reason, 0)
    end
    return owner
end

--- Allocates bounded reusable framing workspaces.
--- @return nil
function SnapshotStream:_initialize()
    self._reader = Reader:new({ budget = self._budget, maximumBytes = self._maximum })
    self._writer = Writer:new({ budget = self._budget, capacity = self._maximum })
    self._valueReader = Reader:new({ budget = self._budget, maximumBytes = self._maximum })
    self._valueWriter = Writer:new({ budget = self._budget, capacity = self._maximum })
end

--- Encodes current authoritative rows, including an empty membership snapshot.
--- @param rows SyncSnapshotRow[] Dense rows sorted by network id.
--- @param sequence integer Strictly increasing source sequence.
--- @return string? bytes Complete bounded frame.
--- @return string? reason Stable validation or capacity failure.
function SnapshotStream:capture(rows, sequence)
    if self._closed then return nil, "snapshot_closed" end
    if not SnapshotStream.integer(sequence, self._captured + 1, 4294967295) then
        return nil, "invalid_snapshot_sequence"
    end
    if type(rows) ~= "table" or getmetatable(rows) ~= nil then return nil, "invalid_snapshot_rows" end
    local count = 0
    for key in next, rows do
        count = count + 1
        if count > self._last - self._first + 1
            or not SnapshotStream.integer(key, 1, self._last - self._first + 1) then
            return nil, "snapshot_capacity"
        end
    end
    local writer, last = self._writer, self._first - 1
    writer:reset()
    writer:writeBytes("SSR1")
    writer:writeUnsigned(self._epoch, 4)
    writer:writeUnsigned(self._authority, 2)
    writer:writeUnsigned(sequence, 4)
    writer:writeBlob(self._contract, 2, 512)
    writer:writeUnsigned(count, 2)
    for index = 1, count do
        local row = rawget(rows, index)
        if type(row) ~= "table" or not SnapshotStream.integer(row.id, last + 1, self._last)
            or not SnapshotStream.integer(row.generation, 1, 4294967295)
            or type(row.entity) ~= "table" or row.entity.class ~= self._class then
            return nil, "invalid_snapshot_row"
        end
        local payload, reason = AttributeCodec.encode(row.entity, self._slots, "other", "initial", self._valueWriter)
        if not payload then return nil, reason end
        writer:writeUnsigned(row.id, 2)
        writer:writeUnsigned(row.generation, 4)
        writer:writeBlob(payload, 2, self._maximum)
        if not writer:ok() then return nil, writer:getError() end
        last = row.id
    end
    local bytes, reason = writer:finish()
    if bytes then self._captured = sequence end
    return bytes, reason
end

--- Installs a complete snapshot atomically after caller-side source authorization.
--- @param bytes string Complete received frame.
--- @return boolean installed Whether current state was replaced.
--- @return string? reason Stale, malformed, incompatible or capacity refusal.
function SnapshotStream:receive(bytes)
    if self._closed then return false, "snapshot_closed" end
    if self._retiring then
        local disposed, reason = self._retiring:dispose()
        if not disposed then return false, reason end
        self._retiring = nil
    end
    local reader = self._reader
    local reset, reason = reader:reset(bytes)
    if not reset then return false, reason end
    local magic = reader:readBytes(4)
    local epoch, authority = reader:readUnsigned(4), reader:readUnsigned(2)
    local sequence = reader:readUnsigned(4)
    local contract = reader:readBlob(2, 512)
    local count = reader:readUnsigned(2)
    if not reader:ok() then return false, reader:getError() end
    if magic ~= "SSR1" or epoch ~= self._epoch or authority ~= self._authority
        or contract ~= self._contract then return false, "snapshot_contract_mismatch" end
    if sequence <= self._sequence then return false, "snapshot_stale" end
    if count > self._last - self._first + 1 then return false, "snapshot_capacity" end
    local staged, stagingReason = ReplicaStore:tryNew({
        budget = self._budget, schema = self._class._schema, capacity = self._last, worldEpoch = self._epoch,
    })
    if not staged then return false, stagingReason end
    local rows, last, failure = {}, self._first - 1
    for _ = 1, count do
        local id, generation = reader:readUnsigned(2), reader:readUnsigned(4)
        local payload = reader:readBlob(2, self._maximum)
        if not reader:ok() then failure = reader:getError(); break end
        if not SnapshotStream.integer(id, last + 1, self._last) or generation < 1 then
            failure = "invalid_snapshot_row"; break
        end
        local previous = self._generations[id]
        if previous and (generation < previous or (generation == previous and not self._rows[id])) then
            failure = "stale_snapshot_generation"; break
        end
        local installed, installReason = staged:spawn(
            self._epoch, id, generation, 1, sequence, self._class, "other", self._slots, self._valueReader, payload)
        if not installed then failure = installReason; break end
        rows[id], last = generation, id
    end
    if not failure then
        local finished = reader:finish()
        if not finished.ok then failure = finished.error end
    end
    if failure then
        self._retiring = staged
        local disposed, disposeReason = staged:dispose()
        if not disposed then return false, disposeReason end
        self._retiring = nil
        return false, failure
    end
    self._retiring = self._store
    self._store, self._rows, self._sequence = staged, rows, sequence
    for id, generation in pairs(rows) do self._generations[id] = generation end
    if self._retiring then
        local disposed, disposeReason = self._retiring:dispose()
        if not disposed then return false, disposeReason end
        self._retiring = nil
    end
    return true
end

--- Reads a copied visible attribute from the current complete snapshot.
--- @param id integer Network id in this authority's range.
--- @param name string Attribute name.
--- @return any? value Independent decoded value.
--- @return string? reason Stable absent or closed refusal.
function SnapshotStream:get(id, name)
    if self._closed then return nil, "snapshot_closed" end
    if not SnapshotStream.integer(id, self._first, self._last) then return nil, "invalid_snapshot_id" end
    if not self._store or not self._rows[id] then return nil, "replica_not_found" end
    return self._store:get(self._epoch, id, self._rows[id], name)
end

--- Reads the installed snapshot sequence without advancing work.
--- @return integer sequence Latest sequence, zero before the first snapshot.
function SnapshotStream:getSequence()
    return self._sequence
end

--- Fences the stream and releases all owned staging and codec resources.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Retryable cleanup failure.
function SnapshotStream:dispose()
    self._closed = true
    for _, key in ipairs({ "_retiring", "_store" }) do
        local resource = self[key]
        if resource then
            local disposed, reason = resource:dispose()
            if not disposed then return false, reason end
            self[key] = nil
        end
    end
    for _, key in ipairs({ "_valueReader", "_valueWriter", "_reader", "_writer" }) do
        local resource = self[key]
        if resource then
            local disposed = pcall(resource.dispose, resource)
            if not disposed then return false, "snapshot_codec_cleanup_failed" end
            self[key] = nil
        end
    end
    self._rows, self._generations = {}, {}
    return true
end

return SnapshotStream
