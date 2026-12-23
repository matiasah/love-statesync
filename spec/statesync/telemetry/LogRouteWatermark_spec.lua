--- Exercises atomic claimed-route watermarks and exact bounded lease ownership.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Ring = require("statesync.core.RingBuffer")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Capture = require("statesync.telemetry.logging.LogCapture")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local RouteQueue = require("statesync.telemetry.logging.LogRouteQueue")
local Records = require("spec.support.LogRecords")

--- @class SyncWatermarkTestClock:SyncClock
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncWatermarkTestClock", Clock)

--- Reads a deterministic fixture time without advancing it.
--- @param _self SyncWatermarkTestClock Receiver, ignored.
--- @return number seconds Controlled source-domain time.
function TestClock.now(_self)
    return 0
end

--- Constructs an immutable record with an explicit increasing source sequence.
--- @param sequence integer Record sequence within the fixture stream.
--- @return SyncLogRecord record Independent canonical record.
local function record(sequence)
    return Records.make({}, {}, nil, { streamId = "s1", sequence = sequence })
end

--- Registers focused multi-route watermark and lease cases.
--- @return nil
describe("claimed log route watermarks", function()
    local budget, fanout, owners, capture, clock, logger, peekThrough, peekAt, view, success

    --- Supplies independently bounded real route and capture resources.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 20000, bytes = 4000000 }) })
        fanout = Fanout:new({
            budget = budget, streamId = "s1",
            routes = {
                { name = "first", maximumRecords = 8, maximumBytes = 8192, maximumBatchRecords = 3 },
                { name = "second", maximumRecords = 8, maximumBytes = 8192, maximumBatchRecords = 3 },
            },
        })
        owners, capture, clock, logger = {}, nil, nil, nil
        peekThrough, peekAt, view, success = RouteQueue.peekBatchThrough, Ring.peekAt, Fanout._view, Result.success
    end)

    --- Restores hooks and retires only fixture-known no-effect leases and retained records.
    --- @return nil
    after_each(function()
        RouteQueue.peekBatchThrough, Ring.peekAt, Fanout._view = peekThrough, peekAt, view
        Result.success = success
        for index, route in ipairs(fanout:status().routes) do
            local consumer = owners[route.name]
            if consumer then
                local lease = fanout._routes[index].lease
                if lease then assert.is_true(fanout:releaseBatch(route.name, lease, consumer).ok) end
                assert.is_true(fanout:detachRoute(route.name, consumer).ok)
            end
        end
        if logger then logger:dispose() end
        if capture then assert.is_true(capture:dispose().ok) end
        if clock then clock:dispose() end
        for _, route in ipairs(fanout:status().routes) do
            while route.records > 0 do
                local batch = assert(fanout:peekBatch(route.name).value)
                assert.is_true(fanout:releaseBatch(route.name, batch).ok)
                route.records = route.records - batch:getCount()
            end
            assert.is_true(fanout:abandonRoutePeeks(route.name).ok)
        end
        assert.is_true(fanout:dispose().ok)
        assert.is_true(budget:dispose().ok)
    end)

    --- Claims a fixture route using an exact caller-owned identity.
    --- @param name string Fixed route identifier.
    --- @param consumer table Consumer identity.
    --- @return nil
    local function claim(name, consumer)
        assert.is_true(fanout:claimRoute(name, consumer).ok)
        owners[name] = consumer
    end

    --- Admits one increasing immutable record to the real fanout.
    --- @param sequence integer Source sequence.
    --- @return nil
    local function admit(sequence)
        assert.is_true(fanout:admit(record(sequence)).ok)
    end

    --- Captured route limits exclude subsequent admissions without closing the producer.
    --- @return nil
    it("leases exact earlier prefixes while later admissions remain queued and budgeted", function()
        local owner = {}
        claim("first", owner)
        claim("second", owner)
        admit(0)
        admit(1)
        local reservedItems, reservedBytes = budget:getUsage("items"), budget:getUsage("bytes")
        local snapshot = fanout:captureRouteWatermarks(owner).value
        assert.equals("s1", snapshot.streamId)
        assert.equals(2, snapshot.count)
        assert.equals(1, snapshot.routes[1].watermark)
        assert.equals(1, snapshot.routes[2].watermark)
        assert.has_error(function() snapshot.routes[1].watermark = 20 end, "log_fanout_evidence_is_immutable")
        admit(2)
        local first = assert(fanout:peekBatchThrough("first", snapshot.routes[1].watermark, owner).value)
        assert.equals(2, first:getCount())
        assert.equals(1, first.lastSequence)
        assert.equals(first, fanout:peekBatchThrough("first", 1, owner).value)
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        assert.equals(3, fanout:status().routes[1].records)
        assert.is_true(fanout:releaseBatch("first", first, owner).ok)
        assert.equals("log_route_empty", fanout:peekBatchThrough("first", 1, owner).error)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals(3, fanout:status().routes[2].records)
        assert.equals(reservedItems, budget:getUsage("items"))
        assert.equals(reservedBytes, budget:getUsage("bytes"))
    end)

    --- Empty and already-drained cursors never admit later records into the old prefix.
    --- @return nil
    it("treats empty, gapped and released watermarks as no matching retained prefix", function()
        local owner = {}
        claim("first", owner)
        local empty = fanout:captureRouteWatermarks(owner).value
        assert.is_nil(empty.routes[1].watermark)
        admit(0)
        admit(2)
        assert.equals("log_route_empty", fanout:peekBatchThrough("first", empty.routes[1].watermark, owner).error)
        local a = assert(fanout:peekBatchThrough("first", 1, owner).value)
        assert.equals(0, a.firstSequence)
        assert.equals(1, a:getCount())
        assert.is_true(fanout:releaseBatch("first", a, owner).ok)
        assert.equals("log_route_empty", fanout:peekBatchThrough("first", 1, owner).error)
        local b = assert(fanout:peekBatchThrough("first", 2, owner).value)
        assert.equals(2, b.firstSequence)
        assert.is_true(fanout:releaseBatch("first", b, owner).ok)
        admit(5)
        assert.equals("log_route_empty", fanout:peekBatchThrough("first", 2, owner).error)
        assert.equals(5, fanout:peekBatchThrough("first", 5, owner).value.firstSequence)
    end)

    --- Overlapping immutable captures share only the single currently claimed prefix.
    --- @return nil
    it("resolves overlapping snapshots without replacing an in-flight lease", function()
        local owner = {}
        claim("first", owner)
        admit(0)
        local earlier = fanout:captureRouteWatermarks(owner).value
        admit(1)
        local later = fanout:captureRouteWatermarks(owner).value
        local first = fanout:peekBatchThrough("first", earlier.routes[1].watermark, owner).value
        assert.equals(0, first.lastSequence)
        assert.equals(first, fanout:peekBatchThrough("first", later.routes[1].watermark, owner).value)
        assert.is_true(fanout:releaseBatch("first", first, owner).ok)
        local second = fanout:peekBatchThrough("first", later.routes[1].watermark, owner).value
        assert.equals(1, second.firstSequence)
        assert.equals("log_route_consumer_pending",
            fanout:peekBatchThrough("first", earlier.routes[1].watermark, owner).error)
        assert.is_true(fanout:releaseBatch("first", second, owner).ok)
        assert.equals("log_route_empty", fanout:peekBatchThrough("first", earlier.routes[1].watermark, owner).error)
    end)

    --- A partially admitted record can advance one route without advancing another.
    --- @return nil
    it("captures independent last-admitted watermarks across partially full routes", function()
        local owner = {}
        claim("first", owner)
        claim("second", owner)
        for sequence = 0, 2 do admit(sequence) end
        local old = fanout:peekBatchThrough("second", 2, owner).value
        assert.is_true(fanout:releaseBatch("second", old, owner).ok)
        for sequence = 3, 6 do admit(sequence) end
        local snapshot = fanout:captureRouteWatermarks(owner).value
        assert.equals(5, snapshot.routes[1].watermark)
        assert.equals(6, snapshot.routes[2].watermark)
        assert.equals(6, fanout:status().lastSequence)
    end)

    --- Existing broader leases cannot be replaced or silently truncated for a narrower cursor.
    --- @return nil
    it("preserves overlapping exact leases and rejects an incompatible older watermark", function()
        local owner = {}
        claim("first", owner)
        admit(0)
        admit(1)
        local existing = assert(fanout:peekBatch("first", owner).value)
        assert.equals("log_route_consumer_pending", fanout:peekBatchThrough("first", 0, owner).error)
        assert.equals("log_route_consumer_pending", fanout:peekBatchThrough("first", nil, owner).error)
        assert.equals(existing, fanout:peekBatchThrough("first", 1, owner).value)
        assert.equals(existing, fanout:peekBatchThrough("first", 2, owner).value)
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        assert.is_true(fanout:releaseBatch("first", existing, owner).ok)
        assert.equals("log_route_empty", fanout:peekBatchThrough("first", 0, owner).error)
    end)

    --- Different consumers cannot capture or lease each other's fixed routes.
    --- @return nil
    it("requires exact claim identity and validates sequence bounds", function()
        local owner, other = {}, {}
        claim("first", owner)
        claim("second", other)
        admit(0)
        assert.equals(1, fanout:captureRouteWatermarks(owner).value.count)
        assert.equals("first", fanout:captureRouteWatermarks(owner).value.routes[1].name)
        assert.equals("second", fanout:captureRouteWatermarks(other).value.routes[1].name)
        assert.equals("log_route_consumer_owned", fanout:captureRouteWatermarks({}).error)
        assert.equals("invalid_log_consumer", fanout:captureRouteWatermarks(nil).error)
        assert.equals("log_route_consumer_owned", fanout:peekBatchThrough("first", 0, other).error)
        assert.equals("log_route_consumer_owned", fanout:peekBatchThrough("first", 0).error)
        for _, value in ipairs({ -1, 0.5, math.huge, "0", false, 281474976710656 }) do
            assert.equals("invalid_log_watermark", fanout:peekBatchThrough("first", value, owner).error)
        end
    end)

    --- Atomic snapshotting fences reentrant producer admission without sealing the capture.
    --- @return nil
    it("guards watermark snapshots against reentrant fanout admission", function()
        local owner, candidate = {}, record(1)
        claim("first", owner)
        admit(0)
        local nestedAdmission, nestedCapture
        --- Attempts reentrant operations while the immutable snapshot is being created.
        --- @param values table Captured bounded scalar state.
        --- @return table immutable Shared immutable view.
        Fanout._view = function(values)
            if not nestedAdmission then
                nestedAdmission = fanout:admit(candidate)
                nestedCapture = fanout:captureRouteWatermarks(owner)
            end
            return view(values)
        end
        local snapshot = fanout:captureRouteWatermarks(owner)
        Fanout._view = view
        assert.is_true(snapshot.ok)
        assert.equals("log_fanout_in_use", nestedAdmission.error)
        assert.equals("log_fanout_in_use", nestedCapture.error)
        assert.equals(0, snapshot.value.routes[1].watermark)
        assert.is_true(fanout:admit(candidate).ok)
    end)

    --- Snapshot allocation failure does not consume, close or leave the fanout busy.
    --- @return nil
    it("retries a failed watermark snapshot without changing route ownership", function()
        local owner = {}
        claim("first", owner)
        admit(0)
        --- Interrupts only snapshot view creation before any route mutation.
        --- @param _values table Captured state, ignored.
        --- @return table view Never returned.
        Fanout._view = function(_values) error("injected_snapshot_failure") end
        assert.equals("log_fanout_snapshot_failed", fanout:captureRouteWatermarks(owner).error)
        Fanout._view = view
        assert.equals(0, fanout:captureRouteWatermarks(owner).value.routes[1].watermark)
        assert.is_true(fanout:status().routes[1].consumerClaimed)
        assert.is_true(fanout:admit(record(1)).ok)
    end)

    for _, mode in ipairs({ "malformed", "false_empty", "wrong_prefix", "overrun" }) do
        --- Inconsistent queue outcomes must never become an empty barrier or a delivery lease.
        --- @return nil
        it("fences an unsafe limited peek outcome: " .. mode, function()
            local owner = {}
            claim("first", owner)
            local original = record(0)
            assert.is_true(fanout:admit(original).ok)
            local incorrect
            if mode == "overrun" then
                local later = record(1)
                assert.is_true(fanout:admit(later).ok)
                incorrect = Batch:new({ original, later })
            else
                incorrect = Batch:new({ record(0) })
            end
            --- Returns one injected malformed or contradictory bounded-peek outcome.
            --- @param _route SyncLogRouteQueue Selected route, ignored.
            --- @param _watermark integer? Requested boundary, ignored.
            --- @return SyncResult? result Contradictory fixture result.
            RouteQueue.peekBatchThrough = function(_route, _watermark)
                if mode == "malformed" then return nil end
                if mode == "false_empty" then return Result.failure("log_route_empty") end
                return Result.success(incorrect)
            end
            assert.equals("log_fanout_unknown", fanout:peekBatchThrough("first", 0, owner).error)
            RouteQueue.peekBatchThrough = peekThrough
            assert.equals("log_fanout_peek_failed", fanout:status().fault)
            assert.equals("log_fanout_unknown", fanout:captureRouteWatermarks(owner).error)
            assert.is_true(fanout:status().routes[1].consumerClaimed)
            assert.equals(mode == "overrun" and 2 or 1, fanout:status().routes[1].records)
        end)
    end

    --- A failure after installing a lease must keep the original owner and immutable prefix.
    --- @return nil
    it("retains a bounded lease if its success envelope cannot be published", function()
        local owner, calls = {}, 0
        claim("first", owner)
        admit(0)
        --- Interrupts only the fanout's second batch-result allocation, after lease installation.
        --- @param value any Candidate success payload.
        --- @return SyncResult result Normal success envelope except at the injected boundary.
        Result.success = function(value)
            if Class.isInstance(value, Batch) then
                calls = calls + 1
                if calls == 2 then error("injected_lease_publication") end
            end
            return success(value)
        end
        assert.equals("log_fanout_unknown", fanout:peekBatchThrough("first", 0, owner).error)
        Result.success = success
        assert.equals(2, calls)
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        assert.equals(0, fanout._routes[1].lease.firstSequence)
        assert.equals(1, fanout:status().routes[1].records)
    end)

    --- Interrupted validation must keep a previously issued lease and its delivery responsibility.
    --- @return nil
    it("retains an existing lease when bounded-prefix validation is interrupted", function()
        local owner = {}
        claim("first", owner)
        admit(0)
        local lease = assert(fanout:peekBatch("first", owner).value)
        --- Interrupts prefix inspection before any queue mutation.
        --- @return nil
        Ring.peekAt = function() error("injected_prefix_inspection") end
        assert.equals("log_fanout_unknown", fanout:peekBatchThrough("first", 0, owner).error)
        Ring.peekAt = peekAt
        assert.equals("log_route_consumer_pending", fanout:detachRoute("first", owner).error)
        assert.equals(lease, fanout._routes[1].lease)
        assert.equals(1, fanout:status().routes[1].records)
    end)

    --- Active capture stays open and can admit new records around a fixed claimed watermark.
    --- @return nil
    it("does not fence an attached active capture while taking and leasing a watermark", function()
        local owner = {}
        claim("first", owner)
        clock = Clock.new(TestClock)
        capture = Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = fanout })
        logger = capture:getLogger("Server")
        local site = logger:site({ name = "server.watermark", level = "info", message = "Observed", fields = {} })
        assert.is_true(site:emit({}).ok)
        local mark = fanout:captureRouteWatermarks(owner).value.routes[1].watermark
        assert.is_true(site:emit({}).ok)
        local batch = fanout:peekBatchThrough("first", mark, owner).value
        assert.equals(1, batch:getCount())
        assert.equals(mark, batch.lastSequence)
        assert.is_true(fanout:releaseBatch("first", batch, owner).ok)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals("open", capture:status().state)
        assert.is_true(site:emit({}).ok)
    end)
end)
