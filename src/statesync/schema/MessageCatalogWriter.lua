--- Incrementally writes message payload catalogs with their complete stream maps.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local ByteWriter = require("statesync.codec.ByteWriter")
local Schema = require("statesync.schema.Schema")

--- @class SyncMessageCatalogWriterOptions
--- @field schema SyncSchema Frozen declaration owner retained while writing.
--- @field writer SyncByteWriter Exclusively borrowed byte-aligned writer.
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field includeServiceEvents boolean? Include service and event payloads in version three; defaults to false.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncMessageCatalogWriter
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _schema SyncSchema? Retained frozen schema.
--- @field private _retained boolean Whether the schema dependency was acquired.
--- @field private _writer SyncByteWriter? Exclusively borrowed output writer.
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _count integer Number of messages.
--- @field private _includeServiceEvents boolean Whether generated service and event payloads are included.
--- @field private _stream integer One-based named stream being written.
--- @field private _streamCount integer Number of named streams in the frozen schema.
--- @field private _message integer One-based message being written.
--- @field private _field integer One-based field being written.
--- @field private _phase "header"|"stream"|"message"|"field"|"ready"|"failed"|"closed" Current state.
--- @field private _failure string? Stable failure after writer refusal.
--- @field private _busy boolean Whether progress or disposal is active.
--- @field private _modes table<SyncDeliveryMode, integer> Fixed version-one delivery codes.
--- @field private _origins table<string, integer> Fixed version-three payload origin codes.
--- @diagnostic disable-next-line: assign-type-mismatch
local MessageCatalogWriter = Class.define("SyncMessageCatalogWriter")
MessageCatalogWriter._modes = { unreliable = 0, sequenced = 1, reliable = 2, ordered = 3 }
MessageCatalogWriter._origins = { message = 0, service_operation = 1, event = 2 }

--- Initializes diagnostics and retains the schema against premature disposal.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function MessageCatalogWriter:_initialize(parent)
    self.logger = LoggerFactory.derive(parent, "MessageCatalogWriter")
    self._schema:_acquireBinding()
    self._retained = true
end

--- Creates a bounded incremental writer without taking ownership of its writer or budget.
--- Constructor cleanup failure throws the fenced owner for an explicit cleanup retry.
--- @param options SyncMessageCatalogWriterOptions Frozen schema and borrowed capabilities.
--- @return SyncMessageCatalogWriter catalog Pending catalog writer.
function MessageCatalogWriter:new(options)
    assert(self == MessageCatalogWriter, "invalid_message_catalog_writer_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_message_catalog_writer_options")
    for key in next, options do
        assert(key == "schema" or key == "writer" or key == "budget" or key == "includeServiceEvents"
            or key == "logger",
            "invalid_message_catalog_writer_option")
    end
    local schema, writer, budget = options.schema, options.writer, options.budget
    assert(Class.isInstance(schema, Schema) and schema._frozen and not schema._closed,
        "message_catalog_requires_frozen_schema")
    assert(Class.isInstance(writer, ByteWriter) and not writer._disposed and not writer._finished
        and writer:ok() and writer:getBitOffset() == 0, "invalid_message_catalog_writer")
    assert(Class.isInstance(budget, Budget) and not budget._disposed and budget:getLimits():has("items"),
        "invalid_message_catalog_budget")
    assert(options.includeServiceEvents == nil or type(options.includeServiceEvents) == "boolean",
        "invalid_generated_message_option")
    local count = schema:_bindingCountFor(options.includeServiceEvents == true)
    assert(count <= Limits.bootstrap():get("schemaMessages"), "generated_message_capacity_exceeded")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _schema = schema, _writer = writer, _retained = false, _count = count,
        _includeServiceEvents = options.includeServiceEvents == true,
        _stream = 1, _streamCount = schema._streamMap:getCounts(),
        _message = 1, _field = 1, _phase = "header", _busy = false,
    }, MessageCatalogWriter)
    local admitted = Budget.reserve(budget, { items = 1 })
    assert(admitted.ok, "message_catalog_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(MessageCatalogWriter._initialize, owner, parent)
    if not initialized then
        if not pcall(MessageCatalogWriter.dispose, owner) then error(owner, 0) end
        error("message_catalog_writer_initialization_failed", 2)
    end
    return owner
end

--- Writes one complete header, stream, message header, or field after capacity preflight.
--- @return string? failure Stable writer or invariant failure.
function MessageCatalogWriter:_advance()
    local writer = self._writer
    if self._phase == "header" then
        local ok, reason = writer:checkCapacity(11)
        if not ok then return reason end
        assert(writer:writeBytes(self._includeServiceEvents and "SMC\3" or "SMC\2"))
        assert(writer:writeUnsigned(self._schema._poolSize, 3))
        assert(writer:writeUnsigned(self._count, 2))
        assert(writer:writeUnsigned(self._streamCount, 2))
        self._phase = "stream"
        return
    end
    if self._phase == "stream" then
        if self._stream > self._streamCount then self._phase = "message"; return end
        local name = assert(self._schema._streamMap:getName(self._stream))
        local ok, reason = writer:checkCapacity(1 + #name)
        if not ok then return reason end
        assert(writer:writeUnsigned(#name, 1))
        assert(writer:writeBytes(name))
        self._stream = self._stream + 1
        return
    end
    if self._phase == "message" then
        if self._message > self._count then self._phase = "ready"; return end
        local origin, definition, owner, mode, stream =
            self._schema:_bindingDefinitionAt(self._message, self._includeServiceEvents)
        local name = definition:getName()
        local streamLength = stream and #stream or 0
        local ownerLength = owner and #owner or 0
        local extra = self._includeServiceEvents and 2 + ownerLength or 0
        local ok, reason = writer:checkCapacity(4 + #name + streamLength + extra)
        if not ok then return reason end
        if self._includeServiceEvents then
            assert(writer:writeUnsigned(MessageCatalogWriter._origins[origin], 1))
            assert(writer:writeUnsigned(ownerLength, 1))
            if owner then assert(writer:writeBytes(owner)) end
        end
        assert(writer:writeUnsigned(#name, 1))
        assert(writer:writeBytes(name))
        assert(writer:writeUnsigned(assert(MessageCatalogWriter._modes[mode]), 1))
        assert(writer:writeUnsigned(streamLength, 1))
        if stream then assert(writer:writeBytes(stream)) end
        local fields = origin == "message" and definition:getFieldCount()
            or origin == "event" and definition:getAttributeCount() or definition:getParameterCount()
        assert(writer:writeUnsigned(fields, 1))
        self._field, self._phase = 1, "field"
        return
    end
    local origin, definition = self._schema:_bindingDefinitionAt(self._message, self._includeServiceEvents)
    local fields = origin == "message" and definition:getFieldCount()
        or origin == "event" and definition:getAttributeCount() or definition:getParameterCount()
    if self._field > fields then
        self._message, self._phase = self._message + 1, "message"
        return
    end
    local name, wireType
    if origin == "message" then name, wireType = definition:getField(self._field)
    elseif origin == "event" then name, wireType = definition:getAttribute(self._field)
    else name, wireType = definition:getParameter(self._field) end
    local signature = wireType:getSignature()
    local ok, reason = writer:checkCapacity(3 + #name + #signature)
    if not ok then return reason end
    assert(writer:writeUnsigned(#name, 1))
    assert(writer:writeBytes(name))
    assert(writer:writeUnsigned(#signature, 2))
    assert(writer:writeBytes(signature))
    self._field = self._field + 1
end

--- Advances a finite number of catalog transitions without finalizing the borrowed writer.
--- @param maximumWork any Number of transitions, from 1 through schemaDescriptorWork.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string processed Number of transitions or a stable failure reason.
function MessageCatalogWriter:step(maximumWork)
    if self._phase == "closed" then return nil, "message_catalog_writer_closed" end
    if self._busy then return nil, "message_catalog_writer_in_use" end
    if self._failure then return nil, self._failure end
    if not Schema._inRange(maximumWork, 1, Limits.bootstrap():get("schemaDescriptorWork")) then
        return nil, "invalid_message_catalog_work"
    end
    if self._phase == "ready" then return "ready", 0 end
    self._busy = true
    local processed = 0
    while processed < maximumWork and self._phase ~= "ready" do
        local called, failure = pcall(MessageCatalogWriter._advance, self)
        if not called then failure = "message_catalog_writer_failed" end
        if failure then
            self._phase, self._failure, self._busy = "failed", failure, false
            return nil, failure
        end
        processed = processed + 1
    end
    self._busy = false
    if self._phase == "ready" then return "ready", processed end
    return "pending", processed
end

--- Releases retained schema and owned accounting in retryable order.
--- @return nil
function MessageCatalogWriter:_retire()
    if self._retained then self._schema:_releaseBinding(); self._retained = false end
    self._schema, self._writer = nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "message_catalog_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences progress and retires only owned resources; cleanup may be retried.
--- @return nil
function MessageCatalogWriter:dispose()
    if self._busy then error("message_catalog_writer_in_use", 2) end
    if not self._reservation then return end
    self._phase, self._busy = "closed", true
    local retired = pcall(MessageCatalogWriter._retire, self)
    self._busy = false
    if not retired then error("message_catalog_writer_disposal_failed", 2) end
end

return MessageCatalogWriter
