--- Exercises profile-bound baseline entity framing and failure fencing.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local Client = require("statesync.Client")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local CatalogWriter = require("statesync.schema.EntityCatalogWriter")
local CatalogReader = require("statesync.schema.EntityCatalogReader")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local BaselineRecord = require("statesync.replication.BaselineRecord")
local StateRecord = require("statesync.replication.StateRecord")

--- Registers baseline record cases.
--- @return nil
describe("BaselineRecord", function()
    local budget, schema, world, entity, writer, valueWriter, reader, valueReader, receiver, codec

    --- Creates an authority and independently staged baseline.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 120000, bytes = 1000000 }) })
        schema = Schema:new({ budget = budget, maximumFields = 3,
            maximumEntityClasses = 1, maximumBytes = 4096 })
        local player = schema:entityClass("Player")
            :attribute("secret", T.uint8, { audience = "server" })
            :attribute("position", T.uint16)
            :attribute("private", T.uint8, { audience = "owner" })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, schema = schema, name = "test", maximumEntities = 1 })
        entity = assert(world:spawn(player, { secret = 99, position = 42, private = 7 }))
        writer = Writer:new({ budget = budget, capacity = 128 })
        valueWriter = Writer:new({ budget = budget, capacity = 128 })
        reader = Reader:new({ budget = budget, maximumBytes = 128 })
        valueReader = Reader:new({ budget = budget, maximumBytes = 128 })
        receiver = assert(BaselineReceiver:tryNew({
            budget = budget, schema = schema, capacity = 1, worldEpoch = 5, tick = 2, expectedEntities = 1,
        }))
        codec = BaselineRecord:new({ budget = budget, schema = schema, idBits = 3, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3,
            classBits = 2, classMaximum = 3 })
    end)

    --- Releases all fixture owners.
    --- @return nil
    after_each(function()
        assert.is_true(codec:dispose())
        assert.is_true(receiver:dispose())
        reader:dispose()
        valueReader:dispose()
        writer:dispose()
        valueWriter:dispose()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Encodes an initial record for the non-owner audience.
    --- @return string bytes Exact baseline record.
    local function encode()
        return assert(codec:encode(entity, 1, 1, 1, "other", writer, valueWriter))
    end

    --- A reconstructed catalog and transported baseline produce a separate client world.
    --- @return nil
    it("stages transported records against an independently reconstructed schema", function()
        local catalogWriter = CatalogWriter:new({ budget = budget, schema = schema, writer = writer })
        local state = "pending"
        while state == "pending" do state = assert(catalogWriter:step(1)) end
        local catalog = assert(writer:finish())
        catalogWriter:dispose()
        local catalogReader = CatalogReader:new({ budget = budget, bytes = catalog })
        state = "pending"
        while state == "pending" do state = assert(catalogReader:step(1)) end
        local remoteSchema = assert(catalogReader:getSchema())
        local remote = assert(BaselineReceiver:tryNew({
            budget = budget, schema = remoteSchema, capacity = 1, worldEpoch = 5, tick = 2, expectedEntities = 1,
            maximumCatchupChanges = 1, maximumCatchupBytes = 128,
        }))
        local remoteCodec = BaselineRecord:new({ budget = budget, schema = remoteSchema, idBits = 3, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3,
            classBits = 2, classMaximum = 3 })
        local network = MemoryNetwork:new()
        local server = MemoryTransport:new({ network = network })
        local peer = MemoryTransport:new({ network = network })
        assert.is_true(server:bind("server", 1000).ok)
        local destination = assert(peer:bind("peer", 1001).value)
        local record = encode()
        local stateOptions = { budget = budget, schema = schema, idBits = 3, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 }
        local outgoing = StateRecord:new(stateOptions)
        stateOptions.schema = remoteSchema
        local incoming = StateRecord:new(stateOptions)
        assert.is_true(entity:set("position", 50))
        local duringBaseline = assert(outgoing:encode(entity, 1, 1, 1, { 2 }, "other", writer, valueWriter))
        assert.is_true(server:send(duringBaseline, destination).ok)
        assert.is_true(server:send(record, destination).ok)
        assert.is_true(remote:enqueueStateRecord(incoming, 5, 3, assert(peer:receive())))
        assert.is_true(remoteCodec:stage(remote, "other", assert(peer:receive()), reader, valueReader))
        assert.same({ false, "baseline_catchup_pending" }, { remote:finish() })
        assert.same({ "ready", 1 }, { remote:step(reader, 1, valueReader) })
        local client = Client:new({ budget = budget, schema = remoteSchema })
        assert.is_true(client:connect("client", 1234).ok)
        assert.is_true(client:joinBaseline(nil, remote).ok)
        assert.equals(50, client.world:get(1, 1, "position"))
        assert.same({ nil, "replica_attribute_not_visible" }, { client.world:get(1, 1, "private") })
        assert.same({ nil, "replica_attribute_not_visible" }, { client.world:get(1, 1, "secret") })
        assert.is_true(entity:set("position", 55))
        local change = assert(outgoing:encode(entity, 1, 1, 1, { 2 }, "other", writer, valueWriter))
        assert.is_true(server:send(change, destination).ok)
        local applied = client:applyStateRecord(incoming, 4, assert(peer:receive()), reader, valueReader)
        assert.is_true(applied.ok)
        assert.equals(1, applied.value)
        assert.equals(55, client.world:get(1, 1, "position"))
        assert.is_true(incoming:dispose())
        assert.is_true(outgoing:dispose())
        assert.is_true(client:dispose().ok)
        assert.is_true(remoteCodec:dispose())
        assert.is_true(remote:dispose())
        catalogReader:dispose()
        assert.is_true(server:close().ok)
        assert.is_true(peer:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- A framed live spawn shares the baseline format and applies only after a despawn.
    --- @return nil
    it("applies a complete live spawn record to a published baseline", function()
        assert.is_true(codec:stage(receiver, "other", encode(), reader, valueReader))
        assert.is_true(receiver:finish())
        assert.is_true(receiver:applyDespawn(5, 1, 1, 1, 3))
        assert.is_true(entity:set("position", 55))
        local bytes = assert(codec:encode(entity, 1, 2, 1, "other", writer, valueWriter))
        --- Attempts reentrant retirement during framed record parsing.
        --- @param self SyncByteReader Reader being reset.
        --- @param input string Input record.
        --- @return boolean accepted Whether the reader accepted input.
        --- @return string? reason Optional reader refusal.
        reader.reset = function(self, input)
            assert.same({ false, "baseline_in_use" }, { receiver:dispose() })
            assert.same({ false, "baseline_record_in_use" }, { codec:dispose() })
            return Reader.reset(self, input)
        end
        assert.is_true(codec:applySpawn(receiver, 4, "other", bytes, reader, valueReader))
        reader.reset = nil
        assert.equals(55, receiver:getStore():get(5, 1, 2, "position"))
    end)

    --- A malformed ordered spawn cannot be skipped while retaining a published view.
    --- @return nil
    it("fences a published baseline when a framed live spawn is truncated", function()
        assert.is_true(codec:stage(receiver, "other", encode(), reader, valueReader))
        assert.is_true(receiver:finish())
        local store = assert(receiver:getStore())
        assert.is_true(receiver:applyDespawn(5, 1, 1, 1, 3))
        local bytes = assert(codec:encode(entity, 1, 2, 1, "other", writer, valueWriter))
        assert.same({ false, "truncated_input" },
            { codec:applySpawn(receiver, 4, "other", bytes:sub(1, -2), reader, valueReader) })
        assert.same({ nil, "baseline_rejected" }, { receiver:getStore() })
        assert.same({ nil, "replica_store_failed" }, { store:get(5, 1, 1, "position") })
    end)

    --- Profile-bound despawn identities retire only the exact live exposure.
    --- @return nil
    it("round trips a live despawn identity", function()
        assert.is_true(codec:stage(receiver, "other", encode(), reader, valueReader))
        assert.is_true(receiver:finish())
        local bytes = assert(codec:encodeDespawn(1, 1, 1, writer))
        assert.is_true(codec:applyDespawn(receiver, 3, bytes, reader))
        assert.same({ nil, "replica_not_found" }, { receiver:getStore():get(5, 1, 1, "position") })
    end)

    --- Malformed lifecycle framing must not leave the previous replica visible.
    --- @return nil
    it("fences a published baseline on noncanonical despawn padding", function()
        assert.is_true(codec:stage(receiver, "other", encode(), reader, valueReader))
        assert.is_true(receiver:finish())
        local store = assert(receiver:getStore())
        local bytes = assert(codec:encodeDespawn(1, 1, 1, writer))
        local malformed = string.char(bytes:byte(1) + 128)
        assert.same({ false, "nonzero_padding" }, { codec:applyDespawn(receiver, 3, malformed, reader) })
        assert.same({ nil, "baseline_rejected" }, { receiver:getStore() })
        assert.same({ nil, "replica_store_failed" }, { store:get(5, 1, 1, "position") })
    end)

    --- A valid frame for an obsolete exposure cannot remove the current replica.
    --- @return nil
    it("fences a published baseline on an exposure-mismatched despawn", function()
        assert.is_true(codec:stage(receiver, "other", encode(), reader, valueReader))
        assert.is_true(receiver:finish())
        local bytes = assert(codec:encodeDespawn(1, 1, 2, writer))
        assert.same({ false, "replica_exposure_mismatch" }, { codec:applyDespawn(receiver, 3, bytes, reader) })
        assert.same({ nil, "baseline_rejected" }, { receiver:getStore() })
    end)

    --- Invalid framing must poison the baseline rather than permit partial publication.
    --- @return nil
    it("rejects malformed padding and fences baseline publication", function()
        local bytes = encode()
        local malformed = bytes:sub(1, 1) .. string.char(bytes:byte(2) + 128) .. bytes:sub(3)
        assert.same({ false, "nonzero_padding" }, { codec:stage(receiver, "other", malformed, reader, valueReader) })
        assert.same({ false, "baseline_rejected" }, { receiver:finish() })
        assert.same({ nil, "baseline_rejected" }, { receiver:getStore() })
    end)

    --- A complete header with truncated values also fences the entire receiver.
    --- @return nil
    it("rejects truncated values without publishing a partial entity", function()
        local bytes = encode()
        assert.same({ false, "truncated_input" },
            { codec:stage(receiver, "other", bytes:sub(1, -2), reader, valueReader) })
        assert.same({ false, "truncated_input" }, { receiver:finish() })
    end)

    --- A known profile cannot make an unregistered class id meaningful.
    --- @return nil
    it("rejects unregistered classes before baseline publication", function()
        assert.is_true(writer:reset())
        assert.is_true(writer:writeBits(1, 3))
        assert.is_true(writer:writeBits(1, 2))
        assert.is_true(writer:writeBits(1, 2))
        assert.is_true(writer:writeBits(2, 2))
        local bytes = assert(writer:finish())
        assert.same({ false, "invalid_baseline_record_class" },
            { codec:stage(receiver, "other", bytes, reader, valueReader) })
        assert.same({ false, "baseline_rejected" }, { receiver:finish() })
    end)

    --- Incorrect recipient metadata cannot widen an audience during decoding.
    --- @return nil
    it("rejects an owner payload when decoded for another audience", function()
        local bytes = assert(codec:encode(entity, 1, 1, 1, "owner", writer, valueWriter))
        assert.same({ false, "trailing_input" }, { codec:stage(receiver, "other", bytes, reader, valueReader) })
        assert.same({ false, "trailing_input" }, { receiver:finish() })
    end)

    --- The receiver and codec cannot retire or publish while record parsing calls a borrowed reader.
    --- @return nil
    it("fences reentrant baseline operations during parsing", function()
        local bytes = encode()
        --- Attempts reentrant operations before resetting the real reader.
        --- @param self SyncByteReader Reader being reset.
        --- @param input string Input record.
        --- @return boolean accepted Whether the reader accepted input.
        --- @return string? reason Optional reader refusal.
        reader.reset = function(self, input)
            assert.same({ false, "baseline_in_use" }, { receiver:finish() })
            assert.same({ false, "baseline_in_use" }, { receiver:dispose() })
            assert.same({ false, "baseline_record_in_use" }, { codec:dispose() })
            return Reader.reset(self, input)
        end
        assert.is_true(codec:stage(receiver, "other", bytes, reader, valueReader))
        reader.reset = nil
        assert.is_true(receiver:finish())
        assert.equals(42, receiver:getStore():get(5, 1, 1, "position"))
    end)
end)
