--- Exercises local client installation of a completed, borrowed baseline.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local World = require("statesync.world.World")
local Client = require("statesync.Client")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local AttributeCodec = require("statesync.replication.AttributeCodec")
local StateRecord = require("statesync.replication.StateRecord")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")

--- Registers client baseline installation cases.
--- @return nil
describe("Client baseline installation", function()
    local budget, schema, entityClass, authority, entity, reader, writer, receiver, client

    --- Creates an authority and an independently staged client replica.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumFields = 2,
            maximumEntityClasses = 1, maximumBytes = 4096 })
        entityClass = schema:entityClass("Player"):attribute("visible", T.uint8)
            :attribute("secret", T.uint8, { audience = "server" })
        assert.is_true(schema:freeze())
        authority = World:new({ budget = budget, schema = schema, name = "test", maximumEntities = 1 })
        entity = assert(authority:spawn(entityClass, { visible = 7, secret = 9 }))
        reader = Reader:new({ budget = budget, maximumBytes = 16 })
        writer = Writer:new({ budget = budget, capacity = 16 })
        receiver = assert(BaselineReceiver:tryNew({
            budget = budget, schema = schema, capacity = 1, worldEpoch = 5, tick = 2, expectedEntities = 1,
        }))
        client = Client:new({ budget = budget, schema = schema })
        assert.is_true(client:connect("client", 1234).ok)
    end)

    --- Retires all owned and borrowed resources.
    --- @return nil
    after_each(function()
        assert.is_true(client:dispose().ok)
        assert.is_true(receiver:dispose())
        reader:dispose()
        writer:dispose()
        assert.is_true(authority:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Finishes the fixture's complete baseline.
    --- @return nil
    local function finishBaseline()
        local bytes = assert(AttributeCodec.encode(entity, { 1 }, "other", "initial", writer))
        assert.is_true(receiver:add(1, 1, 1, entityClass, "other", { 1 }, reader, bytes))
        assert.is_true(receiver:finish())
    end

    --- A world is published only after the complete baseline is ready.
    --- @return nil
    it("installs a completed independent read-only world and fences it on disconnect", function()
        assert.equals("baseline_pending", client:joinBaseline(nil, receiver).error)
        assert.is_nil(client.world)
        assert.equals("connecting", client:state())
        finishBaseline()
        local session = assert(client:joinBaseline(nil, receiver).value)
        local world = client.world
        assert.equals(world, session.world)
        assert.equals(5, world:getEpoch())
        assert.equals(7, world:get(1, 1, "visible"))
        assert.same({ nil, "replica_attribute_not_visible" }, { world:get(1, 1, "secret") })
        assert.is_nil(world.spawn)
        assert.is_nil(world.dispose)
        assert.is_nil(world._receiver)
        assert.has_error(function() world.value = 1 end, "replica_world_is_read_only")
        assert.is_true(entity:set("visible", 8))
        assert.equals(7, world:get(1, 1, "visible"))
        local change = assert(AttributeCodec.encode(entity, { 1 }, "other", "change", writer))
        assert.equals(1, receiver:getStore():apply(5, 1, 1, 1, 3, { 1 }, reader, change))
        assert.equals(8, world:get(1, 1, "visible"))
        assert.is_true(client:disconnect().ok)
        assert.is_nil(client.world)
        assert.same({ nil, "replica_world_closed" }, { world:get(1, 1, "visible") })
        assert.is_table(receiver:getStore())
        assert.is_false(session:isOpen())
        assert.equals(0, #client.sessions)
        assert.is_true(client:connect("client", 1234).ok)
        local nextSession = assert(client:joinBaseline(nil, receiver).value)
        assert.is_not.equal(world, nextSession.world)
        assert.equals(8, client.world:get(1, 1, "visible"))
        assert.equals(1, #client.sessions)
    end)

    --- A caller-owned pre-bound transport remains reusable across local connections.
    --- @return nil
    it("reuses a borrowed bound transport without closing or rebinding it", function()
        local network = MemoryNetwork:new()
        local transport = MemoryTransport:new({ network = network })
        assert.is_true(transport:bind("borrowed", 0).ok)
        local other = Client:new({ budget = budget, schema = schema, transport = transport })
        assert.is_true(other:connect("server", 1234).ok)
        assert.is_true(other:join(nil).ok)
        assert.is_true(other:disconnect().ok)
        assert.is_true(other:connect("server", 1234).ok)
        assert.is_true(other:dispose().ok)
        assert.is_true(transport:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- A failed owned transport replacement is explicit and may be retried.
    --- @return nil
    it("reports an owned transport replacement failure and permits retry", function()
        assert.is_true(client:disconnect().ok)
        local new = MemoryTransport.new
        --- Simulates a transport constructor failure.
        --- @return nil
        MemoryTransport.new = function() error("injected_constructor_failure") end
        local result = client:connect("client", 1234)
        MemoryTransport.new = new
        assert.equals("client_transport_initialization_failed", result.error)
        assert.is_true(client:connect("client", 1234).ok)
    end)

    --- Local transport adapters can apply authenticated records without obtaining the store.
    --- @return nil
    it("applies state records through the joined client and fences reentrant disconnects", function()
        finishBaseline()
        assert.is_true(client:joinBaseline(nil, receiver).ok)
        local codec = StateRecord:new({ budget = budget, schema = schema, idBits = 2, idMaximum = 1,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3 })
        local frameWriter = Writer:new({ budget = budget, capacity = 16 })
        local frameReader = Reader:new({ budget = budget, maximumBytes = 16 })
        assert.is_true(entity:set("visible", 8))
        local bytes = assert(codec:encode(entity, 1, 1, 1, { 1 }, "other", frameWriter, writer))
        --- Attempts client teardown before the record parser resets.
        --- @param self SyncByteReader Reader being reset.
        --- @param input string Record bytes.
        --- @return boolean accepted Whether input was admitted.
        --- @return string? reason Optional input refusal.
        frameReader.reset = function(self, input)
            assert.equals("client_in_use", client:disconnect().error)
            assert.equals("client_in_use", client:dispose().error)
            return Reader.reset(self, input)
        end
        local result = client:applyStateRecord(codec, 3, bytes, frameReader, reader)
        assert.is_true(result.ok)
        assert.equals(1, result.value)
        assert.equals(8, client.world:get(1, 1, "visible"))
        assert.equals(0, client:applyStateRecord(codec, 2, bytes, frameReader, reader).value)
        frameReader.reset = nil
        assert.is_true(client:disconnect().ok)
        assert.equals("client_baseline_inactive", client:applyStateRecord(codec, 4, bytes, frameReader, reader).error)
        assert.is_true(codec:dispose())
        frameReader:dispose()
        frameWriter:dispose()
    end)

    --- Lifecycle updates preserve the public read-only world boundary.
    --- @return nil
    it("applies authorized lifecycle updates through the joined client", function()
        finishBaseline()
        assert.is_true(client:joinBaseline(nil, receiver).ok)
        local view = client.world
        local initial = assert(AttributeCodec.encode(entity, { 1 }, "other", "initial", writer))
        assert.is_nil(view.applySpawn)
        assert.is_nil(view.applyDespawn)
        assert.equals("replica_exposure_mismatch", client:applyReplicaDespawn(1, 1, 2, 3).error)
        assert.equals(7, view:get(1, 1, "visible"))
        assert.is_true(client:applyReplicaDespawn(1, 1, 1, 3).ok)
        assert.same({ nil, "replica_not_found" }, { view:get(1, 1, "visible") })
        assert.equals("stale_replica_generation",
            client:applyReplicaSpawn(1, 1, 1, 4, entityClass, "other", { 1 }, reader, initial).error)
        --- Attempts client teardown during replica decoding.
        --- @param self SyncByteReader Reader being reset.
        --- @param input string Encoded value bytes.
        --- @return boolean accepted Whether input was admitted.
        --- @return string? reason Optional input refusal.
        reader.reset = function(self, input)
            assert.equals("client_in_use", client:disconnect().error)
            return Reader.reset(self, input)
        end
        assert.is_true(client:applyReplicaSpawn(1, 2, 1, 4, entityClass, "other", { 1 }, reader, initial).ok)
        reader.reset = nil
        assert.equals(7, view:get(1, 2, "visible"))
        assert.is_true(client:disconnect().ok)
        assert.equals("client_baseline_inactive", client:applyReplicaDespawn(1, 2, 1, 5).error)
    end)

    --- A borrowed baseline must belong to the client's declared schema.
    --- @return nil
    it("rejects a baseline when the client has no matching schema", function()
        local other = Client:new({ budget = budget })
        assert.is_true(other:connect("other", 1234).ok)
        assert.equals("invalid_client_baseline", other:joinBaseline(nil, receiver).error)
        assert.is_nil(other.world)
        assert.is_true(other:dispose().ok)
    end)

    --- Group session placeholders must not be overwritten by a single-session install.
    --- @return nil
    it("rejects a single baseline for a group connection", function()
        local group = Client:new({ budget = budget, schema = schema })
        assert.is_true(group:connect("group", 1234, { sessions = { {}, {} } }).ok)
        finishBaseline()
        assert.equals("client_baseline_session_conflict", group:joinBaseline(nil, receiver).error)
        assert.is_nil(group.world)
        assert.equals(2, #group.sessions)
        assert.is_true(group:dispose().ok)
    end)

    --- Resource exhaustion cannot publish a partially installed session or view.
    --- @return nil
    it("leaves the client connecting when view admission is exhausted", function()
        finishBaseline()
        local remaining = 4096 - budget:getUsage("items")
        local lease = assert(budget:reserve({ items = remaining }).value)
        assert.equals("capacity_exhausted", client:joinBaseline(nil, receiver).error)
        assert.is_nil(client.world)
        assert.equals(0, #client.sessions)
        assert.equals("connecting", client:state())
        assert.is_true(lease:release().ok)
        assert.is_true(client:joinBaseline(nil, receiver).ok)
    end)

    --- A retained view must not keep reading after client disposal.
    --- @return nil
    it("fences an installed world when the client is disposed", function()
        finishBaseline()
        assert.is_true(client:joinBaseline(nil, receiver).ok)
        local world, session = client.world, client.sessions[1]
        assert.is_true(client:dispose().ok)
        assert.is_nil(client.world)
        assert.is_false(session:isOpen())
        assert.same({ nil, "replica_world_closed" }, { world:get(1, 1, "visible") })
    end)

    --- Disposing the borrowed baseline reports its closure rather than stale data.
    --- @return nil
    it("reports closure if the borrowed baseline is retired early", function()
        finishBaseline()
        assert.is_true(client:joinBaseline(nil, receiver).ok)
        local world = client.world
        assert.is_true(receiver:dispose())
        assert.same({ nil, "baseline_closed" }, { world:get(1, 1, "visible") })
    end)

    --- A failed view release fences reads but leaves cleanup retryable.
    --- @return nil
    it("retains a failed view cleanup for retry", function()
        finishBaseline()
        assert.is_true(client:joinBaseline(nil, receiver).ok)
        local world = client.world
        local release = budget._release
        --- Rejects release until the accounting owner is restored.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        budget._release = function(_target, _id) return Result.failure("injected_release_failure") end
        assert.equals("injected_release_failure", client:disconnect().error)
        assert.same({ nil, "replica_world_closed" }, { world:get(1, 1, "visible") })
        assert.equals("client_cleanup_pending", client:connect("client", 1234).error)
        budget._release = release
        assert.is_true(client:disconnect().ok)
    end)

    --- Reentrant client disposal cannot interrupt an in-flight view release.
    --- @return nil
    it("fences client disposal during disconnect cleanup", function()
        finishBaseline()
        assert.is_true(client:joinBaseline(nil, receiver).ok)
        local release = budget._release
        --- Attempts client disposal before releasing the view's reservation.
        --- @param target SyncBudget Accounting owner.
        --- @param id integer Reservation identity.
        --- @return SyncResult result Reservation release result.
        budget._release = function(target, id)
            assert.equals("client_in_use", client:dispose().error)
            return release(target, id)
        end
        assert.is_true(client:disconnect().ok)
        budget._release = release
        assert.is_false(client._closed)
    end)

    --- Transport close failure must not look like a completed disconnect.
    --- @return nil
    it("reports and retries transport close failure after fencing the world", function()
        finishBaseline()
        assert.is_true(client:joinBaseline(nil, receiver).ok)
        local world, transport = client.world, client._transport
        local close = transport.close
        --- Rejects close until the transport implementation is restored.
        --- @param _target SyncMemoryTransport Endpoint being retired.
        --- @return SyncResult result Injected failure.
        transport.close = function(_target) return Result.failure("injected_transport_failure") end
        assert.equals("injected_transport_failure", client:disconnect().error)
        assert.same({ nil, "replica_world_closed" }, { world:get(1, 1, "visible") })
        assert.equals("client_cleanup_pending", client:connect("client", 1234).error)
        assert.equals("client_cleanup_pending", client:reconnect("1234567890123456", 0).error)
        transport.close = close
        assert.is_true(client:disconnect().ok)
    end)
end)
