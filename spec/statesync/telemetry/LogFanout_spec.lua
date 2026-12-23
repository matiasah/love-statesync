--- Exercises bounded independent route admission, global reserves and uncertain effects.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Declaration = require("statesync.core.LogDeclaration")
local NoopLogger = require("statesync.core.NoopLogger")
local Ring = require("statesync.core.RingBuffer")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Records = require("spec.support.LogRecords")

--- @class SyncFanoutFaultLogger:SyncNoopLogger
--- @field private _fail boolean Whether fanout diagnostics reject retirement.
--- @field private _failRoute integer? Route derivation index to fail.
--- @field private _routeCalls integer Route derivations observed by the fixture.
--- @field private _owner SyncLogFanout? Nested cleanup target.
--- @field private _nested SyncResult? Nested cleanup outcome.
--- @diagnostic disable-next-line: assign-type-mismatch
local Fault = Class.define("SyncFanoutFaultLogger", NoopLogger)
Fault._routeCalls = 0

--- Derives independently owned fixture diagnostics or injects a route construction failure.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncFanoutFaultLogger logger Fault-capable child handle.
function Fault:child(component, context)
    if component == "LogRouteQueue" then
        Fault._routeCalls = Fault._routeCalls + 1
        if Fault._routeCalls == Fault._failRoute then error("injected_fanout_route_failure") end
    end
    return setmetatable(NoopLogger.child(self, component, context), Fault)
end

--- Injects nested cleanup and an optional diagnostic-retirement failure.
--- @return nil
function Fault:dispose()
    if self._scope:match("LogFanout$") then
        if Fault._owner then Fault._nested = Fault._owner:dispose() end
        if Fault._fail then error("injected_fanout_cleanup") end
    end
    NoopLogger.dispose(self)
end

--- Builds one immutable record with explicit stream, severity and sequence.
--- @param sequence integer Local generation sequence.
--- @param level string? Severity; defaults to info.
--- @param stream string? Stream; defaults to s1.
--- @return SyncLogRecord record Independent immutable record.
local function record(sequence, level, stream)
    return Records.make({}, {}, nil, {
        streamId = stream or "s1", sequence = sequence,
        declaration = Declaration:new({ name = "game.event", level = level or "info", message = "Observed", fields = {} }),
    })
end

--- Registers focused owner-local fan-out cases.
--- @return nil
describe("LogFanout", function()
    local budget, owners, parent, push, pop

    --- Creates and tracks two small independent named routes.
    --- @param options table? Constructor overrides; defaults to two four-record routes.
    --- @return SyncLogFanout owner Fixture-owned fanout.
    local function create(options)
        options = options or {}
        options.budget, options.streamId = budget, "s1"
        if options.routes == nil then
            options.routes = {
                { name = "first", maximumRecords = 4, maximumBytes = 8192 },
                { name = "second", maximumRecords = 4, maximumBytes = 8192 },
            }
        end
        local owner = Fanout:new(options)
        owners[#owners + 1] = owner
        return owner
    end

    --- Supplies finite independent route and shared fanout capacity.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 2000, bytes = 100000 }) })
        owners, parent, push, pop = {}, nil, Ring.push, Ring.pop
        Fault._fail, Fault._failRoute, Fault._routeCalls, Fault._owner, Fault._nested = false, nil, 0, nil, nil
    end)

    --- Restores hooks, drains fixture prefixes and assures no fixture peek remains in use.
    --- @return nil
    after_each(function()
        Ring.push, Ring.pop = push, pop
        Fault._fail, Fault._failRoute, Fault._owner = false, nil, nil
        for _, owner in ipairs(owners) do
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
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Full acceptance reports immutable per-route evidence, not downstream delivery.
    --- @return nil
    it("admits a record to every independent route and protects its evidence", function()
        local owner = create()
        local result = owner:admit(record(0))
        assert.is_true(result.ok)
        assert.equals("accepted", result.value.outcome)
        assert.equals(2, result.value.accepted)
        assert.equals(0, result.value.rejected)
        assert.equals("first", result.value.routes[1].route)
        assert.equals("accepted", result.value.routes[2].outcome)
        assert.equals(2, owner:status().records)
        assert.has_error(function() result.value.routes[1].outcome = "changed" end, "log_fanout_evidence_is_immutable")
        assert.has_error(function() result.value.routes[1] = {} end, "log_fanout_evidence_is_immutable")
    end)

    --- A full route does not prevent an independent route from admitting the same record.
    --- @return nil
    it("reports partial acceptance when one route is full", function()
        local owner = create()
        for sequence = 0, 2 do assert.is_true(owner:admit(record(sequence)).ok) end
        assert.is_true(owner:releaseBatch("second", owner:peekBatch("second").value).ok)
        local result = owner:admit(record(3))
        assert.is_true(result.ok)
        assert.equals("partial", result.value.outcome)
        assert.equals(1, result.value.accepted)
        assert.equals(1, result.value.rejected)
        assert.equals("log_route_full", result.value.routes[1].reason)
        assert.equals("accepted", result.value.routes[2].outcome)
        assert.equals(3, owner:status().routes[1].records)
        assert.equals(1, owner:status().routes[2].records)
    end)

    --- Global pending count includes every route delivery, not only unique records.
    --- @return nil
    it("enforces global count and error reserve across independent deliveries", function()
        local owner = create({ maximumRecords = 4 })
        assert.is_true(owner:admit(record(0)).ok)
        local partial = owner:admit(record(1))
        assert.equals("partial", partial.value.outcome)
        assert.equals("log_fanout_full", partial.value.routes[2].reason)
        assert.equals(3, owner:status().records)
        local errorResult = owner:admit(record(2, "error"))
        assert.equals("partial", errorResult.value.outcome)
        assert.equals(4, owner:status().records)
        assert.equals("log_fanout_unavailable", owner:admit(record(3, "error")).error)
    end)

    --- The same global accounting independently bounds logical bytes.
    --- @return nil
    it("enforces global byte capacity and reports the saturated route", function()
        local value = record(0)
        local owner = create({ maximumBytes = value:getScalarBytes() * 2 })
        local result = owner:admit(value)
        assert.equals("partial", result.value.outcome)
        assert.equals("log_fanout_full", result.value.routes[2].reason)
        assert.equals(value:getScalarBytes(), owner:status().bytes)
    end)

    --- A known all-route refusal leaves the sequence reusable after downstream capacity is reclaimed.
    --- @return nil
    it("does not consume sequence on a known all-route rejection", function()
        local owner = create()
        for sequence = 0, 2 do assert.is_true(owner:admit(record(sequence)).ok) end
        local denied = owner:admit(record(3))
        assert.equals("log_fanout_unavailable", denied.error)
        assert.equals("rejected", denied.value.outcome)
        assert.equals(2, denied.value.rejected)
        assert.equals(2, owner:status().lastSequence)
        assert.is_true(owner:releaseBatch("first", owner:peekBatch("first").value).ok)
        assert.equals("partial", owner:admit(record(3)).value.outcome)
    end)

    --- Generation and strictly increasing admitted identities remain checked after queues drain.
    --- @return nil
    it("rejects foreign, duplicate and regressing records without mutation", function()
        local owner = create()
        assert.equals("invalid_log_fanout_record", owner:admit({}).error)
        assert.equals("log_fanout_stream", owner:admit(record(0, nil, "other")).error)
        assert.is_true(owner:admit(record(2)).ok)
        assert.equals("log_fanout_order", owner:admit(record(2)).error)
        assert.equals("log_fanout_order", owner:admit(record(1)).error)
        assert.equals(2, owner:status().records)
    end)

    --- Unknown mutation halts later admissions and preserves exact safe per-route evidence.
    --- @return nil
    it("fences an uncertain route admission and marks later routes unattempted", function()
        local owner = create({ routes = {
            { name = "first", maximumRecords = 4, maximumBytes = 8192 },
            { name = "second", maximumRecords = 4, maximumBytes = 8192 },
            { name = "third", maximumRecords = 4, maximumBytes = 8192 },
        } })
        Ring.push = function(queue, value, bytes)
            assert.is_true(push(queue, value, bytes).ok)
            error("injected_after_route_mutation")
        end
        local result = owner:admit(record(0))
        Ring.push = push
        assert.equals("log_fanout_unknown", result.error)
        assert.equals("unknown", result.value.outcome)
        assert.equals(1, result.value.unknown)
        assert.equals(2, result.value.unattempted)
        assert.equals("unknown", result.value.routes[1].outcome)
        assert.equals("unattempted", result.value.routes[2].outcome)
        assert.equals(1, owner:status().records)
        assert.equals("log_fanout_closed", owner:admit(record(1)).error)
    end)

    --- An interrupted route release fences new fanout admission and preserves the surviving suffix.
    --- @return nil
    it("retains a surviving route suffix after an uncertain release", function()
        local owner = create()
        assert.is_true(owner:admit(record(0)).ok)
        assert.is_true(owner:admit(record(1)).ok)
        local batch = owner:peekBatch("first").value
        Ring.pop = function(queue)
            pop(queue)
            error("injected_after_route_removal")
        end
        assert.equals("log_fanout_unknown", owner:releaseBatch("first", batch).error)
        Ring.pop = pop
        assert.equals("log_fanout_release_failed", owner:status().fault)
        assert.equals(1, owner:status().routes[1].records)
        assert.equals(1, owner:peekBatch("first").value.firstSequence)
    end)

    --- Cleanup refuses pending work, and closing never discards records.
    --- @return nil
    it("fences new admission but allows explicit draining after close", function()
        local owner = create()
        assert.is_true(owner:admit(record(0)).ok)
        assert.equals("log_fanout_pending", owner:dispose().error)
        assert.is_true(owner:close().ok)
        assert.equals("log_fanout_closed", owner:admit(record(1)).error)
        assert.equals("unknown_log_route", owner:peekBatch("missing").error)
        assert.is_true(owner:releaseBatch("first", owner:peekBatch("first").value).ok)
        assert.is_true(owner:releaseBatch("second", owner:peekBatch("second").value).ok)
        assert.is_true(owner:abandonRoutePeeks("first").ok)
        assert.is_true(owner:abandonRoutePeeks("second").ok)
        assert.is_true(owner:dispose().ok)
    end)

    --- User-owned route option tables are captured before any diagnostic callback can mutate them.
    --- @return nil
    it("copies route declarations and rejects duplicates and malformed bounds", function()
        local routes = { { name = "first", maximumRecords = 4, maximumBytes = 8192 } }
        local owner = create({ routes = routes })
        routes[1].name = "changed"
        assert.is_true(owner:admit(record(0)).ok)
        assert.is_true(owner:peekBatch("first").ok)
        assert.equals("unknown_log_route", owner:peekBatch("changed").error)
        for _, bad in ipairs({
            {}, { { name = "same" }, { name = "same" } },
            { { name = "valid", maximumRecords = false } }, { [2] = { name = "gap" } },
        }) do
            assert.has_error(function() Fanout:new({ budget = budget, streamId = "s1", routes = bad }) end)
        end
    end)

    --- The maximum route count is exercised with actual queues and deliveries, not only metadata.
    --- @return nil
    it("admits all eight bounded routes and rejects a ninth declaration", function()
        local routes = {}
        for index = 1, 8 do
            routes[index] = { name = "route" .. index, maximumRecords = 4, maximumBytes = 8192 }
        end
        local owner = create({ routes = routes })
        local result = owner:admit(record(0))
        assert.is_true(result.ok)
        assert.equals(8, result.value.accepted)
        assert.equals(8, owner:status().records)
        routes[9] = { name = "route9", maximumRecords = 4, maximumBytes = 8192 }
        assert.has_error(function() Fanout:new({ budget = budget, streamId = "s1", routes = routes }) end)
    end)

    --- A failed owner diagnostic cleanup cannot recurse and keeps its remaining reservation.
    --- @return nil
    it("retries diagnostic cleanup after rejecting recursive disposal", function()
        parent = setmetatable(NoopLogger:new({ component = "FanoutFault" }), Fault)
        local owner = create({ logger = parent })
        Fault._owner, Fault._fail = owner, true
        assert.equals("log_fanout_disposal_failed", owner:dispose().error)
        assert.equals("log_fanout_in_use", Fault._nested.error)
        assert.equals(3, budget:getUsage("items"))
        assert.equals("log_fanout_closed", owner:admit(record(0)).error)
        Fault._owner, Fault._fail = nil, false
        assert.is_true(owner:dispose().ok)
    end)

    --- Failed constructor rollback returns a fenced owner carrying all remaining obligations.
    --- @return nil
    it("hands back the owner when route creation and diagnostic rollback fail", function()
        parent = setmetatable(NoopLogger:new({ component = "FanoutFault" }), Fault)
        Fault._failRoute, Fault._fail = 2, true
        local ok, owner = pcall(Fanout.new, Fanout, {
            budget = budget, streamId = "s1", logger = parent, routes = {
                { name = "first", maximumRecords = 4, maximumBytes = 8192 },
                { name = "second", maximumRecords = 4, maximumBytes = 8192 },
            },
        })
        assert.is_false(ok)
        assert.is_true(Class.isInstance(owner, Fanout))
        owners[#owners + 1] = owner
        assert.equals("log_fanout_closed", owner:admit(record(0)).error)
        Fault._failRoute, Fault._fail = nil, false
        assert.is_true(owner:dispose().ok)
    end)
end)
