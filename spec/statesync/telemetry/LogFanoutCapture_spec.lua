--- Exercises immediate scoped logging fan-out, admission evidence and exclusive lifecycle ownership.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local NoopLogger = require("statesync.core.NoopLogger")
local Result = require("statesync.core.Result")
local Ring = require("statesync.core.RingBuffer")
local TokenBucket = require("statesync.core.TokenBucket")
local Capture = require("statesync.telemetry.logging.LogCapture")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Records = require("spec.support.LogRecords")

--- @class SyncFanoutCaptureClock:SyncClock
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncFanoutCaptureClock", Clock)

--- Returns a fixed deterministic monotonic observation.
--- @param _self SyncFanoutCaptureClock Fixture receiver, ignored.
--- @return number seconds Controlled source-domain time.
function TestClock.now(_self)
    return 0
end

--- @class SyncFanoutCaptureFault:SyncNoopLogger
--- @diagnostic disable-next-line: assign-type-mismatch
local Fault = Class.define("SyncFanoutCaptureFault", NoopLogger)

--- Refuses capture diagnostics after the fanout producer has been attached.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncLogger logger Dedicated fixture child.
function Fault:child(component, context)
    if component == "LogCapture" then error("injected_capture_initialization") end
    return setmetatable(NoopLogger.child(self, component, context), Fault)
end

--- Registers direct active-capture and fanout integration cases.
--- @return nil
describe("LogCapture fanout", function()
    local budget, clock, fanouts, captures, loggers, parent, push, pop, release, consume, memory, completions, handles

    --- Creates and tracks an independent bounded fanout owner.
    --- @param options table? Constructor overrides; defaults to two four-record routes.
    --- @return SyncLogFanout fanout Tracked owner.
    local function fanout(options)
        options = options or {}
        options.budget, options.streamId = budget, "s1"
        if options.routes == nil then
            options.routes = {
                { name = "first", maximumRecords = 4, maximumBytes = 8192 },
                { name = "second", maximumRecords = 4, maximumBytes = 8192 },
            }
        end
        local owner = Fanout:new(options)
        fanouts[#fanouts + 1] = owner
        return owner
    end

    --- Creates one bound active capture and independently owned scoped logger.
    --- @param routes SyncLogFanout Borrowed route owner.
    --- @return SyncLogCapture capture Fixture-owned capture.
    --- @return SyncCaptureLogger logger Fixture-owned producer handle.
    local function producer(routes)
        local capture = Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = routes })
        captures[#captures + 1] = capture
        local logger = capture:getLogger("Server")
        loggers[#loggers + 1] = logger
        return capture, logger
    end

    --- Creates one static scalar diagnostic declaration.
    --- @param name string? Site name; defaults to example.
    --- @param level string? Severity; defaults to info.
    --- @return table descriptor Independent declaration.
    local function descriptor(name, level)
        return {
            name = name or "server.example", level = level or "info", message = "Observed",
            fields = { value = { type = "string", maxBytes = 1024 } },
        }
    end

    --- Supplies finite independent capture, fanout, record and logger capacity.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 20000, bytes = 4000000, handles = 8, observers = 8 }) })
        clock, fanouts, captures, loggers, parent = Clock.new(TestClock), {}, {}, {}, nil
        memory, completions, handles = nil, nil, {}
        push, pop, release, consume = Ring.push, Ring.pop, Budget._release, TokenBucket.tryConsume
    end)

    --- Reclaims fixture handles and routes after assuring no fixture peek remains in use.
    --- @return nil
    after_each(function()
        Ring.push, Ring.pop, Budget._release, TokenBucket.tryConsume = push, pop, release, consume
        if memory then
            for _ = 1, 3 do
                if memory:status().state == "running" then
                    local stopped = memory:stop()
                    assert.is_true(stopped.ok)
                    handles[#handles + 1] = stopped.value
                end
                assert.is_true(memory:update().ok)
            end
            for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
            assert.is_true(memory:dispose().ok)
        end
        if completions then assert.is_true(completions:dispose().ok) end
        for _, logger in ipairs(loggers) do logger:dispose() end
        for _, capture in ipairs(captures) do assert.is_true(capture:dispose().ok) end
        for _, owner in ipairs(fanouts) do
            for _, route in ipairs(owner:status().routes) do
                while route.records > 0 do
                    local batch = owner:peekBatch(route.name).value
                    assert.is_true(owner:releaseBatch(route.name, batch).ok)
                    route.records = route.records - batch:getCount()
                end
                if route.state ~= "disposed" then assert.is_true(owner:abandonRoutePeeks(route.name).ok) end
            end
            assert.is_true(owner:dispose().ok)
        end
        if parent then parent:dispose() end
        clock:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- A site immediately returns per-route local admission evidence using captured scalars.
    --- @return nil
    it("fans out active scoped records immediately without claiming output", function()
        local routes = fanout()
        local capture, logger = producer(routes)
        local site = logger:site(descriptor())
        local values = { value = "original" }
        local result = site:emit(values)
        values.value = "changed"
        assert.is_true(result.ok)
        assert.equals("accepted", result.value.outcome)
        assert.equals(2, result.value.accepted)
        assert.equals(2, capture:status().records)
        assert.equals("original", routes:peekBatch("first").value:getRecord(1).fields.value)
        assert.equals("original", routes:peekBatch("second").value:getRecord(1).fields.value)
        assert.equals("log_capture_routed", capture:peekBatch().error)
        assert.equals("log_fanout_owned", routes:admit(Records.make()).error)
        assert.equals("log_fanout_owned", routes:close().error)
        assert.equals("log_fanout_owned", routes:dispose().error)
    end)

    --- A full route cannot prevent the producer from admitting to an independent route.
    --- @return nil
    it("returns partial evidence while preserving independent pending prefixes", function()
        local routes = fanout()
        local capture, logger = producer(routes)
        local site = logger:site(descriptor())
        for _ = 1, 3 do assert.is_true(site:emit({ value = "x" }).ok) end
        assert.is_true(routes:releaseBatch("second", routes:peekBatch("second").value).ok)
        local result = site:emit({ value = "x" })
        assert.is_true(result.ok)
        assert.equals("partial", result.value.outcome)
        assert.equals("log_route_full", result.value.routes[1].reason)
        assert.equals("accepted", result.value.routes[2].outcome)
        assert.equals(4, capture:status().nextSequence)
        assert.equals(4, capture:status().records)
    end)

    --- A real memory adapter receives one selected route only after asynchronous owner updates.
    --- @return nil
    it("hands one active route to the actual asynchronous memory adapter", function()
        local routes = fanout()
        local _, logger = producer(routes)
        completions = Completions:new({ budget = budget, maximumHandles = 4, maximumObservers = 4 })
        memory = Memory:new({
            budget = budget, clock = clock, completions = completions, streamId = "s1",
            maximumRecords = 4, maximumBytes = 4096,
        })
        local start = memory:start().value
        handles[#handles + 1] = start
        assert.is_true(memory:update().ok)
        assert.is_true(start:result().ok)
        assert.is_true(logger:site(descriptor()):emit({ value = "x" }).ok)
        local batch = routes:peekBatch("first").value
        local write = memory:writeBatch(batch).value
        handles[#handles + 1] = write
        assert.is_nil(write:result())
        assert.equals(2, routes:status().records)
        assert.is_true(memory:update().ok)
        assert.is_true(write:result().ok)
        assert.equals(1, memory:status().history.records)
        assert.is_true(routes:releaseBatch("first", batch).ok)
        assert.equals(1, routes:status().records)
    end)

    --- Global count reserve is shared by all route deliveries, with error admission preserved.
    --- @return nil
    it("applies global count reserve to actual scoped emissions", function()
        local routes = fanout({ maximumRecords = 4 })
        local capture, logger = producer(routes)
        local normal, urgent = logger:site(descriptor()), logger:site(descriptor("server.urgent", "error"))
        assert.equals("accepted", normal:emit({ value = "x" }).value.outcome)
        assert.equals("partial", normal:emit({ value = "x" }).value.outcome)
        assert.equals("log_capture_full", normal:emit({ value = "x" }).error)
        assert.equals("partial", urgent:emit({ value = "x" }).value.outcome)
        assert.equals("log_capture_full", urgent:emit({ value = "x" }).error)
        assert.equals(3, capture:status().nextSequence)
        assert.equals(4, routes:status().records)
    end)

    --- Rejected destination-size admission consumes neither the shared rate nor sequence.
    --- @return nil
    it("does not consume sequence or rate on known all-route capacity rejection", function()
        local routes = fanout({ routes = {
            { name = "first", maximumRecords = 32, maximumBytes = 8192, maximumRecordBytes = 200 },
            { name = "second", maximumRecords = 32, maximumBytes = 8192, maximumRecordBytes = 200 },
        } })
        local capture, logger = producer(routes)
        local site = logger:site(descriptor())
        for _ = 1, 20 do assert.equals("log_fanout_unavailable", site:emit({ value = string.rep("x", 256) }).error) end
        assert.equals(0, capture:status().nextSequence)
        for _ = 1, 20 do assert.is_true(site:emit({ value = "x" }).ok) end
        assert.equals("rate_limited", site:emit({ value = "x" }).error)
        assert.equals(20, capture:status().nextSequence)
    end)

    --- Exclusive binding requires identical stream and budget, and survives rejected competitors.
    --- @return nil
    it("enforces exclusive same-scope producer ownership", function()
        local routes = fanout()
        local capture = producer(routes)
        assert.has_error(function() Capture:new({ budget = budget, clock = clock, streamId = "s1", fanout = routes }) end)
        assert.has_error(function() Capture:new({ budget = budget, clock = clock, streamId = "other", fanout = routes }) end)
        assert.is_true(routes:status().captureAttached)
        assert.equals("open", capture:status().state)
    end)

    --- A newly attached producer continues after any earlier manual admissions.
    --- @return nil
    it("continues the existing route generation without reusing admitted sequence identities", function()
        local routes = fanout()
        assert.is_true(routes:admit(Records.make({}, {}, nil, { sequence = 7 })).ok)
        local capture, logger = producer(routes)
        assert.equals(8, capture:status().nextSequence)
        assert.is_true(logger:site(descriptor()):emit({ value = "x" }).ok)
        assert.equals(8, routes:status().lastSequence)
    end)

    --- Retiring a producer never silently drops records held by its independently owned fanout.
    --- @return nil
    it("detaches a retired producer while preserving pending routes and sequence history", function()
        local routes = fanout()
        local capture, logger = producer(routes)
        assert.is_true(logger:site(descriptor()):emit({ value = "x" }).ok)
        logger:dispose()
        assert.is_true(capture:dispose().ok)
        assert.is_false(routes:status().captureAttached)
        assert.equals(2, routes:status().records)
        assert.is_true(routes:admit(Records.make({}, {}, nil, { sequence = 1 })).ok)
        assert.equals(4, routes:status().records)
    end)

    --- Unknown partial effects fence both admission owners and retain route evidence for inspection.
    --- @return nil
    it("fences capture and fanout after an uncertain route admission", function()
        local routes = fanout()
        local capture, logger = producer(routes)
        local site = logger:site(descriptor())
        Ring.push = function(queue, value, bytes)
            assert.is_true(push(queue, value, bytes).ok)
            error("injected_after_route_mutation")
        end
        local result = site:emit({ value = "x" })
        Ring.push = push
        assert.equals("log_fanout_unknown", result.error)
        assert.equals(1, result.value.unknown)
        assert.equals(1, result.value.unattempted)
        assert.equals("log_capture_fanout_unknown", capture:status().fault)
        assert.equals("logging_closed", site:emit({ value = "x" }).error)
        assert.equals(1, routes:status().records)
    end)

    --- A route release fault must also fence producer registration and appear in producer status.
    --- @return nil
    it("surfaces an uncertain external route release to its bound producer", function()
        local routes = fanout()
        local capture, logger = producer(routes)
        local site = logger:site(descriptor())
        assert.is_true(site:emit({ value = "x" }).ok)
        assert.is_true(site:emit({ value = "y" }).ok)
        local batch = routes:peekBatch("first").value
        --- Removes one retained record before injecting an uncertain interruption.
        --- @param queue SyncRingBuffer Fixture queue.
        --- @return nil
        local function interruptedPop(queue)
            pop(queue)
            error("injected_after_route_removal")
        end
        Ring.pop = interruptedPop
        assert.equals("log_fanout_unknown", routes:releaseBatch("first", batch).error)
        Ring.pop = pop
        assert.equals("closing", capture:status().state)
        assert.equals("log_fanout_release_failed", capture:status().fault)
        assert.equals("logging_closed", site:emit({ value = "z" }).error)
        assert.has_error(function() capture:getLogger("Other") end, "logging_closed")
        assert.has_error(function() logger:site(descriptor("server.other")) end, "logging_closed")
    end)

    --- A late rate-commit failure cannot relabel already admitted route records as rejected.
    --- @return nil
    it("reports uncertain capture with route evidence if rate commit unexpectedly fails", function()
        local routes = fanout()
        local capture, logger = producer(routes)
        local site = logger:site(descriptor())
        --- Refuses the commit after route admission has already succeeded.
        --- @param _bucket SyncTokenBucket Fixture bucket, ignored.
        --- @param _cost integer Requested units, ignored.
        --- @return boolean consumed Always false.
        --- @return string reason Injected safe refusal.
        local function refuseCommit(_bucket, _cost)
            return false, "rate_limited"
        end
        TokenBucket.tryConsume = refuseCommit
        local result = site:emit({ value = "x" })
        TokenBucket.tryConsume = consume
        assert.equals("log_capture_unknown", result.error)
        assert.equals(2, result.value.accepted)
        assert.equals("log_capture_rate_commit_failed", capture:status().fault)
        assert.equals(2, routes:status().records)
        assert.equals("logging_closed", site:emit({ value = "x" }).error)
    end)

    --- A failed capture reservation release keeps the producer attached until cleanup succeeds.
    --- @return nil
    it("retains exclusive binding and budget on capture cleanup failure", function()
        local routes = fanout()
        local capture, logger = producer(routes)
        logger:dispose()
        local id = capture._capacity._id
        Budget._release = function(target, candidate)
            if target == budget and candidate == id then return Result.failure("invalid_reservation") end
            return release(target, candidate)
        end
        assert.equals("log_capture_disposal_failed", capture:dispose().error)
        assert.is_true(routes:status().captureAttached)
        assert.equals("log_fanout_owned", routes:dispose().error)
        Budget._release = release
        assert.is_true(capture:dispose().ok)
        assert.is_false(routes:status().captureAttached)
    end)

    --- A rejected handle reservation release cannot silently orphan scoped logging capacity.
    --- @return nil
    it("retains a logger handle when its accounting release is refused", function()
        local routes = fanout()
        local capture, logger = producer(routes)
        local id = logger._capacity._id
        Budget._release = function(target, candidate)
            if target == budget and candidate == id then return Result.failure("invalid_reservation") end
            return release(target, candidate)
        end
        assert.has_error(function() logger:dispose() end, "log_handle_disposal_failed")
        assert.equals(1, capture:status().handles)
        Budget._release = release
        logger:dispose()
        assert.equals(0, capture:status().handles)
    end)

    --- Failed producer construction retains its fanout binding until explicit rollback succeeds.
    --- @return nil
    it("hands back a fenced producer if constructor accounting rollback fails", function()
        local routes = fanout()
        parent = setmetatable(NoopLogger:new({ component = "Failure" }), Fault)
        Budget._release = function(target, id)
            local amounts = target._leases[id]
            if target == budget and amounts and amounts.items == 257 then return Result.failure("invalid_reservation") end
            return release(target, id)
        end
        local ok, capture = pcall(Capture.new, Capture, {
            budget = budget, clock = clock, streamId = "s1", fanout = routes, logger = parent,
        })
        assert.is_false(ok)
        assert.is_true(Class.isInstance(capture, Capture))
        captures[#captures + 1] = capture
        assert.is_true(routes:status().captureAttached)
        Budget._release = release
        assert.is_true(capture:dispose().ok)
        assert.is_false(routes:status().captureAttached)
    end)
end)
