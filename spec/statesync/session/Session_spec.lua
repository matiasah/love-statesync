--- Exercises standalone session peers, fixed ticks, dispatch and composition roots.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Class = require("statesync.core.Class")
local Server = require("statesync.session.Server")
local Client = require("statesync.session.Client")
local TickClock = require("statesync.session.TickClock")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

--- Registers focused L3 session and composition cases.
--- @return nil
describe("Session", function()
    local budget, schema, server, client

    --- Creates independent server and client roots.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumServices = 2,
            maximumEntityClasses = 2, maximumFields = 4, maximumBytes = 4096 })
        local chat = schema:service("Chat")
        chat:operation("send"):runsOn("server"):param("text", T.string(1, 64))
        assert.is_true(schema:freeze())
        server = Server:new({ budget = budget, schema = schema, port = 22122, tickRate = 30 })
        client = Client:new({ budget = budget, schema = schema, tickRate = 60 })
    end)

    --- Disposes composition roots and shared accounting.
    --- @return nil
    after_each(function()
        if not server._closed then server:stop("test") end
        client:dispose()
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Fixed tick accumulation produces bounded whole ticks.
    --- @return nil
    it("advances fixed ticks and isolates work to explicit updates", function()
        local clock = TickClock:new({ tickRate = 10 })
        local ticks = clock:update(0.25, 32)
        assert.equals(2, #ticks)
        assert.same({ 1, 2 }, ticks)
        assert.equals(2, clock:getTick())
    end)

    --- Server joins peers and updates the default authoritative world.
    --- @return nil
    it("starts, joins, dispatches and shuts down through composition roots", function()
        assert.is_true(server:start().ok)
        local session = assert(server:join({ name = "Ana" }))
        assert.is_true(session:isOpen())
        assert.equals("default", session.world.name)
        assert.equals(1, #server:peersSnapshot())
        assert.is_true(server:update(1 / 30))

        local service = schema:getService("Chat")
        local operation = service:getOperation(1)
        local Handler = Class.define("ChatHandler")
        local handler = setmetatable({ received = nil }, Handler)
        function handler:handle(receiver, text)
            self.received = text
            return receiver.id
        end
        assert.is_true(server.dispatcher:register(operation, handler, "handle"))
        local dispatched, result = server.dispatcher:dispatch(operation, session, "hello")
        assert.is_true(dispatched)
        assert.equals(1, result)
        assert.equals("hello", handler.received)

        local confirmed = server:request(operation, session, "confirmed")
        assert.is_true(confirmed.ok)
        assert.is_true(confirmed.value.result.ok)
        assert.equals(1, confirmed.value.result.value)
        assert.equals("confirmed", handler.received)

        assert.is_true(server:kick(session.peer, "test"))
        assert.is_false(session.peer:isConnected())
        assert.is_true(server:stop("test").ok)
    end)

    --- Client connection is admission-only and exposes explicit lifecycle state.
    --- @return nil
    it("admission-only client connect and disconnect", function()
        assert.is_true(client:connect("127.0.0.1", 22122).ok)
        assert.equals("connecting", client:state())
        assert.is_true(client:update(1 / 60))
        assert.is_true(client:disconnect("test").ok)
        assert.equals("idle", client:state())
    end)
end)
