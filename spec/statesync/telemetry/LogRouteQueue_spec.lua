--- Exercises independent bounded route admission, prefix ownership and cleanup failure boundaries.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Clock = require("statesync.core.Clock")
local Completions = require("statesync.core.CompletionQueue")
local Declaration = require("statesync.core.LogDeclaration")
local NoopLogger = require("statesync.core.NoopLogger")
local Ring = require("statesync.core.RingBuffer")
local RouteQueue = require("statesync.telemetry.logging.LogRouteQueue")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Records = require("spec.support.LogRecords")

--- @class SyncRouteQueueClock:SyncClock
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SyncRouteQueueClock", Clock)

--- Observes a fixed finite source time without platform dependencies.
--- @param _self SyncRouteQueueClock Fixture receiver, ignored.
--- @return number seconds Controlled source-domain time.
function TestClock.now(_self)
    return 0
end

--- @class SyncRouteQueueFaultLogger:SyncNoopLogger
--- @field private _fail boolean Whether route diagnostics reject retirement.
--- @field private _failChild boolean Whether the route storage logger fails to derive.
--- @field private _owner SyncLogRouteQueue? Reentrant cleanup target.
--- @field private _nested SyncResult? Nested disposal result.
--- @diagnostic disable-next-line: assign-type-mismatch
local Fault = Class.define("SyncRouteQueueFaultLogger", NoopLogger)
Fault._fail = false
Fault._failChild = false

--- Creates a separately owned fault-capable diagnostic child.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncRouteQueueFaultLogger logger Independently owned child.
function Fault:child(component, context)
    if Fault._failChild and component == "RingBuffer" and self._scope:match("LogRouteQueue$") then
        error("injected_route_storage_initialization")
    end
    return setmetatable(NoopLogger.child(self, component, context), Fault)
end

--- Injects nested route cleanup and a temporary owner-diagnostic failure.
--- @return nil
function Fault:dispose()
    if self._scope:match("LogRouteQueue$") then
        if Fault._owner then Fault._nested = Fault._owner:dispose() end
        if Fault._fail then error("injected_route_cleanup") end
    end
    NoopLogger.dispose(self)
end

--- Creates one immutable ordered fixture record at a chosen severity.
--- @param sequence integer Local generation sequence.
--- @param level string? Severity; defaults to info.
--- @param stream string? Generation; defaults to s1.
--- @return SyncLogRecord record Independent canonical record.
local function record(sequence, level, stream)
    return Records.make({}, {}, nil, {
        streamId = stream or "s1", sequence = sequence,
        declaration = Declaration:new({ name = "game.event", level = level or "info", message = "Observed", fields = {} }),
    })
end

--- Registers focused owner-local route queue cases.
--- @return nil
describe("LogRouteQueue", function()
    local budget, routes, parent, push, pop, peek

    --- Creates and tracks one bounded independent route.
    --- @param options table? Constructor overrides; defaults to a four-slot route.
    --- @return SyncLogRouteQueue route Fixture-owned route.
    local function create(options)
        options = options or {}
        options.budget, options.streamId = budget, "s1"
        if options.maximumRecords == nil then options.maximumRecords = 4 end
        if options.maximumBytes == nil then options.maximumBytes = 8192 end
        local route = RouteQueue:new(options)
        routes[#routes + 1] = route
        return route
    end

    --- Provides finite shared capacity for independently reserved routes.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 1000, bytes = 100000, handles = 8, observers = 8 }) })
        routes, parent, push, pop = {}, nil, Ring.push, Ring.pop
        peek = RouteQueue._peek
        Fault._fail, Fault._failChild, Fault._owner, Fault._nested = false, false, nil, nil
    end)

    --- Releases only fixture-owned retained prefixes and explicitly retires owners.
    --- @return nil
    after_each(function()
        Ring.push, Ring.pop = push, pop
        RouteQueue._peek = peek
        Fault._fail, Fault._failChild, Fault._owner = false, false, nil
        for _, route in ipairs(routes) do
            while route:status().records > 0 do
                assert.is_true(route:releaseBatch(route:peekBatch().value).ok)
            end
            assert.is_true(route:dispose().ok)
        end
        if parent then parent:dispose() end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Each route rejects independently, reserving the last quarter for error records.
    --- @return nil
    it("isolates pending count and byte admission between routes", function()
        local first, second = create(), create()
        for sequence = 0, 2 do assert.is_true(first:admit(record(sequence)).ok) end
        assert.equals("log_route_full", first:admit(record(3)).error)
        assert.is_true(second:admit(record(3)).ok)
        assert.is_true(first:admit(record(4, "error")).ok)
        assert.equals("log_route_full", first:admit(record(5, "error")).error)
        assert.equals(4, first:status().records)
        assert.equals(1, second:status().records)
    end)

    --- Stream and monotonic identity checks apply even after prior pending records retire.
    --- @return nil
    it("rejects foreign, duplicate and regressing sequences without resetting after drain", function()
        local route = create()
        assert.equals("invalid_log_route_record", route:admit({}).error)
        assert.equals("log_route_stream", route:admit(record(0, nil, "other")).error)
        assert.is_true(route:admit(record(2)).ok)
        assert.equals("log_route_order", route:admit(record(2)).error)
        assert.equals("log_route_order", route:admit(record(1)).error)
        assert.is_true(route:releaseBatch(route:peekBatch().value).ok)
        assert.equals("log_route_order", route:admit(record(2)).error)
        assert.is_true(route:admit(record(4)).ok)
        assert.equals(4, route:status().lastSequence)
    end)

    --- Batches use captured destination bounds and release only an exact identity prefix.
    --- @return nil
    it("retains bounded batch prefixes until explicitly released and rejects stale batches", function()
        local first = record(0)
        local size = first:getScalarBytes()
        local route = create({ maximumBatchRecords = 2, maximumBatchBytes = size * 2, maximumRecordBytes = size })
        assert.is_true(route:admit(first).ok)
        assert.is_true(route:admit(record(1)).ok)
        assert.is_true(route:admit(record(2)).ok)
        local batch = route:peekBatch().value
        assert.equals(2, batch:getCount())
        assert.equals(size * 2, batch:getBytes())
        assert.equals("log_route_pending", route:dispose().error)
        assert.is_true(route:releaseBatch(batch).ok)
        assert.equals("stale_log_batch", route:releaseBatch(batch).error)
        assert.equals(1, route:status().records)
    end)

    --- Sequence-limited peeks exclude later records even when their batch would otherwise fit.
    --- @return nil
    it("reads exact inclusive prefixes through empty and already-drained boundaries", function()
        local route = create()
        assert.equals("log_route_empty", route:peekBatchThrough(nil).error)
        assert.is_true(route:admit(record(0)).ok)
        assert.is_true(route:admit(record(2)).ok)
        local first = route:peekBatchThrough(1).value
        assert.equals(1, first:getCount())
        assert.equals(0, first.lastSequence)
        assert.is_true(route:releaseBatch(first).ok)
        assert.equals("log_route_empty", route:peekBatchThrough(1).error)
        assert.equals(2, route:peekBatchThrough(2).value.firstSequence)
        assert.equals(2, route:peekBatch().value.firstSequence)
        assert.equals("invalid_log_watermark", route:peekBatchThrough(-1).error)
        assert.equals("invalid_log_watermark", route:peekBatchThrough(1.5).error)
        assert.equals("invalid_log_watermark", route:peekBatchThrough(math.huge).error)
    end)

    --- A malformed empty internal result cannot hide an eligible retained head.
    --- @return nil
    it("fences an inconsistent bounded peek without losing the queued record", function()
        local route = create()
        assert.is_true(route:admit(record(0)).ok)
        --- Reports no batch despite a matching retained record.
        --- @return nil
        RouteQueue._peek = function() return nil end
        assert.equals("log_route_unknown", route:peekBatchThrough(0).error)
        RouteQueue._peek = peek
        assert.equals("log_route_peek_failed", route:status().fault)
        assert.equals(1, route:status().records)
        assert.equals(0, route:peekBatch().value.firstSequence)
    end)

    --- A batch containing different record objects is not an exact route prefix.
    --- @return nil
    it("fences a malformed bounded batch without granting foreign records", function()
        local route = create()
        assert.is_true(route:admit(record(0)).ok)
        local foreign = Batch:new({ record(0) })
        --- Substitutes an equal-sequence but different immutable record.
        --- @return SyncLogRecordBatch batch Foreign fixture batch.
        RouteQueue._peek = function() return foreign end
        assert.equals("log_route_unknown", route:peekBatchThrough(0).error)
        RouteQueue._peek = peek
        assert.equals(1, route:status().records)
        assert.equals("log_route_peek_failed", route:status().fault)
    end)

    --- Refusal occurs before mutation when a record cannot fit the configured destination.
    --- @return nil
    it("rejects records larger than the fixed individual or pending byte capacity", function()
        local value = record(0)
        local size = value:getScalarBytes()
        local narrow = create({ maximumBatchBytes = size - 1 })
        assert.equals("log_route_record_capacity", narrow:admit(value).error)
        assert.equals(0, narrow:status().records)
        local errorRecord = record(0, "error")
        local errorSize = errorRecord:getScalarBytes()
        local small = create({
            maximumBytes = errorSize, maximumBatchBytes = errorSize, maximumRecordBytes = errorSize,
        })
        assert.equals("log_route_full", small:admit(value).error)
        assert.is_true(small:admit(errorRecord).ok)
    end)

    --- Closing keeps pending records readable and explicitly releasable, never silently dropped.
    --- @return nil
    it("seals new admission while preserving pending ownership", function()
        local route = create()
        assert.is_true(route:admit(record(0)).ok)
        assert.is_true(route:close().ok)
        assert.equals("log_route_closed", route:admit(record(1)).error)
        assert.equals("log_route_pending", route:dispose().error)
        assert.is_true(route:releaseBatch(route:peekBatch().value).ok)
        assert.is_true(route:dispose().ok)
        assert.equals("log_route_closed", route:peekBatch().error)
    end)

    --- A real asynchronous destination receives a retained prefix before route responsibility is released.
    --- @return nil
    it("hands a retained prefix to the actual asynchronous memory adapter", function()
        local route = create()
        local clock = Clock.new(TestClock)
        local completions = Completions:new({
            budget = budget, maximumHandles = 4, maximumObservers = 4,
        })
        local memory = Memory:new({
            budget = budget, clock = clock, completions = completions, streamId = "s1",
            maximumRecords = 4, maximumBytes = 4096,
        })
        local start = memory:start().value
        assert.is_true(memory:update().ok)
        assert.is_true(start:result().ok)
        assert.is_true(route:admit(record(0)).ok)
        local batch = route:peekBatch().value
        local write = memory:writeBatch(batch).value
        assert.is_nil(write:result())
        assert.equals(1, route:status().records)
        assert.is_true(memory:update().ok)
        assert.is_true(write:result().ok)
        assert.equals(1, memory:status().history.records)
        assert.is_true(route:releaseBatch(batch).ok)
        local stop = memory:stop().value
        assert.is_true(memory:update().ok)
        assert.is_true(stop:result().ok)
        assert.is_true(start:dispose().ok)
        assert.is_true(write:dispose().ok)
        assert.is_true(stop:dispose().ok)
        assert.is_true(memory:dispose().ok)
        assert.is_true(completions:dispose().ok)
        clock:dispose()
    end)

    --- An exception after real queue mutation is uncertain and permanently fences new admission.
    --- @return nil
    it("retains inspectable ownership and fences uncertain admission effects", function()
        local route = create()
        Ring.push = function(queue, value, bytes)
            local result = push(queue, value, bytes)
            assert.is_true(result.ok)
            error("injected_after_queue_mutation")
        end
        assert.equals("log_route_unknown", route:admit(record(0)).error)
        Ring.push = push
        assert.equals("log_route_closed", route:admit(record(1)).error)
        assert.equals("log_route_admission_failed", route:status().fault)
        assert.equals(1, route:status().records)
        assert.is_true(route:releaseBatch(route:peekBatch().value).ok)
    end)

    --- Interrupted prefix removal is uncertain, so remaining records must not be blindly replayed.
    --- @return nil
    it("fences an interrupted release and keeps its surviving suffix inspectable", function()
        local route = create()
        assert.is_true(route:admit(record(0)).ok)
        assert.is_true(route:admit(record(1)).ok)
        local batch = route:peekBatch().value
        Ring.pop = function(queue)
            pop(queue)
            error("injected_after_queue_removal")
        end
        assert.equals("log_route_unknown", route:releaseBatch(batch).error)
        Ring.pop = pop
        assert.equals("log_route_release_failed", route:status().fault)
        assert.equals(1, route:status().records)
        assert.equals("stale_log_batch", route:releaseBatch(batch).error)
        assert.equals(1, route:peekBatch().value.firstSequence)
        assert.is_true(route:releaseBatch(route:peekBatch().value).ok)
    end)

    --- A failed owner diagnostic cleanup cannot recurse or lose its remaining budget.
    --- @return nil
    it("retries cleanup after diagnostic failure while refusing reentrancy", function()
        parent = setmetatable(NoopLogger:new({ component = "RouteFault" }), Fault)
        local route = create({ logger = parent })
        Fault._owner, Fault._fail = route, true
        assert.equals("log_route_disposal_failed", route:dispose().error)
        assert.equals("log_route_in_use", Fault._nested.error)
        assert.equals(1, budget:getUsage("items"))
        assert.equals("log_route_closed", route:peekBatch().error)
        assert.equals("log_route_closed", route:admit(record(0)).error)
        Fault._owner, Fault._fail = nil, false
        assert.is_true(route:dispose().ok)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Invalid limits never silently become defaults or reserve owned budget.
    --- @return nil
    it("rejects invalid constructor bounds without retaining admission", function()
        for _, options in ipairs({
            { maximumRecords = false }, { maximumRecords = 3 }, { maximumBytes = 0 },
            { maximumBatchRecords = 65 }, { maximumBatchBytes = 0 }, { maximumRecordBytes = 9000 },
        }) do
            options.budget, options.streamId = budget, "s1"
            assert.has_error(function() RouteQueue:new(options) end)
        end
        assert.equals(0, budget:getActiveReservations())
    end)

    --- A failed rollback hands its fenced owner to the caller for explicit cleanup retry.
    --- @return nil
    it("retains a failed constructor owner when diagnostic rollback also fails", function()
        parent = setmetatable(NoopLogger:new({ component = "RouteFault" }), Fault)
        Fault._failChild, Fault._fail = true, true
        local ok, owner = pcall(RouteQueue.new, RouteQueue, {
            budget = budget, streamId = "s1", maximumRecords = 4, maximumBytes = 1024, logger = parent,
        })
        assert.is_false(ok)
        assert.is_true(Class.isInstance(owner, RouteQueue))
        routes[#routes + 1] = owner
        assert.equals("log_route_closed", owner:admit(record(0)).error)
        assert.equals(1, budget:getUsage("items"))
        Fault._failChild, Fault._fail = false, false
        assert.is_true(owner:dispose().ok)
    end)
end)
