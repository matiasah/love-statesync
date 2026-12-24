--- Incrementally compiles one local frozen message schema into per-owner codecs and IDs.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Compiler = require("statesync.codec.FormatCompiler")
local Identifier = require("statesync.schema.Identifier")
local Schema = require("statesync.schema.Schema")

--- @class SyncMessageBindingOptions
--- @field schema SyncSchema Borrowed frozen schema, retained until this binding retires.
--- @field budget SyncBudget Borrowed items accounting scope for metadata and codecs.
--- @field maximumTypeId integer Greatest selected message-type ID, including reserved IDs.
--- @field maximumUnreliableBytes integer Maximum permitted unreliable/sequenced body bytes.
--- @field maximumReliableBytes integer Maximum permitted reliable/ordered body bytes.
--- @field includeServiceEvents boolean? Include service operations and typed events; defaults to false.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncMessageBindingEntry
--- @field name string Frozen semantic message name.
--- @field mode SyncDeliveryMode Frozen delivery property.
--- @field stream string? Named stream or entity-pool selector.
--- @field streamId integer? Canonical ID for a named stream, absent for entity selector.
--- @field codec SyncCompiledCodec Owned per-binding compiled format.
--- @field origin "message"|"service_operation"|"event" Declaration kind.
--- @field owner string? Service name for a generated service operation.

--- @class SyncMessageBinding
--- @field protected logger SyncLogger? Owned diagnostic handle until cleanup.
--- @field private _schema SyncSchema? Retained frozen schema until cleanup.
--- @field private _schemaRetained boolean Whether the schema dependency is acquired.
--- @field private _budget SyncBudget Borrowed plan accounting scope.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _compiler SyncFormatCompiler? Owned incremental format compiler.
--- @field private _pendingCodec SyncCompiledCodec? Compiled codec awaiting publication or cleanup.
--- @field private _entries table<integer, SyncMessageBindingEntry|false>? Preallocated binding slots.
--- @field private _count integer Number of messages included in this binding.
--- @field private _includeServiceEvents boolean Whether service operations and events are included.
--- @field private _compiled integer Number of staged compiled entries.
--- @field private _maximumUnreliableBytes integer Selected unreliable body limit.
--- @field private _maximumReliableBytes integer Selected reliable body limit.
--- @field private _ready boolean Whether all entries were compiled and published.
--- @field private _failure string? Stable failure, absent until compilation fails.
--- @field private _closed boolean Whether all lookups and progress are fenced.
--- @field private _busy boolean Whether compilation or retirement is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local MessageBinding = Class.define("SyncMessageBinding")

--- Initializes fixed slots, diagnostics, schema retention and the owned compiler.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function MessageBinding:_initialize(parent)
    for index = 1, self._count do self._entries[index] = false end
    self.logger = LoggerFactory.derive(parent, "MessageBinding")
    self._schema:_acquireBinding()
    self._schemaRetained = true
    local created, compiler = pcall(Compiler.new, Compiler, { budget = self._budget, logger = self.logger })
    if not created then
        if Class.isInstance(compiler, Compiler) then self._compiler = compiler end
        error(compiler, 0)
    end
    self._compiler = compiler
end

--- Creates a pending binding, reserving metadata before compiling any message.
--- Constructor cleanup failure throws the fenced owner for explicit retry.
--- @param options SyncMessageBindingOptions Frozen local schema, selected profile and budget.
--- @return SyncMessageBinding binding Pending independently owned binding.
function MessageBinding:new(options)
    assert(self == MessageBinding, "invalid_message_binding_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_message_binding_options")
    for key in next, options do
        assert(key == "schema" or key == "budget" or key == "maximumTypeId"
            or key == "maximumUnreliableBytes" or key == "maximumReliableBytes"
            or key == "includeServiceEvents" or key == "logger",
            "invalid_message_binding_option")
    end
    local schema, budget = options.schema, options.budget
    assert(Class.isInstance(schema, Schema) and not schema._closed and schema._frozen,
        "message_binding_requires_frozen_schema")
    assert(Class.isInstance(budget, Budget) and not budget._disposed and budget:getLimits():has("items"),
        "invalid_message_binding_budget")
    assert(Schema._inRange(options.maximumTypeId, 15, 4294967295), "invalid_message_type_maximum")
    assert(Schema._inRange(options.maximumUnreliableBytes, 0, Limits.bootstrap():get("bootstrapDatagramBytes")),
        "invalid_unreliable_body_maximum")
    assert(Schema._inRange(options.maximumReliableBytes, 0, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_reliable_body_maximum")
    assert(options.includeServiceEvents == nil or type(options.includeServiceEvents) == "boolean",
        "invalid_generated_message_option")
    local count = schema._count
    if options.includeServiceEvents then
        count = count + schema._eventCount
        for index = 1, schema._serviceCount do count = count + schema._services[index]._operationCount end
        assert(count <= Limits.bootstrap():get("schemaMessages"), "generated_message_capacity_exceeded")
    end
    assert(count <= options.maximumTypeId - 15, "message_type_capacity_exceeded")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _schema = schema, _schemaRetained = false, _budget = budget, _entries = {}, _count = count,
        _compiled = 0, _includeServiceEvents = options.includeServiceEvents == true,
        _maximumUnreliableBytes = options.maximumUnreliableBytes,
        _maximumReliableBytes = options.maximumReliableBytes, _ready = false, _closed = false, _busy = false,
    }, MessageBinding)
    local admitted = Budget.reserve(budget, { items = 1 + 7 * count })
    assert(admitted.ok, "message_binding_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(MessageBinding._initialize, owner, parent)
    if not initialized then
        if not pcall(MessageBinding.dispose, owner) then error(owner, 0) end
        error("message_binding_initialization_failed", 2)
    end
    return owner
end

--- Resolves one frozen explicit or generated declaration in stable binding order.
--- @param index integer One-based message position.
--- @return string origin Declaration kind.
--- @return SyncMessageType|SyncOperation|SyncEventType definition Frozen declaration.
--- @return string? owner Semantic service name for a service operation.
--- @return SyncDeliveryMode mode Frozen delivery mode.
--- @return string? stream Named selector, entity selector or nil.
--- @return SyncFormat format Borrowed positional payload format.
function MessageBinding:_definitionAt(index)
    if index <= self._schema._count then
        local definition = assert(self._schema:getMessageAt(index))
        local mode, stream = definition:getDelivery()
        return "message", definition, nil, mode, stream, assert(definition:getFormat())
    end
    assert(self._includeServiceEvents, "generated_message_index_invariant")
    index = index - self._schema._count
    for serviceIndex = 1, self._schema._serviceCount do
        local service = self._schema._services[serviceIndex]
        if index <= service._operationCount then
            local operation = service._operations[index]
            local _, _, _, mode, stream = operation:getPolicy()
            return "service_operation", operation, service:getName(), mode, stream,
                assert(operation:getFormat())
        end
        index = index - service._operationCount
    end
    local event = assert(self._schema._events[index], "generated_message_index_invariant")
    local _, mode, stream = event:getPolicy()
    return "event", event, nil, mode, stream, assert(event:getFormat())
end

--- Compiles at most the requested number of definitions without publishing partial bindings.
--- @param maximumWork any Positive message count through 32 for this explicit progress call.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string processed Count compiled in this call or stable failure reason.
function MessageBinding:step(maximumWork)
    if self._closed then return nil, "message_binding_closed" end
    if self._busy then return nil, "message_binding_in_use" end
    if self._failure then return nil, self._failure end
    if not Schema._inRange(maximumWork, 1, Limits.bootstrap():get("schemaBindWork")) then
        return nil, "invalid_message_binding_work"
    end
    if self._ready then return "ready", 0 end
    self._busy = true
    local called, processed, failure = pcall(MessageBinding._compile, self, maximumWork)
    self._busy = false
    if not called then
        self._failure = "message_binding_compile_failed"
        return nil, self._failure
    end
    if failure then self._failure = failure; return nil, failure end
    if self._compiled == self._count then self._ready = true; return "ready", processed end
    return "pending", processed
end

--- Stages a bounded batch of codec plans and captured routing metadata.
--- @param maximumWork integer Admitted maximum definitions for this call.
--- @return integer processed Successfully staged definitions.
--- @return string? failure Stable profile or codec admission failure.
function MessageBinding:_compile(maximumWork)
    local processed = 0
    while self._compiled < self._count and processed < maximumWork do
        local index = self._compiled + 1
        local origin, definition, owner, mode, stream, format = self:_definitionAt(index)
        local _, maximum = format:getSizeBounds()
        local maximumBody = (mode == "unreliable" or mode == "sequenced")
            and self._maximumUnreliableBytes or self._maximumReliableBytes
        if maximum > maximumBody then return processed, "message_body_profile_exceeded" end
        local streamId
        if stream and stream ~= "entity" then streamId = assert(self._schema:getStreamId(stream)) end
        local result = self._compiler:compile(format)
        if not result.ok then return processed, result.error end
        self._pendingCodec = result.value
        self._entries[index] = {
            name = definition:getName(), owner = owner, origin = origin, mode = mode,
            stream = stream, streamId = streamId,
            codec = self._pendingCodec,
        }
        self._pendingCodec = nil
        self._compiled, processed = index, processed + 1
    end
    return processed
end

--- Looks up one locally bound type by its exact schema name after complete publication.
--- @param name any Candidate semantic name.
--- @return integer? id Message type ID beginning at 16, absent on failure.
--- @return string? reason Closed, pending, failed, invalid name or unknown message.
function MessageBinding:getId(name)
    if self._closed then return nil, "message_binding_closed" end
    if self._failure then return nil, self._failure end
    if not self._ready then return nil, "message_binding_pending" end
    if not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    for index = 1, self._count do
        if self._entries[index].origin == "message" and self._entries[index].name == name then return 15 + index end
    end
    return nil, "message_not_found"
end

--- Resolves one generated service operation by its exact owner and operation names.
--- @param service any Candidate service name.
--- @param name any Candidate operation name.
--- @return integer? id Message-type ID, absent on failure.
--- @return string? reason Pending, failed, closed, invalid name or unknown operation.
function MessageBinding:getServiceOperationId(service, name)
    if self._closed then return nil, "message_binding_closed" end
    if self._failure then return nil, self._failure end
    if not self._ready then return nil, "message_binding_pending" end
    if not Identifier.valid(service, Limits.bootstrap():get("schemaIdentifierBytes"))
        or not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    for index = 1, self._count do
        local entry = self._entries[index]
        if entry.origin == "service_operation" and entry.owner == service and entry.name == name then
            return 15 + index
        end
    end
    return nil, "service_operation_not_found"
end

--- Resolves one generated typed event by its exact semantic name.
--- @param name any Candidate event name.
--- @return integer? id Message-type ID, absent on failure.
--- @return string? reason Pending, failed, closed, invalid name or unknown event.
function MessageBinding:getEventId(name)
    if self._closed then return nil, "message_binding_closed" end
    if self._failure then return nil, self._failure end
    if not self._ready then return nil, "message_binding_pending" end
    if not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    for index = 1, self._count do
        local entry = self._entries[index]
        if entry.origin == "event" and entry.name == name then return 15 + index end
    end
    return nil, "event_message_not_found"
end

--- Reads the declaration origin for a completely bound message ID.
--- @param id any Selected wire message ID.
--- @return string? origin Declaration kind, absent on failure.
--- @return string? owner Service name, or a stable failure reason.
--- @return string? name Semantic message, operation or event name.
function MessageBinding:getOrigin(id)
    local codec, reason = self:get(id)
    if not codec then return nil, reason end
    local entry = self._entries[id - 15]
    return entry.origin, entry.owner, entry.name
end

--- Borrows a ready per-binding codec and its immutable routing declaration by wire ID.
--- @param id any Message-type ID, with 0 through 15 reserved for bootstrap controls.
--- @return SyncCompiledCodec? codec Borrowed codec, valid until binding retirement.
--- @return SyncDeliveryMode|string mode Delivery mode or stable lookup failure.
--- @return string? name Semantic message name.
function MessageBinding:get(id)
    if self._closed then return nil, "message_binding_closed" end
    if self._failure then return nil, self._failure end
    if not self._ready then return nil, "message_binding_pending" end
    if not Schema._inRange(id, 16, 15 + self._count) then return nil, "invalid_message_type_id" end
    local entry = self._entries[id - 15]
    return entry.codec, entry.mode, entry.name
end

--- Resolves one named or entity-pool stream in this binding.
--- @param id any Bound message-type ID.
--- @param entitySlot any? Zero-based pool slot for entity streams; otherwise absent.
--- @return integer? streamId Stream ID, absent on failure.
--- @return string? reason Closed, pending, failed, invalid type/slot or no stream.
function MessageBinding:getStreamId(id, entitySlot)
    local codec, reason = self:get(id)
    if not codec then return nil, reason end
    local entry = self._entries[id - 15]
    if not entry.stream then return nil, "message_unstreamed" end
    if entry.stream == "entity" then return self._schema:getEntityStreamId(entitySlot) end
    if entitySlot ~= nil then return nil, "unexpected_entity_slot" end
    return entry.streamId
end

--- Retires all staged/published plans and dependencies while preserving failed ownership.
--- @return nil
function MessageBinding:_retire()
    if self._pendingCodec then
        assert(self._pendingCodec:dispose().ok, "message_codec_disposal_failed")
        self._pendingCodec = nil
    end
    if self._entries then
        for index = 1, self._count do
            local entry = self._entries[index]
            if entry then
                assert(entry.codec:dispose().ok, "message_codec_disposal_failed")
                self._entries[index] = false
            end
        end
        self._entries = nil
    end
    if self._compiler then
        assert(self._compiler:dispose().ok, "message_compiler_disposal_failed")
        self._compiler = nil
    end
    if self._schemaRetained then self._schema:_releaseBinding(); self._schemaRetained = false end
    self._schema = nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "message_binding_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences the binding and retries cleanup without disposing its borrowed schema or budget.
--- @return nil
function MessageBinding:dispose()
    if self._busy then error("message_binding_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._busy = true, true
    local retired = pcall(MessageBinding._retire, self)
    self._busy = false
    if not retired then error("message_binding_disposal_failed", 2) end
end

return MessageBinding
