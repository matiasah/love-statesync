--- Demonstrates library-backed replication across two UDP servers and ten independent clients.

local Model = require("model")
local World = require("statesync.world.World")
local Address = require("statesync.transport.Address")
local UdpTransport = require("statesync.transport.UdpTransport")
local ReplicaClient = require("statesync.ReplicaClient")

--- @class TwoServerClient
--- @field runtime SyncReplicaClient Library client and independent mirror.
--- @field transport SyncUdpTransport Independent UDP socket.
--- @field entity SyncEntity Game-owned local movement proposal.
--- @field automatic boolean Whether the client follows its demo orbit.
--- @field initial table<integer, table> First observed positions.
--- @field moved table<integer, boolean> Players observed moving.

local budget, schema, world
--- @type TwoServerClient[]
local clients = {}
--- @type love.Thread[]
local threads = {}
local statuses = {}
local elapsed, sendElapsed, frozen, smoke = 0, 0, false, false
local selected, finished, stopped = 1, false, false
local clientPorts = { 22331, 22332 }
local linkPorts = { 22341, 22342 }

--- Stops bounded worker loops and closes every owned resource.
--- @return nil
local function shutdown()
    if stopped then return end
    stopped = true
    for index = 1, #threads do love.thread.getChannel("two-servers-stop-" .. index):push(true) end
    for _, thread in ipairs(threads) do thread:wait() end
    for _, client in ipairs(clients) do
        assert(client.runtime:dispose())
        assert(client.transport:close().ok)
    end
    if world then assert(world:dispose()) end
    if schema then schema:dispose() end
    if budget then assert(budget:dispose().ok) end
end

--- Finishes the smoke test once, after preserving a screenshot.
--- @param passed boolean Whether end-to-end acceptance succeeded.
--- @param detail string Concise evidence or failure.
--- @return nil
local function finish(passed, detail)
    if finished then return end
    finished = true
    print("[two servers] smoke: " .. (passed and "PASS " or "FAIL ") .. detail)
    --- Preserves live replica panels before cleanup and process exit.
    --- @param image love.ImageData Completed screenshot pixels.
    --- @return nil
    local function saveScreenshot(image)
        image:encode("png", "two-servers.png")
        shutdown()
        love.event.quit(passed and 0 or 1)
    end
    love.graphics.captureScreenshot(saveScreenshot)
end

--- Creates ten independently bound clients, then launches two server Lua states.
--- @param args string[] LÖVE command arguments.
--- @return nil
function love.load(args)
    io.stdout:setvbuf("no")
    for _, argument in ipairs(args) do if argument == "--smoke-test" then smoke = true end end
    local player, topology
    budget, schema, player, topology = Model.create()
    world = World:new({ budget = budget, schema = schema, name = "client_proposals", maximumEntities = 10 })
    local ports = {}
    for id = 1, 10 do
        local transport = UdpTransport:new({ budget = budget, maximumDatagramBytes = 1200 })
        local bound = transport:bind("127.0.0.1", 0)
        assert(bound.ok, bound.error)
        ports[id] = bound.value.port
        local x, y = Model.position(id)
        local entity = assert(world:spawn(player, { x = x, y = y }))
        local authority = id <= 5 and 1 or 2
        clients[id] = {
            transport = transport, entity = entity, automatic = true, initial = {}, moved = {},
            runtime = ReplicaClient:new({
                budget = budget, transport = transport, server = Address:new("127.0.0.1", clientPorts[authority]),
                topology = topology, epoch = 1, id = id, entity = entity, unprotectedDevelopment = true,
            }),
        }
    end
    for index = 1, 2 do
        love.thread.getChannel("two-servers-stop-" .. index):clear()
        love.thread.getChannel("two-servers-status-" .. index):clear()
        threads[index] = love.thread.newThread("server_thread.lua")
        threads[index]:start(index, clientPorts[index], linkPorts[index], linkPorts[3 - index], ports)
    end
    print("[two servers] started 2 UDP servers and 10 client sockets; movement runs only in clients")
end

--- Runs local movement for one client; servers never execute this function.
--- @param id integer Client and player id.
--- @param dt number Frame delta.
--- @return nil
local function moveClient(id, dt)
    if frozen then return end
    local client = clients[id]
    local x, y = client.entity:get("x"), client.entity:get("y")
    if client.automatic then
        local baseX, baseY = Model.position(id)
        local phase = elapsed * (0.8 + id * 0.035) + id
        x, y = baseX + math.cos(phase) * 24, baseY + math.sin(phase) * 30
    elseif selected == id then
        local horizontal = (love.keyboard.isDown("d", "right") and 1 or 0)
            - (love.keyboard.isDown("a", "left") and 1 or 0)
        local vertical = (love.keyboard.isDown("s", "down") and 1 or 0)
            - (love.keyboard.isDown("w", "up") and 1 or 0)
        x, y = x + horizontal * 150 * dt, y + vertical * 150 * dt
    end
    assert(client.entity:set("x", math.floor(math.max(20, math.min(480, x)) + 0.5)))
    assert(client.entity:set("y", math.floor(math.max(20, math.min(260, y)) + 0.5)))
end

--- Checks exact frozen-state convergence in all ten independent mirrors and both servers.
--- @return boolean converged Whether every player value and movement observation matches.
local function converged()
    for id = 1, 10 do
        local x, y = clients[id].entity:get("x"), clients[id].entity:get("y")
        for _, client in ipairs(clients) do
            if client.runtime:get(id, "x") ~= x or client.runtime:get(id, "y") ~= y
                or not client.moved[id] then return false end
        end
        for index = 1, 2 do
            local status = statuses[index]
            local position = status and status.positions[id]
            if not position or position.x ~= x or position.y ~= y
                or status.accepted < 10 or status.remote < 2 then return false end
        end
    end
    return true
end

--- Drives client movement, bounded networking, and measurable smoke-test acceptance.
--- @param dt number Frame delta.
--- @return nil
function love.update(dt)
    if finished then return end
    elapsed, sendElapsed = elapsed + dt, sendElapsed + dt
    if smoke and elapsed >= 2.5 then frozen = true end
    for index, thread in ipairs(threads) do
        local reason = thread:getError()
        if reason then finish(false, "server " .. index .. ": " .. reason); return end
        local status = love.thread.getChannel("two-servers-status-" .. index):pop()
        if status then statuses[index] = status end
    end
    for id, client in ipairs(clients) do
        moveClient(id, math.min(dt, 0.05))
        local updated, reason = client.runtime:update(64)
        if not updated then finish(false, reason); return end
        for player = 1, 10 do
            local x, y = client.runtime:get(player, "x"), client.runtime:get(player, "y")
            if x and y then
                local initial = client.initial[player]
                if not initial then client.initial[player] = { x = x, y = y }
                elseif math.abs(x - initial.x) + math.abs(y - initial.y) > 2 then client.moved[player] = true end
            end
        end
    end
    if sendElapsed >= 1 / 30 then
        sendElapsed = sendElapsed % (1 / 30)
        for _, client in ipairs(clients) do
            local sent, reason = client.runtime:send()
            if not sent then finish(false, reason); return end
        end
    end
    if smoke and elapsed >= 3.5 and converged() then
        finish(true, "2 servers and all 10 clients converged exactly; all 10 players moved at clients")
    elseif smoke and elapsed >= 12 then
        finish(false, "timed out waiting for exact convergence in all 12 views")
    end
end

--- Draws one complete server/client view within its comparison panel.
--- @param title string Panel heading.
--- @param x number Panel left.
--- @param y number Panel top.
--- @param positions table<integer, table> Snapshot to present.
--- @return nil
local function panel(title, x, y, positions)
    love.graphics.setColor(0.11, 0.14, 0.2)
    love.graphics.rectangle("fill", x, y, 520, 325, 8, 8)
    love.graphics.setColor(0.9, 0.94, 1)
    love.graphics.print(title, x + 14, y + 12)
    for id = 1, 10 do
        local position = positions[id]
        if position then
            if id <= 5 then love.graphics.setColor(0.25, 0.72, 1)
            else love.graphics.setColor(1, 0.65, 0.25) end
            local px, py = x + 10 + position.x, y + 40 + position.y
            love.graphics.circle("fill", px, py, 11)
            if id == selected then
                love.graphics.setColor(1, 1, 1)
                love.graphics.circle("line", px, py, 15)
            end
            love.graphics.setColor(0.95, 0.96, 1)
            love.graphics.print(tostring(id), px - 4, py - 28)
        end
    end
end

--- Draws both server replicas and independently selected clients from each server.
--- @return nil
function love.draw()
    love.graphics.clear(0.045, 0.06, 0.09)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("2 UDP servers / 5 controllers each / 10 independently synchronized clients", 24, 18)
    love.graphics.print("TAB: select player   SPACE: toggle its autopilot   WASD/arrows: move   ESC: quit", 24, 42)
    love.graphics.print("Blue: server 1 owns 1-5   Orange: server 2 owns 6-10   All movement is client-calculated", 24, 64)
    for index = 1, 2 do
        local status = statuses[index]
        local detail = status and string.format(" | proposals %d | remote snapshots %d", status.accepted, status.remote) or " | starting"
        panel("Server " .. index .. detail, 20 + (index - 1) * 540, 96, status and status.positions or {})
        local clientId = index == 1 and (selected <= 5 and selected or 1) or (selected > 5 and selected or 6)
        local positions = {}
        if clients[clientId] then
            for id = 1, 10 do
                local x, y = clients[clientId].runtime:get(id, "x"), clients[clientId].runtime:get(id, "y")
                if x and y then positions[id] = { x = x, y = y } end
            end
        end
        panel("Client " .. clientId .. "'s independent mirror (connected to server " .. index .. ")",
            20 + (index - 1) * 540, 436, positions)
    end
    love.graphics.setColor(0.8, 0.85, 0.92)
    love.graphics.print("Selected client: " .. selected .. (clients[selected] and clients[selected].automatic
        and " / autopilot" or " / manual") .. (frozen and " | frozen for exact convergence check" or ""), 24, 780)
    love.graphics.print("Explicit unprotected loopback development profile; fixed owners, no failover or ownership handoff.", 24, 806)
end

--- Selects client-owned controls without modifying any server state directly.
--- @param key string Pressed key.
--- @return nil
function love.keypressed(key)
    if key == "escape" then love.event.quit()
    elseif key == "tab" then selected = selected % 10 + 1
    elseif key == "space" then clients[selected].automatic = not clients[selected].automatic end
end

--- Releases both servers and all clients before exiting.
--- @return nil
function love.quit()
    shutdown()
end
