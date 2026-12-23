--- Exercises exclusive capture lifecycle ownership without claiming producer loggers.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Limits = require("statesync.core.Limits")
local Capture = require("statesync.telemetry.logging.LogCapture")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local RouteQueue = require("statesync.telemetry.logging.LogRouteQueue")

--- @class SyncCaptureLifecycleTestClock:SyncClock
--- @field target SyncLogCapture? Optional capture for recursive lifecycle attempts.
--- @field identity table? Exact claimed test identity.
--- @field inner table? Recorded recursive lifecycle results.
--- @field invalid boolean? Whether the source emits an invalid negative time.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncCaptureLifecycleTestClock", Clock)

--- Samples a deterministic time while optionally trying recursive lifecycle calls.
--- @return number seconds Controlled source-domain observation.
function TestClock:now()
    if self.target then
        local target, identity = self.target, self.identity
        self.inner = {
            claim = target:claimLifecycle(identity), release = target:releaseLifecycle(identity),
            close = target:close(identity), dispose = target:dispose(identity),
        }
    end
    return self.invalid and -1 or 0
end

--- Registers capture lifecycle ownership tests with a real routed producer.
--- @return nil
describe("LogCapture lifecycle lease", function()
    local budget, clock, fanout, capture, loggers, identity, detach, peek

    --- Creates borrowed source owners and one routed capture.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 8192, bytes = 2097152 }) })
        clock = Clock.new(TestClock)
        fanout = Fanout:new({ budget = budget, streamId = "s1", routes = {
            { name = "route", maximumRecords = 8, maximumBytes = 8192 },
        } })
        capture = Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = fanout })
        loggers, identity, detach, peek = {}, nil, Fanout._detach, RouteQueue.peekBatch
    end)

    --- Retires caller-owned logger ports and all separately owned fixture resources.
    --- @return nil
    after_each(function()
        Fanout._detach = detach
        RouteQueue.peekBatch = peek
        clock.target, clock.identity = nil, nil
        for _, logger in ipairs(loggers) do logger:dispose() end
        assert.is_true(capture:dispose(identity).ok)
        local route = fanout:status().routes[1]
        while route.records > 0 do
            local batch = assert(fanout:peekBatch("route").value)
            assert.is_true(fanout:releaseBatch("route", batch).ok)
            route.records = route.records - batch:getCount()
        end
        assert.is_true(fanout:abandonRoutePeeks("route").ok)
        assert.is_true(fanout:dispose().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Protects lifecycle entry points without sharing the opaque identity.
    --- @return nil
    it("blocks competing close and disposal while claimed", function()
        identity = {}
        assert.equals("invalid_log_capture_lifecycle", capture:claimLifecycle(false).error)
        assert.is_true(capture:claimLifecycle(identity).ok)
        assert.is_true(capture:claimLifecycle(identity).ok)
        assert.is_true(capture:status().lifecycleClaimed)
        assert.equals("log_capture_lifecycle_owned", capture:claimLifecycle({}).error)
        assert.equals("log_capture_lifecycle_owned", capture:close().error)
        assert.equals("log_capture_lifecycle_owned", capture:dispose().error)
        assert.equals("log_capture_lifecycle_owned", capture:close({}).error)
        assert.equals("log_capture_lifecycle_owned", capture:releaseLifecycle({}).error)
        assert.equals("open", capture:status().state)
        assert.is_true(capture:releaseLifecycle(identity).ok)
        assert.equals("log_capture_lifecycle_owned", capture:close(identity).error)
        identity = nil
        assert.is_true(capture:close().ok)
    end)

    --- Uses exact identity rather than a caller-controlled table equality metamethod.
    --- @return nil
    it("does not accept an equal but distinct lifecycle identity", function()
        local meta = {}
        --- Claims distinct fixture identities are equal.
        --- @param _left table First identity.
        --- @param _right table Second identity.
        --- @return boolean same Always true for this fixture.
        meta.__eq = function(_left, _right) return true end
        identity = setmetatable({}, meta)
        local other = setmetatable({}, meta)
        assert.is_true(identity == other)
        assert.is_true(capture:claimLifecycle(identity).ok)
        assert.equals("log_capture_lifecycle_owned", capture:releaseLifecycle(other).error)
        assert.equals("log_capture_lifecycle_owned", capture:dispose(other).error)
    end)

    --- Existing and new component ports remain independent of the lifecycle claim.
    --- @return nil
    it("leaves independently owned producer loggers usable", function()
        local first = capture:getLogger("First")
        loggers[#loggers + 1] = first
        identity = {}
        assert.is_true(capture:claimLifecycle(identity).ok)
        local second = capture:getLogger("Second")
        loggers[#loggers + 1] = second
        local site = second:site({ name = "capture.event", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } } })
        assert.is_true(site:emit({ value = "example" }).ok)
        assert.equals(1, fanout:status().routes[1].records)
        assert.equals("log_capture_handles", capture:dispose(identity).error)
        assert.is_true(capture:releaseLifecycle(identity).ok)
        identity = nil
        assert.is_true(site:emit({ value = "after_release" }).ok)
    end)

    --- Prevents a clock source from handing off lifecycle during active record capture.
    --- @return nil
    it("refuses recursive lifecycle mutations while capturing a record", function()
        local logger = capture:getLogger("Component")
        loggers[#loggers + 1] = logger
        local site = logger:site({ name = "capture.event", level = "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 16 } } })
        identity = {}
        assert.is_true(capture:claimLifecycle(identity).ok)
        clock.target, clock.identity = capture, identity
        assert.is_true(site:emit({ value = "sample" }).ok)
        clock.target = nil
        assert.is_not_nil(clock.inner)
        for _, result in pairs(clock.inner) do assert.equals("log_capture_in_use", result.error) end
        assert.is_true(capture:status().lifecycleClaimed)
    end)

    --- Does not hand over lifecycle control while the attached fanout is executing.
    --- @return nil
    it("blocks lifecycle handoff while the attached fanout is guarded", function()
        local logger = capture:getLogger("Component")
        loggers[#loggers + 1] = logger
        local site = logger:site({ name = "capture.event", level = "info", message = "Observed", fields = {} })
        assert.is_true(site:emit().ok)
        identity = {}
        assert.is_true(capture:claimLifecycle(identity).ok)
        local claim, release
        --- Attempts reentrant lifecycle operations inside real fanout peeking.
        --- @param queue SyncLogRouteQueue Fixture queue.
        --- @return SyncResult result Real queue peek.
        RouteQueue.peekBatch = function(queue)
            claim = capture:claimLifecycle(identity)
            release = capture:releaseLifecycle(identity)
            return peek(queue)
        end
        local result = fanout:peekBatch("route")
        RouteQueue.peekBatch = peek
        assert.is_true(result.ok)
        assert.equals("log_capture_in_use", claim.error)
        assert.equals("log_capture_in_use", release.error)
        assert.is_true(capture:status().lifecycleClaimed)
    end)

    --- Does not grant lifecycle ownership over a known faulted capture generation.
    --- @return nil
    it("refuses a new lifecycle claim after a capture clock fault", function()
        local logger = capture:getLogger("Component")
        loggers[#loggers + 1] = logger
        local site = logger:site({ name = "capture.event", level = "info", message = "Observed", fields = {} })
        clock.invalid = true
        assert.is_false(site:emit().ok)
        assert.equals("log_capture_unknown", capture:claimLifecycle({}).error)
    end)

    --- Retains the exact lifecycle owner after a partial cleanup failure.
    --- @return nil
    it("retains lifecycle ownership across failed fanout detachment", function()
        identity = {}
        assert.is_true(capture:claimLifecycle(identity).ok)
        --- Interrupts detachment after the capture's earlier owned resources retire.
        --- @param _fanout SyncLogFanout Fixture route owner.
        --- @param _capture SyncLogCapture Exact producer binding.
        --- @return nil
        Fanout._detach = function(_fanout, _capture) error("injected_detach") end
        local result = capture:dispose(identity)
        Fanout._detach = detach
        assert.equals("log_capture_disposal_failed", result.error)
        assert.is_true(capture:status().retiring)
        assert.is_true(capture:status().lifecycleClaimed)
        assert.is_true(fanout:status().captureAttached)
        assert.equals("log_capture_pending", capture:releaseLifecycle(identity).error)
        assert.equals("log_capture_lifecycle_owned", capture:dispose({}).error)
        assert.equals("logging_closed", capture:claimLifecycle({}).error)
        assert.is_true(capture:dispose(identity).ok)
        assert.is_false(capture:status().lifecycleClaimed)
        assert.is_false(fanout:status().captureAttached)
    end)

    --- Leaves an unclaimed failed disposal retryable through the legacy API.
    --- @return nil
    it("preserves unclaimed cleanup retries after partial disposal", function()
        --- Interrupts the final fanout detachment.
        --- @param _fanout SyncLogFanout Fixture route owner.
        --- @param _capture SyncLogCapture Exact producer binding.
        --- @return nil
        Fanout._detach = function(_fanout, _capture) error("injected_detach") end
        local result = capture:dispose()
        Fanout._detach = detach
        assert.equals("log_capture_disposal_failed", result.error)
        assert.equals("logging_closed", capture:claimLifecycle({}).error)
        assert.is_true(capture:dispose().ok)
    end)
end)
