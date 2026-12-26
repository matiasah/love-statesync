--- Exercises session-bound baseline and catch-up registration coordination.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local Writer = require("statesync.codec.ByteWriter")
local Reader = require("statesync.codec.ByteReader")
local World = require("statesync.world.World")
local Session = require("statesync.session.Session")
local BaselineRecord = require("statesync.replication.BaselineRecord")
local BaselineSnapshot = require("statesync.replication.BaselineSnapshot")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local BaselineCoordinator = require("statesync.replication.BaselineCoordinator")
local PendingChanges = require("statesync.replication.PendingChanges")
local ReplicationFanout = require("statesync.replication.ReplicationFanout")

--- Registers focused session-boundary cases.
--- @return nil
describe("BaselineCoordinator", function()
    local budget, schema, world, session, first, second, markerClass, writer, valueWriter, reader, valueReader
    local codec, snapshot, receiver, fanout, trackers, coordinator

    --- Creates a selected two-entity snapshot and independent catch-up trackers.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 10000, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumFields = 1,
            maximumEntityClasses = 2, maximumBytes = 4096, poolSize = 1 })
        local player = schema:entityClass("Player"):attribute("position", T.uint8)
        markerClass = schema:entityClass("Marker")
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, schema = schema, name = "test", maximumEntities = 3 })
        first, second = assert(world:spawn(player)), assert(world:spawn(player))
        session = Session:new({ id = 1, world = world })
        writer = Writer:new({ budget = budget, capacity = 64 })
        valueWriter = Writer:new({ budget = budget, capacity = 64 })
        reader = Reader:new({ budget = budget, maximumBytes = 64 })
        valueReader = Reader:new({ budget = budget, maximumBytes = 64 })
        codec = BaselineRecord:new({ budget = budget, schema = schema, idBits = 2, idMaximum = 3,
            generationBits = 2, generationMaximum = 3, exposureBits = 2, exposureMaximum = 3,
            classBits = 2, classMaximum = 3 })
        snapshot = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
            writer = writer, valueWriter = valueWriter, capacity = 2, maximumBytes = 128, tick = 7 })
        receiver = assert(BaselineReceiver:tryNew({ budget = budget, schema = schema,
            capacity = 2, expectedEntities = 2, worldEpoch = 1, tick = 7 }))
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        assert.is_true(snapshot:add(second, 2, 1, 1, "other"))
        fanout = ReplicationFanout:new({ budget = budget, world = world, maximumViews = 2 })
        trackers = {
            PendingChanges:new({ budget = budget, attributes = 1, packets = 2 }),
            PendingChanges:new({ budget = budget, attributes = 1, packets = 2 }),
        }
        coordinator = BaselineCoordinator:new({ budget = budget, session = session,
            snapshot = snapshot, fanout = fanout, trackers = trackers })
    end)

    --- Retires the coordinator before its borrowed owners and world.
    --- @return nil
    after_each(function()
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
        session:close()
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Changes after the pinned boundary are retained while encoding progresses.
    --- @return nil
    it("registers both catch-up views before pinning the boundary", function()
        assert.is_true(first:set("position", 2))
        assert.is_true(second:set("position", 3))
        assert.is_true(coordinator:begin())
        assert.is_true(first:set("position", 8))
        assert.is_true(second:set("position", 9))
        assert.same({ "pending", 1 }, { coordinator:step(1) })
        assert.same({ "ready", 2 }, { fanout:step(32) })
        assert.same({ 1 }, trackers[1]:pending())
        assert.same({ 1 }, trackers[2]:pending())
        assert.same({ "ready", 1 }, { coordinator:step(1) })
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(2)), reader, valueReader))
        assert.is_true(receiver:finish())
        local store = assert(receiver:getStore())
        assert.equals(2, store:get(1, 1, 1, "position"))
        assert.equals(3, store:get(1, 2, 1, "position"))
    end)

    --- Entities with no state still participate in a selected session baseline.
    --- @return nil
    it("captures an entity with no attributes", function()
        assert.is_true(coordinator:dispose())
        assert.is_true(snapshot:dispose())
        assert.is_true(trackers[1]:dispose())
        trackers[1] = PendingChanges:new({ budget = budget, attributes = 0, packets = 2 })
        local marker = assert(world:spawn(markerClass))
        snapshot = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
            writer = writer, valueWriter = valueWriter, capacity = 1, maximumBytes = 64, tick = 7 })
        assert.is_true(snapshot:add(marker, 1, 1, 1, "other"))
        coordinator = BaselineCoordinator:new({ budget = budget, session = session,
            snapshot = snapshot, fanout = fanout, trackers = { trackers[1] } })
        assert.is_true(coordinator:begin())
        assert.same({ "ready", 1 }, { coordinator:step(1) })
        assert.is_true(codec:stage(receiver, "other", assert(snapshot:get(1)), reader, valueReader))
        assert.same({ "ready", 2 }, { fanout:step(32) })
        assert.same({}, trackers[1]:pending())
        assert.same({ false, "invalid_attribute_slot" }, { trackers[1]:mark(1) })
        assert.same({ false, "invalid_attribute_slots" }, { trackers[1]:begin(1, {}) })
    end)

    --- A late tracker refusal rolls back every earlier registration.
    --- @return nil
    it("rolls back earlier views when a tracker is already registered", function()
        assert.is_true(fanout:add(second, trackers[2], "other"))
        assert.same({ false, "duplicate_replication_fanout_tracker" }, { coordinator:begin() })
        assert.is_nil(trackers[1]._fanoutOwner)
        assert.equals(fanout, trackers[2]._fanoutOwner)
        assert.equals("preparing", snapshot._state)
        assert.is_true(fanout:remove(trackers[2]))
        assert.is_true(coordinator:begin())
    end)

    --- Pending state from an earlier view cannot be relabeled as this baseline's catch-up.
    --- @return nil
    it("refuses a tracker with preexisting pending changes", function()
        assert.is_true(trackers[2]:mark(1))
        assert.same({ false, "baseline_coordinator_tracker_not_fresh" }, { coordinator:begin() })
        assert.is_nil(trackers[1]._fanoutOwner)
        assert.equals("preparing", snapshot._state)
    end)

    --- A session closure fences further baseline progress without publishing it.
    --- @return nil
    it("fences capture when its session closes", function()
        assert.is_true(coordinator:begin())
        session:close()
        assert.same({ nil, "baseline_coordinator_session_inactive" }, { coordinator:step(1) })
        assert.same({ nil, "baseline_coordinator_not_capturing" }, { coordinator:step(1) })
        assert.is_true(coordinator:dispose())
        assert.is_nil(trackers[1]._fanoutOwner)
        assert.is_nil(trackers[2]._fanoutOwner)
    end)

    --- A ready view also refuses further use when the session is no longer active.
    --- @return nil
    it("detects session closure after capture is ready", function()
        assert.is_true(coordinator:begin())
        assert.same({ "ready", 2 }, { coordinator:step(2) })
        assert.same({ "ready", 0 }, { coordinator:step(1) })
        session:close()
        assert.same({ nil, "baseline_coordinator_session_inactive" }, { coordinator:step(1) })
    end)

    --- A detached session cannot keep driving a prior connection's view after resume.
    --- @return nil
    it("fences an old view when its session detaches", function()
        local credential = "0123456789abcdef"
        assert.is_true(session:enableReconnect(credential, 0, 10))
        assert.is_true(coordinator:begin())
        assert.is_true(session:detach(1))
        assert.is_true(session:resume(credential, 2))
        assert.same({ nil, "baseline_coordinator_session_inactive" }, { coordinator:step(1) })
        assert.same({ nil, "baseline_coordinator_not_capturing" }, { coordinator:step(1) })
    end)

    --- Cleanup retains registrations and metadata when the fan-out is busy.
    --- @return nil
    it("allows cleanup to be retried after a busy fan-out", function()
        assert.is_true(coordinator:begin())
        fanout._busy = true
        assert.same({ false, "replication_fanout_in_use" }, { coordinator:dispose() })
        fanout._busy = false
        assert.is_true(coordinator:dispose())
        assert.is_nil(trackers[1]._fanoutOwner)
        assert.is_nil(trackers[2]._fanoutOwner)
    end)

    --- A changed selection cannot silently omit an entity from catch-up tracking.
    --- @return nil
    it("rejects a selection extended after coordinator construction", function()
        assert.is_true(coordinator:dispose())
        assert.is_true(snapshot:dispose())
        snapshot = BaselineSnapshot:new({ budget = budget, world = world, codec = codec,
            writer = writer, valueWriter = valueWriter, capacity = 2, maximumBytes = 128, tick = 7 })
        assert.is_true(snapshot:add(first, 1, 1, 1, "other"))
        coordinator = BaselineCoordinator:new({ budget = budget, session = session,
            snapshot = snapshot, fanout = fanout, trackers = { trackers[1] } })
        assert.is_true(snapshot:add(second, 2, 1, 1, "other"))
        assert.same({ false, "baseline_coordinator_selection_changed" }, { coordinator:begin() })
        assert.is_nil(trackers[1]._fanoutOwner)
    end)

    --- Either cleanup order releases views without leaving a permanent coordinator lease.
    --- @return nil
    it("retires after the fan-out already released its views", function()
        assert.is_true(coordinator:begin())
        assert.is_true(fanout:dispose())
        assert.is_true(coordinator:dispose())
    end)

    --- A failed reservation release keeps the coordinator fenced and retryable.
    --- @return nil
    it("retains accounting after an injected release failure", function()
        local release = Reservation.release
        Reservation.release = function() error("injected_release_failure") end
        local disposed, reason = coordinator:dispose()
        Reservation.release = release
        assert.same({ false, "baseline_coordinator_disposal_failed" }, { disposed, reason })
        assert.is_true(coordinator:dispose())
    end)
end)
