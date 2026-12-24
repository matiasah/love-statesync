--- Reconstructs and atomically binds a standalone remote message catalog.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Schema = require("statesync.schema.Schema")
local Identifier = require("statesync.schema.Identifier")
local MessageCatalogReader = require("statesync.schema.MessageCatalogReader")
local MessageBinding = require("statesync.schema.MessageBinding")
local CatalogHashVerifier = require("statesync.schema.CatalogHashVerifier")

--- @class SyncRemoteMessageBindingOptions:SyncMessageCatalogReaderOptions
--- @field maximumTypeId integer Greatest selected message-type ID including reserved IDs.
--- @field maximumUnreliableBytes integer Maximum unreliable and sequenced body bytes.
--- @field maximumReliableBytes integer Maximum reliable and ordered body bytes.
--- @field expectedDigest string? Independently authenticated raw SHA-256 digest; defaults to caller-verified input.
--- @field digestProvider SyncDigestProvider? Exclusive host SHA-256 provider, required with expectedDigest.
--- @field chunkBytes integer? Maximum digest update bytes, 1 through 4096; defaults to 1024.
--- @field requiredSchema SyncSchema? Frozen local payload expectations; defaults to no compatibility check.

--- @class SyncRemoteMessageBinding
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _budget SyncBudget Borrowed metadata and codec accounting scope.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _reader SyncMessageCatalogReader? Owned staged catalog.
--- @field private _verifier SyncCatalogHashVerifier? Owned optional staged digest verification.
--- @field private _binding SyncMessageBinding? Owned staged or published binding.
--- @field private _requiredSchema SyncSchema? Retained local payload expectations.
--- @field private _requiredRetained boolean Whether the local schema dependency was acquired.
--- @field private _requiredCount integer Number of required payload declarations.
--- @field private _requiredIndex integer Next local payload expectation.
--- @field private _searchIndex integer Next remote payload candidate.
--- @field private _matchedIndex integer? Matching remote payload while checking its fields.
--- @field private _fieldIndex integer Next expected field in the matching payload.
--- @field private _maximumTypeId integer Selected maximum message-type ID.
--- @field private _maximumUnreliableBytes integer Selected unreliable body limit.
--- @field private _maximumReliableBytes integer Selected reliable body limit.
--- @field private _phase "verifying"|"hash_cleanup"|"decoding"|"starting"|"binding"|"checking"|"ready"|"failed"|"closed" Lifecycle state.
--- @field private _failure string? Stable failure before publication.
--- @field private _busy boolean Whether progress or retirement is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local RemoteMessageBinding = Class.define("SyncRemoteMessageBinding")

--- Derives diagnostics and acquires the owned catalog reader.
--- @param options SyncRemoteMessageBindingOptions Validated construction arguments.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function RemoteMessageBinding:_initialize(options, parent)
    self.logger = LoggerFactory.derive(parent, "RemoteMessageBinding")
    if self._requiredSchema then
        self._requiredSchema:_acquireBinding()
        self._requiredRetained = true
    end
    local created, reader = pcall(MessageCatalogReader.new, MessageCatalogReader, {
        bytes = options.bytes, budget = self._budget, maximumMessages = options.maximumMessages,
        maximumFields = options.maximumFields, maximumBytes = options.maximumBytes,
        maximumNodes = options.maximumNodes, maxStreams = options.maxStreams, logger = self.logger,
    })
    if not created then
        if Class.isInstance(reader, MessageCatalogReader) then self._reader = reader end
        error("remote_message_catalog_unavailable", 0)
    end
    self._reader = reader
    if options.expectedDigest ~= nil then
        local started, verifier = pcall(CatalogHashVerifier.new, CatalogHashVerifier, {
            bytes = options.bytes, expectedDigest = options.expectedDigest, provider = options.digestProvider,
            budget = self._budget, maximumBytes = options.maximumBytes, chunkBytes = options.chunkBytes,
            logger = self.logger,
        })
        if not started then
            if Class.isInstance(verifier, CatalogHashVerifier) then self._verifier = verifier end
            error("remote_catalog_hash_unavailable", 0)
        end
        self._verifier, self._phase = verifier, "verifying"
    end
end

--- Creates a staged remote binding with caller verification or optional integrated digest verification.
--- Failed constructor rollback throws the fenced owner for an explicit cleanup retry.
--- @param options SyncRemoteMessageBindingOptions Input, optional digest, selected profile and budget.
--- @return SyncRemoteMessageBinding binding Pending independently owned binding.
function RemoteMessageBinding:new(options)
    assert(self == RemoteMessageBinding, "invalid_remote_message_binding_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_remote_message_binding_options")
    for key in next, options do
        assert(key == "bytes" or key == "budget" or key == "maximumMessages" or key == "maximumFields"
            or key == "maximumBytes" or key == "maximumNodes" or key == "maxStreams" or key == "logger"
            or key == "maximumTypeId" or key == "maximumUnreliableBytes" or key == "maximumReliableBytes"
            or key == "expectedDigest" or key == "digestProvider" or key == "chunkBytes"
            or key == "requiredSchema",
            "invalid_remote_message_binding_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"),
        "invalid_remote_message_binding_budget")
    assert(Schema._inRange(options.maximumTypeId, 15, 4294967295), "invalid_message_type_maximum")
    assert(Schema._inRange(options.maximumUnreliableBytes, 0, Limits.bootstrap():get("bootstrapDatagramBytes")),
        "invalid_unreliable_body_maximum")
    assert(Schema._inRange(options.maximumReliableBytes, 0, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_reliable_body_maximum")
    assert((options.expectedDigest == nil) == (options.digestProvider == nil)
        and (options.chunkBytes == nil or options.expectedDigest ~= nil), "invalid_remote_catalog_hash_options")
    local required = options.requiredSchema
    assert(required == nil or (Class.isInstance(required, Schema) and required._frozen and not required._closed),
        "invalid_remote_required_schema")
    local requiredCount = required and required:_bindingCountFor(true) or 0
    assert(requiredCount <= Limits.bootstrap():get("schemaMessages"), "required_payload_capacity_exceeded")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _maximumTypeId = options.maximumTypeId,
        _maximumUnreliableBytes = options.maximumUnreliableBytes,
        _maximumReliableBytes = options.maximumReliableBytes, _phase = "decoding", _busy = false,
        _requiredSchema = required, _requiredRetained = false, _requiredCount = requiredCount,
        _requiredIndex = 1, _searchIndex = 1, _fieldIndex = 1,
    }, RemoteMessageBinding)
    local admitted = Budget.reserve(budget, { items = 1 })
    assert(admitted.ok, "remote_message_binding_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(RemoteMessageBinding._initialize, owner, options, parent)
    if not initialized then
        if not pcall(RemoteMessageBinding.dispose, owner) then error(owner, 0) end
        error("remote_message_binding_initialization_failed", 2)
    end
    return owner
end

--- Reads the field count of one local expectation.
--- @param origin "message"|"service_operation"|"event" Payload declaration kind.
--- @param definition SyncMessageType|SyncOperation|SyncEventType Local declaration.
--- @return integer count Number of fields.
function RemoteMessageBinding._fieldCount(origin, definition)
    if origin == "message" then return definition:getFieldCount() end
    if origin == "event" then return definition:getAttributeCount() end
    return definition:getParameterCount()
end

--- Reads one local expectation's semantic field and qualified type.
--- @param origin "message"|"service_operation"|"event" Payload declaration kind.
--- @param definition SyncMessageType|SyncOperation|SyncEventType Local declaration.
--- @param index integer One-based field position.
--- @return string name Semantic field name.
--- @return SyncWireType wireType Qualified field type.
function RemoteMessageBinding._field(origin, definition, index)
    if origin == "message" then return definition:getField(index) end
    if origin == "event" then return definition:getAttribute(index) end
    return definition:getParameter(index)
end

--- Checks one candidate identity or one field before publishing any remote codec.
--- @return string? failure Stable missing or incompatible payload reason.
function RemoteMessageBinding:_checkRequired()
    if self._requiredIndex > self._requiredCount then self._phase = "ready"; return end
    local origin, expected, owner, mode, stream =
        self._requiredSchema:_bindingDefinitionAt(self._requiredIndex, true)
    if not self._matchedIndex then
        if self._searchIndex > self._reader._count then return "required_payload_missing" end
        local candidate, candidateOwner, name = self._reader:getOrigin(self._searchIndex + 15)
        if candidate ~= origin or candidateOwner ~= owner or name ~= expected:getName() then
            self._searchIndex = self._searchIndex + 1
            return
        end
        local actual = self._reader._schema:getMessageAt(self._searchIndex)
        local actualMode, actualStream = actual:getDelivery()
        if mode ~= actualMode or stream ~= actualStream
            or RemoteMessageBinding._fieldCount(origin, expected) ~= actual:getFieldCount() then
            return "required_payload_incompatible"
        end
        self._matchedIndex, self._fieldIndex = self._searchIndex, 1
        return
    end
    local count = RemoteMessageBinding._fieldCount(origin, expected)
    if self._fieldIndex > count then
        self._requiredIndex, self._searchIndex, self._matchedIndex = self._requiredIndex + 1, 1, nil
        return
    end
    local expectedName, expectedType = RemoteMessageBinding._field(origin, expected, self._fieldIndex)
    local actualName, actualType = self._reader._schema:getMessageAt(self._matchedIndex):getField(self._fieldIndex)
    if expectedName ~= actualName or expectedType:getSignature() ~= actualType:getSignature() then
        return "required_payload_incompatible"
    end
    self._fieldIndex = self._fieldIndex + 1
end

--- Advances one reconstruction, binding construction, or codec compilation transition.
--- @return string? failure Stable verifier, reader, profile or compiler failure.
--- @return boolean? retryable Whether cleanup can be retried without fencing the binding.
function RemoteMessageBinding:_advance()
    if self._phase == "checking" then return self:_checkRequired() end
    if self._phase == "verifying" then
        local state, reason = self._verifier:step(1)
        if not state then return reason end
        if state == "ready" then self._phase = "hash_cleanup" end
        return
    end
    if self._phase == "hash_cleanup" then
        if not pcall(CatalogHashVerifier.dispose, self._verifier) then
            return "remote_catalog_hash_cleanup_failed", true
        end
        self._verifier, self._phase = nil, "decoding"
        return
    end
    if self._phase == "decoding" then
        local state, reason = self._reader:step(1)
        if not state then return reason end
        if state == "ready" then self._phase = "starting" end
        return
    end
    if self._phase == "starting" then
        local schema = assert(self._reader:getSchema())
        local count = assert(schema:getStatus())
        if count > self._maximumTypeId - 15 then return "message_type_capacity_exceeded" end
        local created, binding = pcall(MessageBinding.new, MessageBinding, {
            schema = schema, budget = self._budget,
            maximumTypeId = self._maximumTypeId, maximumUnreliableBytes = self._maximumUnreliableBytes,
            maximumReliableBytes = self._maximumReliableBytes, logger = self.logger,
        })
        if not created then
            if Class.isInstance(binding, MessageBinding) then self._binding = binding end
            return "remote_message_binding_unavailable"
        end
        self._binding, self._phase = binding, "binding"
        return
    end
    local state, reason = self._binding:step(1)
    if not state then return reason end
    if state == "ready" then self._phase = self._requiredSchema and "checking" or "ready" end
end

--- Advances bounded work while keeping staged schema and codecs private until complete.
--- Digest-provider cleanup failures are returned without fencing and may be retried.
--- @param maximumWork any Number of transitions, from 1 through schemaDescriptorWork.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string processed Transition count or stable failure reason.
function RemoteMessageBinding:step(maximumWork)
    if self._phase == "closed" then return nil, "remote_message_binding_closed" end
    if self._busy then return nil, "remote_message_binding_in_use" end
    if self._failure then return nil, self._failure end
    if not Schema._inRange(maximumWork, 1, Limits.bootstrap():get("schemaDescriptorWork")) then
        return nil, "invalid_remote_message_binding_work"
    end
    if self._phase == "ready" then return "ready", 0 end
    self._busy = true
    local processed = 0
    while processed < maximumWork and self._phase ~= "ready" do
        local called, failure, retryable = pcall(RemoteMessageBinding._advance, self)
        if not called then failure = "remote_message_binding_failed" end
        if failure then
            if retryable then self._busy = false; return nil, failure end
            self._phase, self._failure, self._busy = "failed", failure, false
            return nil, failure
        end
        processed = processed + 1
    end
    self._busy = false
    if self._phase == "ready" then return "ready", processed end
    return "pending", processed
end

--- Checks publication without exposing staged metadata.
--- @return boolean ready Whether all codecs are available.
--- @return string? reason Pending, failed or closed reason.
function RemoteMessageBinding:_available()
    if self._phase == "closed" then return false, "remote_message_binding_closed" end
    if self._failure then return false, self._failure end
    if self._phase ~= "ready" then return false, "remote_message_binding_pending" end
    return true
end

--- Looks up one fully bound remote message by semantic name.
--- @param name any Candidate message name.
--- @return integer? id Message-type ID, absent on failure.
--- @return string? reason Pending, failed, closed or lookup refusal.
function RemoteMessageBinding:getId(name)
    local ready, reason = self:_available()
    if not ready then return nil, reason end
    return self:_findOrigin("message", nil, name, "message_not_found")
end

--- Resolves one semantic payload identity within the fully published catalog.
--- @param origin string Selected payload origin.
--- @param owner string? Required service owner, absent for other origins.
--- @param name any Candidate semantic name.
--- @param missing string Stable missing-identity reason.
--- @return integer? id Message-type ID, absent on failure.
--- @return string? reason Invalid name or missing identity.
function RemoteMessageBinding:_findOrigin(origin, owner, name, missing)
    local maximum = Limits.bootstrap():get("schemaIdentifierBytes")
    if not Identifier.valid(name, maximum) or (owner ~= nil and not Identifier.valid(owner, maximum)) then
        return nil, "invalid_schema_identifier"
    end
    for index = 1, self._reader._count do
        local id = index + 15
        local candidate, candidateOwner, candidateName = self._reader:getOrigin(id)
        if candidate == origin and candidateOwner == owner and candidateName == name then return id end
    end
    return nil, missing
end

--- Resolves a fully bound remote service-operation payload by owner and operation.
--- @param owner any Candidate service name.
--- @param name any Candidate operation name.
--- @return integer? id Message-type ID, absent on failure.
--- @return string? reason Pending, failed, closed, invalid or unknown identity.
function RemoteMessageBinding:getServiceOperationId(owner, name)
    local ready, reason = self:_available()
    if not ready then return nil, reason end
    if not Identifier.valid(owner, Limits.bootstrap():get("schemaIdentifierBytes")) then
        return nil, "invalid_schema_identifier"
    end
    return self:_findOrigin("service_operation", owner, name, "service_operation_not_found")
end

--- Resolves a fully bound remote event payload by its semantic name.
--- @param name any Candidate event name.
--- @return integer? id Message-type ID, absent on failure.
--- @return string? reason Pending, failed, closed, invalid or unknown identity.
function RemoteMessageBinding:getEventId(name)
    local ready, reason = self:_available()
    if not ready then return nil, reason end
    return self:_findOrigin("event", nil, name, "event_message_not_found")
end

--- Reads one fully bound remote payload's semantic origin.
--- @param id any Selected wire message ID.
--- @return string? origin Declaration kind, absent on failure.
--- @return string? owner Service owner or stable refusal.
--- @return string? name Semantic payload name.
function RemoteMessageBinding:getOrigin(id)
    local ready, reason = self:_available()
    if not ready then return nil, reason end
    return self._reader:getOrigin(id)
end

--- Borrows one complete remote codec and routing declaration.
--- @param id any Selected wire message ID.
--- @return SyncCompiledCodec? codec Borrowed codec, absent on failure.
--- @return SyncDeliveryMode|string mode Declared delivery mode or stable refusal.
--- @return string? name Semantic message name.
function RemoteMessageBinding:get(id)
    local ready, reason = self:_available()
    if not ready then return nil, reason end
    local codec, mode = self._binding:get(id)
    if not codec then return nil, mode end
    local origin, _, name = self._reader:getOrigin(id)
    if not origin then return nil, "remote_message_binding_invariant" end
    return codec, mode, name
end

--- Resolves a fully bound remote message's named or entity-pool stream.
--- @param id any Selected wire message ID.
--- @param entitySlot any? Zero-based entity slot when required.
--- @return integer? streamId Selected stream ID, absent on failure.
--- @return string? reason Pending, failed, closed or lookup refusal.
function RemoteMessageBinding:getStreamId(id, entitySlot)
    local ready, reason = self:_available()
    if not ready then return nil, reason end
    return self._binding:getStreamId(id, entitySlot)
end

--- Releases staged or published codecs before their reconstructed definitions.
--- @return nil
function RemoteMessageBinding:_retire()
    if self._binding then self._binding:dispose(); self._binding = nil end
    if self._reader then self._reader:dispose(); self._reader = nil end
    if self._verifier then self._verifier:dispose(); self._verifier = nil end
    if self._requiredRetained then self._requiredSchema:_releaseBinding(); self._requiredRetained = false end
    self._requiredSchema = nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "remote_message_binding_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences lookups and retries retirement without closing borrowed parents.
--- @return nil
function RemoteMessageBinding:dispose()
    if self._busy then error("remote_message_binding_in_use", 2) end
    if not self._reservation then return end
    self._phase, self._busy = "closed", true
    local retired = pcall(RemoteMessageBinding._retire, self)
    self._busy = false
    if not retired then error("remote_message_binding_disposal_failed", 2) end
end

return RemoteMessageBinding
