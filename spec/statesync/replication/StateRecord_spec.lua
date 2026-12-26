--- Exercises profile-bound state records and atomic replica application.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Result = require("statesync.core.Result")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local AttributeCodec = require("statesync.replication.AttributeCodec")
local PendingChanges = require("statesync.replication.PendingChanges")
local ReplicaStore = require("statesync.replication.ReplicaStore")
local StateRecord = require("statesync.replication.StateRecord")

--- Registers focused state-record cases.
--- @return nil
describe("StateRecord", function()
    local budget, schema, world, player, entityClass, writer, valueWriter
    local reader, valueReader, replicas, codec

    --- Creates an authority, a visible replica and independent record buffers.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 8192, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 1, maximumFields = 4,
            maximumBytes = 4096, poolSize = 1 })
        entityClass = schema:entityClass("Player")
            :attribute("x", T.uint16)
            :attribute("secret", T.uint8, { audience = "server" })
            :attribute("y", T.uint16)
            :attribute("private", T.uint8, { audience = "owner" })
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, name = "test", schema = schema, maximumEntities = 1 })
        player = assert(world:spawn(entityClass, { x = 10, secret = 99, y = 20, private = 30 }))
        writer = Writer:new({ budget = budget, capacity = 32 })
        valueWriter = Writer:new({ budget = budget, capacity = 32 })
        reader = Reader:new({ budget = budget, maximumBytes = 32 })
        valueReader = Reader:new({ budget = budget, maximumBytes = 32 })
        replicas = ReplicaStore:new({ budget = budget, schema = schema, capacity = 4, worldEpoch = 5 })
        local initial = assert(AttributeCodec.encode(player, { 1, 3 }, "other", "initial", valueWriter))
        assert.is_true(replicas:spawn(5, 1, 1, 2, 1, entityClass, "other", { 1, 3 }, valueReader, initial))
        codec = StateRecord:new({ budget = budget, schema = schema, idBits = 3, idMaximum = 4,
            generationBits = 4, generationMaximum = 12, exposureBits = 3, exposureMaximum = 6 })
    end)

    --- Retires all owners and verifies that resource accounting is released.
    --- @return nil
    after_each(function()
        assert.is_true(codec:dispose())
        assert.is_true(replicas:dispose())
        reader:dispose()
        valueReader:dispose()
        writer:dispose()
        valueWriter:dispose()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Encodes an exact state record for this fixture.
    --- @param slots integer[] Visible changed attribute slots.
    --- @param generation integer? Entity generation; defaults to one.
    --- @param exposure integer? Exposure revision; defaults to two.
    --- @return string bytes Complete encoded record.
    local function encode(slots, generation, exposure)
        return assert(codec:encode(player, 1, generation or 1, exposure or 2,
            slots, "other", writer, valueWriter))
    end

    --- Out-of-order packets update unrelated slots but never roll back newer values.
    --- @return nil
    it("round-trips selected slots with per-attribute tick ordering", function()
        assert.is_true(player:set("x", 50))
        local x = encode({ 1 })
        assert.is_true(player:set("y", 60))
        local y = encode({ 3 })
        assert.equals(1, codec:apply(replicas, 5, 4, x, reader, valueReader))
        assert.equals(1, codec:apply(replicas, 5, 2, y, reader, valueReader))
        assert.equals(0, codec:apply(replicas, 5, 3, x, reader, valueReader))
        assert.equals(50, replicas:get(5, 1, 1, "x"))
        assert.equals(60, replicas:get(5, 1, 1, "y"))
    end)

    --- Server-only declarations do not change the client-projected wire mask.
    --- @return nil
    it("applies records to a matching projection without server-only fields", function()
        local clientSchema = Schema:new({ budget = budget, maximumEntityClasses = 1, maximumFields = 3,
            maximumBytes = 4096, poolSize = 1 })
        local clientClass = clientSchema:entityClass("Player")
            :attribute("x", T.uint16):attribute("y", T.uint16)
            :attribute("private", T.uint8, { audience = "owner" })
        assert.is_true(clientSchema:freeze())
        local clientStore = ReplicaStore:new({ budget = budget, schema = clientSchema, capacity = 4, worldEpoch = 5 })
        local clientCodec = StateRecord:new({ budget = budget, schema = clientSchema, idBits = 3, idMaximum = 4,
            generationBits = 4, generationMaximum = 12, exposureBits = 3, exposureMaximum = 6 })
        local initial = assert(AttributeCodec.encode(player, { 1, 3 }, "other", "initial", valueWriter))
        assert.is_true(clientStore:spawn(5, 1, 1, 2, 1, clientClass, "other", { 1, 2 }, valueReader, initial))
        assert.is_true(player:set("y", 80))
        assert.equals(1, clientCodec:apply(clientStore, 5, 2, encode({ 3 }), reader, valueReader))
        assert.equals(80, clientStore:get(5, 1, 1, "y"))
        assert.is_true(clientCodec:dispose())
        assert.is_true(clientStore:dispose())
        clientSchema:dispose()
    end)

    --- Loss bookkeeping resends the current values while late records remain tick-fenced.
    --- @return nil
    it("converges through explicit loss and reordering over memory datagrams", function()
        local network = MemoryNetwork:new()
        local sender = MemoryTransport:new({ network = network })
        local receiver = MemoryTransport:new({ network = network })
        assert.is_true(sender:bind("sender", 1010).ok)
        local destination = assert(receiver:bind("receiver", 2020).value)
        local changes = PendingChanges:new({ budget = budget, attributes = 4, packets = 3 })
        assert.is_true(player:set("x", 50))
        assert.is_true(player:set("y", 60))
        assert.is_true(changes:mark(1))
        assert.is_true(changes:mark(3))
        assert.is_true(changes:begin(1, { 1, 3 }))
        assert.is_true(sender:send(encode({ 1, 3 }), destination).ok)
        assert.is_true(changes:commit(1))
        assert.is_true(player:set("x", 70))
        assert.is_true(changes:mark(1))
        assert.is_true(changes:begin(2, { 1 }))
        assert.is_true(sender:send(encode({ 1 }), destination).ok)
        assert.is_true(changes:commit(2))
        local lost = assert(receiver:receive())
        local later = assert(receiver:receive())
        assert.is_true(changes:resolve(1, "lost"))
        assert.same({ 3 }, changes:pending())
        assert.equals(1, codec:apply(replicas, 5, 4, later, reader, valueReader))
        assert.equals(1, codec:apply(replicas, 5, 3, lost, reader, valueReader))
        assert.is_true(changes:resolve(2, "acked"))
        assert.is_true(player:set("y", 80))
        assert.is_true(changes:mark(3))
        assert.is_true(changes:begin(3, { 3 }))
        assert.is_true(sender:send(encode({ 3 }), destination).ok)
        assert.is_true(changes:commit(3))
        assert.equals(1, codec:apply(replicas, 5, 5, assert(receiver:receive()), reader, valueReader))
        assert.is_true(changes:resolve(3, "acked"))
        assert.same({}, changes:pending())
        assert.equals(70, replicas:get(5, 1, 1, "x"))
        assert.equals(80, replicas:get(5, 1, 1, "y"))
        assert.is_true(changes:dispose())
        assert.is_true(sender:close().ok)
        assert.is_true(receiver:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- Receiver identity and exposure checks precede any replica mutation.
    --- @return nil
    it("rejects wrong epochs, generations and exposure revisions", function()
        local change = encode({ 1 })
        assert.same({ nil, "replica_world_epoch_mismatch" },
            { codec:apply(replicas, 6, 2, change, reader, valueReader) })
        assert.same({ nil, "replica_not_found" },
            { codec:apply(replicas, 5, 2, encode({ 1 }, 2), reader, valueReader) })
        assert.same({ nil, "replica_exposure_mismatch" },
            { codec:apply(replicas, 5, 2, encode({ 1 }, 1, 3), reader, valueReader) })
        assert.equals(10, replicas:get(5, 1, 1, "x"))
    end)

    --- Truncation, trailing bytes and forbidden mask bits do not mutate a replica.
    --- @return nil
    it("rejects malformed or unauthorized records atomically", function()
        local change = encode({ 1 })
        assert.same({ nil, "truncated_input" },
            { codec:apply(replicas, 5, 2, change:sub(1, -2), reader, valueReader) })
        assert.same({ nil, "trailing_input" },
            { codec:apply(replicas, 5, 2, change .. "\0", reader, valueReader) })
        local hidden = assert(codec:encode(player, 1, 1, 2, { 4 }, "owner", writer, valueWriter))
        assert.same({ nil, "attribute_not_visible" },
            { codec:apply(replicas, 5, 2, hidden, reader, valueReader) })
        local noncanonical = change:sub(1, 1) .. string.char(change:byte(2) + 128) .. change:sub(3)
        assert.same({ nil, "nonzero_padding" },
            { codec:apply(replicas, 5, 2, noncanonical, reader, valueReader) })
        local invalidId = string.char(change:byte(1) + 4) .. change:sub(2)
        assert.same({ nil, "invalid_value" },
            { codec:apply(replicas, 5, 2, invalidId, reader, valueReader) })
        assert.equals(10, replicas:get(5, 1, 1, "x"))
    end)

    --- Profile range and audience are enforced before emitting any record.
    --- @return nil
    it("enforces selected profile ranges and source visibility", function()
        assert.same({ nil, "invalid_state_record" },
            { codec:encode(player, 5, 1, 2, { 1 }, "other", writer, valueWriter) })
        assert.same({ nil, "attribute_not_visible" },
            { codec:encode(player, 1, 1, 2, { 4 }, "other", writer, valueWriter) })
        assert.same({ nil, "invalid_state_record" },
            { codec:encode(player, 1, 1, 2, { 1 }, "other", writer, writer) })
    end)

    --- Callbacks cannot change the mask after the slot list has been admitted.
    --- @return nil
    it("snapshots the caller's slot selection before reading entity values", function()
        local slots = { 1 }
        --- Changes the caller's selection during value encoding.
        --- @param self SyncEntity Source entity.
        --- @param name string Attribute name.
        --- @return any value Current attribute value.
        --- @return string? reason Optional read failure.
        player.get = function(self, name)
            slots[1] = 2
            return getmetatable(self).get(self, name)
        end
        local change = encode(slots)
        player.get = nil
        assert.equals(1, codec:apply(replicas, 5, 2, change, reader, valueReader))
        assert.equals(10, replicas:get(5, 1, 1, "x"))
        assert.equals(20, replicas:get(5, 1, 1, "y"))
    end)

    --- Failed cleanup keeps the codec fenced and its reservation available for retry.
    --- @return nil
    it("retries cleanup without reopening a fenced codec", function()
        local release = budget._release
        --- Injects a retryable accounting failure.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        budget._release = function(_target, _id) return Result.failure("injected_release_failure") end
        assert.same({ false, "injected_release_failure" }, { codec:dispose() })
        assert.same({ nil, "state_record_closed" },
            { codec:encode(player, 1, 1, 2, { 1 }, "other", writer, valueWriter) })
        budget._release = release
        assert.is_true(codec:dispose())
    end)
end)
