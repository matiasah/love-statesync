--- Incrementally reconstructs bounded client-visible entity and operation declarations.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Identifier = require("statesync.schema.Identifier")
local Schema = require("statesync.schema.Schema")
local StreamMap = require("statesync.schema.StreamMap")
local TypeDecoder = require("statesync.schema.TypeDecoder")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local Ieee754 = require("statesync.codec.Ieee754")

--- @class SyncEntityCatalogReaderOptions
--- @field bytes string Complete caller-authenticated catalog bytes.
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field maximumClasses integer? Maximum entity classes; defaults to 32.
--- @field maximumFields integer? Maximum attributes or operation fields per declaration; defaults to 16.
--- @field maximumOperations integer? Maximum resolved operations per class; defaults to 16.
--- @field maximumStreams integer? Maximum selected streams including control; defaults to 4096.
--- @field maximumBytes integer? Maximum input and schema bytes; defaults to 65536.
--- @field maximumNodes integer? Maximum nodes per type; defaults to 256.

--- @class SyncEntityCatalogReader
--- @field private _budget SyncBudget Borrowed accounting scope.
--- @field private _reservation SyncReservation? Owned input and metadata admission.
--- @field private _input string? Retained catalog bytes.
--- @field private _decoder SyncTypeDecoder? Owned incremental descriptor decoder.
--- @field private _schema SyncSchema? Owned tentative or published projection.
--- @field private _partialStream SyncStreamMap? Failed freeze owner awaiting cleanup.
--- @field private _leases table<integer, SyncReservation|false>? Owned reconstructed-type leases.
--- @field private _leaseCount integer Number of reconstructed-type leases.
--- @field private _maximumClasses integer Maximum accepted class count.
--- @field private _maximumFields integer Maximum accepted fields per class.
--- @field private _maximumOperations integer Maximum accepted operations per class.
--- @field private _maximumStreams integer Maximum accepted total stream count.
--- @field private _maximumBytes integer Maximum input and declaration bytes.
--- @field private _maximumNodes integer Maximum nodes per descriptor.
--- @field private _position integer Next byte to parse.
--- @field private _count integer Advertised class count.
--- @field private _entity integer Next one-based class.
--- @field private _streamCount integer Advertised named stream count.
--- @field private _streamIndex integer Next one-based named stream.
--- @field private _previousStream string? Last canonical stream name.
--- @field private _field integer Next one-based attribute, parameter or result.
--- @field private _fieldCount integer Declared attributes for the current class.
--- @field private _operationCount integer Advertised operations for the current class.
--- @field private _operationIndex integer Next one-based operation.
--- @field private _operation SyncOperation? Tentative operation.
--- @field private _parameterCount integer Advertised parameters for the current operation.
--- @field private _resultCount integer Advertised result fields for the current operation.
--- @field private _resultPresent boolean Whether a result format was declared.
--- @field private _resultTypes SyncWireType[]? Staged result types.
--- @field private _typeTarget "attribute"|"parameter"|"result"? Pending decoded type destination.
--- @field private _definition SyncEntityClass? Current tentative class.
--- @field private _fieldName string? Pending attribute name.
--- @field private _audience string? Pending audience.
--- @field private _send string? Pending send policy.
--- @field private _phase "header"|"stream"|"entity"|"field"|"operation"|"parameter"|"result"|"type"|"ready"|"failed"|"closed" Current state.
--- @field private _failure string? Sticky parse or capacity failure.
--- @field private _busy boolean Whether progress or cleanup is active.
--- @field private _audiences table<integer, string> Fixed client audience codes.
--- @field private _sends table<integer, string> Fixed attribute send-policy codes.
--- @field private _directions table<integer, string> Operation direction codes.
--- @field private _access table<integer, string> Server-operation access codes.
--- @field private _destinations table<integer, string> Client-operation audience codes.
--- @field private _modes table<integer, string> Delivery mode codes.
--- @field private _overflow table<integer, string> Overflow policy codes.
local EntityCatalogReader = Class.define("SyncEntityCatalogReader")
EntityCatalogReader._audiences = { [0] = "all", "owner", "others" }
EntityCatalogReader._sends = { [0] = "onChange", "initial" }
EntityCatalogReader._directions = { "server", "clients" }
EntityCatalogReader._access = { "controller", "owner", "scope" }
EntityCatalogReader._destinations = { "scope", "owner", "others" }
EntityCatalogReader._modes = { "unreliable", "sequenced", "reliable", "ordered" }
EntityCatalogReader._overflow = { "drop", "resync", "disconnect" }

--- Creates a staged reader with input and slot capacity admitted before parsing.
--- Failed constructor cleanup throws the fenced owner for an explicit retry.
--- @param options SyncEntityCatalogReaderOptions Immutable input and finite capacities.
--- @return SyncEntityCatalogReader reader Pending catalog reader.
function EntityCatalogReader:new(options)
    assert(self == EntityCatalogReader and type(options) == "table" and getmetatable(options) == nil,
        "invalid_entity_catalog_reader_options")
    for key in next, options do
        assert(key == "bytes" or key == "budget" or key == "maximumClasses" or key == "maximumFields"
            or key == "maximumOperations" or key == "maximumStreams"
            or key == "maximumBytes" or key == "maximumNodes",
            "invalid_entity_catalog_reader_option")
    end
    local budget = options.budget
    local classes = options.maximumClasses
    local fields = options.maximumFields
    local operations = options.maximumOperations
    local streams = options.maximumStreams
    local bytes = options.maximumBytes
    local nodes = options.maximumNodes
    if classes == nil then classes = 32 end
    if fields == nil then fields = 16 end
    if operations == nil then operations = 16 end
    if streams == nil then streams = 4096 end
    if bytes == nil then bytes = 65536 end
    if nodes == nil then nodes = 256 end
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"), "invalid_entity_catalog_budget")
    assert(Schema._inRange(classes, 0, Limits.bootstrap():get("schemaMessages")), "invalid_entity_catalog_classes")
    assert(Schema._inRange(fields, 0, Limits.bootstrap():get("formatFields")), "invalid_entity_catalog_fields")
    assert(Schema._inRange(operations, 0, Limits.bootstrap():get("formatFields")),
        "invalid_entity_catalog_operations")
    assert(Schema._inRange(streams, 1, 16777216), "invalid_entity_catalog_streams")
    assert(Schema._inRange(bytes, 12, Limits.bootstrap():get("schemaDeclarationBytes")), "invalid_entity_catalog_bytes")
    assert(Schema._inRange(nodes, 1, Limits.bootstrap():get("schemaDescriptorNodes")), "invalid_entity_catalog_nodes")
    assert(type(options.bytes) == "string" and #options.bytes <= bytes, "invalid_entity_catalog_input")
    -- Every descriptor requires a two-byte length and at least two signature bytes.
    local descriptors = math.min(classes * (fields + operations * fields * 2),
        math.floor(#options.bytes / 4))
    local admitted = Budget.reserve(budget, {
        items = 2 + descriptors + math.min(fields, descriptors), bytes = #options.bytes,
    })
    assert(admitted.ok, "entity_catalog_capacity_unavailable")
    local owner = setmetatable({
        _budget = budget, _reservation = admitted.value, _input = options.bytes,
        _leases = {}, _leaseCount = 0, _maximumClasses = classes, _maximumFields = fields,
        _maximumOperations = operations, _maximumStreams = streams,
        _maximumBytes = bytes, _maximumNodes = nodes, _position = 1, _count = 0,
        _entity = 1, _streamCount = 0, _streamIndex = 1, _field = 1, _fieldCount = 0, _operationCount = 0,
        _operationIndex = 1, _parameterCount = 0, _resultCount = 0,
        _resultPresent = false, _phase = "header", _busy = false,
    }, EntityCatalogReader)
    local created, decoder = pcall(TypeDecoder.new, TypeDecoder, { budget = budget, maximumNodes = nodes })
    if not created then
        if Class.isInstance(decoder, TypeDecoder) then owner._decoder = decoder end
        local retired = pcall(EntityCatalogReader.dispose, owner)
        if not retired then error(owner, 0) end
        error("entity_catalog_decoder_unavailable", 2)
    end
    owner._decoder = decoder
    return owner
end

--- Reads one bounded little-endian integer without advancing on truncation.
--- @param width integer Byte count.
--- @return integer? value Decoded integer, absent on truncation.
function EntityCatalogReader:_unsigned(width)
    if self._position + width - 1 > #self._input then return nil end
    local value = UnsignedLE.decode(self._input, self._position, width)
    self._position = self._position + width
    return value
end

--- Reads one nonempty bounded identifier.
--- @return string? name Valid identifier, absent on malformed input.
function EntityCatalogReader:_name()
    local length = self:_unsigned(1)
    if not length or length == 0 or length > Limits.bootstrap():get("schemaIdentifierBytes")
        or self._position + length - 1 > #self._input then return nil end
    local name = self._input:sub(self._position, self._position + length - 1)
    self._position = self._position + length
    if not Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")) then return nil end
    return name
end

--- Reads an already bounded byte sequence.
--- @param length integer Nonnegative byte count.
--- @return string? bytes Copied bytes, absent on truncation.
function EntityCatalogReader:_bytes(length)
    if self._position + length - 1 > #self._input then return nil end
    local bytes = self._input:sub(self._position, self._position + length - 1)
    self._position = self._position + length
    return bytes
end

--- Validates the catalog header and creates an isolated tentative schema.
--- @return string? reason Stable parsing or admission refusal.
function EntityCatalogReader:_header()
    if #self._input < 12 or self._input:sub(1, 4) ~= "SEC\2" then return "invalid_entity_catalog_header" end
    self._position = 5
    local count = self:_unsigned(2)
    local pool, streams = self:_unsigned(4), self:_unsigned(2)
    if count > self._maximumClasses then return "entity_catalog_capacity_exceeded" end
    if streams > Limits.bootstrap():get("schemaNamedStreams")
        or 1 + pool + streams > self._maximumStreams then return "entity_catalog_stream_capacity_exceeded" end
    local created, schema = pcall(Schema.new, Schema, {
        budget = self._budget, maximumMessages = 1, maximumComponents = 0, maximumEntityClasses = count,
        maximumServices = 0, maximumEvents = 0, maximumTypes = 0,
        maximumOperations = self._maximumOperations,
        maximumFields = self._maximumFields, maximumBytes = self._maximumBytes,
        poolSize = pool, maxStreams = self._maximumStreams,
    })
    if not created then
        if Class.isInstance(schema, Schema) then self._schema = schema end
        return "entity_catalog_schema_unavailable"
    end
    self._schema, self._count, self._streamCount, self._phase = schema, count, streams, "stream"
end

--- Declares the next canonical stream name before reconstructing classes.
--- @return string? reason Stable malformed-input or declaration refusal.
function EntityCatalogReader:_streamName()
    if self._streamIndex > self._streamCount then
        self._phase = "entity"
        return
    end
    local name = self:_name()
    if not name or not StreamMap._validName(name)
        or (self._previousStream and not StreamMap._less(self._previousStream, name)) then
        return "invalid_entity_catalog_stream"
    end
    local declared = pcall(self._schema.stream, self._schema, name)
    if not declared then return "entity_catalog_stream_refused" end
    self._previousStream, self._streamIndex = name, self._streamIndex + 1
end

--- Reads a class header or publishes a fully reconstructed projection.
--- @return string? reason Stable invalid or incomplete catalog refusal.
function EntityCatalogReader:_entityHeader()
    if self._entity > self._count then
        if self._position ~= #self._input + 1 then return "entity_catalog_trailing_bytes" end
        local called, frozen = pcall(Schema.freeze, self._schema)
        if not called or not frozen then
            if Class.isInstance(frozen, StreamMap) then self._partialStream = frozen end
            return "entity_catalog_freeze_failed"
        end
        self._phase = "ready"
        return
    end
    local name, count, operations = self:_name(), self:_unsigned(1), self:_unsigned(1)
    if not name or not count or count > self._maximumFields
        or not operations or operations > self._maximumOperations then return "invalid_entity_catalog_class" end
    if self._schema:getEntityClass(name) then return "duplicate_entity_catalog_class" end
    local created, entity = pcall(Schema.entityClass, self._schema, name)
    if not created then return "entity_catalog_class_refused" end
    self._definition, self._fieldCount, self._field = entity, count, 1
    self._operationCount, self._operationIndex, self._phase = operations, 1, "field"
end

--- Starts one bounded field descriptor after validating metadata.
--- @return string? reason Stable malformed-input or decoder refusal.
function EntityCatalogReader:_fieldHeader()
    if self._field > self._fieldCount then
        self._field, self._phase = 1, "operation"
        return
    end
    local name, audienceCode, sendCode = self:_name(), self:_unsigned(1), self:_unsigned(1)
    local length = self:_unsigned(2)
    local audience, send = EntityCatalogReader._audiences[audienceCode], EntityCatalogReader._sends[sendCode]
    if not name or not audience or not send or not length or length < 2
        or length > #self._input - self._position + 1 then return "invalid_entity_catalog_field" end
    local started, reason = self._decoder:beginSlice(self._input, self._position, length)
    if not started then return reason end
    self._position = self._position + length
    self._fieldName, self._audience, self._send, self._typeTarget, self._phase =
        name, audience, send, "attribute", "type"
end

--- Parses and validates a complete operation header before declaring it.
--- @return string? reason Stable malformed-input or declaration refusal.
function EntityCatalogReader:_operationHeader()
    if self._operationIndex > self._operationCount then
        self._entity, self._definition, self._phase = self._entity + 1, nil, "entity"
        return
    end
    local name = self:_name()
    local directionCode, accessCode, audienceCode, modeCode =
        self:_unsigned(1), self:_unsigned(1), self:_unsigned(1), self:_unsigned(1)
    local streamLength = self:_unsigned(1)
    local direction, access = EntityCatalogReader._directions[directionCode], EntityCatalogReader._access[accessCode]
    local audience, mode = EntityCatalogReader._destinations[audienceCode], EntityCatalogReader._modes[modeCode]
    if not name or not direction or not accessCode or (accessCode ~= 0 and not access)
        or not audience or not mode or not streamLength
        or streamLength > Limits.bootstrap():get("schemaIdentifierBytes") then
        return "invalid_entity_catalog_operation"
    end
    local stream
    if streamLength > 0 then
        stream = self:_bytes(streamLength)
        if not stream then return "invalid_entity_catalog_operation" end
    end
    local rateFlag = self:_unsigned(1)
    if rateFlag ~= 0 and rateFlag ~= 1 then return "invalid_entity_catalog_operation" end
    local rate
    if rateFlag == 1 then
        local nextPosition
        rate, nextPosition = Ieee754.decode64(self._input, self._position)
        if not nextPosition then return "invalid_entity_catalog_operation" end
        self._position = nextPosition
    end
    local resultFlag, resultCount, coalesceFlag = self:_unsigned(1), self:_unsigned(1), self:_unsigned(1)
    if (resultFlag ~= 0 and resultFlag ~= 1) or not resultCount
        or resultCount > self._maximumFields or (resultFlag == 0 and resultCount ~= 0)
        or (coalesceFlag ~= 0 and coalesceFlag ~= 1) then
        return "invalid_entity_catalog_operation"
    end
    local coalesce
    if coalesceFlag == 1 then
        local length = self:_unsigned(1)
        if not length or length > 64 then return "invalid_entity_catalog_operation" end
        coalesce = self:_bytes(length)
        if not coalesce then return "invalid_entity_catalog_operation" end
    end
    local overflowCode, parameterCount = self:_unsigned(1), self:_unsigned(1)
    local overflow = EntityCatalogReader._overflow[overflowCode]
    if not overflowCode or (overflowCode ~= 0 and not overflow)
        or not parameterCount or parameterCount > self._maximumFields then
        return "invalid_entity_catalog_operation"
    end
    local streamed = mode == "ordered" or mode == "sequenced"
    if (streamed and not stream) or (not streamed and stream)
        or (direction == "server" and (not access or audience ~= "scope"))
        or (direction == "clients" and (access or rate)) then
        return "invalid_entity_catalog_operation"
    end
    local created, operation = pcall(self._definition.operation, self._definition, name)
    if not created then return "entity_catalog_operation_refused" end
    local configured = pcall(function()
        operation:runsOn(direction):delivery(mode)
        if access then operation:from(access) end
        if direction == "clients" then operation:audience(audience) end
        if stream then operation:stream(stream) end
        if rate then operation:rateLimit(rate) end
        if coalesce then operation:coalesce(coalesce) end
        if overflow then operation:overflow(overflow) end
    end)
    if not configured then return "entity_catalog_operation_refused" end
    self._operation, self._parameterCount = operation, parameterCount
    self._resultPresent, self._resultCount, self._resultTypes = resultFlag == 1, resultCount, {}
    self._field, self._phase = 1, "parameter"
end

--- Starts a parameter or result type descriptor without publishing its declaration.
--- @return string? reason Stable malformed-input or decoder refusal.
function EntityCatalogReader:_operationField()
    if self._phase == "parameter" and self._field > self._parameterCount then
        self._field, self._phase = 1, "result"
        return
    end
    if self._phase == "result" and self._field > self._resultCount then
        if self._resultPresent then
            local added = pcall(self._operation.returns, self._operation,
                unpack(self._resultTypes, 1, self._resultCount))
            if not added then return "entity_catalog_result_refused" end
        end
        self._operation, self._resultTypes = nil, nil
        self._operationIndex, self._phase = self._operationIndex + 1, "operation"
        return
    end
    local target = self._phase
    local name
    if target == "parameter" then
        name = self:_name()
        if not name then return "invalid_entity_catalog_operation_field" end
    end
    local length = self:_unsigned(2)
    if not length or length < 2 or length > #self._input - self._position + 1 then
        return "invalid_entity_catalog_operation_field"
    end
    local started, reason = self._decoder:beginSlice(self._input, self._position, length)
    if not started then return reason end
    self._position = self._position + length
    self._fieldName, self._typeTarget, self._phase = name, target, "type"
end

--- Advances one descriptor transition and commits only a completely decoded field.
--- @return string? reason Stable decoder or declaration refusal.
function EntityCatalogReader:_type()
    local state, reason = self._decoder:step(1)
    if not state then return reason end
    if state ~= "ready" then return end
    local wireType, lease = self._decoder:take()
    self._leaseCount = self._leaseCount + 1
    self._leases[self._leaseCount] = lease
    local target = self._typeTarget
    if target == "attribute" then
        local added = pcall(self._definition.attribute, self._definition, self._fieldName, wireType,
            { audience = self._audience, send = self._send })
        if not added then return "entity_catalog_field_refused" end
    elseif target == "parameter" then
        local added = pcall(self._operation.param, self._operation, self._fieldName, wireType)
        if not added then return "entity_catalog_parameter_refused" end
    else
        self._resultTypes[self._field] = wireType
    end
    self._fieldName, self._audience, self._send = nil, nil, nil
    self._typeTarget = nil
    self._field, self._phase = self._field + 1, target == "attribute" and "field" or target
end

--- Advances one bounded parser transition.
--- @return string? reason Stable refusal.
function EntityCatalogReader:_advance()
    if self._phase == "header" then return self:_header() end
    if self._phase == "stream" then return self:_streamName() end
    if self._phase == "entity" then return self:_entityHeader() end
    if self._phase == "field" then return self:_fieldHeader() end
    if self._phase == "operation" then return self:_operationHeader() end
    if self._phase == "parameter" or self._phase == "result" then return self:_operationField() end
    return self:_type()
end

--- Advances staged reconstruction without exposing incomplete classes.
--- @param maximumWork integer Work units from one through schemaDescriptorWork.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string outcome Work performed or stable failure.
function EntityCatalogReader:step(maximumWork)
    if self._phase == "closed" then return nil, "entity_catalog_reader_closed" end
    if self._busy then return nil, "entity_catalog_reader_in_use" end
    if self._failure then return nil, self._failure end
    if not Schema._inRange(maximumWork, 1, Limits.bootstrap():get("schemaDescriptorWork")) then
        return nil, "invalid_entity_catalog_work"
    end
    if self._phase == "ready" then return "ready", 0 end
    self._busy = true
    local processed = 0
    while processed < maximumWork and self._phase ~= "ready" do
        local called, failure = pcall(EntityCatalogReader._advance, self)
        if not called then failure = "entity_catalog_reader_failed" end
        if failure then
            self._phase, self._failure, self._busy = "failed", failure, false
            return nil, failure
        end
        processed = processed + 1
    end
    self._busy = false
    return self._phase == "ready" and "ready" or "pending", processed
end

--- Borrows the fully reconstructed schema while this reader remains alive.
--- @return SyncSchema? schema Frozen projected schema, absent before publication.
--- @return string? reason Pending, failed or closed refusal.
function EntityCatalogReader:getSchema()
    if self._phase == "closed" then return nil, "entity_catalog_reader_closed" end
    if self._failure then return nil, self._failure end
    if self._phase ~= "ready" then return nil, "entity_catalog_pending" end
    return self._schema
end

--- Releases owned schema, decoder, type leases and input accounting.
--- @return nil
function EntityCatalogReader:_retire()
    if self._partialStream then self._partialStream:dispose(); self._partialStream = nil end
    if self._schema then self._schema:dispose(); self._schema = nil end
    if self._decoder then self._decoder:dispose(); self._decoder = nil end
    if self._leases then
        for index = 1, self._leaseCount do
            if self._leases[index] then
                assert(self._leases[index]:release().ok, "entity_catalog_type_release_failed")
                self._leases[index] = false
            end
        end
        self._leases = nil
    end
    self._input, self._definition, self._fieldName = nil, nil, nil
    self._operation, self._resultTypes, self._typeTarget = nil, nil, nil
    self._previousStream = nil
    if self._reservation then
        assert(self._reservation:release().ok, "entity_catalog_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences parsing and retries retirement after dependent bindings have retired.
--- @return nil
function EntityCatalogReader:dispose()
    if self._busy then error("entity_catalog_reader_in_use", 2) end
    if not self._reservation then return end
    if self._schema and self._schema._bindingCount > 0 then error("schema_binding_in_use", 2) end
    self._phase, self._busy = "closed", true
    local retired = pcall(EntityCatalogReader._retire, self)
    self._busy = false
    if not retired then error("entity_catalog_reader_disposal_failed", 2) end
end

return EntityCatalogReader
