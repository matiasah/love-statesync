--- Runs one real UDP server with five controllers and read-only replicas of the other five.

package.path = "./?.lua;./?/init.lua;" .. package.path
require("love.timer")

local authority, clientPort, linkPort, remotePort, clientPorts = ...
local Model = require("model")
local World = require("statesync.world.World")
local Address = require("statesync.transport.Address")
local UdpTransport = require("statesync.transport.UdpTransport")
local ReplicaServer = require("statesync.ReplicaServer")

local budget, schema, player, topology, policy = Model.create()
local world = World:new({ budget = budget, schema = schema, name = "shared", maximumEntities = 5 })
local clientSocket = UdpTransport:new({ budget = budget, maximumDatagramBytes = 1200 })
local linkSocket = UdpTransport:new({ budget = budget, maximumDatagramBytes = 1200 })
local bound = clientSocket:bind("127.0.0.1", clientPort)
assert(bound.ok, bound.error)
bound = linkSocket:bind("127.0.0.1", linkPort)
assert(bound.ok, bound.error)
local peers = {}
for id = (authority - 1) * 5 + 1, authority * 5 do
    local x, y = Model.position(id)
    peers[#peers + 1] = {
        id = id, address = Address:new("127.0.0.1", clientPorts[id]),
        entity = assert(world:spawn(player, { x = x, y = y })),
    }
end
local server = ReplicaServer:new({
    budget = budget, world = world, entityClass = player, topology = topology, authority = authority,
    epoch = 1, clients = peers, links = {
        { authority = 3 - authority, address = Address:new("127.0.0.1", remotePort) },
    },
    clientTransport = clientSocket, linkTransport = linkSocket,
    writeAttributes = { "x", "y" }, writePolicy = policy, unprotectedDevelopment = true,
})

local status = love.thread.getChannel("two-servers-status-" .. authority)
local stop = love.thread.getChannel("two-servers-stop-" .. authority)
local started, lastSend = love.timer.getTime(), -1
print(string.format("[server %d] ready; client UDP %d; replication UDP %d", authority, clientPort, linkPort))

while stop:pop() ~= true do
    local elapsed = love.timer.getTime() - started
    assert(server:update(elapsed, 64))
    if elapsed - lastSend >= 1 / 30 then
        lastSend = elapsed
        assert(server:publish())
        if status:getCount() == 0 then
            local positions = {}
            for id = 1, 10 do
                local x = server:get(id, "x")
                local y = server:get(id, "y")
                if x and y then positions[id] = { x = x, y = y } end
            end
            local accepted, rejected, remote = server:getStats()
            status:push({ positions = positions, accepted = accepted, rejected = rejected, remote = remote })
        end
    end
    love.timer.sleep(0.001)
end

assert(server:dispose())
assert(clientSocket:close().ok)
assert(linkSocket:close().ok)
assert(world:dispose())
schema:dispose()
assert(budget:dispose().ok)
print(string.format("[server %d] stopped and released resources", authority))
