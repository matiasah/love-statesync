--- Launches separate server and client LÖVE threads sharing only UDP channels.

local serverThread
local clientThread
local smokeTest = false
local smokeElapsed = 0
local stopped = false
local mirrorX = 360
local mirrorY = 300
local mirrorTick = 0
local packetCount = 0
local logLines = {}
local logChannel
local mirrorChannel

--- Adds a bounded visible log line.
--- @param line string Terminal/log line.
--- @return nil
local function addLog(line)
    logLines[#logLines + 1] = line
    if #logLines > 14 then table.remove(logLines, 1) end
end

--- Starts both UDP threads.
--- @param args string[] LÖVE arguments.
--- @return nil
function love.load(args)
    io.stdout:setvbuf("no")
    for _, argument in ipairs(args) do
        if argument == "--smoke-test" then smokeTest = true end
    end
    logChannel = love.thread.getChannel("udp-demo-log")
    mirrorChannel = love.thread.getChannel("udp-demo-mirror")
    serverThread = love.thread.newThread("server_thread.lua")
    clientThread = love.thread.newThread("client_thread.lua")
    serverThread:start()
    clientThread:start()
    print("[UDP Demo] started separate server and client threads")
    print("[UDP Demo] server authority: UDP 127.0.0.1:22122")
    print("[UDP Demo] client mirror: separate UDP socket")
end

--- Stops thread loops and releases no shared application state.
--- @return nil
local function stopThreads()
    if stopped then return end
    stopped = true
    love.thread.getChannel("udp-demo-server-stop"):push(true)
    love.thread.getChannel("udp-demo-client-stop"):push(true)
    if serverThread then serverThread:wait() end
    if clientThread then clientThread:wait() end
    print("[UDP Demo] threads stopped")
end

--- Drains thread logs and mirror state.
--- @param dt number Frame delta.
--- @return nil
function love.update(dt)
    while true do
        local line = logChannel:pop()
        if not line then break end
        print(line)
        addLog(line)
    end
    while true do
        local state = mirrorChannel:pop()
        if not state then break end
        local tickText, xText, yText, countText =
            state:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
        mirrorTick = tonumber(tickText) or mirrorTick
        mirrorX = tonumber(xText) or mirrorX
        mirrorY = tonumber(yText) or mirrorY
        packetCount = tonumber(countText) or packetCount
    end

    if serverThread then
        local errorText = serverThread:getError()
        if errorText then print("[UDP Demo] server thread error: " .. errorText) end
    end
    if clientThread then
        local errorText = clientThread:getError()
        if errorText then print("[UDP Demo] client thread error: " .. errorText) end
    end

    if smokeTest then
        smokeElapsed = smokeElapsed + dt
        if smokeElapsed >= 1.5 then
            stopThreads()
            if packetCount > 0 then
                print("[UDP Demo] smoke: PASS")
                love.event.quit(0)
            else
                print("[UDP Demo] smoke: FAIL no UDP mirror packets")
                love.event.quit(1)
            end
        end
    end
end

--- Stops threads on Escape.
--- @param key string Pressed key.
--- @return nil
function love.keypressed(key)
    if key == "escape" then
        stopThreads()
        love.event.quit(0)
    end
end

--- Draws the client mirror and thread status.
--- @return nil
function love.draw()
    love.graphics.clear(0.06, 0.08, 0.12)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("Separate UDP server/client threads", 40, 32)
    love.graphics.print("Server: 127.0.0.1:22122", 40, 58)
    love.graphics.print(string.format("Mirror tick: %d", mirrorTick), 40, 84)
    love.graphics.print(string.format("UDP packets: %d", packetCount), 40, 110)

    love.graphics.setColor(0.25, 0.65, 1)
    love.graphics.circle("fill", mirrorX, mirrorY, 18)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("Client mirror", mirrorX - 38, mirrorY - 42)

    local y = 170
    for index = 1, #logLines do
        love.graphics.print(logLines[index], 40, y)
        y = y + 18
    end
end
