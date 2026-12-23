--- Exercises exact-consumer fanout admission fencing with a live attached capture.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Limits = require("statesync.core.Limits")
local Ring = require("statesync.core.RingBuffer")
local TokenBucket = require("statesync.core.TokenBucket")
local Capture = require("statesync.telemetry.logging.LogCapture")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local RouteQueue = require("statesync.telemetry.logging.LogRouteQueue")
local Records = require("spec.support.LogRecords")

--- @class SyncFanoutFenceTestClock:SyncClock
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncFanoutFenceTestClock", Clock)

--- Returns a stable source observation.
--- @param _self SyncFanoutFenceTestClock Receiver, ignored.
--- @return number seconds Controlled source-domain time.
function TestClock.now(_self)
    return 0
end

--- Registers focused attached-producer admission-fence cases.
--- @return nil
describe("LogFanout consumer admission fence", function()
    local budget, clock, routes, capture, logger, site, claims, push, consume, queueStatus, clockNow

    --- Creates an active producer over two independently retained routes.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 20000, bytes = 4000000 }) })
        clock = Clock.new(TestClock)
        routes = Fanout:new({
            budget = budget, streamId = "s1",
            routes = {
                { name = "first", maximumRecords = 8, maximumBytes = 8192 },
                { name = "second", maximumRecords = 8, maximumBytes = 8192 },
            },
        })
        capture = Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = routes })
        logger = capture:getLogger("Server")
        site = logger:site({
            name = "server.fence", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } },
        })
        claims, push, consume = {}, Ring.push, TokenBucket.tryConsume
        queueStatus, clockNow = RouteQueue.status, TestClock.now
    end)

    --- Restores hooks and explicitly retires fixture-owned leases and producer resources.
    --- @return nil
    after_each(function()
        Ring.push, TokenBucket.tryConsume = push, consume
        RouteQueue.status, TestClock.now = queueStatus, clockNow
        for index, route in ipairs(routes:status().routes) do
            local owner = claims[route.name]
            if owner then
                local lease = routes._routes[index].lease
                if lease then assert.is_true(routes:releaseBatch(route.name, lease, owner).ok) end
                assert.is_true(routes:detachRoute(route.name, owner).ok)
            end
        end
        logger:dispose()
        assert.is_true(capture:dispose().ok)
        for _, route in ipairs(routes:status().routes) do
            while route.records > 0 do
                local batch = assert(routes:peekBatch(route.name).value)
                assert.is_true(routes:releaseBatch(route.name, batch).ok)
                route.records = route.records - batch:getCount()
            end
            assert.is_true(routes:abandonRoutePeeks(route.name).ok)
        end
        assert.is_true(routes:dispose().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Retains one named exclusive route claim for fixture cleanup.
    --- @param name string Fixed route identifier.
    --- @param owner table Exact consumer identity.
    --- @return nil
    local function claim(name, owner)
        assert.is_true(routes:claimRoute(name, owner).ok)
        claims[name] = owner
    end

    --- A fence preserves accepted records and remains closed after capture detachment.
    --- @return nil
    it("fences an attached producer without dropping records or reopening on detach", function()
        local owner = {}
        claim("first", owner)
        claim("second", owner)
        assert.is_true(site:emit({ value = "before" }).ok)
        local existing = routes:peekBatch("first", owner).value
        local items, bytes = budget:getUsage("items"), budget:getUsage("bytes")
        assert.is_true(routes:fenceAdmission(owner).ok)
        assert.is_true(routes:fenceAdmission(owner).ok)
        assert.equals("closing", routes:status().state)
        assert.equals("closing", capture:status().state)
        assert.is_true(routes:status().captureAttached)
        assert.equals("logging_closed", site:emit({ value = "after" }).error)
        assert.has_error(function() capture:getLogger("Later") end, "logging_closed")
        assert.equals("log_fanout_owned", routes:close().error)
        local marks = routes:captureRouteWatermarks(owner).value
        assert.equals(0, marks.routes[1].watermark)
        assert.equals(0, marks.routes[2].watermark)
        for index, name in ipairs({ "first", "second" }) do
            local batch = assert(routes:peekBatchThrough(name, marks.routes[index].watermark, owner).value)
            assert.equals(0, batch.firstSequence)
            if name == "first" then assert.is_true(rawequal(existing, batch)) end
            assert.is_true(routes:releaseBatch(name, batch, owner).ok)
            assert.is_true(routes:detachRoute(name, owner).ok)
            claims[name] = nil
        end
        assert.equals(items, budget:getUsage("items"))
        assert.equals(bytes, budget:getUsage("bytes"))
        assert.equals("log_route_consumer_owned", routes:fenceAdmission(owner).error)
        logger:dispose()
        assert.is_true(capture:dispose().ok)
        assert.is_false(routes:status().captureAttached)
        assert.equals("log_fanout_closed", routes:admit(Records.make({}, {}, nil, {
            streamId = "s1", sequence = 1,
        })).error)
        assert.has_error(function()
            Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = routes })
        end)
    end)

    --- No partial owner or equal-valued impostor can fence another consumer's route.
    --- @return nil
    it("refuses partial and nonidentical ownership without affecting capture", function()
        local same = { __eq = function() return true end }
        local owner, other = setmetatable({}, same), setmetatable({}, same)
        claim("first", owner)
        assert.equals("log_route_consumer_owned", routes:fenceAdmission(owner).error)
        claim("second", other)
        assert.equals("log_route_consumer_owned", routes:fenceAdmission(owner).error)
        assert.equals("log_route_consumer_owned", routes:fenceAdmission(other).error)
        assert.equals("invalid_log_consumer", routes:fenceAdmission(nil).error)
        assert.equals("open", routes:status().state)
        assert.equals("open", capture:status().state)
        assert.is_true(site:emit({ value = "active" }).ok)
        assert.equals(2, routes:status().records)
    end)

    --- A route mutation in progress must finish before the fence can establish its boundary.
    --- @return nil
    it("rejects reentrant fencing during active route admission and permits retry", function()
        local owner, nested = {}, nil
        claim("first", owner)
        claim("second", owner)
        --- Attempts the fence from inside a guarded route append.
        --- @param queue SyncRingBuffer Actual route queue.
        --- @param value any Captured route record.
        --- @param bytes integer Accounted bytes.
        --- @return SyncResult result Actual route append outcome.
        Ring.push = function(queue, value, bytes)
            if not nested then nested = routes:fenceAdmission(owner) end
            return push(queue, value, bytes)
        end
        assert.is_true(site:emit({ value = "accepted" }).ok)
        Ring.push = push
        assert.equals("log_fanout_in_use", nested.error)
        assert.equals("open", routes:status().state)
        assert.is_true(routes:fenceAdmission(owner).ok)
        assert.equals(0, routes:captureRouteWatermarks(owner).value.routes[1].watermark)
        assert.equals(2, routes:status().records)
    end)

    --- Even after fanout admission, an in-progress capture commit must not be fenced reentrantly.
    --- @return nil
    it("waits for the attached capture's own guarded commit before fencing", function()
        local owner, nested = {}, nil
        claim("first", owner)
        claim("second", owner)
        --- Attempts the fence while the capture is committing rate credit.
        --- @param bucket SyncTokenBucket Capture's shared rate owner.
        --- @param cost integer Requested token count.
        --- @return boolean accepted Whether the original rate commit succeeded.
        --- @return string? reason Optional original refusal.
        TokenBucket.tryConsume = function(bucket, cost)
            nested = routes:fenceAdmission(owner)
            return consume(bucket, cost)
        end
        assert.is_true(site:emit({ value = "accepted" }).ok)
        TokenBucket.tryConsume = consume
        assert.equals("log_fanout_in_use", nested.error)
        assert.equals(1, capture:status().nextSequence)
        assert.equals("open", capture:status().state)
        assert.is_true(routes:fenceAdmission(owner).ok)
    end)

    --- Fencing during an emission's pre-guard availability check still prevents admission.
    --- @return nil
    it("does not admit an emission whose preflight is interrupted by a fence", function()
        local owner, nested = {}, nil
        claim("first", owner)
        claim("second", owner)
        --- Fences once from the producer's passive route availability check.
        --- @param queue SyncLogRouteQueue Queue being inspected.
        --- @return SyncLogRouteQueueStatus status Original passive status.
        RouteQueue.status = function(queue)
            if not nested then nested = routes:fenceAdmission(owner) end
            return queueStatus(queue)
        end
        local result = site:emit({ value = "not accepted" })
        RouteQueue.status = queueStatus
        assert.is_true(nested.ok)
        assert.equals("log_fanout_closed", result.error)
        assert.equals(0, routes:status().records)
        assert.equals(0, capture:status().nextSequence)
    end)

    --- A prior uncertain route mutation is not converted into a successful clean fence.
    --- @return nil
    it("reports an existing uncertain fanout fault rather than false fence success", function()
        local owner = {}
        claim("first", owner)
        claim("second", owner)
        --- Interrupts the actual route append after its mutation.
        --- @param queue SyncRingBuffer Actual route storage.
        --- @param value any Candidate immutable record.
        --- @param bytes integer Accounted bytes.
        --- @return nil
        Ring.push = function(queue, value, bytes)
            assert.is_true(push(queue, value, bytes).ok)
            error("injected_uncertain_admission")
        end
        assert.equals("log_fanout_unknown", site:emit({ value = "uncertain" }).error)
        Ring.push = push
        assert.equals("log_fanout_unknown", routes:fenceAdmission(owner).error)
        assert.equals("log_fanout_admission_unknown", routes:status().fault)
        assert.equals(1, routes:status().records)
    end)

    --- A capture-only post-admission fault remains visible even if the fanout itself is healthy.
    --- @return nil
    it("refuses a capture's uncertain post-admission commit failure", function()
        local owner = {}
        claim("first", owner)
        claim("second", owner)
        --- Refuses a token commit after route admission.
        --- @param _bucket SyncTokenBucket Existing capture bucket, ignored.
        --- @param _cost integer Requested tokens, ignored.
        --- @return boolean accepted Always false for the injected failure.
        --- @return string reason Safe fixture refusal.
        TokenBucket.tryConsume = function(_bucket, _cost)
            return false, "injected_rate_commit"
        end
        assert.equals("log_capture_unknown", site:emit({ value = "uncertain" }).error)
        TokenBucket.tryConsume = consume
        assert.equals("log_capture_rate_commit_failed", capture:status().fault)
        assert.is_nil(routes:status().fault)
        assert.equals(2, routes:status().records)
        assert.equals("log_fanout_unknown", routes:fenceAdmission(owner).error)
        assert.equals("open", routes:status().state)
    end)

    --- A latched producer clock fault must remain visible instead of reporting a clean fence.
    --- @return nil
    it("refuses an attached capture with a latched clock fault", function()
        local owner = {}
        claim("first", owner)
        claim("second", owner)
        --- Returns an invalid fixture time to trip the guarded producer clock.
        --- @return number seconds Invalid negative observation.
        TestClock.now = function() return -1 end
        assert.is_false(site:emit({ value = "not accepted" }).ok)
        TestClock.now = clockNow
        assert.equals("invalid_clock_value", capture:status().fault)
        assert.equals("log_fanout_unknown", routes:fenceAdmission(owner).error)
        assert.equals("open", routes:status().state)
        assert.equals(0, routes:status().records)
    end)
end)
