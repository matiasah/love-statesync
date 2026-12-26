--- Exercises standalone session peers, fixed ticks, dispatch and composition roots.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Class = require("statesync.core.Class")
local Server = require("statesync.Server")
local Client = require("statesync.Client")
local TickClock = require("statesync.session.TickClock")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local WorldSystem = require("statesync.world.System")
local ServerSystem = require("statesync.session.ServerSystem")
local GroupAuthenticator = require("statesync.session.GroupAuthenticator")
local Authenticator = require("statesync.session.Authenticator")
local Session = require("statesync.session.Session")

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

    --- Exhaustion does not discard an unadmitted fixed step.
    --- @return nil
    it("keeps an exhausted tick pending", function()
        local clock = TickClock:new({ tickRate = 10, tick = Limits.bootstrap():get("sequenceValue") })
        assert.same({ {}, "tick_exhausted" }, { clock:update(0.1, 1) })
        assert.same({ {}, "tick_exhausted" }, { clock:update(0, 1) })
    end)

    --- Catch-up runs fixed deltas in constructor order and defers newly added systems.
    --- @return nil
    it("uses fixed deltas and stable system boundaries during catch-up", function()
        assert.is_true(server:stop("replace").ok)
        server = Server:new({ budget = budget, schema = schema, tickRate = 10,
            worlds = { { name = "z" }, { name = "a" } } })
        local events, deltas = {}, {}
        local WorldProbe = Class.define("FixedTickWorldProbe", WorldSystem)
        --- Records one world callback and optionally registers a later phase.
        --- @param world SyncWorld Active world.
        --- @param dt number Fixed tick duration.
        --- @return nil
        function WorldProbe:update(world, dt)
            events[#events + 1], deltas[#deltas + 1] = self.label, dt
            if self.add then
                assert.is_true(world:addSystem(self.add).ok)
                self.add = nil
            end
        end
        local ServerProbe = Class.define("FixedTickServerProbe", ServerSystem)
        --- Records one server callback and optionally registers a later phase.
        --- @param root SyncServer Active server.
        --- @param dt number Fixed tick duration.
        --- @return nil
        function ServerProbe:update(root, dt)
            events[#events + 1], deltas[#deltas + 1] = self.label, dt
            if self.add then
                assert.is_true(root:addSystem(self.add).ok)
                self.add = nil
            end
        end
        local lateWorld = setmetatable({ phase = "postSimulate", label = "late-world" }, WorldProbe)
        local input = setmetatable({ phase = "input", label = "z", add = lateWorld }, WorldProbe)
        local other = setmetatable({ label = "a" }, WorldProbe)
        local lateServer = setmetatable({ phase = "afterWorlds", label = "late-server" }, ServerProbe)
        local before = setmetatable({ phase = "beforeWorlds", label = "before", add = lateServer }, ServerProbe)
        local after = setmetatable({ phase = "afterWorlds", label = "after" }, ServerProbe)
        assert.is_true(server.worlds.z:addSystem(input).ok)
        assert.is_true(server.worlds.a:addSystem(other).ok)
        assert.is_true(server:addSystem(before).ok)
        assert.is_true(server:addSystem(after).ok)
        assert.is_true(server:start().ok)
        assert.is_true(server:update(0.25))
        assert.same({ "before", "z", "a", "after",
            "before", "z", "late-world", "a", "after", "late-server" }, events)
        for index = 1, #deltas do assert.near(0.1, deltas[index], 0.0000001) end
    end)

    --- All worlds capture their scheduler lists before any system runs.
    --- @return nil
    it("defers cross-owner system additions until the next fixed tick", function()
        assert.is_true(server:stop("replace").ok)
        server = Server:new({ budget = budget, schema = schema, tickRate = 10,
            worlds = { { name = "first" }, { name = "second" } } })
        local events = {}
        local Probe = Class.define("CrossOwnerWorldProbe", WorldSystem)
        --- Records an invocation and optionally registers a system in the other world.
        --- @param _world SyncWorld Active world.
        --- @param _dt number Fixed tick duration.
        --- @return nil
        function Probe:update(_world, _dt)
            events[#events + 1] = self.label
            if self.target then
                assert.is_true(self.target:addSystem(self.add).ok)
                self.target = nil
            end
        end
        local Before = Class.define("CrossOwnerServerProbe", ServerSystem)
        --- Registers a world system from the server phase.
        --- @param root SyncServer Active server.
        --- @param _dt number Fixed tick duration.
        --- @return nil
        function Before:update(root, _dt)
            if not self.done then
                assert.is_true(root.worlds.first:addSystem(self.add).ok)
                self.done = true
            elseif self.remove then
                assert.is_true(root.worlds.first:removeSystem(self.remove).ok)
                self.remove = nil
            end
        end
        local firstLate = setmetatable({ label = "first-late" }, Probe)
        local secondLate = setmetatable({ label = "second-late" }, Probe)
        local cross = setmetatable({ label = "cross", target = server.worlds.second, add = secondLate }, Probe)
        local registration = server.worlds.first:addSystem(cross)
        assert.is_true(registration.ok)
        assert.is_true(server:addSystem(setmetatable({ add = firstLate, remove = registration.value }, Before)).ok)
        assert.is_true(server:start().ok)
        assert.is_true(server:update(0.1))
        assert.same({ "cross" }, events)
        assert.is_true(server:update(0.1))
        assert.same({ "cross", "cross", "first-late", "second-late" }, events)
        assert.is_true(server:update(0.1))
        assert.same({ "cross", "cross", "first-late", "second-late", "first-late", "second-late" }, events)
    end)

    --- Server system refusals propagate rather than appearing successful.
    --- @return nil
    it("reports a server system failure", function()
        local Failing = Class.define("FailingServerSystem", ServerSystem)
        --- Rejects a scheduled tick.
        --- @param _root SyncServer Active server.
        --- @param _dt number Fixed tick duration.
        --- @return boolean accepted Always false.
        function Failing:update(_root, _dt)
            return false
        end
        assert.is_true(server:addSystem(setmetatable({}, Failing)).ok)
        assert.is_true(server:start().ok)
        local updated, reason = server:update(1 / 30)
        assert.is_false(updated)
        assert.equals("server_system_failed", reason)
    end)

    --- Catch-up publishes the currently executing tick and retains later work on failure.
    --- @return nil
    it("advances catch-up ticks individually and preserves unrun ticks", function()
        assert.is_true(server:stop("replace").ok)
        server = Server:new({ budget = budget, schema = schema, tickRate = 10 })
        local seen = {}
        local Failing = Class.define("CatchupFailureProbe", ServerSystem)
        --- Fails only on the first tick.
        --- @param root SyncServer Active server.
        --- @param _dt number Fixed tick duration.
        --- @return boolean accepted Whether this tick succeeds.
        function Failing:update(root, _dt)
            seen[#seen + 1] = root._tick:getTick()
            return root._tick:getTick() ~= 1
        end
        local registration = server:addSystem(setmetatable({}, Failing))
        assert.is_true(registration.ok)
        assert.is_true(server:start().ok)
        assert.same({ false, "server_system_failed" }, { server:update(0.31) })
        assert.same({ 1 }, seen)
        assert.equals(1, server._tick:getTick())
        assert.is_true(server:update(0))
        assert.same({ 1, 2, 3 }, seen)
        assert.equals(3, server._tick:getTick())
    end)

    --- A provider must return its decision result even if it mutated the request.
    --- @return nil
    it("rejects malformed single-session authenticator results", function()
        assert.is_true(server:stop("replace").ok)
        local Invalid = Class.define("InvalidResultAuthenticator", Authenticator)
        --- Accepts a request but violates the authenticator result contract.
        --- @param request SyncAuthRequest Admission request.
        --- @return nil
        function Invalid:authenticate(request)
            request:accept({ name = "unverified" })
        end
        server = Server:new({ budget = budget, schema = schema, authenticator = Invalid:new() })
        assert.is_true(server:start().ok)
        assert.same({ nil, "auth" }, { server:join({ name = "candidate" }) })
        assert.equals(0, #server:peersSnapshot())
    end)

    --- Server shutdown fences session state and reconnect credentials.
    --- @return nil
    it("closes admitted sessions and their resume credentials on shutdown", function()
        assert.is_true(server:start().ok)
        local session = assert(server:join({ name = "player" }))
        assert.is_true(session:enableReconnect("resume-credential", 0, 5))
        assert.is_true(session:detach(1))
        assert.is_true(server:stop("shutdown").ok)
        assert.is_false(session:isOpen())
        assert.is_false(session.peer:isConnected())
        assert.same({ false, "reconnect_closed" }, { session:resume("resume-credential", 2) })
    end)

    --- A failed session cleanup keeps shutdown fenced and retryable.
    --- @return nil
    it("retries session cleanup after a shutdown failure", function()
        assert.is_true(server:start().ok)
        local session = assert(server:join({ name = "player" }))
        local close = Session.close
        --- Injects a session cleanup failure.
        --- @param _session SyncSession Session being closed.
        --- @return nil
        Session.close = function(_session) error("injected_session_close_failure") end
        local failed = server:stop("shutdown")
        Session.close = close
        assert.is_false(failed.ok)
        assert.equals("server_session_disposal_failed", failed.error)
        assert.is_false(session.peer:isConnected())
        assert.is_true(server:stop("retry").ok)
        assert.is_false(session:isOpen())
    end)

    --- A server cannot resume a session admitted by a different owner.
    --- @return nil
    it("rejects foreign sessions during resume", function()
        local other = Server:new({ budget = budget, schema = schema })
        assert.is_true(server:start().ok)
        assert.is_true(other:start().ok)
        local session = assert(other:join({ name = "player" }))
        assert.is_true(session:enableReconnect("resume-credential", 0, 5))
        assert.is_true(session:detach(1))
        assert.same({ false, "invalid_resume_session" }, { server:resume(session, "resume-credential", 2) })
        assert.is_true(other:resume(session, "resume-credential", 2))
        assert.is_true(other:stop("test").ok)
    end)

    --- Local admissions release bounded slots when a session closes or is kicked.
    --- @return nil
    it("reuses disconnected peer capacity without reusing identities", function()
        assert.is_true(server:stop("replace").ok)
        server = Server:new({ budget = budget, schema = schema, maximumPeers = 1 })
        assert.is_true(server:start().ok)
        local previousId = 0
        for index = 1, 6 do
            local session = assert(server:join())
            assert.is_true(session.peer.id > previousId)
            previousId = session.peer.id
            assert.equals(1, #server.peers)
            if index % 2 == 0 then
                assert.is_true(server:kick(session.peer, "test"))
            else
                session:close()
            end
        end
        assert.is_not_nil(server:join())
        assert.equals(1, #server.peers)
    end)

    --- A server must not disconnect or change its own count for a foreign peer.
    --- @return nil
    it("rejects kicks targeting a peer from another server", function()
        local other = Server:new({ budget = budget, schema = schema, maximumPeers = 1 })
        assert.is_true(server:start().ok)
        assert.is_true(other:start().ok)
        local own = assert(server:join())
        local foreign = assert(other:join())
        assert.same({ false, "peer_not_found" }, { server:kick(foreign.peer, "test") })
        assert.is_true(foreign.peer:isConnected())
        assert.is_true(own.peer:isConnected())
        assert.equals(1, #server:peersSnapshot())
        assert.is_true(other:stop("test").ok)
    end)

    --- Exhausted peer and session IDs refuse new admissions without publishing state.
    --- @return nil
    it("fences local admission when identity space is exhausted", function()
        assert.is_true(server:start().ok)
        local maximum = Limits.bootstrap():get("sequenceValue")
        server._nextPeer = maximum
        local last = assert(server:join())
        assert.equals(maximum, last.peer.id)
        assert.same({ nil, "peer_id_exhausted" }, { server:join() })
        assert.equals(1, #server:peersSnapshot())
        assert.is_true(server:kick(last.peer, "test"))
        server._nextPeer = 1
        server._nextSession = maximum + 1
        assert.same({ nil, "session_id_exhausted" }, { server:join() })
        assert.equals(0, #server:peersSnapshot())
    end)

    --- Group admission requires enough identities for every member before publication.
    --- @return nil
    it("refuses a group that cannot receive a complete fresh identity range", function()
        local Group = Class.define("IdentityRangeGroup", GroupAuthenticator)
        --- Accepts the already provided fixture identities.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Group decision.
        function Group:authenticate(request)
            return request:accept(request.members)
        end
        assert.is_true(server:stop("replace").ok)
        server = Server:new({ budget = budget, schema = schema, maximumPeers = 2,
            groupAuthenticator = Group:new(), maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local members = { { name = "A" }, { name = "B" } }
        local maximum = Limits.bootstrap():get("sequenceValue")
        server._nextPeer = maximum
        assert.same({ nil, "peer_id_exhausted" }, { server:joinGroup(members) })
        server._nextPeer, server._nextSession = 1, maximum
        assert.same({ nil, "session_id_exhausted" }, { server:joinGroup(members) })
        assert.equals(0, #server:peersSnapshot())
        server._nextPeer, server._nextSession = maximum - 1, maximum - 1
        local sessions = assert(server:joinGroup(members))
        assert.equals(maximum - 1, sessions[1].peer.id)
        assert.equals(maximum, sessions[2].peer.id)
        assert.equals(maximum, sessions[2].id)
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
