--- Exercises baseline coordination through real standalone server tick scheduling.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local Writer = require("statesync.codec.ByteWriter")
local Reader = require("statesync.codec.ByteReader")
local Server = require("statesync.Server")
local Peer = require("statesync.session.Peer")
local BaselineRecord = require("statesync.replication.BaselineRecord")
local BaselineSnapshot = require("statesync.replication.BaselineSnapshot")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local BaselineCoordinator = require("statesync.replication.BaselineCoordinator")
local PendingChanges = require("statesync.replication.PendingChanges")
local ReplicationFanout = require("statesync.replication.ReplicationFanout")
local BaselineCoordinatorSystem = require("statesync.adapter.BaselineCoordinatorSystem")

--- Registers server-driven boundary and lifecycle cases.
--- @return nil
describe("BaselineCoordinatorSystem", function()
    local budget, schema, server, session, first, second, writer, valueWriter, reader, valueReader
    local codec, snapshot, receiver, trackers, fanout, coordinator, system, worldHandle, serverHandle

    --- Creates an admitted local session and a two-record baseline at tick one.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 20000, bytes = 100000 }) })
        schema = Schema:new({ budget = budget, maximumFields = 1,
            maximumEntityClasses = 1, maximumBytes = 4096, poolSize = 1 })
        local player = schema:entityClass("Player"):attribute("position", T.uint8)
        assert.is_true(schema:freeze())
        server = Server:new({ budget = budget, schema = schema, maximumEntities = 2, tickRate = 30 })
        assert.is_true(server:start().ok)
        session = assert(server:join({ name = "test" }))
        first = assert(server.world:spawn(player, { position = 2 }))
        second = assert(server.world:spawn(player, { position = 3 }))
        writer = Writer:new({ budget = budget, capacity = 64 })
        valueWriter = Writer:new({ budget = budget, capacity = 64 })
        reader = Reader:new({ budget = budget, maximumBytes = 64 })
        valueReader = Reader:new({ budget = budget, maximumBytes = 64 })
        codec = BaselineRecord:new({ budget = budget, schema = schema, idBits = 2, idMaximum = 3,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3,
            classBits = 2, classMaximum = 3 })
        snapshot = BaselineSnapshot:new({ budget = budget, world = server.world, codec = codec,
            writer = writer, valueWriter = valueWriter, capacity = 2, maximumBytes = 128, tick = 1 })
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(snapshot:add(second, 2, 1, 1, "other"))
        receiver = assert(BaselineReceiver:tryNew({ budget = budget, schema = schema,
            capacity = 2, expectedEntities = 2, worldEpoch = 1, tick = 1 }))
        trackers = {
            PendingChanges:new({ budget = budget, attributes = 1, packets = 2 }),
            PendingChanges:new({ budget = budget, attributes = 1, packets = 2 }),
        }
        fanout = ReplicationFanout:new({ budget = budget, world = server.world, maximumViews = 2 })
        worldHandle = assert(server.world:addSystem(fanout).value)
        coordinator = BaselineCoordinator:new({ budget = budget, session = session,
            snapshot = snapshot, fanout = fanout, trackers = trackers })
        system = BaselineCoordinatorSystem:new({ budget = budget, server = server,
            coordinator = coordinator, workPerTick = 1 })
        serverHandle = assert(server:addSystem(system).value)
    end)

    --- Removes scheduled systems before retiring their borrowed owners.
    --- @return nil
    after_each(function()
        if serverHandle:isLive() and not server._serverPendingRemovals[1] then
            assert.is_true(server:removeSystem(serverHandle).ok)
        end
        if worldHandle:isLive() and not server.world._pendingRemovals[1] then
            assert.is_true(server.world:removeSystem(worldHandle).ok)
        end
        assert.is_true(server:update(1 / 30))
        assert.is_true(system:dispose())
        assert.is_true(coordinator:dispose())
        assert.is_true(snapshot:dispose())
        assert.is_true(receiver:dispose())
        assert.is_true(fanout:dispose())
        assert.is_true(trackers[1]:dispose())
        assert.is_true(trackers[2]:dispose())
        assert.is_true(codec:dispose())
        writer:dispose()
        valueWriter:dispose()
        reader:dispose()
        valueReader:dispose()
        assert.is_true(server:stop("test").ok)
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- The scheduler captures at the configured tick and fans later changes out.
    --- @return nil
    it("drives bounded capture after each world tick", function()
        assert.same({ false, "baseline_coordinator_in_use" }, { coordinator:begin() })
        assert.same({ false, "baseline_coordinator_in_use" }, { coordinator:dispose() })
        assert.has_error(function()
            BaselineCoordinatorSystem:new({ budget = budget, server = server, coordinator = coordinator })
        end, "invalid_baseline_coordinator_system_coordinator")
        assert.is_true(server:update(1 / 30))
        assert.same({ nil, "baseline_snapshot_not_ready" }, { snapshot:get(1) })
        assert.is_true(first:set("position", 8))
        assert.is_true(second:set("position", 9))
        assert.is_true(server:update(1 / 30))
        assert.same({ 1 }, trackers[1]:pending())
        assert.same({ 1 }, trackers[2]:pending())
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(2)), reader, valueReader))
        assert.is_true(receiver:finish())
        local store = assert(receiver:getStore())
        assert.equals(2, store:get(1, 1, 1, "position"))
        assert.equals(3, store:get(1, 2, 1, "position"))
    end)

    --- A missed declared boundary fails explicitly instead of pinning the wrong tick.
    --- @return nil
    it("rejects a snapshot whose declared tick does not match the scheduler", function()
        snapshot._tick = 2
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("baseline_system_tick_mismatch", system:getFailure())
        assert.equals("preparing", snapshot._state)
        assert.is_nil(trackers[1]._fanoutOwner)
    end)

    --- A removed fan-out cannot leave the system claiming tracked catch-up.
    --- @return nil
    it("rejects capture after its fan-out registration is removed", function()
        assert.is_true(server.world:removeSystem(worldHandle).ok)
        assert.same({ false, "server_system_failed" }, { server:update(1 / 30) })
        assert.equals("baseline_system_membership_inactive", system:getFailure())
        assert.equals("preparing", snapshot._state)
    end)

    --- A session with a peer not owned by this server cannot establish the boundary.
    --- @return nil
    it("rejects a session detached from the server's peer set", function()
        local original = session.peer
        local foreign = Peer:new({ id = 99, world = server.world })
        foreign:_addSession(session)
        session.peer = foreign
        local updated, reason = server:update(1 / 30)
        session.peer = original
        assert.same({ false, "server_system_failed" }, { updated, reason })
        assert.equals("baseline_system_membership_inactive", system:getFailure())
        assert.equals("preparing", snapshot._state)
    end)

    --- A malformed capture result cannot bypass the configured per-tick work bound.
    --- @return nil
    it("rejects invalid coordinator progress", function()
        --- Simulates an invalid successful coordinator result.
        --- @return string state Malformed state.
        --- @return integer work Invalid work count.
        coordinator.step = function() return "unexpected", 2 end
        local updated, reason = server:update(1 / 30)
        coordinator.step = nil
        assert.same({ false, "server_system_failed" }, { updated, reason })
        assert.equals("baseline_system_invalid_progress", system:getFailure())
    end)
end)
