--- Qualifies real bounded structured retention, paged copies, sequence gaps and owned cleanup failure paths.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local History = require("statesync.telemetry.logging.LogHistory")
local Record = require("statesync.telemetry.logging.LogRecord")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Records = require("spec.support.LogRecords")

--- @class SyncHistoryFaultLogger:SyncNoopLogger
--- @field private _childFailure boolean Whether ring diagnostic construction fails.
--- @field private _disposalFailure boolean Whether owned history diagnostics refuse retirement.
local Fault = Class.define("SyncHistoryFaultLogger", NoopLogger)
Fault._childFailure, Fault._disposalFailure = false, false

--- Derives real dedicated handles except at an explicitly selected owned constructor boundary.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncLogger logger Dedicated concrete fault-capable child.
function Fault:child(component, context)
    if Fault._childFailure and component == "RingBuffer" then error("injected_history_child_failure") end
    return setmetatable(NoopLogger.child(self, component, context), Fault)
end

--- Refuses cleanup until the fixture restores provider health, otherwise performs real handle retirement.
--- @return nil
function Fault:dispose()
    if Fault._disposalFailure and self._scope:find("LogHistory", 1, true) then error("injected_history_disposal_failure") end
    NoopLogger.dispose(self)
end

--- @class SyncHistorySnapshotSpy
--- @field private _owner SyncLogHistory? Fixture-owned guarded history.
--- @field private _original (fun(self: SyncLogRecord): table)? Original snapshot operation.
--- @field private _mode "reenter"|"throw" Injected boundary behavior.
--- @field private _append SyncResult? Nested append refusal.
--- @field private _dispose SyncResult? Nested cleanup refusal.
--- @field private _page SyncResult? Nested page refusal.
--- @field private _retain (fun(self:SyncLogHistory,record:SyncLogRecord,bytes:integer))? Original retention boundary.
local Spy = Class.define("SyncHistorySnapshotSpy")
Spy._mode = "reenter"

--- Models allocation-boundary reentrancy or a throwing snapshot without exposing error objects.
--- @param record SyncLogRecord Current immutable retained input.
--- @return table snapshot Original canonical copy, absent when throwing.
function Spy.snapshot(record)
    if Spy._mode == "throw" then error({ unexpected = true }, 0) end
    Spy._append = Spy._owner:append(record)
    Spy._dispose = Spy._owner:dispose()
    Spy._page = Spy._owner:readPage()
    return Spy._original(record)
end

--- Fails after an admitted batch prefix without changing the original retention behavior otherwise.
--- @param owner SyncLogHistory Fixture owner.
--- @param record SyncLogRecord Current immutable input.
--- @param bytes integer Already validated logical cost.
--- @return nil
function Spy.retain(owner, record, bytes)
    if record.sequence == 1 then error({ unexpected = true }, 0) end
    Spy._retain(owner, record, bytes)
end

--- Creates independent fixed-stream records with supplied increasing sequence and bounded scalar text.
--- @param sequence integer Local admission sequence.
--- @param value string? Field content; defaults to x.
--- @return SyncLogRecord record Immutable canonical input.
local function make(sequence, value)
    return Records.make({ v = value or "x" }, {}, nil, { sequence = sequence })
end

--- Appends a record whose only remaining strong owner is the actual history.
--- @param history SyncLogHistory Fixture history.
--- @return table weak Weak witness to the retained record, not its exported map.
local function retain(history)
    local record = make(0)
    local weak = setmetatable({ record }, { __mode = "v" })
    assert.is_true(history:append(record).ok)
    return weak
end

--- Registers focused storage, read, resource and failure-boundary cases.
--- @return nil
describe("LogHistory", function()
    local budget, histories, loggers

    --- Creates and tracks one bounded actual owner.
    --- @param options table? Constructor overrides; defaults to two slots and the qualified byte ceiling.
    --- @return SyncLogHistory history Fixture-owned structured storage.
    local function create(options)
        options = options or {}
        options.budget, options.streamId = budget, "s1"
        if options.maximumRecords == nil then options.maximumRecords = 2 end
        local owner = History:new(options)
        histories[#histories + 1] = owner
        return owner
    end

    --- Establishes sufficient finite shared capacity for maximum-sized qualification units.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 2097152 }) })
        histories, loggers = {}, {}
        Fault._childFailure, Fault._disposalFailure = false, false
    end)

    --- Restores only fixture-owned injected methods and retires every admitted/quarantined owner.
    --- @return nil
    after_each(function()
        if Spy._original then Record.toTable = Spy._original end
        if Spy._retain then History._retain = Spy._retain; Spy._retain = nil end
        Spy._original, Spy._owner, Spy._append, Spy._dispose, Spy._page = nil, nil, nil, nil, nil
        Fault._childFailure, Fault._disposalFailure = false, false
        for _, owner in ipairs(histories) do assert.is_true(owner:dispose().ok) end
        for _, logger in ipairs(loggers) do logger:dispose() end
        assert.is_true(budget:dispose().ok)
    end)

    --- Retention eviction differs from pending-queue rejection and must be visible to paged readers.
    --- @return nil
    it("overwrites completed history in order and returns independent nonconsuming pages", function()
        local owner = create()
        for sequence = 0, 3 do assert.is_true(owner:append(make(sequence)).ok) end
        local before = owner:status()
        local page = owner:readPage({ streamId = "s1", afterSequence = 0, limit = 1 }).value
        assert.equals(2, page.oldestSequence)
        assert.equals(3, page.newestSequence)
        assert.equals(2, page.overwritten)
        assert.is_true(page.gap)
        assert.is_true(page.hasMore)
        assert.equals(2, page.nextSequence)
        assert.equals(2, page.records[1].sequence)
        page.records[1].fields.v = "changed"
        assert.equals("x", owner:readPage().value.records[1].fields.v)
        local following = owner:readPage({ streamId = page.streamId, afterSequence = page.nextSequence }).value
        assert.equals(3, following.records[1].sequence)
        assert.is_false(following.gap)
        assert.is_false(following.hasMore)
        assert.same(before, owner:status())
    end)

    --- All records must fit individually before any old history can be evicted for a batch.
    --- @return nil
    it("preflights whole batches before rejecting a later oversized or unordered record", function()
        local small = make(0)
        local owner = create({ maximumBytes = 2 * small:getScalarBytes() })
        owner:append(small)
        local before = owner:status()
        local batch = Batch:new({ make(1), make(2, string.rep("x", 1024)) })
        assert.equals("log_history_record_capacity", owner:appendBatch(batch).error)
        assert.equals("invalid_log_record_batch", owner:appendBatch({}).error)
        assert.equals("log_history_order", owner:appendBatch(Batch:new({ make(0), make(1) })).error)
        local foreign = Batch:new({ Records.make({}, {}, nil, { streamId = "other", sequence = 1 }) })
        assert.equals("log_history_stream", owner:appendBatch(foreign).error)
        assert.same(before, owner:status())
    end)

    --- Accepted completed-history prefixes may be overwritten by later records in the same bounded batch.
    --- @return nil
    it("retains complete ordered batches with honest intra-batch overwrite accounting", function()
        local owner = create()
        owner:append(make(0))
        local batch = Batch:new({ make(1), make(2), make(3), make(4) })
        assert.is_true(owner:appendBatch(batch).ok)
        local page = owner:readPage().value
        assert.equals(2, #page.records)
        assert.equals(3, page.records[1].sequence)
        assert.equals(4, page.records[2].sequence)
        assert.equals(3, page.overwritten)
        assert.equals("log_history_order", owner:appendBatch(batch).error)
        owner:dispose()
        assert.equals("logging_closed", owner:appendBatch(batch).error)
    end)

    --- Unexpected commit failure must report failure and retain a fenced owner rather than claim atomic rollback.
    --- @return nil
    it("fences an unexpected partial batch failure without fabricating complete admission", function()
        local owner = create()
        Spy._retain, History._retain = History._retain, Spy.retain
        local result = owner:appendBatch(Batch:new({ make(0), make(1), make(2) }))
        History._retain, Spy._retain = Spy._retain, nil
        assert.equals("log_history_failed", result.error)
        local status = owner:status()
        assert.equals("closing", status.state)
        assert.equals("log_history_batch_failed", status.fault)
        assert.equals(0, status.newestSequence)
        assert.equals(1, status.records)
        assert.equals("logging_closed", owner:append(make(3)).error)
    end)

    --- Oversized input cannot destroy old history and byte pressure may require more than one eviction.
    --- @return nil
    it("applies both byte and count bounds with saturated overwrite accounting", function()
        local small = make(0)
        local owner = create({ maximumBytes = 2 * small:getScalarBytes() })
        owner:append(small)
        owner:append(make(1))
        local before = owner:status()
        assert.equals("log_history_record_capacity", owner:append(make(2, string.rep("x", 1024))).error)
        assert.same(before, owner:status())
        local larger = make(2, "xx")
        assert.is_true(owner:append(larger).ok)
        assert.equals(1, owner:status().records)
        assert.equals(2, owner:status().overwritten)
        assert.equals(larger:getScalarBytes(), owner:status().bytes)
        owner._overwritten = 281474976710655
        assert.is_true(owner:append(make(3)).ok)
        assert.equals(281474976710655, owner:status().overwritten)
        assert.is_true(owner:status().overwrittenSaturated)
    end)

    --- Stream changes, stale cursors, reused sequences and malformed pages refuse without eviction or hidden progress.
    --- @return nil
    it("rejects foreign unordered and malformed inputs unchanged", function()
        local owner = create()
        owner:append(make(1))
        local before = owner:status()
        assert.equals("invalid_log_record", owner:append({}).error)
        assert.equals("log_history_order", owner:append(make(1)).error)
        assert.equals("log_history_order", owner:append(make(0)).error)
        assert.equals("log_history_stream", owner:append(Records.make({}, {}, nil, { streamId = "other", sequence = 2 })).error)
        assert.equals("log_history_stream", owner:readPage({ streamId = "old", afterSequence = 0 }).error)
        for _, options in ipairs({
            { limit = 0 }, { limit = 65 }, { maximumBytes = 0 }, { maximumBytes = 65537 },
            { streamId = "s1", afterSequence = -1 }, { streamId = "s1", afterSequence = 0 / 0 },
            { streamId = "s1", afterSequence = {} }, { afterSequence = 0 }, { streamId = {} },
            { unknown = true }, setmetatable({}, {}),
        }) do assert.equals("invalid_log_history_page", owner:readPage(options).error) end
        assert.same(before, owner:status())
    end)

    --- The maximum allowed read must cap actual copied logical bytes, not just the record count.
    --- @return nil
    it("copies at most 64 KiB per page and reports an undersized first-record budget", function()
        local values = {}
        for index = 1, 8 do values["f" .. index] = string.rep("\0", index == 8 and 861 or 1024) end
        local owner = create({ maximumRecords = 16 })
        for sequence = 0, 8 do
            local record = Records.make(values, { zone = 0 }, nil, { sequence = sequence })
            assert.equals(8192, record:getScalarBytes())
            assert.is_true(owner:append(record).ok)
        end
        local page = owner:readPage().value
        assert.equals(65536, page.bytes)
        assert.equals(8, #page.records)
        assert.equals(7, page.nextSequence)
        assert.is_true(page.hasMore)
        assert.equals(1, #owner:readPage({ streamId = "s1", afterSequence = 7 }).value.records)
        assert.equals("log_history_page_capacity", owner:readPage({ maximumBytes = 8191 }).error)
        assert.equals(9, owner:status().records)
    end)

    --- Exported maps must not keep private record objects alive after their storage is retired.
    --- @return nil
    it("releases retained records and reservations without closing the borrowed parent", function()
        local owner = create()
        local weak = retain(owner)
        collectgarbage("collect")
        assert.is_not_nil(weak[1])
        local page = owner:readPage().value
        assert.is_true(owner:dispose().ok)
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_nil(weak[1])
        assert.equals("x", page.records[1].fields.v)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
        assert.equals("logging_closed", owner:append(make(1)).error)
        assert.equals("logging_closed", owner:readPage().error)
        local reservation = budget:reserve({ items = 1 })
        assert.is_true(reservation.ok)
        reservation.value:release()
    end)

    --- The fixed admission maximum must work at its actual limit through physical ring wraparound.
    --- @return nil
    it("qualifies 512 retained records and actual 64-record pages without implicit growth", function()
        local owner = History:new({ budget = budget, streamId = "s1" })
        histories[#histories + 1] = owner
        for sequence = 0, 513 do assert.is_true(owner:append(make(sequence)).ok) end
        local status, page = owner:status(), owner:readPage().value
        assert.equals(512, status.records)
        assert.equals(2, status.oldestSequence)
        assert.equals(513, status.newestSequence)
        assert.equals(2, status.overwritten)
        assert.equals(64, #page.records)
        assert.equals(65, page.nextSequence)
        assert.is_true(page.hasMore)
    end)

    --- Late capacity refusal must retire its already-created diagnostics and leave existing reservations intact.
    --- @return nil
    it("rolls back late admission and rejects constructor bounds without resource leaks", function()
        local held = budget:reserve({ items = 2047 }).value
        local ok = pcall(History.new, History, { budget = budget, streamId = "s1" })
        assert.is_false(ok)
        assert.equals(2047, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
        held:release()
        for _, options in ipairs({
            { maximumRecords = 513 }, { maximumBytes = 524289 }, { maximumBytes = 0 },
            { streamId = "" }, { format = "jsonl" },
        }) do
            options.budget = budget
            if options.streamId == nil then options.streamId = "s1" end
            assert.is_false(pcall(History.new, History, options))
        end
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Quarantined constructor/retirement failures must return ownership rather than orphan admission.
    --- @return nil
    it("hands back failed constructor cleanup and retries owned retirement", function()
        local parent = setmetatable(NoopLogger:new({ component = "Failure" }), Fault)
        loggers[#loggers + 1] = parent
        Fault._childFailure, Fault._disposalFailure = true, true
        local ok, owner = pcall(History.new, History, { budget = budget, streamId = "s1", logger = parent })
        assert.is_false(ok)
        assert.is_true(Class.isInstance(owner, History))
        histories[#histories + 1] = owner
        assert.equals("log_history_initialization_failed", owner:status().fault)
        assert.equals(1, budget:getUsage("items"))
        Fault._childFailure, Fault._disposalFailure = false, false
        assert.is_true(owner:dispose().ok)
        local active = create({ logger = parent })
        active:append(make(0))
        Fault._disposalFailure = true
        assert.equals("log_history_disposal_failed", active:dispose().error)
        assert.equals("closing", active:status().state)
        assert.equals("logging_closed", active:append(make(1)).error)
        assert.is_true(budget:getActiveReservations() > 0)
        Fault._disposalFailure = false
        assert.is_true(active:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Snapshot allocation cannot interleave storage changes, and unexpected error objects remain contained.
    --- @return nil
    it("guards snapshot reentrancy and exposes safe quarantined failure", function()
        local owner = create()
        owner:append(make(0))
        Spy._owner, Spy._original, Spy._mode = owner, Record.toTable, "reenter"
        Record.toTable = Spy.snapshot
        local ran, page = pcall(History.readPage, owner)
        Record.toTable = Spy._original
        assert.is_true(ran)
        assert.is_true(page.ok)
        assert.equals("log_history_in_use", Spy._append.error)
        assert.equals("log_history_in_use", Spy._dispose.error)
        assert.equals("log_history_in_use", Spy._page.error)
        assert.equals(1, owner:status().records)
        Spy._mode, Record.toTable = "throw", Spy.snapshot
        local completed, failed = pcall(History.readPage, owner)
        Record.toTable = Spy._original
        assert.is_true(completed)
        assert.equals("log_history_failed", failed.error)
        assert.equals("log_history_snapshot_failed", owner:status().fault)
        assert.equals("closing", owner:status().state)
    end)
end)
