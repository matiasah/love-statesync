--- Runs a UDP client that renders server-authoritative Player state.

local UdpTransport = require("statesync.transport.UdpTransport")

local transport
local mirrorX = 360
local mirrorY = 300
local mirrorTick = 0
local packetsReceived = 0
local serverAddress
local smokeTest = false
local smokeElapsed = 0
local helloElapsed = 0

--- Prints one client status line.
--- @param detail string Status detail.
--- @return nil
local function printStatus(detail)
    print(string.format("[Client] %s", detail))
end

--- Starts the UDP client socket and sends one discovery packet.
--- @param args string[] LÖVE arguments.
--- @return nil
function love.load(args)
    for _, argument in ipairs(args) do
        if argument == "--smoke-test" then smokeTest = true end
    end
    io.stdout:setvbuf("no")
    transport = UdpTransport:new({ maximumDatagramBytes = 1200 })
    local bound = transport:bind("127.0.0.1", 0)
    assert(bound.ok, bound.error)
    serverAddress = require("statesync.transport.Address"):new("127.0.0.1", 22122)
    local sent = transport:send("HELLO", serverAddress)
    assert(sent.ok, sent.error)
    printStatus(string.format("bound to UDP %s:%d",
        bound.value.ip, bound.value.port))
    printStatus("sent HELLO to 127.0.0.1:22122")
end

--- Stops the UDP client.
--- @return nil
local function stopClient()
    if transport then transport:close() end
    printStatus("stopped")
end

--- Polls UDP state and updates the local mirror.
--- @param dt number Frame delta.
--- @return nil
function love.update(dt)
    if not transport then return end
    helloElapsed = helloElapsed + dt
    if packetsReceived == 0 and helloElapsed >= 0.25 then
        helloElapsed = 0
        local sent = transport:send("HELLO", serverAddress)
        if not sent.ok then printStatus("hello resend failed: " .. sent.error) end
    end
    while true do
        local datagram, source, reason = transport:receive()
        if reason then
            if reason ~= "would_block" then printStatus("receive failed: " .. reason) end
            break
        end
        if not datagram then break end
        if source then serverAddress = source end
        local kind, tickText, xText, yText =
            datagram:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
        if kind == "PLAYER" then
            local tick = tonumber(tickText)
            local x = tonumber(xText)
            local y = tonumber(yText)
            if tick and x and y then
                mirrorTick = tick
                mirrorX = x
                mirrorY = y
                packetsReceived = packetsReceived + 1
                if packetsReceived == 1 or packetsReceived % 30 == 0 then
                    printStatus(string.format(
                        "received Player#1 x=%.0f y=%.0f tick=%d packets=%d",
                        mirrorX, mirrorY, mirrorTick, packetsReceived))
                end
            end
        end
    end
    if smokeTest then
        smokeElapsed = smokeElapsed + dt
        if packetsReceived > 0 or smokeElapsed >= 4 then
            local passed = packetsReceived > 0
            printStatus(passed and "smoke: PASS" or "smoke: FAIL no server packets")
            stopClient()
            love.event.quit(passed and 0 or 1)
        end
    end
end

--- Handles Escape shutdown.
--- @param key string Pressed key.
--- @return nil
function love.keypressed(key)
    if key == "escape" then
        stopClient()
        love.event.quit(0)
    end
end

--- Draws the client-side mirror.
--- @return nil
function love.draw()
    love.graphics.clear(0.08, 0.10, 0.16)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("UDP client - received Player mirror", 40, 36)
    love.graphics.print("Press Escape to stop", 40, 64)
    love.graphics.print(string.format("Packets: %d", packetsReceived),
        40, 92)
    love.graphics.print(string.format("Server tick: %d", mirrorTick),
        40, 116)
    love.graphics.setColor(0.25, 0.65, 1)
    love.graphics.circle("fill", mirrorX, mirrorY, 18)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("Player#1", mirrorX - 28, mirrorY - 42)
end
