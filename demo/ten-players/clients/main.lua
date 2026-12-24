--- Runs ten UDP client simulations and displays one client's view of all players.

local Address = require("statesync.transport.Address")
local UdpTransport = require("statesync.transport.UdpTransport")

--- @class TenPlayerPosition
--- @field x number Horizontal position.
--- @field y number Vertical position.

--- @class TenPlayerClient
--- @field transport SyncUdpTransport Independent client socket.
--- @field positions table<integer, TenPlayerPosition> Latest complete or partial snapshot.
--- @field initial table<integer, TenPlayerPosition> First observed positions.
--- @field moved table<integer, boolean> Players observed moving.
--- @field tick integer Latest received server tick.
--- @field packets integer Accepted snapshot count.
--- @field lastState number Time of last accepted snapshot.

local playerCount = 10
local serverAddress = Address:new("127.0.0.1", 22123)
--- @type TenPlayerClient[]
local clients = {}
local elapsed = 0
local heartbeatElapsed = 0
local smokeTest = false

--- Sends one client's heartbeat to the server.
--- @param index integer Client slot.
--- @return nil
local function sendHello(index)
    local sent = clients[index].transport:send("HELLO|" .. index, serverAddress)
    if not sent.ok then print("[10-player clients] hello failed: " .. sent.error) end
end

--- Decodes a bounded demo snapshot.
--- @param datagram string UDP payload.
--- @return integer? tick Server tick, or nil for an invalid payload.
--- @return table<integer, TenPlayerPosition>? positions Positions by player slot.
local function decodeSnapshot(datagram)
    local tickText, entries = datagram:match("^STATE|(%d+)(.*)$")
    if not tickText or (entries ~= "" and entries:sub(1, 1) ~= "|") then return nil end
    local positions = {}
    for entry in entries:gmatch("|([^|]+)") do
        local idText, xText, yText = entry:match("^(%d+),([%d%.%-]+),([%d%.%-]+)$")
        local index, x, y = tonumber(idText), tonumber(xText), tonumber(yText)
        if not index or index < 1 or index > playerCount or positions[index]
            or not x or not y then return nil end
        positions[index] = { x = x, y = y }
    end
    return tonumber(tickText), positions
end

--- Starts ten independently bound UDP clients.
--- @param args string[] LÖVE arguments.
--- @return nil
function love.load(args)
    io.stdout:setvbuf("no")
    for _, argument in ipairs(args) do
        if argument == "--smoke-test" then smokeTest = true end
    end
    for index = 1, playerCount do
        local transport = UdpTransport:new({ maximumDatagramBytes = 1200 })
        local bound = transport:bind("127.0.0.1", 0)
        assert(bound.ok, bound.error)
        clients[index] = {
            transport = transport, positions = {}, initial = {}, moved = {},
            tick = -1, packets = 0, lastState = -10,
        }
        sendHello(index)
        print(string.format("[10-player clients] client %d bound to %s:%d",
            index, bound.value.ip, bound.value.port))
    end
    print("[10-player clients] sent HELLO from all 10 clients")
end

--- Polls one client and updates its independent mirror.
--- @param client TenPlayerClient Client to update.
--- @return nil
local function receiveSnapshots(client)
    for _ = 1, 128 do
        local datagram, source, reason = client.transport:receive()
        if reason then
            if reason ~= "would_block" then print("[10-player clients] receive failed: " .. reason) end
            break
        end
        if not datagram then break end
        if source and source.key == serverAddress.key then
            local tick, positions = decodeSnapshot(datagram)
            if tick and elapsed - client.lastState > 2 then
                client.tick = -1
                client.initial = {}
                client.moved = {}
            end
            if tick and positions and tick >= client.tick then
                client.tick = tick
                client.positions = positions
                client.packets = client.packets + 1
                client.lastState = elapsed
                for index = 1, playerCount do
                    local position = positions[index]
                    if position then
                        local initial = client.initial[index]
                        if not initial then
                            client.initial[index] = position
                        elseif math.abs(position.x - initial.x) > 1
                            or math.abs(position.y - initial.y) > 1 then
                            client.moved[index] = true
                        end
                    end
                end
            end
        end
    end
end

--- Tests whether a client has a fresh view of every player.
--- @param client TenPlayerClient Client mirror.
--- @param requireMovement boolean Whether every player must have changed position.
--- @return boolean ready Whether the requested observations are present.
local function clientReady(client, requireMovement)
    if elapsed - client.lastState > 2 then return false end
    for index = 1, playerCount do
        if not client.positions[index] or (requireMovement and not client.moved[index]) then
            return false
        end
    end
    return true
end

--- Updates all clients and verifies movement in every mirror during smoke tests.
--- @param dt number Frame delta.
--- @return nil
function love.update(dt)
    elapsed = elapsed + dt
    heartbeatElapsed = heartbeatElapsed + dt
    if heartbeatElapsed >= 0.5 then
        heartbeatElapsed = 0
        for index = 1, playerCount do sendHello(index) end
    end
    local ready = 0
    for index = 1, playerCount do
        receiveSnapshots(clients[index])
        if clientReady(clients[index], smokeTest) then ready = ready + 1 end
    end
    if smokeTest and (ready == playerCount or elapsed >= 7) then
        local passed = ready == playerCount
        print(passed and "[10-player clients] smoke: PASS 10 clients saw 10 moving players"
            or string.format("[10-player clients] smoke: FAIL only %d/10 complete mirrors", ready))
        love.event.quit(passed and 0 or 1)
    end
end

--- Draws client one's mirror and the status of all ten simulated clients.
--- @return nil
function love.draw()
    love.graphics.clear(0.06, 0.08, 0.13)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("10 simulated UDP clients - showing client 1's view", 30, 25)
    local ready = 0
    for index = 1, playerCount do
        if clientReady(clients[index], false) then ready = ready + 1 end
    end
    love.graphics.print(string.format("Clients with all players: %d / %d  |  UDP 127.0.0.1:22123",
        ready, playerCount), 30, 50)
    love.graphics.print("Press Escape to exit", 30, 75)
    if elapsed - clients[1].lastState > 2 then return end
    for index = 1, playerCount do
        local position = clients[1].positions[index]
        if position then
            if index == 1 then love.graphics.setColor(1, 0.7, 0.25)
            else love.graphics.setColor(0.3, 0.7, 1) end
            love.graphics.circle("fill", position.x, position.y, 16)
            love.graphics.setColor(1, 1, 1)
            love.graphics.printf("Player " .. index, position.x - 40, position.y - 36, 80, "center")
        end
    end
end

--- Quits when Escape is pressed.
--- @param key string Pressed key.
--- @return nil
function love.keypressed(key)
    if key == "escape" then love.event.quit() end
end

--- Disconnects and closes every client socket.
--- @return nil
function love.quit()
    for index = 1, #clients do
        local sent = clients[index].transport:send("BYE|" .. index, serverAddress)
        if not sent.ok then print("[10-player clients] disconnect failed: " .. sent.error) end
        clients[index].transport:close()
    end
end
