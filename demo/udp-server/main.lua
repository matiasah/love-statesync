--- Runs an authoritative UDP server that moves one Player entity.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local UdpTransport = require("statesync.transport.UdpTransport")
local World = require("statesync.world.World")

local transport, budget, schema, world, entity
local elapsed = 0
local sendElapsed = 0
local lastTick = -1
local clientAddress
local smokeTest = false

--- Prints one server status line.
--- @param detail string Status detail.
--- @return nil
local function printStatus(detail)
    print(string.format("[Server] %s", detail))
end

--- Starts the server, world and UDP endpoint.
--- @param args string[] LÖVE arguments.
--- @return nil
function love.load(args)
    for _, argument in ipairs(args) do
        if argument == "--smoke-test" then smokeTest = true end
    end
    io.stdout:setvbuf("no")
    budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 65536, handles = 16 }) })
    schema = Schema:new({
        budget = budget,
        maximumEntityClasses = 2,
        maximumFields = 4,
        maximumBytes = 4096,
        poolSize = 1,
    })
    local playerClass = schema:entityClass("Player")
        :attribute("x", T.float32, { default = 360 })
        :attribute("y", T.float32, { default = 300 })
    assert(schema:freeze())
    world = World:new({
        budget = budget,
        name = "default",
        schema = schema,
        maximumEntities = 8,
    })
    entity = assert(world:spawn(playerClass))

    transport = UdpTransport:new({ maximumDatagramBytes = 1200, budget = budget })
    local bound = transport:bind("127.0.0.1", 22122)
    assert(bound.ok, bound.error)
    printStatus("listening on UDP 127.0.0.1:22122")
    printStatus("authoritative Player#1 started")
end

--- Stops owned server resources.
--- @return nil
local function stopServer()
    if transport then transport:close() end
    if world then world:dispose() end
    if schema then schema:dispose() end
    if budget then budget:dispose() end
    printStatus("stopped")
end

--- Moves the authoritative entity and broadcasts its position.
--- @param dt number Frame delta.
--- @return nil
function love.update(dt)
    elapsed = elapsed + dt
    sendElapsed = sendElapsed + dt
    if not entity or not entity:isAlive() then return end

    local phase = elapsed * 1.25
    local x = 360 + math.cos(phase) * 220
    local y = 300 + math.sin(phase) * 140
    assert(entity:set("x", x))
    assert(entity:set("y", y))

    local tick = math.floor(elapsed * 30)
    if tick ~= lastTick and tick % 30 == 0 then
        lastTick = tick
        printStatus(string.format("Player#1 x=%.0f y=%.0f tick=%d",
            x, y, tick))
    end

    if sendElapsed >= 1 / 30 then
        sendElapsed = 0
        local socketDatagram = string.format("PLAYER|%d|%.2f|%.2f",
            tick, x, y)
        if clientAddress then
            local sent = transport:send(socketDatagram, clientAddress)
            if not sent.ok then printStatus("send failed: " .. sent.error) end
        end
    end

    while true do
        local datagram, source, reason = transport:receive()
        if reason then
            if reason ~= "would_block" then printStatus("receive failed: " .. reason) end
            break
        end
        if not datagram then break end
        if datagram == "HELLO" then
            clientAddress = source
            printStatus(string.format("client connected from %s:%d",
                source.ip, source.port))
            local sent = transport:send(
                string.format("PLAYER|%d|%.2f|%.2f",
                    tick, x, y),
                source)
            if not sent.ok then printStatus("hello send failed: " .. sent.error) end
        end
    end
    if smokeTest and elapsed >= 5 then
        local passed = clientAddress ~= nil
        printStatus(passed and "smoke: PASS" or "smoke: FAIL no client")
        stopServer()
        love.event.quit(passed and 0 or 1)
    end
end

--- Handles Escape shutdown.
--- @param key string Pressed key.
--- @return nil
function love.keypressed(key)
    if key == "escape" then
        stopServer()
        love.event.quit(0)
    end
end

--- Draws the authoritative entity and server status.
--- @return nil
function love.draw()
    love.graphics.clear(0.08, 0.10, 0.16)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("UDP server - authoritative Player", 40, 36)
    love.graphics.print("Press Escape to stop", 40, 64)
    if not entity or not entity:isAlive() then return end
    local x = entity:get("x")
    local y = entity:get("y")
    love.graphics.setColor(1, 0.35, 0.25)
    love.graphics.circle("fill", x, y, 18)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("Player#1", x - 28, y - 42)
end
