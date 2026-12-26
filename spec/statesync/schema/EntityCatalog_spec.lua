--- Exercises staged client entity projections and state-record interoperability.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local CatalogWriter = require("statesync.schema.EntityCatalogWriter")
local CatalogReader = require("statesync.schema.EntityCatalogReader")
local AttributeCodec = require("statesync.replication.AttributeCodec")
local ReplicaStore = require("statesync.replication.ReplicaStore")
local StateRecord = require("statesync.replication.StateRecord")

--- Registers entity catalog cases.
--- @return nil
describe("Entity catalog", function()
    local budget, schema, output, encoder, decoder

    --- Creates one frozen authoritative schema with inherited and private attributes.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 300000, bytes = 2000000 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumFields = 4, maximumBytes = 4096, poolSize = 1 })
        local base = schema:entityClass("Base"):attribute("hidden", T.uint8, { audience = "server" })
            :attribute("position", T.uint16)
        base:operation("move"):runsOn("server"):from("controller")
            :delivery("sequenced"):stream("move_stream"):rateLimit(12.5)
            :param("delta", T.array(T.uint8, 3)):returns(T.uint16, T.optional(T.uint8))
            :coalesce(""):overflow("resync")
        local player = schema:entityClass("Player", base)
            :attribute("inventory", T.array(T.uint8, 3), { audience = "owner" })
            :attribute("once", T.uint8, { send = "initial" })
        player:operation("notify"):runsOn("clients"):audience("others"):returns()
        schema:stream("unused_stream")
        assert.is_true(schema:freeze())
        output = Writer:new({ budget = budget, capacity = 4096 })
        encoder = CatalogWriter:new({ budget = budget, schema = schema, writer = output })
    end)

    --- Retires all fixture resources and checks accounting.
    --- @return nil
    after_each(function()
        if decoder then decoder:dispose(); decoder = nil end
        encoder:dispose()
        output:dispose()
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Completes a writer using one bounded unit per step.
    --- @return string bytes Finalized catalog.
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

    --- Drives a reader to publication or stable failure.
    --- @param reader SyncEntityCatalogReader Staged catalog reader.
    --- @return string? state Ready state or nil on failure.
    --- @return integer|string outcome Work count or refusal.
    local function decode(reader)
        local state, outcome = "pending", 0
        local work = 0
        while state == "pending" do
            state, outcome = reader:step(1)
            work = work + 1
            assert.is_true(work < 1000)
        end
        return state, outcome
    end

    --- The complete projection preserves order, signatures and visibility without authority-only data.
    --- @return nil
    it("reconstructs independent projected classes and interoperates with state records", function()
        assert.has_error(function() schema:dispose() end, "schema_binding_in_use")
        local bytes = encode()
        assert.is_nil(bytes:find("hidden", 1, true))
        decoder = CatalogReader:new({ budget = budget, bytes = bytes })
        assert.same({ nil, "entity_catalog_pending" }, { decoder:getSchema() })
        assert.equals("ready", decode(decoder))
        local remote = assert(decoder:getSchema())
        local player = assert(remote:getEntityClassAt(2))
        assert.equals("Player", player:getName())
        assert.equals(3, player:getResolvedAttributeCount())
        local name, wireType, audience = player:getResolvedAttribute(2)
        assert.equals("inventory", name)
        assert.equals(T.array(T.uint8, 3):getSignature(), wireType:getSignature())
        assert.equals("owner", audience)
        local _, _, _, send = player:getResolvedAttribute(3)
        assert.equals("initial", send)
        assert.equals(2, player:getResolvedOperationCount())
        local move = assert(player:getResolvedOperation(1))
        assert.equals("move", move:getName())
        assert.same({ "server", "controller", "scope", "sequenced", "move_stream", 12.5 },
            { move:getPolicy() })
        local parameter, parameterType = move:getParameter(1)
        assert.equals("delta", parameter)
        assert.equals(T.array(T.uint8, 3):getSignature(), parameterType:getSignature())
        local returns, coalesce, overflow = move:getDeliveryPolicy()
        assert.equals(2, returns:getFieldCount())
        assert.equals("", coalesce)
        assert.equals("resync", overflow)
        assert.equals(T.optional(T.uint8):getSignature(), select(2, returns:getField(2)):getSignature())
        local notify = assert(player:getResolvedOperation(2))
        assert.same({ "clients", nil, "others", "ordered", "entity" }, { notify:getPolicy() })
        assert.equals(0, notify:getDeliveryPolicy():getFieldCount())
        assert.equals(schema:getStreamId("move_stream"), remote:getStreamId("move_stream"))
        assert.equals(schema:getStreamId("unused_stream"), remote:getStreamId("unused_stream"))
        assert.equals(schema:getEntityStreamId(0), remote:getEntityStreamId(0))
        local world = World:new({ budget = budget, schema = schema, name = "test", maximumEntities = 1 })
        local source = assert(world:spawn(schema:getEntityClass("Player"),
            { hidden = 1, position = 10, inventory = { 2 }, once = 3 }))
        local writer = Writer:new({ budget = budget, capacity = 64 })
        local values = Writer:new({ budget = budget, capacity = 64 })
        local reader = Reader:new({ budget = budget, maximumBytes = 64 })
        local valueReader = Reader:new({ budget = budget, maximumBytes = 64 })
        local store = ReplicaStore:new({ budget = budget, schema = remote, capacity = 1, worldEpoch = 5 })
        local initial = assert(AttributeCodec.encode(source, { 2, 4 }, "other", "initial", values))
        assert.is_true(store:spawn(5, 1, 1, 1, 1, player, "other", { 1, 3 }, valueReader, initial))
        local options = { budget = budget, schema = schema, idBits = 2, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 }
        local sendCodec = StateRecord:new(options)
        options.schema = remote
        local receiveCodec = StateRecord:new(options)
        assert.is_true(source:set("position", 42))
        local record = assert(sendCodec:encode(source, 1, 1, 1, { 2 }, "other", writer, values))
        assert.equals(1, receiveCodec:apply(store, 5, 2, record, reader, valueReader))
        assert.equals(42, store:get(5, 1, 1, "position"))
        assert.has_error(function() decoder:dispose() end, "schema_binding_in_use")
        assert.is_true(receiveCodec:dispose())
        assert.is_true(sendCodec:dispose())
        assert.is_true(store:dispose())
        reader:dispose()
        valueReader:dispose()
        writer:dispose()
        values:dispose()
        assert.is_true(world:dispose())
    end)

    --- Truncated input must never publish a tentative class.
    --- @return nil
    it("fences truncated and trailing input before publication", function()
        local bytes = encode()
        for length = 0, #bytes - 1 do
            decoder = CatalogReader:new({ budget = budget, bytes = bytes:sub(1, length) })
            local state, reason = decode(decoder)
            assert.is_nil(state)
            assert.is_string(reason)
            assert.same({ nil, reason }, { decoder:getSchema() })
            decoder:dispose()
        end
        decoder = CatalogReader:new({ budget = budget, bytes = bytes .. "\0" })
        assert.same({ nil, "entity_catalog_trailing_bytes" }, { decode(decoder) })
    end)

    --- An empty catalog is valid even with zero class and field capacity.
    --- @return nil
    it("reconstructs an empty projection within zero class capacity", function()
        decoder = CatalogReader:new({ budget = budget, bytes = "SEC\2\0\0\0\0\0\0\0\0",
            maximumClasses = 0, maximumFields = 0 })
        assert.equals("ready", decode(decoder))
        assert.equals(0, decoder:getSchema():getEntityClassCount())
    end)

    --- A small projected class and its type fit in the default client item budget.
    --- @return nil
    it("admits a small catalog under a modest item budget", function()
        local minimal = Schema:new({ budget = budget, maximumEntityClasses = 1,
            maximumFields = 1, maximumBytes = 1024, poolSize = 1 })
        minimal:entityClass("P"):attribute("x", T.uint8)
        assert.is_true(minimal:freeze())
        local sink = Writer:new({ budget = budget, capacity = 1024 })
        local writer = CatalogWriter:new({ budget = budget, schema = minimal, writer = sink })
        local state = "pending"
        while state == "pending" do state = writer:step(1) end
        assert.equals("ready", state)
        local bytes = assert(sink:finish())
        local small = Budget:new({ limits = Limits:new({ items = 1024, bytes = 131072 }) })
        local reader = CatalogReader:new({ budget = small, bytes = bytes })
        assert.equals("ready", decode(reader))
        assert.equals("x", reader:getSchema():getEntityClass("P"):getResolvedAttribute(1))
        reader:dispose()
        assert.equals(0, small:getActiveReservations())
        assert.is_true(small:dispose().ok)
        writer:dispose()
        sink:dispose()
        minimal:dispose()
    end)

    --- Resource ceilings are checked against the advertised class count.
    --- @return nil
    it("rejects class counts above the admitted capacity", function()
        decoder = CatalogReader:new({ budget = budget, bytes = encode(), maximumClasses = 1 })
        assert.same({ nil, "entity_catalog_capacity_exceeded" }, { decode(decoder) })
    end)

    --- Profile ceilings reject operations and stream mappings before publication.
    --- @return nil
    it("enforces operation and stream ceilings", function()
        local bytes = encode()
        decoder = CatalogReader:new({ budget = budget, bytes = bytes, maximumOperations = 1 })
        assert.same({ nil, "invalid_entity_catalog_class" }, { decode(decoder) })
        decoder:dispose()
        decoder = CatalogReader:new({ budget = budget, bytes = bytes, maximumStreams = 2 })
        assert.same({ nil, "entity_catalog_stream_capacity_exceeded" }, { decode(decoder) })
    end)

    --- Operation direction and access codes are not silently downgraded.
    --- @return nil
    it("rejects malformed operation policies", function()
        local bytes = encode()
        local start = assert(bytes:find("\4move", 1, true))
        local direction = start + 5
        local malformed = bytes:sub(1, direction - 1) .. "\0" .. bytes:sub(direction + 1)
        decoder = CatalogReader:new({ budget = budget, bytes = malformed })
        assert.same({ nil, "invalid_entity_catalog_operation" }, { decode(decoder) })
        decoder:dispose()
        local access = start + 6
        malformed = bytes:sub(1, access - 1) .. "\0" .. bytes:sub(access + 1)
        decoder = CatalogReader:new({ budget = budget, bytes = malformed })
        assert.same({ nil, "invalid_entity_catalog_operation" }, { decode(decoder) })
    end)

    --- Named streams must be unique and in canonical order.
    --- @return nil
    it("rejects duplicate stream names", function()
        decoder = CatalogReader:new({ budget = budget,
            bytes = "SEC\2\0\0\0\0\0\0\2\0\1a\1a" })
        assert.same({ nil, "invalid_entity_catalog_stream" }, { decode(decoder) })
    end)

    --- Repeated class names are rejected even when their individual headers are valid.
    --- @return nil
    it("rejects duplicate classes without exposing the first", function()
        decoder = CatalogReader:new({ budget = budget,
            bytes = "SEC\2\2\0\0\0\0\0\0\0\1A\0\0\1A\0\0" })
        assert.same({ nil, "duplicate_entity_catalog_class" }, { decode(decoder) })
        assert.same({ nil, "duplicate_entity_catalog_class" }, { decoder:getSchema() })
    end)

    --- Invalid audience policy codes must not be interpreted as a default audience.
    --- @return nil
    it("rejects unknown attribute audience codes", function()
        local bytes = "SEC\2\1\0\0\0\0\0\0\0\1A\1\0\1x\3\0\2\0xx"
        decoder = CatalogReader:new({ budget = budget, bytes = bytes })
        assert.same({ nil, "invalid_entity_catalog_field" }, { decode(decoder) })
    end)

    --- Output exhaustion does not claim that a partially emitted catalog is ready.
    --- @return nil
    it("fences output capacity failures", function()
        local small = Writer:new({ budget = budget, capacity = 12 })
        local writing = CatalogWriter:new({ budget = budget, schema = schema, writer = small })
        assert.equals("pending", writing:step(1))
        assert.same({ nil, "writer_capacity" }, { writing:step(1) })
        assert.same({ nil, "writer_capacity" }, { writing:step(1) })
        writing:dispose()
        small:dispose()
    end)

    --- An operation header is admitted as a whole before any of its bytes are written.
    --- @return nil
    it("does not partially write an operation header when one byte short", function()
        local bytes = encode()
        local start = assert(bytes:find("\4move", 1, true))
        local parameter = assert(bytes:find("\5delta", start + 1, true))
        local small = Writer:new({ budget = budget, capacity = parameter - 2 })
        local writing = CatalogWriter:new({ budget = budget, schema = schema, writer = small })
        while writing._phase ~= "operation" do assert.equals("pending", writing:step(1)) end
        assert.equals(start - 1, small:getLength())
        assert.same({ nil, "writer_capacity" }, { writing:step(1) })
        assert.equals(start - 1, small:getLength())
        writing:dispose()
        small:dispose()
    end)

    --- Cleanup retains its final reservation if the accounting owner temporarily rejects release.
    --- @return nil
    it("keeps failed cleanup fenced and retryable", function()
        decoder = CatalogReader:new({ budget = budget, bytes = encode() })
        assert.equals("ready", decode(decoder))
        local release, target = budget._release, decoder._reservation._id
        --- Rejects only the catalog's own final reservation.
        --- @param owner SyncBudget Accounting owner.
        --- @param id integer Reservation identity.
        --- @return SyncResult result Injected failure or real release.
        budget._release = function(owner, id)
            if id == target then return Result.failure("injected_release_failure") end
            return release(owner, id)
        end
        assert.has_error(function() decoder:dispose() end, "entity_catalog_reader_disposal_failed")
        assert.same({ nil, "entity_catalog_reader_closed" }, { decoder:getSchema() })
        budget._release = release
        decoder:dispose()
    end)
end)
