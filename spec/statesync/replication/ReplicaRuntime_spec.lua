--- Exercises two fixed-owner servers and ten independent client mirrors over datagrams.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local World = require("statesync.world.World")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local StaticTopology = require("statesync.replication.StaticTopology")
local ClientWritePolicy = require("statesync.replication.ClientWritePolicy")
local ReplicaServer = require("statesync.ReplicaServer")
local ReplicaClient = require("statesync.ReplicaClient")

--- @class TestPositionPolicy:SyncClientWritePolicy
local PositionPolicy = Class.define("TestPositionPolicy", ClientWritePolicy)

--- Admits only positions within the game-defined rectangle.
--- @param _self TestPositionPolicy Fixture policy.
--- @param _entity SyncEntity Current authoritative entity.
--- @param values table<string, number> Proposed positions.
--- @param _elapsed number Time since previous acceptance.
--- @return boolean accepted Whether the proposal is legal.
function PositionPolicy.accept(_self, _entity, values, _elapsed)
    if values.x == 777 then error("test_policy_failure", 0) end
    return values.x >= 0 and values.x <= 1000 and values.y >= 0 and values.y <= 1000
end

--- Registers end-to-end fixed-topology tests.
--- @return nil
describe("Replica runtime", function()
    local budget, schema, entityClass, topology, network
    local transports, worlds, servers, clients, proposals, sockets, links, clientSockets, now

    --- Creates and binds one independent transport.
    --- @param port integer Local port, or zero for an ephemeral one.
    --- @return SyncMemoryTransport transport Bound endpoint.
    local function socket(port)
        local transport = MemoryTransport:new({ network = network })
        assert.is_true(transport:bind("127.0.0.1", port).ok)
        transports[#transports + 1] = transport
        return transport
    end

    --- Creates ten controllers split equally between independent authoritative worlds.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 262144, bytes = 2097152 }) })
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumEntityClasses = 1,
            maximumFields = 2, maximumBytes = 4096, poolSize = 1 })
        entityClass = schema:entityClass("Player"):attribute("x", T.int16):attribute("y", T.int16)
        assert.is_true(schema:freeze())
        topology = StaticTopology:new({
            { id = 1, firstId = 1, lastId = 5 }, { id = 2, firstId = 6, lastId = 10 },
        })
        network = MemoryNetwork:new({ maximumEndpoints = 16, maximumQueuedDatagrams = 512,
            maximumQueuedBytes = 262144 })
        transports, worlds, servers, clients, proposals, sockets, links, clientSockets = {}, {}, {}, {}, {}, {}, {}, {}
        now = 0
        for index = 1, 2 do sockets[index], links[index] = socket(24000 + index), socket(24100 + index) end
        local clientWorld = World:new({ budget = budget, schema = schema, name = "proposals", maximumEntities = 10 })
        worlds[#worlds + 1] = clientWorld
        for id = 1, 10 do
            clientSockets[id] = socket(0)
            proposals[id] = assert(clientWorld:spawn(entityClass, { x = id, y = id }))
            local owner = id <= 5 and 1 or 2
            clients[id] = ReplicaClient:new({
                budget = budget, transport = clientSockets[id], server = sockets[owner]:getLocalAddress(),
                topology = topology, epoch = 1, id = id, entity = proposals[id], unprotectedDevelopment = true,
            })
        end
        for index = 1, 2 do
            local world = World:new({ budget = budget, schema = schema, name = "world", maximumEntities = 5 })
            worlds[#worlds + 1] = world
            local peers = {}
            for id = (index - 1) * 5 + 1, index * 5 do
                peers[#peers + 1] = { id = id, address = clientSockets[id]:getLocalAddress(),
                    entity = assert(world:spawn(entityClass, { x = id, y = id })) }
            end
            servers[index] = ReplicaServer:new({
                budget = budget, world = world, entityClass = entityClass, topology = topology,
                authority = index, epoch = 1, clients = peers,
                links = { { authority = 3 - index, address = links[3 - index]:getLocalAddress() } },
                clientTransport = sockets[index], linkTransport = links[index],
                writeAttributes = { "x", "y" }, writePolicy = setmetatable({}, PositionPolicy),
                unprotectedDevelopment = true,
            })
        end
    end)

    --- Releases every runtime and proves all reservations were returned.
    --- @return nil
    after_each(function()
        for _, client in ipairs(clients) do assert.is_true(client:dispose()) end
        for _, server in ipairs(servers) do assert.is_true(server:dispose()) end
        for _, world in ipairs(worlds) do assert.is_true(world:dispose()) end
        for _, transport in ipairs(transports) do assert.is_true(transport:close().ok) end
        assert.is_true(network:dispose().ok)
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Drives a complete proposal/replication round.
    --- @param dropClient integer? Client whose inbound snapshots are discarded; defaults to none.
    --- @return integer dropped Number of snapshots deliberately discarded.
    local function round(dropClient)
        local dropped = 0
        now = now + 1 / 30
        for _, client in ipairs(clients) do assert.is_true(client:send()) end
        for _, server in ipairs(servers) do
            assert.is_true(server:update(now, 64))
            assert.is_true(server:publish())
        end
        if dropClient then
            while clientSockets[dropClient]:receive() do dropped = dropped + 1 end
        end
        for _, client in ipairs(clients) do assert.is_true(client:update(64)) end
        return dropped
    end

    --- Both servers and every client converge after loss and reordered old snapshots.
    --- @return nil
    it("converges all twelve views to client-calculated positions under loss and reordering", function()
        round()
        assert.is_true(servers[1]:publish())
        local delayed = clientSockets[1]:receive()
        local dropped = 0
        for tick = 1, 8 do
            for id = 1, 10 do
                assert.is_true(proposals[id]:set("x", id * 10 + tick))
                assert.is_true(proposals[id]:set("y", id * 20 + tick))
            end
            dropped = dropped + round(tick < 6 and 3 or nil)
            if tick < 6 then
                while links[2]:receive() do end
            end
            assert.is_true(dropped > 0)
        end
        assert.is_true(sockets[1]:send(delayed, clientSockets[1]:getLocalAddress()).ok)
        for _ = 1, 4 do round() end
        for id = 1, 10 do
            for _, server in ipairs(servers) do
                assert.equals(id * 10 + 8, server:get(id, "x"))
                assert.equals(id * 20 + 8, server:get(id, "y"))
            end
            for _, client in ipairs(clients) do
                assert.equals(id * 10 + 8, client:get(id, "x"))
                assert.equals(id * 20 + 8, client:get(id, "y"))
            end
        end
    end)

    --- Policy denials, forged control ids and cross-endpoint traffic do not mutate authority.
    --- @return nil
    it("rejects unauthorized sources, illegal movement and wrong-controller identities", function()
        round()
        local old = servers[1]:get(1, "x")
        proposals[1]:set("x", -50)
        assert.is_true(clients[1]:send())
        assert.is_true(servers[1]:update(now, 64))
        assert.equals(old, servers[1]:get(1, "x"))
        local rogue = socket(0)
        local _, beforeRogue = servers[1]:getStats()
        assert.is_true(rogue:send("garbage", sockets[1]:getLocalAddress()).ok)
        assert.is_true(servers[1]:update(now, 64))
        local _, afterRogue = servers[1]:getStats()
        assert.equals(beforeRogue + 1, afterRogue)
        assert.is_true(clients[2]:send())
        local bytes = sockets[1]:receive()
        assert.is_true(clientSockets[1]:send(bytes, sockets[1]:getLocalAddress()).ok)
        assert.is_true(clientSockets[1]:send(bytes, links[1]:getLocalAddress()).ok)
        assert.is_true(servers[1]:update(now, 64))
        assert.equals(old, servers[1]:get(1, "x"))
        local _, rejected = servers[1]:getStats()
        assert.is_true(rejected >= 4)
    end)

    --- Polling, clocks and snapshot publication cannot simulate movement.
    --- @return nil
    it("keeps all authoritative positions unchanged when clients stop proposing", function()
        round()
        for _ = 1, 10 do
            now = now + 1
            for _, server in ipairs(servers) do
                assert.is_true(server:update(now, 64))
                assert.is_true(server:publish())
            end
            for _, client in ipairs(clients) do assert.is_true(client:update(64)) end
        end
        for id = 1, 10 do
            for _, server in ipairs(servers) do assert.equals(id, server:get(id, "x")) end
            for _, client in ipairs(clients) do assert.equals(id, client:get(id, "y")) end
        end
    end)

    --- Trusted game failures and local exhaustion are surfaced, not hidden as hostile input.
    --- @return nil
    it("reports resource exhaustion and policy exceptions without authoritative mutation", function()
        round()
        local remaining = budget:getLimits():get("items") - budget:getUsage("items")
        local reservation = assert(budget:reserve({ items = remaining }).value)
        assert.is_true(clients[1]:send())
        assert.same({ false, "capacity_exhausted" }, { servers[1]:update(now, 64) })
        assert.equals(1, servers[1]:get(1, "x"))
        assert.is_true(reservation:release().ok)
        assert.is_true(proposals[1]:set("x", 777))
        assert.is_true(clients[1]:send())
        assert.has_error(function() servers[1]:update(now, 64) end, "test_policy_failure")
        assert.equals(1, servers[1]:get(1, "x"))
    end)

    --- Topology admission cannot assign one id to two managers.
    --- @return nil
    it("rejects overlapping ownership before runtime startup", function()
        assert.has_error(function()
            StaticTopology:new({ { id = 1, firstId = 1, lastId = 5 }, { id = 2, firstId = 5, lastId = 9 } })
        end, "overlapping_static_authority")
    end)
end)
