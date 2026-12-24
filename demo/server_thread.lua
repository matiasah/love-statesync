--- Runs the authoritative UDP server in a dedicated LÖVE thread.

package.path = "./?.lua;./?/init.lua;" .. package.path

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local UdpTransport = require("statesync.transport.UdpTransport")
local World = require("statesync.world.World")

local logChannel = love.thread.getChannel("udp-demo-log")
local stopChannel = love.thread.getChannel("udp-demo-server-stop")
local socket = require("socket")

--- Pushes a terminal-visible server line.
--- @param detail string Status detail.
--- @return nil
local function log(detail)
    logChannel:push("[Server Thread] " .. detail)
end

local budget = Budget:new({ limits = Limits:new({
    items = 2048,
    bytes = 65536,
    handles = 16,
}) })
local schema = Schema:new({
    budget = budget,
    maximumEntityClasses = 2,
    maximumFields = 4,
    maximumBytes = 4096,
    poolSize = 1,
})
local playerClass = schema:entityClass("Player")
    :attribute("x", T.float32, { default = 360 })
    :attribute("y", T.float32, { default = 300 })
schema:freeze()

local world = World:new({
    budget = budget,
    name = "default",
    schema = schema,
    maximumEntities = 8,
})
local entity = assert(world:spawn(playerClass))
local transport = UdpTransport:new({ maximumDatagramBytes = 1200, budget = budget })
local bound = transport:bind("127.0.0.1", 22122)
assert(bound.ok, bound.error)

local clientAddress
local startTime = os.clock()
local elapsed = 0
local lastLogTick = -1
local sendCount = 0
local lastSendTime = -1 / 30

log("UDP listening on 127.0.0.1:22122")
log("authoritative Player#1 spawned")

while stopChannel:pop() ~= true do
    elapsed = os.clock() - startTime

    local phase = elapsed * 1.25
    local x = 360 + math.cos(phase) * 220
    local y = 300 + math.sin(phase) * 140
    assert(entity:set("x", x))
    assert(entity:set("y", y))

    local tick = math.floor(elapsed * 30)
    if tick ~= lastLogTick and tick % 30 == 0 then
        lastLogTick = tick
        log(string.format("Player#1 x=%.0f y=%.0f tick=%d", x, y, tick))
    end

    while true do
        local datagram, source, reason = transport:receive()
        if reason then break end
        if not datagram then break end
        if datagram == "HELLO" then
            clientAddress = source
            log(string.format("client connected from %s:%d", source.ip, source.port))
        end
    end

    if clientAddress and elapsed - lastSendTime >= 1 / 30 then
        lastSendTime = elapsed
        local datagram = string.format("PLAYER|%d|%.2f|%.2f",
            tick, x, y)
        local sent = transport:send(datagram, clientAddress)
        if not sent.ok then log("send failed: " .. sent.error) end
        if sent.ok then
            sendCount = sendCount + 1
            if sendCount == 1 or sendCount % 30 == 0 then
                log(string.format("sent Player#1 state packets=%d", sendCount))
            end
        end
    end
    socket.sleep(0.001)
end

transport:close()
world:dispose()
schema:dispose()
budget:dispose()
log("UDP server stopped")
