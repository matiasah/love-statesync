--- Incrementally reconstructs bounded message payload catalogs.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local Identifier = require("statesync.schema.Identifier")
local Schema = require("statesync.schema.Schema")
local StreamMap = require("statesync.schema.StreamMap")
local TypeDecoder = require("statesync.schema.TypeDecoder")

--- @class SyncMessageCatalogReaderOptions
--- @field bytes string Complete immutable catalog section, already bounded by the caller.
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field maximumMessages integer? Maximum accepted messages; defaults to 32.
--- @field maximumFields integer? Maximum fields per message; defaults to 16.
--- @field maximumBytes integer? Maximum catalog and schema declaration bytes; defaults to 65536.
--- @field maximumNodes integer? Maximum nodes per type; defaults to 256.
--- @field maxStreams integer? Maximum streams including control; defaults to 4096.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncMessageCatalogReader
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _budget SyncBudget Borrowed accounting scope.
--- @field private _reservation SyncReservation? Owned input and metadata admission.
--- @field private _input string? Retained immutable input until cleanup.
--- @field private _decoder SyncTypeDecoder? Owned incremental descriptor decoder.
--- @field private _schema SyncSchema? Owned tentative or published schema.
--- @field private _partialStream SyncStreamMap? Fenced stream-map owner awaiting cleanup.
--- @field private _leases table<integer, SyncReservation|false>? Owned reconstructed-type reservations.
--- @field private _leaseCount integer Number of reconstructed types retained.
--- @field private _maximumMessages integer Accepted message count.
--- @field private _maximumFields integer Accepted fields per message.
--- @field private _maximumBytes integer Accepted input and declaration bytes.
--- @field private _maximumNodes integer Accepted nodes per descriptor.
--- @field private _maxStreams integer Selected stream capacity.
--- @field private _position integer Next input byte.
--- @field private _count integer Advertised message count.
--- @field private _version integer Parsed catalog version.
--- @field private _origins table<integer, string|false>? Version-three semantic origin slots.
--- @field private _owners table<integer, string|false>? Version-three service owner slots.
--- @field private _names table<integer, string|false>? Version-three semantic payload names.
--- @field private _lastOrigin integer Last version-three origin code.
--- @field private _lastService string? Last version-three service owner.
--- @field private _streamCount integer Advertised version-two named-stream count.
--- @field private _stream integer One-based stream being read.
--- @field private _previousStream string? Last canonical stream name.
--- @field private _message integer One-based current message.
--- @field private _field integer One-based current field.
--- @field private _fieldCount integer Declared current-message field count.
--- @field private _definition SyncMessageType? Current tentative message.
--- @field private _fieldName string? Pending descriptor's field name.
--- @field private _phase "header"|"stream"|"message"|"field"|"type"|"ready"|"failed"|"closed" Lifecycle state.
--- @field private _failure string? Stable failure after input or capacity refusal.
--- @field private _busy boolean Whether progress or cleanup is active.
--- @field private _modes table<integer, SyncDeliveryMode> Fixed version-one delivery modes.
--- @field private _originCodes table<integer, string> Fixed version-three payload origins.
--- @diagnostic disable-next-line: assign-type-mismatch
local MessageCatalogReader = Class.define("SyncMessageCatalogReader")
MessageCatalogReader._modes = { [0] = "unreliable", "sequenced", "reliable", "ordered" }
MessageCatalogReader._originCodes = { [0] = "message", "service_operation", "event" }

--- Initializes fixed slots, diagnostics and the owned descriptor decoder.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function MessageCatalogReader:_initialize(parent)
    for index = 1, self._maximumMessages * self._maximumFields do self._leases[index] = false end
    if self._origins then
        for index = 1, self._maximumMessages do
            self._origins[index], self._owners[index], self._names[index] = false, false, false
        end
    end
    self.logger = LoggerFactory.derive(parent, "MessageCatalogReader")
    local created, decoder = pcall(TypeDecoder.new, TypeDecoder, {
        budget = self._budget, maximumNodes = self._maximumNodes, logger = self.logger,
    })
    if not created then
        if Class.isInstance(decoder, TypeDecoder) then self._decoder = decoder end
        error("message_catalog_decoder_initialization_failed", 0)
    end
    self._decoder = decoder
end

--- Creates a staged remote catalog reader, charging its entire retained input first.
--- Failed constructor cleanup throws the fenced owner for an explicit cleanup retry.
--- @param options SyncMessageCatalogReaderOptions Immutable input and finite capacities.
--- @return SyncMessageCatalogReader catalog Pending catalog reader.
function MessageCatalogReader:new(options)
    assert(self == MessageCatalogReader, "invalid_message_catalog_reader_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_message_catalog_reader_options")
    for key in next, options do
        assert(key == "bytes" or key == "budget" or key == "maximumMessages" or key == "maximumFields"
            or key == "maximumBytes" or key == "maximumNodes" or key == "maxStreams" or key == "logger",
            "invalid_message_catalog_reader_option")
    end
    local budget, bytes = options.budget, options.bytes
    local maximumMessages = options.maximumMessages
    local maximumFields = options.maximumFields
    local maximumBytes = options.maximumBytes
    local maximumNodes = options.maximumNodes
    local maxStreams = options.maxStreams
    if maximumMessages == nil then maximumMessages = 32 end
    if maximumFields == nil then maximumFields = 16 end
    if maximumBytes == nil then maximumBytes = 65536 end
    if maximumNodes == nil then maximumNodes = 256 end
    if maxStreams == nil then maxStreams = 4096 end
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"), "invalid_message_catalog_budget")
    assert(Schema._inRange(maximumMessages, 1, Limits.bootstrap():get("schemaMessages")),
        "invalid_message_catalog_messages")
    assert(Schema._inRange(maximumFields, 0, Limits.bootstrap():get("formatFields")),
        "invalid_message_catalog_fields")
    assert(Schema._inRange(maximumBytes, 9, Limits.bootstrap():get("schemaDeclarationBytes")),
        "invalid_message_catalog_bytes")
    assert(Schema._inRange(maximumNodes, 1, Limits.bootstrap():get("schemaDescriptorNodes")),
        "invalid_message_catalog_nodes")
    assert(Schema._inRange(maxStreams, 1, 16777216), "invalid_stream_capacity")
    assert(type(bytes) == "string" and #bytes <= maximumBytes, "invalid_message_catalog_input")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _input = bytes, _leases = {}, _leaseCount = 0,
        _maximumMessages = maximumMessages, _maximumFields = maximumFields,
        _maximumBytes = maximumBytes, _maximumNodes = maximumNodes, _maxStreams = maxStreams,
        _position = 1, _count = 0, _version = 0, _streamCount = 0, _stream = 1,
        _message = 1, _field = 1, _fieldCount = 0,
        _phase = "header", _busy = false, _lastOrigin = 0,
    }, MessageCatalogReader)
    local generated = bytes:byte(4) == 3
    if generated then owner._origins, owner._owners, owner._names = {}, {}, {} end
    local admitted = Budget.reserve(budget, {
        items = 1 + maximumMessages * maximumFields + (generated and 3 * maximumMessages or 0),
        bytes = #bytes * (generated and 2 or 1),
    })
    assert(admitted.ok, "message_catalog_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(MessageCatalogReader._initialize, owner, parent)
    if not initialized then
        if not pcall(MessageCatalogReader.dispose, owner) then error(owner, 0) end
        error("message_catalog_reader_initialization_failed", 2)
    end
    return owner
end

--- Reads one bounded unsigned number without advancing on truncation.
--- @param width integer Byte count through six.
--- @return integer? value Decoded integer, absent when truncated.
function MessageCatalogReader:_unsigned(width)
    if self._position + width - 1 > #self._input then return nil end
    local value = UnsignedLE.decode(self._input, self._position, width)
    self._position = self._position + width
    return value
end

--- Reads one bounded, one-byte-length-prefixed semantic identifier.
--- @param empty boolean Whether zero length denotes an absent optional identifier.
--- @return string? name Identifier, or nil for an absent optional identifier.
--- @return boolean valid Whether a complete permitted value was read.
function MessageCatalogReader:_name(empty)
    local length = self:_unsigned(1)
    if not length then return nil, false end
    if length == 0 then return nil, empty end
    if length > Limits.bootstrap():get("schemaIdentifierBytes")
        or self._position + length - 1 > #self._input then return nil, false end
    local name = self._input:sub(self._position, self._position + length - 1)
    self._position = self._position + length
    return name, Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes"))
end

--- Starts an empty schema after validating the exact version and resource ceilings.
--- @return string? failure Stable malformed-input or allocation reason.
function MessageCatalogReader:_header()
    if #self._input < 9 or self._input:sub(1, 3) ~= "SMC" then return "invalid_message_catalog_header" end
    local version = self._input:byte(4)
    if version ~= 1 and version ~= 2 and version ~= 3 then return "invalid_message_catalog_header" end
    if version >= 2 and #self._input < 11 then return "invalid_message_catalog_header" end
    self._position = 5
    local pool, count = self:_unsigned(3), self:_unsigned(2)
    local streamCount = version >= 2 and self:_unsigned(2) or 0
    if count > self._maximumMessages or pool >= self._maxStreams
        or streamCount > Limits.bootstrap():get("schemaNamedStreams")
        or streamCount > self._maxStreams - pool - 1 then return "message_catalog_capacity_exceeded" end
    local created, schema = pcall(Schema.new, Schema, {
        budget = self._budget, maximumMessages = math.max(1, count), maximumFields = self._maximumFields,
        maximumBytes = self._maximumBytes, poolSize = pool, maxStreams = self._maxStreams, logger = self.logger,
    })
    if not created then
        if Class.isInstance(schema, Schema) then self._schema = schema end
        return "message_catalog_schema_unavailable"
    end
    self._schema, self._count, self._version, self._streamCount = schema, count, version, streamCount
    self._phase = version >= 2 and "stream" or "message"
end

--- Reads one canonical named stream before processing version-two messages.
--- @return string? failure Stable malformed-input or admission reason.
function MessageCatalogReader:_streamName()
    if self._stream > self._streamCount then self._phase = "message"; return end
    local name, valid = self:_name(false)
    if not valid or not StreamMap._validName(name)
        or (self._previousStream and not Identifier.less(self._previousStream, name)) then
        return "invalid_message_catalog_stream"
    end
    local declared = pcall(Schema.stream, self._schema, name)
    if not declared then return "message_catalog_stream_refused" end
    self._previousStream, self._stream = name, self._stream + 1
end

--- Reads a message header or atomically freezes and publishes the completed schema.
--- @return string? failure Stable malformed-input or schema-admission reason.
function MessageCatalogReader:_messageHeader()
    if self._message > self._count then
        if self._position ~= #self._input + 1 then return "message_catalog_trailing_bytes" end
        local frozen, result = pcall(Schema.freeze, self._schema)
        if not frozen then
            if Class.isInstance(result, StreamMap) then self._partialStream = result end
            return "message_catalog_freeze_failed"
        end
        if self._version >= 2 and self._schema._streamMap:getCounts() ~= self._streamCount then
            return "message_catalog_stream_mismatch"
        end
        self._phase = "ready"
        return
    end
    local code, origin, owner
    if self._version == 3 then
        code = self:_unsigned(1)
        origin = MessageCatalogReader._originCodes[code]
        local validOwner
        owner, validOwner = self:_name(true)
        if not origin or not validOwner or code < self._lastOrigin
            or ((origin == "service_operation") ~= (owner ~= nil)) then
            return "invalid_message_catalog_origin"
        end
    end
    local name, valid = self:_name(false)
    if not valid then return "invalid_message_catalog_message" end
    local modeCode = self:_unsigned(1)
    local stream, validStream = self:_name(true)
    local fieldCount = self:_unsigned(1)
    local mode = MessageCatalogReader._modes[modeCode]
    if not validStream or not modeCode or not mode or not fieldCount
        or fieldCount > self._maximumFields then return "invalid_message_catalog_message" end
    local schemaName = name
    if self._version == 3 then
        for index = 1, self._message - 1 do
            if self._origins[index] == origin and self._owners[index] == (owner or false)
                and self._names[index] == name then return "duplicate_message_catalog_message" end
            if origin == "service_operation" and self._owners[index] == owner
                and self._lastService ~= owner then return "invalid_message_catalog_origin" end
        end
        self._origins[self._message], self._owners[self._message], self._names[self._message] =
            origin, owner or false, name
        self._lastOrigin = code
        if owner then self._lastService = owner end
        schemaName = "m" .. self._message
    elseif self._schema:getMessage(name) then
        return "duplicate_message_catalog_message"
    end
    local created, definition = pcall(Schema.message, self._schema, schemaName, mode, stream)
    if not created then return "message_catalog_declaration_refused" end
    self._definition, self._fieldCount, self._field, self._phase = definition, fieldCount, 1, "field"
end

--- Reads one published payload's semantic origin without exposing tentative metadata.
--- @param id any Selected wire message ID.
--- @return string? origin Message, service operation or event, absent on failure.
--- @return string? owner Service owner, or a stable failure reason.
--- @return string? name Semantic payload name.
function MessageCatalogReader:getOrigin(id)
    if self._phase == "closed" then return nil, "message_catalog_reader_closed" end
    if self._failure then return nil, self._failure end
    if self._phase ~= "ready" then return nil, "message_catalog_pending" end
    if not Schema._inRange(id, 16, 15 + self._count) then return nil, "invalid_message_type_id" end
    local index = id - 15
    if self._version == 3 then return self._origins[index], self._owners[index] or nil, self._names[index] end
    return "message", nil, self._schema:getMessageAt(index):getName()
end

--- Starts one descriptor directly from its bounded slice in the accounted input.
--- @return string? failure Stable malformed-input or descriptor-admission reason.
function MessageCatalogReader:_fieldHeader()
    if self._field > self._fieldCount then
        self._message, self._definition, self._phase = self._message + 1, nil, "message"
        return
    end
    local name, valid = self:_name(false)
    local length = self:_unsigned(2)
    if not valid or not length or length < 2 or length > #self._input - self._position + 1 then
        return "invalid_message_catalog_field"
    end
    local started, reason = self._decoder:beginSlice(self._input, self._position, length)
    if not started then return reason end
    self._position, self._fieldName, self._phase = self._position + length, name, "type"
end

--- Advances one descriptor transition and commits a fully rebuilt field only after success.
--- @return string? failure Stable descriptor or declaration failure.
function MessageCatalogReader:_type()
    local state, reason = self._decoder:step(1)
    if not state then return reason end
    if state ~= "ready" then return end
    local wireType, lease = self._decoder:take()
    self._leaseCount = self._leaseCount + 1
    self._leases[self._leaseCount] = lease
    local added = pcall(self._definition.field, self._definition, self._fieldName, wireType)
    if not added then return "message_catalog_field_refused" end
    self._fieldName, self._field, self._phase = nil, self._field + 1, "field"
end

--- Performs one bounded parser transition.
--- @return string? failure Stable parser failure.
function MessageCatalogReader:_advance()
    if self._phase == "header" then return self:_header() end
    if self._phase == "stream" then return self:_streamName() end
    if self._phase == "message" then return self:_messageHeader() end
    if self._phase == "field" then return self:_fieldHeader() end
    return self:_type()
end

--- Advances bounded reconstruction without exposing an incomplete schema.
--- @param maximumWork any Number of transitions, from 1 through schemaDescriptorWork.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string processed Number of transitions or a stable failure reason.
function MessageCatalogReader:step(maximumWork)
    if self._phase == "closed" then return nil, "message_catalog_reader_closed" end
    if self._busy then return nil, "message_catalog_reader_in_use" end
    if self._failure then return nil, self._failure end
    if not Schema._inRange(maximumWork, 1, Limits.bootstrap():get("schemaDescriptorWork")) then
        return nil, "invalid_message_catalog_work"
    end
    if self._phase == "ready" then return "ready", 0 end
    self._busy = true
    local processed = 0
    while processed < maximumWork and self._phase ~= "ready" do
        local called, failure = pcall(MessageCatalogReader._advance, self)
        if not called then failure = "message_catalog_reader_failed" end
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

--- Borrows the fully reconstructed schema while this reader remains alive.
--- @return SyncSchema? schema Frozen reconstructed schema after successful publication.
--- @return string? reason Pending, failed or closed reason.
function MessageCatalogReader:getSchema()
    if self._phase == "closed" then return nil, "message_catalog_reader_closed" end
    if self._failure then return nil, self._failure end
    if self._phase ~= "ready" then return nil, "message_catalog_pending" end
    return self._schema
end

--- Retires all owned schema, type, input and accounting resources in retryable order.
--- @return nil
function MessageCatalogReader:_retire()
    if self._partialStream then self._partialStream:dispose(); self._partialStream = nil end
    if self._schema then self._schema:dispose(); self._schema = nil end
    if self._decoder then self._decoder:dispose(); self._decoder = nil end
    if self._leases then
        for index = 1, self._leaseCount do
            if self._leases[index] then
                assert(self._leases[index]:release().ok, "message_catalog_type_release_failed")
                self._leases[index] = false
            end
        end
        self._leases = nil
    end
    self._input, self._definition, self._fieldName, self._previousStream = nil, nil, nil, nil
    self._origins, self._owners, self._names, self._lastService = nil, nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "message_catalog_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences parsing and retries retirement; borrowed bindings must be disposed first.
--- @return nil
function MessageCatalogReader:dispose()
    if self._busy then error("message_catalog_reader_in_use", 2) end
    if not self._reservation then return end
    if self._schema and self._schema._bindingCount > 0 then error("schema_binding_in_use", 2) end
    self._phase, self._busy = "closed", true
    local retired = pcall(MessageCatalogReader._retire, self)
    self._busy = false
    if not retired then error("message_catalog_reader_disposal_failed", 2) end
end

return MessageCatalogReader
