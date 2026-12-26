--- Incrementally writes client-visible entity attributes and operation contracts.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local ByteWriter = require("statesync.codec.ByteWriter")

--- @class SyncEntityCatalogWriterOptions
--- @field schema SyncSchema Frozen source schema.
--- @field writer SyncByteWriter Exclusively borrowed byte-aligned writer.
--- @field budget SyncBudget Borrowed metadata accounting scope.

--- @class SyncEntityCatalogWriter
--- @field private _schema SyncSchema? Retained frozen schema.
--- @field private _retained boolean Whether the schema dependency is held.
--- @field private _writer SyncByteWriter? Borrowed output writer.
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _count integer Number of source entity classes.
--- @field private _entity integer Next one-based class.
--- @field private _field integer Next one-based projected attribute or operation field.
--- @field private _operation integer Next one-based resolved operation.
--- @field private _stream integer Next one-based named stream.
--- @field private _streamCount integer Number of canonical named streams.
--- @field private _phase "header"|"stream"|"entity"|"field"|"operation"|"parameter"|"result"|"ready"|"failed"|"closed" Current state.
--- @field private _failure string? Sticky failure.
--- @field private _busy boolean Whether progress or cleanup is active.
--- @field private _audiences table<string, integer> Fixed client audience codes.
--- @field private _sends table<string, integer> Fixed attribute send-policy codes.
--- @field private _directions table<string, integer> Operation direction codes.
--- @field private _access table<string, integer> Server-operation access codes.
--- @field private _destinations table<string, integer> Client-operation audience codes.
--- @field private _modes table<string, integer> Delivery mode codes.
--- @field private _overflow table<string, integer> Overflow policy codes.
local EntityCatalogWriter = Class.define("SyncEntityCatalogWriter")
EntityCatalogWriter._audiences = { all = 0, owner = 1, others = 2 }
EntityCatalogWriter._sends = { onChange = 0, initial = 1 }
EntityCatalogWriter._directions = { server = 1, clients = 2 }
EntityCatalogWriter._access = { controller = 1, owner = 2, scope = 3 }
EntityCatalogWriter._destinations = { scope = 1, owner = 2, others = 3 }
EntityCatalogWriter._modes = { unreliable = 1, sequenced = 2, reliable = 3, ordered = 4 }
EntityCatalogWriter._overflow = { drop = 1, resync = 2, disconnect = 3 }

--- Creates a bounded staged catalog writer without owning its output writer.
--- Failed constructor cleanup throws the fenced owner for cleanup retry.
--- @param options SyncEntityCatalogWriterOptions Frozen source and bounded capabilities.
--- @return SyncEntityCatalogWriter catalog Pending writer.
function EntityCatalogWriter:new(options)
    assert(self == EntityCatalogWriter and type(options) == "table" and getmetatable(options) == nil,
        "invalid_entity_catalog_writer_options")
    for key in next, options do
        assert(key == "schema" or key == "writer" or key == "budget", "invalid_entity_catalog_writer_option")
    end
    local schema, writer, budget = options.schema, options.writer, options.budget
    assert(Class.isInstance(schema, Schema) and schema._frozen and not schema._closed,
        "entity_catalog_requires_frozen_schema")
    assert(Class.isInstance(writer, ByteWriter) and not writer._disposed and not writer._finished
        and writer:ok() and writer:getBitOffset() == 0, "invalid_entity_catalog_writer")
    assert(Class.isInstance(budget, Budget) and not budget._disposed and budget:getLimits():has("items"),
        "invalid_entity_catalog_budget")
    local admitted = Budget.reserve(budget, { items = 1 })
    assert(admitted.ok, "entity_catalog_capacity_unavailable")
    local owner = setmetatable({
        _schema = schema, _retained = false, _writer = writer, _reservation = admitted.value,
        _count = schema:getEntityClassCount(), _entity = 1, _field = 1, _operation = 1,
        _stream = 1, _streamCount = schema._streamMap:getCounts(),
        _phase = "header", _busy = false,
    }, EntityCatalogWriter)
    local initialized = pcall(Schema._acquireBinding, schema)
    if not initialized then
        local retired = pcall(EntityCatalogWriter.dispose, owner)
        if not retired then error(owner, 0) end
        error("entity_catalog_writer_initialization_failed", 2)
    end
    owner._retained = true
    return owner
end

--- Writes one fully capacity-checked catalog transition.
--- @return string? reason Stable refusal, absent on success.
function EntityCatalogWriter:_advance()
    local writer = self._writer
    if self._phase == "header" then
        local _, pool = self._schema._streamMap:getCounts()
        local ok, reason = writer:checkCapacity(12)
        if not ok then return reason end
        assert(writer:writeBytes("SEC\2"))
        assert(writer:writeUnsigned(self._count, 2))
        assert(writer:writeUnsigned(pool, 4))
        assert(writer:writeUnsigned(self._streamCount, 2))
        self._phase = "stream"
        return
    end
    if self._phase == "stream" then
        if self._stream > self._streamCount then
            self._phase = "entity"
            return
        end
        local name = assert(self._schema._streamMap:getName(self._stream))
        local ok, reason = writer:checkCapacity(1 + #name)
        if not ok then return reason end
        assert(writer:writeUnsigned(#name, 1))
        assert(writer:writeBytes(name))
        self._stream = self._stream + 1
        return
    end
    if self._entity > self._count then self._phase = "ready"; return end
    local entity = assert(self._schema:getEntityClassAt(self._entity))
    if self._phase == "entity" then
        local name, count = entity:getName(), entity:getClientAttributeCount()
        local operations = entity:getResolvedOperationCount()
        local ok, reason = writer:checkCapacity(3 + #name)
        if not ok then return reason end
        assert(writer:writeUnsigned(#name, 1))
        assert(writer:writeBytes(name))
        assert(writer:writeUnsigned(count, 1))
        assert(writer:writeUnsigned(operations, 1))
        self._field, self._operation, self._phase = 1, 1, "field"
        return
    end
    if self._phase == "field" and self._field > entity:getClientAttributeCount() then
        self._phase = "operation"
        return
    end
    if self._phase == "field" then
        local name, wireType, audience, send = entity:getClientAttribute(self._field)
        local signature = wireType:getSignature()
        local ok, reason = writer:checkCapacity(5 + #name + #signature)
        if not ok then return reason end
        assert(writer:writeUnsigned(#name, 1))
        assert(writer:writeBytes(name))
        assert(writer:writeUnsigned(assert(EntityCatalogWriter._audiences[audience]), 1))
        assert(writer:writeUnsigned(assert(EntityCatalogWriter._sends[send]), 1))
        assert(writer:writeUnsigned(#signature, 2))
        assert(writer:writeBytes(signature))
        self._field = self._field + 1
        return
    end
    if self._operation > entity:getResolvedOperationCount() then
        self._entity, self._phase = self._entity + 1, "entity"
        return
    end
    local operation = assert(entity:getResolvedOperation(self._operation))
    if self._phase == "operation" then
        local name = operation:getName()
        local direction, access, audience, mode, stream, rate = operation:getPolicy()
        local results, coalesce, overflow = operation:getDeliveryPolicy()
        local streamLength, coalesceLength = stream and #stream or 0, coalesce and #coalesce or 0
        local size = 12 + #name + streamLength + coalesceLength
            + (rate and 8 or 0) + (coalesce and 1 or 0)
        local ok, reason = writer:checkCapacity(size)
        if not ok then return reason end
        assert(writer:writeUnsigned(#name, 1))
        assert(writer:writeBytes(name))
        assert(writer:writeUnsigned(assert(EntityCatalogWriter._directions[direction]), 1))
        assert(writer:writeUnsigned(access and assert(EntityCatalogWriter._access[access]) or 0, 1))
        assert(writer:writeUnsigned(assert(EntityCatalogWriter._destinations[audience]), 1))
        assert(writer:writeUnsigned(assert(EntityCatalogWriter._modes[mode]), 1))
        assert(writer:writeUnsigned(streamLength, 1))
        if stream then assert(writer:writeBytes(stream)) end
        assert(writer:writeUnsigned(rate and 1 or 0, 1))
        if rate then assert(writer:writeFloat64(rate)) end
        assert(writer:writeUnsigned(results and 1 or 0, 1))
        assert(writer:writeUnsigned(results and results:getFieldCount() or 0, 1))
        assert(writer:writeUnsigned(coalesce and 1 or 0, 1))
        if coalesce then
            assert(writer:writeUnsigned(coalesceLength, 1))
            assert(writer:writeBytes(coalesce))
        end
        assert(writer:writeUnsigned(overflow and assert(EntityCatalogWriter._overflow[overflow]) or 0, 1))
        assert(writer:writeUnsigned(operation:getParameterCount(), 1))
        self._field, self._phase = 1, "parameter"
        return
    end
    local results = operation:getDeliveryPolicy()
    if self._phase == "parameter" and self._field > operation:getParameterCount() then
        self._field, self._phase = 1, "result"
        return
    end
    if self._phase == "result" and (not results or self._field > results:getFieldCount()) then
        self._operation, self._phase = self._operation + 1, "operation"
        return
    end
    local name, wireType
    if self._phase == "parameter" then name, wireType = operation:getParameter(self._field)
    else wireType = select(2, results:getField(self._field)) end
    local signature = wireType:getSignature()
    local ok, reason = writer:checkCapacity(2 + #signature + (name and 1 + #name or 0))
    if not ok then return reason end
    if name then
        assert(writer:writeUnsigned(#name, 1))
        assert(writer:writeBytes(name))
    end
    assert(writer:writeUnsigned(#signature, 2))
    assert(writer:writeBytes(signature))
    self._field = self._field + 1
end

--- Advances a finite number of transitions without finalizing the borrowed writer.
--- @param maximumWork integer Work units from one through schemaDescriptorWork.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string outcome Work performed or stable failure.
function EntityCatalogWriter:step(maximumWork)
    if self._phase == "closed" then return nil, "entity_catalog_writer_closed" end
    if self._busy then return nil, "entity_catalog_writer_in_use" end
    if self._failure then return nil, self._failure end
    if not Schema._inRange(maximumWork, 1, Limits.bootstrap():get("schemaDescriptorWork")) then
        return nil, "invalid_entity_catalog_work"
    end
    if self._phase == "ready" then return "ready", 0 end
    self._busy = true
    local processed = 0
    while processed < maximumWork and self._phase ~= "ready" do
        local called, failure = pcall(EntityCatalogWriter._advance, self)
        if not called then failure = "entity_catalog_writer_failed" end
        if failure then
            self._phase, self._failure, self._busy = "failed", failure, false
            return nil, failure
        end
        processed = processed + 1
    end
    self._busy = false
    return self._phase == "ready" and "ready" or "pending", processed
end

--- Fences the writer and retries release of its schema dependency and accounting.
--- @return nil
function EntityCatalogWriter:dispose()
    if self._busy then error("entity_catalog_writer_in_use", 2) end
    if not self._reservation then return end
    self._phase, self._busy = "closed", true
    if self._retained then Schema._releaseBinding(self._schema); self._retained = false end
    self._schema, self._writer = nil, nil
    local called, result = pcall(self._reservation.release, self._reservation)
    self._busy = false
    if not called or type(result) ~= "table" or not result.ok then
        error("entity_catalog_writer_disposal_failed", 2)
    end
    self._reservation = nil
end

return EntityCatalogWriter
