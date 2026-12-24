--- Runs the simplest launchable server/client/entity movement demonstration.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local Server = require("statesync.session.Server")
local Client = require("statesync.session.Client")

local smokeTest = false
local quitAfter = 0
local elapsed = 0
local lastLoggedTick = -1
local network, budget, schema
local serverTransport, clientTransport
local server, client
local session, entity
local playerClass
local stopped = false

--- Prints one visible movement demo step.
--- @param label string Step label.
--- @param detail string Step detail.
--- @return nil
local function printStep(label, detail)
    print(string.format("[Server/Client] %-12s %s", label, detail))
end

--- Starts one in-memory server, client and moving entity.
--- @return nil
local function startDemo()
    network = MemoryNetwork:new()
    serverTransport = MemoryTransport:new({ network = network })
    clientTransport = MemoryTransport:new({ network = network })
    budget = Budget:new({ limits = Limits:new({
        items = 2048,
        bytes = 65536,
    }) })
    schema = Schema:new({
        budget = budget,
        maximumMessages = 4,
        maximumFields = 4,
        maximumComponents = 2,
        maximumEntityClasses = 2,
        maximumServices = 2,
        maximumEvents = 2,
        maximumBytes = 4096,
        poolSize = 2,
    })
    playerClass = schema:entityClass("Player")
        :attribute("x", T.float32, { default = 0 })
        :attribute("y", T.float32, { default = 0 })
    schema:freeze()

    server = Server:new({
        budget = budget,
        schema = schema,
        port = 22122,
        transport = serverTransport,
        tickRate = 30,
        maximumPeers = 1,
    })
    assert(server:start().ok)
    session = assert(server:join({ name = "Player" }))

    client = Client:new({
        budget = budget,
        schema = schema,
        transport = clientTransport,
        tickRate = 60,
    })
    assert(client:connect("client", 22122).ok)
    assert(client:join({ name = "Player" }, server.world).ok)

    entity = assert(server.world:spawn(playerClass))
    printStep("server", "started on an isolated MemoryNetwork")
    printStep("client", "connected and joined the server world")
    printStep("entity", "spawned Player#1")
end

--- Stops every demo owner explicitly.
--- @return nil
local function stopDemo()
    if stopped then return end
    stopped = true
    if client then
        client:disconnect("demo complete")
        client:dispose()
    end
    if server then server:stop("demo complete") end
    if serverTransport then serverTransport:close() end
    if clientTransport then clientTransport:close() end
    if network then network:dispose() end
    if schema then schema:dispose() end
    if budget then budget:dispose() end
    printStep("cleanup", "server, client and entity stopped")
end

--- Advances the in-memory server and moves the authoritative entity.
--- @param dt number Frame delta.
--- @return nil
local function updateDemo(dt)
    elapsed = elapsed + dt
    if not entity or not entity:isAlive() then return end

    server:update(dt)
    client:update(dt)

    local phase = elapsed * 1.25
    local x = 360 + math.cos(phase) * 220
    local y = 300 + math.sin(phase) * 140
    assert(entity:set("x", x))
    assert(entity:set("y", y))

    local tick = math.floor(elapsed * 30)
    if tick ~= lastLoggedTick and tick % 30 == 0 then
        lastLoggedTick = tick
        printStep("move", string.format("Player#1 x=%.0f y=%.0f tick=%d",
            x, y, tick))
    end
end

--- Executes smoke validation or starts the interactive scene.
--- @param args string[] LÖVE arguments.
--- @return nil
function love.load(args)
    for _, argument in ipairs(args) do
        if argument == "--smoke-test" then smokeTest = true end
    end
    io.stdout:setvbuf("no")
    print("love-statesync simplest demo")
    startDemo()
    if smokeTest then
        updateDemo(1)
        assert(entity:get("x") ~= nil)
        assert(entity:get("y") ~= nil)
        printStep("smoke", "PASS")
        stopDemo()
        love.event.quit(0)
    end
end

--- Advances the single moving entity.
--- @param dt number Frame delta.
--- @return nil
function love.update(dt)
    if smokeTest then return end
    updateDemo(dt)
    quitAfter = quitAfter + dt
end

--- Handles Escape for the interactive demo.
--- @param key string Pressed key.
--- @return nil
function love.keypressed(key)
    if key == "escape" then
        stopDemo()
        love.event.quit(0)
    end
end

--- Draws the server/client status and the moving entity.
--- @return nil
function love.draw()
    love.graphics.clear(0.06, 0.08, 0.12)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("love-statesync: server + client + moving entity", 40, 36)
    love.graphics.print("Press Escape to exit", 40, 64)

    if not entity or not entity:isAlive() then return end
    local x = entity:get("x")
    local y = entity:get("y")
    love.graphics.setColor(0.25, 0.65, 1)
    love.graphics.circle("fill", x, y, 18)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("Player#1", x - 28, y - 42)
    love.graphics.print(string.format("Server tick: %.0f", elapsed * 30),
        40, 92)
    love.graphics.print(string.format("Client joined: %s",
        client and client:state() or "idle"), 40, 116)
end
