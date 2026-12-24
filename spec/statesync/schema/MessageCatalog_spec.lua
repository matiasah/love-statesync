--- Exercises message-catalog reconstruction, interoperability and bounded hostile input.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local ByteReader = require("statesync.codec.ByteReader")
local ByteWriter = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local MessageBinding = require("statesync.schema.MessageBinding")
local CatalogWriter = require("statesync.schema.MessageCatalogWriter")
local CatalogReader = require("statesync.schema.MessageCatalogReader")
local RemoteMessageBinding = require("statesync.schema.RemoteMessageBinding")

--- Registers bounded message-catalog scenarios.
--- @return nil
describe("Message catalog", function()
    local budget, schema, output, encoder, decoder, serverBinding, clientBinding, remoteBinding, release

    --- Creates a small frozen local schema and a generous shared accounting scope.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 300000, bytes = 2000000 }) })
        schema = Schema:new({ budget = budget, maximumMessages = 5, maximumFields = 2,
            maximumBytes = 2048, poolSize = 2 })
        schema:message("First", "unreliable"):field("value", T.uint8)
        schema:message("Second", "ordered", "updates"):field("value", T.optional(T.uint16))
        schema:message("Pooled", "ordered", "entity")
        schema:message("Latest", "sequenced", "updates")
        schema:message("Reliable", "reliable")
        schema:freeze()
        output = ByteWriter:new({ budget = budget, capacity = 2048 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget })
        release = Reservation.release
    end)

    --- Retires all resources in dependency order.
    --- @return nil
    after_each(function()
        Reservation.release = release
        if remoteBinding then remoteBinding:dispose(); remoteBinding = nil end
        if clientBinding then clientBinding:dispose(); clientBinding = nil end
        if serverBinding then serverBinding:dispose(); serverBinding = nil end
        if decoder then decoder:dispose(); decoder = nil end
        encoder:dispose()
        output:dispose()
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Drives a catalog writer to completion and returns its finalized bytes.
    --- @return string bytes Encoded message catalog.
    local function encode()
        local state = "pending"
        while state == "pending" do
            local processed
            state, processed = encoder:step(1)
            assert.is_not_nil(state)
            assert.equals(1, processed)
        end
        return assert(output:finish())
    end

    --- Drives a catalog reader to success or a stable failure.
    --- @param reader SyncMessageCatalogReader Pending reader.
    --- @return string? state Ready state, absent on failure.
    --- @return integer|string outcome Work count or failure reason.
    local function decode(reader)
        local state, outcome = "pending", 0
        local total = 0
        while state == "pending" do
            state, outcome = reader:step(1)
            total = total + 1
            assert.is_true(total < 1000)
        end
        return state, outcome
    end

    --- A remote owner reconstructs definitions and independently binds interoperable codecs.
    --- @return nil
    it("round-trips an independent schema and binds its message codecs", function()
        assert.has_error(function() schema:dispose() end, "schema_binding_in_use")
        local bytes = encode()
        decoder = CatalogReader:new({ bytes = bytes, budget = budget })
        assert.same({ nil, "message_catalog_pending" }, { decoder:getSchema() })
        assert.equals("ready", decode(decoder))
        local remote = assert(decoder:getSchema())
        assert.is_not.equal(schema, remote)
        assert.equals(1, remote:getStreamId("updates"))
        assert.equals(2, remote:getEntityStreamId(0))
        assert.equals(3, remote:getEntityStreamId(1))
        local name, wireType = remote:getMessage("Second"):getField(1)
        assert.equals("value", name)
        assert.equals(T.optional(T.uint16):getSignature(), wireType:getSignature())
        local options = { budget = budget, maximumTypeId = 20, maximumUnreliableBytes = 8,
            maximumReliableBytes = 8 }
        options.schema = schema
        serverBinding = MessageBinding:new(options)
        options.schema = remote
        clientBinding = MessageBinding:new(options)
        assert.equals("ready", serverBinding:step(5))
        assert.equals("ready", clientBinding:step(5))
        assert.equals(17, clientBinding:getId("Second"))
        local _, latestMode = clientBinding:get(19)
        local _, reliableMode = clientBinding:get(20)
        assert.equals("sequenced", latestMode)
        assert.equals("reliable", reliableMode)
        local serverCodec, clientCodec = serverBinding:get(17), clientBinding:get(17)
        local payload = ByteWriter:new({ budget = budget, capacity = 8 })
        local input = ByteReader:new({ budget = budget, maximumBytes = 8 })
        assert.is_true(serverCodec:write(payload, 513))
        assert.is_true(input:reset(payload:finish()))
        assert.equals(513, clientCodec:readExact(input))
        assert.has_error(function() decoder:dispose() end, "schema_binding_in_use")
        input:dispose()
        payload:dispose()
    end)

    --- Streams used only by omitted declarations still affect shared and pool IDs.
    --- @return nil
    it("preserves streams belonging to events, services and explicit declarations", function()
        encoder:dispose()
        output:dispose()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1,
            maximumBytes = 2048, poolSize = 2 })
        schema:message("Updates", "ordered", "updates"):field("value", T.uint8)
        schema:event("alpha"):publishedBy("server")
        schema:service("beta"):operation("call"):runsOn("clients")
        schema:stream("gamma")
        assert.is_true(schema:freeze())
        output = ByteWriter:new({ budget = budget, capacity = 2048 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget })
        decoder = CatalogReader:new({ bytes = encode(), budget = budget })
        assert.equals("ready", decode(decoder))
        local remote = assert(decoder:getSchema())
        assert.equals(4, schema:getStreamId("updates"))
        assert.equals(schema:getStreamId("updates"), remote:getStreamId("updates"))
        assert.equals(schema:getStreamId("alpha"), remote:getStreamId("alpha"))
        assert.equals(schema:getStreamId("beta"), remote:getStreamId("beta"))
        assert.equals(schema:getStreamId("gamma"), remote:getStreamId("gamma"))
        assert.equals(schema:getEntityStreamId(0), remote:getEntityStreamId(0))
        serverBinding = MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = 16,
            maximumUnreliableBytes = 1, maximumReliableBytes = 1 })
        clientBinding = MessageBinding:new({ schema = remote, budget = budget, maximumTypeId = 16,
            maximumUnreliableBytes = 1, maximumReliableBytes = 1 })
        assert.equals("ready", serverBinding:step(1))
        assert.equals("ready", clientBinding:step(1))
        assert.equals(serverBinding:getStreamId(16), clientBinding:getStreamId(16))
    end)

    --- Version-three payload catalogs preserve generated origins without conflating semantic names.
    --- @return nil
    it("binds remote service and event payloads with independent namespaces", function()
        encoder:dispose()
        output:dispose()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1,
            maximumServices = 2, maximumEvents = 1, maximumBytes = 2048 })
        schema:message("Shared", "unreliable"):field("value", T.uint8)
        schema:service("First"):operation("Shared"):runsOn("clients"):param("value", T.uint16)
        schema:service("Second"):operation("Shared"):runsOn("server"):delivery("reliable"):param("flag", T.bool)
        schema:event("Shared"):attribute("number", T.uint8):publishedBy("server")
        assert.is_true(schema:freeze())
        output = ByteWriter:new({ budget = budget, capacity = 2048 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget, includeServiceEvents = true })
        local bytes = encode()
        assert.equals(3, bytes:byte(4))
        for size = 0, #bytes - 1 do
            local incomplete = CatalogReader:new({ bytes = bytes:sub(1, size), budget = budget })
            local decoded, reason = decode(incomplete)
            assert.is_nil(decoded)
            assert.same({ nil, reason }, { incomplete:getOrigin(16) })
            incomplete:dispose()
        end
        serverBinding = MessageBinding:new({ schema = schema, budget = budget, includeServiceEvents = true,
            maximumTypeId = 19, maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.equals("ready", serverBinding:step(4))
        remoteBinding = RemoteMessageBinding:new({ bytes = bytes, budget = budget, maximumTypeId = 19,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ nil, "remote_message_binding_pending" }, { remoteBinding:getEventId("Shared") })
        local state = "pending"
        while state == "pending" do state = assert(remoteBinding:step(32)) end
        assert.equals("ready", state)
        assert.equals(16, remoteBinding:getId("Shared"))
        assert.equals(17, remoteBinding:getServiceOperationId("First", "Shared"))
        assert.equals(18, remoteBinding:getServiceOperationId("Second", "Shared"))
        assert.equals(19, remoteBinding:getEventId("Shared"))
        assert.same({ "service_operation", "First", "Shared" }, { remoteBinding:getOrigin(17) })
        assert.same({ "event", nil, "Shared" }, { remoteBinding:getOrigin(19) })
        assert.same({ nil, "service_operation_not_found" }, { remoteBinding:getServiceOperationId("Other", "Shared") })
        assert.same({ nil, "invalid_schema_identifier" }, { remoteBinding:getServiceOperationId(nil, "Shared") })
        assert.equals(serverBinding:getStreamId(17), remoteBinding:getStreamId(17))
        local _, mode, name = remoteBinding:get(17)
        assert.equals("ordered", mode)
        assert.equals("Shared", name)
        local payload = ByteWriter:new({ budget = budget, capacity = 8 })
        local input = ByteReader:new({ budget = budget, maximumBytes = 8 })
        assert.is_true(serverBinding:get(17):write(payload, 513))
        assert.is_true(input:reset(payload:finish()))
        assert.equals(513, remoteBinding:get(17):readExact(input))
        assert.is_true(payload:reset())
        assert.is_true(serverBinding:get(19):write(payload, 73))
        assert.is_true(input:reset(payload:finish()))
        assert.equals(73, remoteBinding:get(19):readExact(input))
        input:dispose()
        payload:dispose()
    end)

    --- Version three has a fixed origin-and-owner prefix ahead of each payload declaration.
    --- @return nil
    it("writes canonical version-three payload identities", function()
        encoder:dispose()
        output:dispose()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumServices = 1,
            maximumEvents = 1, maximumFields = 0, maximumBytes = 512 })
        schema:message("A", "unreliable")
        schema:service("S"):operation("B"):runsOn("clients"):delivery("unreliable")
        schema:event("E"):publishedBy("server"):delivery("unreliable")
        assert.is_true(schema:freeze())
        output = ByteWriter:new({ budget = budget, capacity = 512 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget, includeServiceEvents = true })
        assert.equals("SMC\3\0\0\0\3\0\0\0" .. "\0\0\1A\0\0\0"
            .. "\1\1S\1B\0\0\0" .. "\2\0\1E\0\0\0", encode())
    end)

    --- Generated payload origins are canonical, unique and inaccessible before complete reconstruction.
    --- @return nil
    it("rejects malformed or duplicate version-three payload identities", function()
        local header = "SMC\3\0\0\0\2\0\0\0"
        local message = "\0\0\1A\2\0\0"
        local event = "\2\0\1A\2\0\0"
        local service = "\1\1S\1A\2\0\0"
        local cases = {
            { header .. message .. message, "duplicate_message_catalog_message" },
            { header .. event .. message, "invalid_message_catalog_origin" },
            { header .. "\1\0\1A\2\0\0" .. message, "invalid_message_catalog_origin" },
            { header .. "\0\1S\1A\2\0\0" .. message, "invalid_message_catalog_origin" },
            { header .. "\3\0\1A\2\0\0" .. message, "invalid_message_catalog_origin" },
            { header .. service .. service, "duplicate_message_catalog_message" },
            { "SMC\3\0\0\0\3\0\0\0" .. service .. "\1\1T\1A\2\0\0" .. "\1\1S\1B\2\0\0",
                "invalid_message_catalog_origin" },
        }
        for _, case in ipairs(cases) do
            local reader = CatalogReader:new({ bytes = case[1], budget = budget })
            assert.same({ nil, case[2] }, { decode(reader) })
            assert.same({ nil, case[2] }, { reader:getOrigin(16) })
            reader:dispose()
        end
    end)

    --- Version two has fixed little-endian counts and byte-sorted stream names.
    --- @return nil
    it("writes the exact version-two catalog bytes", function()
        encoder:dispose()
        output:dispose()
        schema:dispose()
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 0,
            maximumBytes = 512, poolSize = 2 })
        schema:message("M", "ordered", "updates")
        schema:event("alpha"):publishedBy("server")
        assert.is_true(schema:freeze())
        output = ByteWriter:new({ budget = budget, capacity = 512 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget })
        assert.equals("SMC\2\2\0\0\1\0\2\0\5alpha\7updates\1M\3\7updates\0", encode())
    end)

    --- Every strict truncation and trailing byte is rejected without publishing a schema.
    --- @return nil
    it("rejects every truncated prefix and noncanonical trailing bytes", function()
        local bytes = encode()
        for size = 0, #bytes - 1 do
            local reader = CatalogReader:new({ bytes = bytes:sub(1, size), budget = budget })
            local state, reason = decode(reader)
            assert.is_nil(state)
            assert.is_string(reason)
            assert.same({ nil, reason }, { reader:getSchema() })
            reader:dispose()
        end
        decoder = CatalogReader:new({ bytes = bytes .. "\0", budget = budget })
        assert.same({ nil, "message_catalog_trailing_bytes" }, { decode(decoder) })
    end)

    --- Repeated semantic names and invalid delivery metadata cannot create partial bindings.
    --- @return nil
    it("rejects duplicate declarations, invalid modes and malformed descriptors", function()
        local header = "SMC\1\0\0\0"
        local entry = "\1A\2\0\0"
        local cases = {
            { header .. "\2\0" .. entry .. entry, "duplicate_message_catalog_message" },
            { header .. "\1\0" .. "\1A\4\0\0", "invalid_message_catalog_message" },
            { header .. "\1\0" .. "\1A\2\1x\0", "message_catalog_declaration_refused" },
            { header .. "\1\0" .. "\1A\2\0\1\1x\2\0\255\255", "unsupported_type_descriptor_version" },
            { header .. "\1\0" .. "\1A\2\0\2\1x\10\0" .. T.bool:getSignature()
                .. "\1x\10\0" .. T.bool:getSignature(), "message_catalog_field_refused" },
            { "SMC\2\0\0\0\0\0", "invalid_message_catalog_header" },
        }
        for _, case in ipairs(cases) do
            local reader = CatalogReader:new({ bytes = case[1], budget = budget })
            assert.same({ nil, case[2] }, { decode(reader) })
            reader:dispose()
        end
    end)

    --- A failed output reservation release remains owned and can be retried.
    --- @return nil
    it("retains reconstructed types until cleanup succeeds", function()
        decoder = CatalogReader:new({ bytes = encode(), budget = budget })
        assert.equals("ready", decode(decoder))
        local lease = decoder._leases[1]
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() decoder:dispose() end, "message_catalog_reader_disposal_failed")
        assert.same({ nil, "message_catalog_reader_closed" }, { decoder:getSchema() })
        Reservation.release = release
        decoder:dispose()
    end)

    --- Writer capacity refusal is sticky and does not publish an incomplete field.
    --- @return nil
    it("reports writer capacity failure before writing a partial record", function()
        encoder:dispose()
        output:dispose()
        output = ByteWriter:new({ budget = budget, capacity = 11 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget })
        assert.same({ "pending", 1 }, { encoder:step(1) })
        assert.same({ nil, "writer_capacity" }, { encoder:step(1) })
        assert.equals(11, output:getLength())
        assert.same({ nil, "writer_capacity" }, { encoder:step(1) })
    end)

    --- Version two rejects unsorted, repeated, reserved and missing stream entries.
    --- @return nil
    it("validates the complete canonical version-two stream list", function()
        local header = "SMC\2\0\0\0\0\0"
        local cases = {
            { header .. "\2\0\1b\1a", "invalid_message_catalog_stream" },
            { header .. "\2\0\1a\1a", "invalid_message_catalog_stream" },
            { header .. "\1\0\6entity", "invalid_message_catalog_stream" },
            { "SMC\2\0\0\0\1\0\0\0\1A\3\1x\0", "message_catalog_stream_mismatch" },
        }
        for _, case in ipairs(cases) do
            local reader = CatalogReader:new({ bytes = case[1], budget = budget })
            assert.same({ nil, case[2] }, { decode(reader) })
            reader:dispose()
        end
    end)

    --- Existing version-one catalogs remain readable under their original stream semantics.
    --- @return nil
    it("reads legacy version-one message catalogs", function()
        decoder = CatalogReader:new({ bytes = "SMC\1\0\0\0\1\0\1A\2\0\0", budget = budget })
        assert.equals("ready", decode(decoder))
        assert.equals("A", decoder:getSchema():getMessageAt(1):getName())
    end)

    --- The documented 4,000-stream profile retains exact named and pooled IDs remotely.
    --- @return nil
    it("round-trips four thousand named streams", function()
        encoder:dispose()
        output:dispose()
        schema:dispose()
        assert.is_true(budget:dispose().ok)
        budget = Budget:new({ limits = Limits:new({ items = 300000, bytes = 2000000 }),
            maximumReservations = 10000 })
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 0,
            maximumBytes = 65536, poolSize = 1, maxStreams = 4002 })
        for index = 1, 4000 do schema:stream(string.format("s%04d", index)) end
        schema:message("Updates", "ordered", "s4000")
        assert.is_true(schema:freeze())
        output = ByteWriter:new({ budget = budget, capacity = 65536 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget })
        local writeState, writeReason = "pending", nil
        while writeState == "pending" do writeState, writeReason = encoder:step(32) end
        assert.equals("ready", writeState, writeReason)
        decoder = CatalogReader:new({ bytes = assert(output:finish()), budget = budget, maxStreams = 4002 })
        local state, reason = "pending", nil
        while state == "pending" do state, reason = decoder:step(32) end
        assert.equals("ready", state, reason)
        local remote = assert(decoder:getSchema())
        assert.equals(4000, remote:getStreamId("s4000"))
        assert.equals(4001, remote:getEntityStreamId(0))
    end)

    --- Capacity and work arguments are checked before any parsing or publication.
    --- @return nil
    it("enforces configured catalog capacities and bounded work", function()
        local bytes = encode()
        decoder = CatalogReader:new({ bytes = bytes, budget = budget, maximumMessages = 4 })
        assert.same({ nil, "invalid_message_catalog_work" }, { decoder:step(0) })
        assert.same({ nil, "invalid_message_catalog_work" }, { decoder:step(33) })
        assert.same({ nil, "message_catalog_capacity_exceeded" }, { decoder:step(1) })
        assert.same({ nil, "message_catalog_capacity_exceeded" }, { decoder:getSchema() })
        assert.has_error(function()
            CatalogReader:new({ bytes = bytes, budget = budget, maximumNodes = false })
        end, "invalid_message_catalog_nodes")
    end)

    --- Parsing and profile-bound codec compilation publish together, never partially.
    --- @return nil
    it("atomically reconstructs and binds a remote catalog", function()
        local bytes = encode()
        remoteBinding = RemoteMessageBinding:new({ bytes = bytes, budget = budget, maximumTypeId = 20,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ nil, "remote_message_binding_pending" }, { remoteBinding:get(16) })
        local state = "pending"
        while state == "pending" do
            local processed
            state, processed = remoteBinding:step(1)
            assert.is_not_nil(state)
            assert.equals(1, processed)
        end
        assert.equals("ready", state)
        assert.same({ "ready", 0 }, { remoteBinding:step(1) })
        assert.equals(17, remoteBinding:getId("Second"))
        assert.same({ "message", nil, "Second" }, { remoteBinding:getOrigin(17) })
        assert.same({ nil, "event_message_not_found" }, { remoteBinding:getEventId("Second") })
        assert.equals(2, remoteBinding:getStreamId(18, 0))
        local codec, mode, name = remoteBinding:get(17)
        assert.is_not_nil(codec)
        assert.equals("ordered", mode)
        assert.equals("Second", name)
        serverBinding = MessageBinding:new({ schema = schema, budget = budget, maximumTypeId = 20,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.equals("ready", serverBinding:step(5))
        local payload = ByteWriter:new({ budget = budget, capacity = 8 })
        local input = ByteReader:new({ budget = budget, maximumBytes = 8 })
        assert.is_true(serverBinding:get(17):write(payload, 513))
        assert.is_true(input:reset(payload:finish()))
        assert.equals(513, codec:readExact(input))
        input:dispose()
        payload:dispose()
    end)

    --- A selected profile that cannot carry all messages never exposes an earlier codec.
    --- @return nil
    it("rejects remote catalog profiles atomically", function()
        local bytes = encode()
        for _, case in ipairs({
            { 19, 8, "message_type_capacity_exceeded" },
            { 20, 1, "message_body_profile_exceeded" },
        }) do
            local binding = RemoteMessageBinding:new({ bytes = bytes, budget = budget, maximumTypeId = case[1],
                maximumUnreliableBytes = 8, maximumReliableBytes = case[2] })
            local state, reason = "pending"
            while state == "pending" do state, reason = binding:step(8) end
            assert.is_nil(state)
            assert.equals(case[3], reason)
            assert.same({ nil, reason }, { binding:get(16) })
            binding:dispose()
        end
    end)

    --- A failed compiled-codec release keeps its reconstructed schema and can be retried.
    --- @return nil
    it("preserves remote schema ownership during failed binding cleanup", function()
        remoteBinding = RemoteMessageBinding:new({ bytes = encode(), budget = budget, maximumTypeId = 20,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        local state = "pending"
        while state == "pending" do state = remoteBinding:step(32) end
        assert.equals("ready", state)
        local lease = remoteBinding._binding._entries[1].codec._reservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.has_error(function() remoteBinding:dispose() end, "remote_message_binding_disposal_failed")
        assert.same({ nil, "remote_message_binding_closed" }, { remoteBinding:get(16) })
        assert.is_not_nil(remoteBinding._reader)
        Reservation.release = release
        remoteBinding:dispose()
    end)
end)
