--- Runs the authoritative UDP server for ten independently connected players.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local UdpTransport = require("statesync.transport.UdpTransport")
local World = require("statesync.world.World")

--- @class TenPlayerPeer
--- @field address SyncAddress Client's UDP endpoint.
--- @field entity SyncEntity Authoritative player entity.
--- @field lastSeen number Time of the last heartbeat.
--- @field startX number Initial horizontal position.
--- @field startY number Initial vertical position.
--- @field firstX number? First simulated horizontal position.
--- @field firstY number? First simulated vertical position.
--- @field moved boolean Whether the entity moved after its first simulation update.

local playerCount = 10
local port = 22123
local budget, schema, world, playerClass, transport
--- @type table<integer, TenPlayerPeer>
local peers = {}
local elapsed = 0
local sendElapsed = 0
local peakClients = 0
local broadcasts = 0
local movedPlayers = {}
local smokeTest = false

--- Counts connected clients.
--- @return integer count Number of active peers.
local function connectedCount()
    local count = 0
    for index = 1, playerCount do
        if peers[index] then count = count + 1 end
    end
    return count
end

--- Removes one player and its endpoint.
--- @param index integer Player slot.
--- @return nil
local function removePeer(index)
    local peer = peers[index]
    if not peer then return end
    assert(world:despawn(peer.entity))
    peers[index] = nil
    print(string.format("[10-player server] player %d disconnected", index))
end

--- Registers or refreshes one client endpoint.
--- @param index integer Player slot.
--- @param address SyncAddress Sender's endpoint.
--- @return nil
local function registerPeer(index, address)
    local peer = peers[index]
    if peer then
        if peer.address.key == address.key then peer.lastSeen = elapsed end
        return
    end
    for other = 1, playerCount do
        if peers[other] and peers[other].address.key == address.key then return end
    end
    local x = 125 + ((index - 1) % 5) * 170
    local y = 235 + math.floor((index - 1) / 5) * 210
    local entity, reason = world:spawn(playerClass, { x = x, y = y })
    assert(entity, reason)
    peers[index] = {
        address = address, entity = entity, lastSeen = elapsed,
        startX = x, startY = y, moved = false,
    }
    peakClients = math.max(peakClients, connectedCount())
    print(string.format("[10-player server] player %d connected (%d/%d)",
        index, connectedCount(), playerCount))
end

--- Starts the authoritative world and UDP socket.
--- @param args string[] LÖVE arguments.
--- @return nil
function love.load(args)
    io.stdout:setvbuf("no")
    for _, argument in ipairs(args) do
        if argument == "--smoke-test" then smokeTest = true end
    end
    budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 131072, handles = 16 }) })
    schema = Schema:new({
        budget = budget, maximumEntityClasses = 2, maximumFields = 4,
        maximumBytes = 4096, poolSize = 1,
    })
    playerClass = schema:entityClass("Player")
        :attribute("x", T.float32, { default = 0 })
        :attribute("y", T.float32, { default = 0 })
    assert(schema:freeze())
    world = World:new({ budget = budget, name = "ten_players", schema = schema,
        maximumEntities = playerCount })
    transport = UdpTransport:new({ maximumDatagramBytes = 1200, budget = budget })
    local bound = transport:bind("127.0.0.1", port)
    assert(bound.ok, bound.error)
    print(string.format("[10-player server] listening on 127.0.0.1:%d", port))
end

--- Polls client heartbeats and disconnect messages.
--- @return nil
local function receiveMessages()
    for _ = 1, 128 do
        local datagram, address, reason = transport:receive()
        if reason then
            if reason ~= "would_block" then print("[10-player server] receive failed: " .. reason) end
            break
        end
        if not datagram then break end
        local command, number = datagram:match("^(%u+)|(%d+)$")
        local index = tonumber(number)
        if index and index >= 1 and index <= playerCount then
            if command == "HELLO" then
                registerPeer(index, address)
            elseif command == "BYE" and peers[index]
                and peers[index].address.key == address.key then
                removePeer(index)
            end
        end
    end
end

--- Sends the complete authoritative snapshot to each connected client.
--- @return nil
local function broadcast()
    local parts = { "STATE", tostring(math.floor(elapsed * 30)) }
    for index = 1, playerCount do
        local peer = peers[index]
        if peer then
            parts[#parts + 1] = string.format("%d,%.2f,%.2f",
                index, peer.entity:get("x"), peer.entity:get("y"))
        end
    end
    local datagram = table.concat(parts, "|")
    for index = 1, playerCount do
        local peer = peers[index]
        if peer then
            local sent = transport:send(datagram, peer.address)
            if not sent.ok then print("[10-player server] send failed: " .. sent.error) end
        end
    end
    if connectedCount() == playerCount then broadcasts = broadcasts + 1 end
end

--- Advances players, handles client lifetimes and broadcasts snapshots.
--- @param dt number Frame delta.
--- @return nil
function love.update(dt)
    elapsed = elapsed + dt
    sendElapsed = sendElapsed + dt
    receiveMessages()
    for index = 1, playerCount do
        local peer = peers[index]
        if peer then
            if elapsed - peer.lastSeen > 3 then
                removePeer(index)
            else
                local phase = elapsed * (0.8 + index * 0.04) + index
                local x = peer.startX + math.cos(phase) * 42
                local y = peer.startY + math.sin(phase) * 62
                assert(peer.entity:set("x", x))
                assert(peer.entity:set("y", y))
                if not peer.firstX or not peer.firstY then
                    peer.firstX, peer.firstY = x, y
                elseif math.abs(x - peer.firstX) > 1 or math.abs(y - peer.firstY) > 1 then
                    peer.moved = true
                end
                if peer.moved then movedPlayers[index] = true end
            end
        end
    end
    if sendElapsed >= 1 / 30 then
        sendElapsed = 0
        broadcast()
    end
    if smokeTest and elapsed >= 10 then
        local passed = peakClients == playerCount and broadcasts >= 2
        for index = 1, playerCount do passed = passed and movedPlayers[index] == true end
        print(passed and "[10-player server] smoke: PASS 10 clients and players"
            or "[10-player server] smoke: FAIL missing clients, movement or broadcasts")
        love.event.quit(passed and 0 or 1)
    end
end

--- Draws the authoritative player positions and connection count.
--- @return nil
function love.draw()
    love.graphics.clear(0.06, 0.08, 0.13)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("10-player server - authoritative world", 30, 25)
    love.graphics.print(string.format("Connected: %d / %d  |  UDP 127.0.0.1:%d",
        connectedCount(), playerCount, port), 30, 50)
    love.graphics.print("Press Escape to exit", 30, 75)
    for index = 1, playerCount do
        local peer = peers[index]
        if peer then
            local x, y = peer.entity:get("x"), peer.entity:get("y")
            love.graphics.setColor(1, 0.45, 0.3)
            love.graphics.circle("fill", x, y, 16)
            love.graphics.setColor(1, 1, 1)
            love.graphics.printf("Player " .. index, x - 40, y - 36, 80, "center")
        end
    end
end

--- Quits when Escape is pressed.
--- @param key string Pressed key.
--- @return nil
function love.keypressed(key)
    if key == "escape" then love.event.quit() end
end

--- Releases owned resources when the window closes.
--- @return nil
function love.quit()
    if transport then transport:close() end
    if world then world:dispose() end
    if schema then schema:dispose() end
    if budget then budget:dispose() end
end
