--- Runs a visible terminal chat, entity and L3 lifecycle demonstration.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local Server = require("statesync.session.Server")
local Client = require("statesync.session.Client")
local System = require("statesync.world.System")
local EventHub = require("statesync.event.EventHub")
local EventListener = require("statesync.event.EventListener")

local smokeTest = false
local quitAfter = 0

--- Prints one visible demo step.
--- @param label string Step label.
--- @param detail string Step detail.
--- @return nil
local function printStep(label, detail)
    print(string.format("[L3] %-18s %s", label, detail))
end

--- Runs one complete local chat/world demonstration.
--- @return boolean passed Whether every demo invariant passed.
local function runDemo()
    local network = MemoryNetwork:new()
    local serverTransport = MemoryTransport:new({ network = network })
    local clientTransportA = MemoryTransport:new({ network = network })
    local clientTransportB = MemoryTransport:new({ network = network })
    local budget = Budget:new({ limits = Limits:new({
        items = 4096, bytes = 65536, handlers = 128,
    }) })

    local schema = Schema:new({
        budget = budget,
        maximumMessages = 16,
        maximumFields = 16,
        maximumComponents = 8,
        maximumEntityClasses = 8,
        maximumServices = 8,
        maximumEvents = 8,
        maximumBytes = 8192,
        poolSize = 8,
    })
    local chat = schema:service("Chat")
    local send = chat:operation("send")
    send:runsOn("server"):param("text", T.string(1, 64))
    local player = schema:entityClass("Player")
        :attribute("health", T.uint16, { default = 100 })
    player:operation("heal"):runsOn("server"):from("controller"):param("amount", T.uint16)
    schema:freeze()
    printStep("schema", "Chat.say and Player.health/heal declarations frozen")

    local SeenSystem = Class.define("DemoSeenSystem", System)
    SeenSystem.phase = "postSimulate"
    function SeenSystem:update(world, dt)
        self.ticks = self.ticks + 1
        world.demoTick = dt
    end
    function SeenSystem:new()
        return setmetatable({ ticks = 0 }, SeenSystem)
    end

    local server = Server:new({
        budget = budget,
        schema = schema,
        port = 22122,
        transport = serverTransport,
        tickRate = 30,
        maximumPeers = 8,
        worlds = { { name = "default", systems = { SeenSystem:new() } } },
    })
    assert(server:start().ok)
    printStep("transport", "server and two clients share the isolated MemoryNetwork")
    printStep("lifecycle", "server admitted startup; no OS socket or provider is required")

    local handler = setmetatable({ messages = {} }, Class.define("ChatHandler"))
    function handler:handle(receiver, text)
        self.messages[#self.messages + 1] = tostring(text)
        printStep("chat", receiver.peer and ("peer " .. receiver.peer.id .. ": " .. text) or text)
        return Result.success(text)
    end
    assert(server.dispatcher:register(send, handler, "handle"))

    local clientA = Client:new({ budget = budget, schema = schema,
        transport = clientTransportA, tickRate = 60 })
    local clientB = Client:new({ budget = budget, schema = schema,
        transport = clientTransportB, tickRate = 60 })
    assert(clientA:connect("client-a", 22122).ok)
    assert(clientB:connect("client-b", 22122).ok)

    local sessionA = assert(server:join({ name = "Ana" }))
    local sessionB = assert(server:join({ name = "Mia" }))
    assert(clientA:join({ name = "Ana" }, server.world).ok)
    assert(clientB:join({ name = "Mia" }, server.world).ok)

    printStep("server", "started on memory port 22122")
    printStep("clients", "Ana and Mia joined")

    local dispatchedA, dispatchResultA = server.dispatcher:dispatch(send, sessionA, "Hello!")
    local dispatchedB, dispatchResultB = server.dispatcher:dispatch(send, sessionB, "Ready.")
    assert(dispatchedA and dispatchedB)
    printStep("dispatch", "handler isolated call 1=Hello!, call 2=Ready.")

    local entity = assert(server.world:spawn(player))
    assert(entity:set("health", 75))
    printStep("world", "spawned Player#1 at health=100, changed it to 75")

    assert(server:update(1 / 30))
    printStep("tick", "server advanced one 30 Hz fixed step; world systems ran")

    local HubListener = Class.define("DemoEventListener", EventListener)
    function HubListener:new()
        local listener = EventListener.new(self, {})
        listener.received = 0
        return listener
    end
    function HubListener:onEvent(_occurrence)
        self.received = self.received + 1
    end
    local hub = EventHub:new({ budget = budget, maximumListeners = 8,
        maximumQueued = 16 })
    assert(hub:subscribe("DemoChat", HubListener:new()).ok)
    assert(hub:publish("DemoChat", { text = "Hello!" }).ok)
    assert(hub:update(1) == 1)
    printStep("events", "DemoChat queued, listener snapshot dispatched, no entity required")

    assert(entity:get("health") == 75)

    assert(clientA:update(1 / 60))
    assert(clientB:update(1 / 60))

    assert(server.controls:grant(sessionA.peer, entity, {
        operations = { "heal" },
        attributes = { "health" },
    }).ok)
    printStep("control", "Ana received a revisioned heal/health grant for Player#1")

    local doomed = false
    local atomic = server.world:atomic({
        execute = function(_command, scope)
            assert(scope:set(entity, "health", 50))
            doomed = false
            return true
        end,
    })
    assert(atomic.ok)
    assert(entity:get("health") == 50)
    printStep("atomic", "staged health=50 commit published; earlier health=75 snapshot replaced")

    assert(hub:dispose())
    assert(clientA:disconnect("demo complete").ok)
    assert(clientB:disconnect("demo complete").ok)
    assert(clientA:dispose().ok)
    assert(clientB:dispose().ok)
    assert(server:stop("demo complete").ok)
    assert(serverTransport:close().ok)
    assert(clientTransportA:close().ok)
    assert(clientTransportB:close().ok)
    assert(network:dispose().ok)
    schema:dispose()
    assert(budget:dispose().ok)
    printStep("cleanup", "all owners retired")
    return true
end

--- Executes smoke validation or interactive demonstration.
--- @param args string[] LÖVE arguments.
--- @return nil
function love.load(args)
    for _, arg in ipairs(args) do
        if arg == "--smoke-test" then smokeTest = true end
    end
    io.stdout:setvbuf("no")
    print("love-statesync L3 launchable demo")
    local passed = runDemo()
    assert(passed)
    if smokeTest then
        print("[L3] smoke-test: PASS")
        quitAfter = 0
        love.event.quit(0)
    else
        print("[L3] demo complete: PASS")
        print("[L3] close the window or press Escape to exit")
    end
end

--- Keeps the visible demo window open after terminal output.
--- @param dt number Frame delta.
--- @return nil
function love.update(dt)
    quitAfter = quitAfter + dt
end

--- Handles Escape for the interactive demo.
--- @param key string Pressed key.
--- @return nil
function love.keypressed(key)
    if key == "escape" then love.event.quit(0) end
end

--- Draws a minimal result panel in the demo window.
--- @return nil
function love.draw()
    love.graphics.clear(0.06, 0.08, 0.12)
    love.graphics.setColor(1, 1, 1)
    love.graphics.print("love-statesync L3 demo", 40, 40)
    love.graphics.print("Check the terminal for server, client, world and event output.", 40, 72)
    love.graphics.print("Press Escape to exit.", 40, 104)
end
