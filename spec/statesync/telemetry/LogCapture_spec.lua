--- Qualifies active scoped capture, aggregate rate/privacy admission and exact-prefix ownership handoff.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Clock = require("statesync.core.Clock")
local Logger = require("statesync.core.Logger")
local Site = require("statesync.core.LogSite")
local Noop = require("statesync.core.NoopLogger")
local Privacy = require("statesync.core.LogPrivacy")
local Ring = require("statesync.core.RingBuffer")
local Capture = require("statesync.telemetry.logging.LogCapture")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Record = require("statesync.telemetry.logging.LogRecord")
local Memory = require("statesync.telemetry.logging.MemoryLogAdapter")
local Completions = require("statesync.core.CompletionQueue")

--- @class SyncCaptureTestClock:SyncClock
--- @field value number Controlled observation.
--- @field reads integer Actual provider calls.
--- @field target SyncLogCapture? Owner used for explicit reentrancy.
--- @field site SyncLogSite? Bound reentrant emission port.
--- @field inner table? Captured reentrant results.
local TestClock = Class.define("SyncCaptureTestClock", Clock)

--- Constructs an unobserved borrowed source.
--- @return SyncCaptureTestClock clock Independently owned fixture.
function TestClock:new()
    local clock = Clock.new(self)
    clock.value, clock.reads = 0, 0
    return clock
end

--- Observes controlled time and optionally attempts nested owner mutation.
--- @return number seconds Controlled source-domain observation.
function TestClock:now()
    self.reads = self.reads + 1
    if self.target then
        self.inner = { self.target:close(), self.target:dispose(), self.site:emit({ v = "nested" }) }
    end
    return self.value
end

--- @class SyncCaptureFaultLogger:SyncNoopLogger
--- @field private _failChild boolean Whether nested rate-clock construction fails.
--- @field private _failDispose boolean Whether owned rate diagnostics refuse cleanup.
local Fault = Class.define("SyncCaptureFaultLogger", Noop)
Fault._failChild, Fault._failDispose = false, false

--- Fails only after a rate owner has acquired its diagnostic handle.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncLogger logger Dedicated concrete child.
function Fault:child(component, context)
    if Fault._failChild and component == "SyncGuardedClock" and self._scope:find("TokenBucket", 1, true) then
        error("injected_capture_rate_clock_failure")
    end
    return setmetatable(Noop.child(self, component, context), Fault)
end

--- Refuses selected owned cleanup until provider health is restored.
--- @return nil
function Fault:dispose()
    if Fault._failDispose and self._scope:find("TokenBucket", 1, true) then error("injected_capture_cleanup") end
    Noop.dispose(self)
end

--- Creates a static scalar site with a family-wide stable name.
--- @param name string? Site name; defaults to capture.note.
--- @param level string? Severity; defaults to info.
--- @return table descriptor Caller-owned static declaration.
local function descriptor(name, level)
    return {
        name = name or "capture.note", level = level or "info", message = "Captured diagnostic",
        fields = { v = { type = "string", maxBytes = 1024 } },
    }
end

--- Registers focused real-capture, ownership and failure cases.
--- @return nil
describe("LogCapture", function()
    local budget, clock, capture, ports, parent, push, memory, completions, handles, recordConstructor

    --- Creates one bounded capture and tracks its root port.
    --- @param records integer? Slot ceiling; defaults to eight.
    --- @param bytes integer? Byte ceiling; defaults to 65536.
    --- @param options table? Extra constructor options; defaults to none.
    --- @return SyncCaptureLogger logger Tracked root port.
    local function create(records, bytes, options)
        options = options or {}
        options.budget, options.clock, options.streamId = budget, clock, "capture-1"
        options.maximumRecords, options.maximumBytes = records or 8, bytes or 65536
        capture = Capture:new(options)
        local logger = capture:getLogger("Server")
        ports[#ports + 1] = logger
        return logger
    end

    --- Provisions only local finite ownership and an independently retired clock.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({
            items = 16384, bytes = 8388608, handles = 16, observers = 32,
        }) })
        clock, ports = TestClock:new(), {}
        capture, parent, push = nil, nil, Ring.push
        memory, completions, handles = nil, nil, {}
        recordConstructor = Record.new
    end)

    --- Explicitly drains retained records and retires ports before their owner and borrowed dependencies.
    --- @return nil
    after_each(function()
        Ring.push = push
        Record.new = recordConstructor
        Fault._failChild, Fault._failDispose = false, false
        clock.target, clock.site = nil, nil
        if memory then
            for _ = 1, 3 do
                if memory:status().state == "running" then
                    local stopped = memory:stop()
                    assert.is_true(stopped.ok)
                    handles[#handles + 1] = stopped.value
                end
                assert.is_true(memory:update().ok)
            end
            assert.is_true(completions:update().ok)
            for _, handle in ipairs(handles) do assert.is_true(handle:dispose().ok) end
            assert.is_true(memory:dispose().ok)
            assert.is_true(completions:dispose().ok)
        end
        if capture then
            for _, port in ipairs(ports) do port:dispose() end
            for _ = 1, 16 do
                if capture:status().records == 0 then break end
                assert.is_true(capture:releaseBatch(capture:peekBatch().value).ok)
            end
            assert.is_true(capture:dispose().ok)
        end
        if parent then parent:dispose() end
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Captured records cannot observe later changes to caller maps or retain the emitting parent.
    --- @return nil
    it("binds real roles and snapshots inherited context, declarations and dynamic scalars", function()
        local logger = create()
        assert.equals(logger, Logger.validate(logger))
        local context = { session = "one", active = false }
        local child = logger:child("World", context)
        ports[#ports + 1] = child
        context.session = "mutated"
        local declaration = descriptor()
        local site = child:site(declaration)
        assert.equals(site, Site.validate(site))
        declaration.message = "mutated"
        local values = { v = "original" }
        assert.is_true(site:emit(values).ok)
        values.v = "mutated"
        logger:dispose()
        local record = capture:peekBatch().value:getRecord(1)
        assert.equals("Server.World", record.component)
        assert.equals("original", record.fields.v)
        assert.equals("one", record.context:toTable().session)
        assert.is_false(record.context:toTable().active)
        assert.equals("Captured diagnostic", record.message)
        assert.has_error(function() record.fields.v = "other" end, "log_declaration_is_immutable")
        assert.is_true(site:emit({ v = "child lives" }).ok)
    end)

    --- A disabled site never traverses hostile input or reads the clock.
    --- @return nil
    it("keeps filtered emissions and passive checks free of value inspection and clock reads", function()
        local logger = create()
        local site = logger:site(descriptor(nil, "debug"))
        local hostile = setmetatable({}, { __index = error, __pairs = error })
        assert.is_false(site:isEnabled())
        assert.equals("log_filtered", site:emit(hostile).error)
        capture:status()
        assert.equals(0, clock.reads)
        assert.equals(0, capture:status().nextSequence)
    end)

    --- Hard/extra exclusions are checked even when an optional value would be absent.
    --- @return nil
    it("enforces privacy at registration and across flattened child contexts", function()
        local privacy = Privacy:new({ fields = { reviewed = true } })
        local logger = create(nil, nil, { privacy = privacy })
        local declaration = descriptor()
        declaration.fields = { reviewed = { type = "string", maxBytes = 8, optional = true } }
        assert.has_error(function() logger:site(declaration) end)
        assert.has_error(function() logger:withContext({ reviewed = "hidden" }) end)
        declaration.fields = { password = { type = "string", maxBytes = 8, optional = true } }
        assert.has_error(function() logger:site(declaration) end)
        assert.equals(0, clock.reads)
        assert.equals(0, capture:status().records)
    end)

    --- Scoped instances cannot multiply the burst allowance of the same static site.
    --- @return nil
    it("shares rates and conflicting-name checks across independent logger handles", function()
        local logger = create(64)
        local child = logger:child("Other")
        ports[#ports + 1] = child
        local first, second = logger:site(descriptor()), child:site(descriptor())
        assert.equals(first, logger:site(descriptor()))
        for index = 1, 20 do
            assert.is_true((index % 2 == 0 and first or second):emit({ v = "x" }).ok)
        end
        assert.equals("rate_limited", second:emit({ v = "x" }).error)
        assert.equals(20, capture:status().nextSequence)
        clock.value = 0.1
        assert.is_true(first:emit({ v = "refilled" }).ok)
        assert.equals("rate_limited", second:emit({ v = "x" }).error)
        local conflict = descriptor()
        conflict.message = "different"
        assert.has_error(function() child:site(conflict) end)
    end)

    --- Invalid values never consume admission sequences or rate tokens.
    --- @return nil
    it("rejects undeclared, missing and malformed scalars without consuming admission", function()
        local site = create(64):site(descriptor())
        for _, values in ipairs({ {}, { v = 1 }, { v = "x", extra = true }, { v = string.rep("x", 1025) } }) do
            assert.equals("invalid_log_values", site:emit(values).error)
        end
        assert.equals(0, capture:status().nextSequence)
        for _ = 1, 20 do assert.is_true(site:emit({ v = "x" }).ok) end
        assert.equals("rate_limited", site:emit({ v = "x" }).error)
    end)

    --- Total canonical size is checked before invoking the record constructor or consuming admission.
    --- @return nil
    it("distinguishes known oversize capture from unexpected record construction failure", function()
        local logger = create()
        local declaration, values = descriptor(), {}
        declaration.fields = {}
        for index = 1, 16 do
            declaration.fields["v" .. index] = { type = "string", maxBytes = 1024 }
            values["v" .. index] = string.rep("x", 1024)
        end
        local large = logger:site(declaration)
        assert.equals("log_capture_record_capacity", large:emit(values).error)
        assert.equals("open", capture:status().state)
        assert.equals(0, capture:status().nextSequence)
        local ordinary = logger:site(descriptor("capture.ordinary"))
        --- Models an opaque unexpected constructor defect after validation, not malformed game values.
        --- @param _self SyncLogRecord Class receiver, ignored.
        --- @param _options table Validated record options, ignored.
        --- @return SyncLogRecord record Never returned.
        Record.new = function(_self, _options) error({ opaque = true }, 0) end
        assert.equals("log_capture_unknown", ordinary:emit({ v = "valid" }).error)
        assert.equals("closing", capture:status().state)
        assert.equals(0, capture:status().records)
    end)

    --- Nonerror traffic cannot consume the reserved count tail.
    --- @return nil
    it("reserves count capacity for errors without evicting pending records", function()
        local logger = create(4)
        local ordinary, exceptional = logger:site(descriptor()), logger:site(descriptor("capture.error", "error"))
        for _ = 1, 3 do assert.is_true(ordinary:emit({ v = "x" }).ok) end
        assert.equals("log_capture_full", ordinary:emit({ v = "x" }).error)
        assert.is_true(exceptional:emit({ v = "error" }).ok)
        assert.equals("log_capture_full", exceptional:emit({ v = "error" }).error)
        assert.equals(4, capture:status().records)
        assert.equals(0, capture:peekBatch().value.firstSequence)
    end)

    --- Count availability does not override exact logical byte admission or its reserved tail.
    --- @return nil
    it("enforces the independent byte ceiling and reserved error bytes", function()
        local logger = create(8, 1000)
        local ordinary, exceptional = logger:site(descriptor()), logger:site(descriptor("capture.error", "error"))
        assert.is_true(ordinary:emit({ v = string.rep("x", 500) }).ok)
        local before = capture:status()
        assert.equals("log_capture_full", ordinary:emit({ v = string.rep("x", 500) }).error)
        assert.equals(before.bytes, capture:status().bytes)
        assert.equals(1, capture:status().nextSequence)
        assert.is_true(exceptional:emit({ v = "" }).ok)
        assert.is_true(capture:status().bytes <= 1000)
    end)

    --- Repeated batch views do not consume ownership and stale views cannot discard newer records.
    --- @return nil
    it("hands off at most64 records and preflights complete prefix identity before release", function()
        local logger = create(128)
        local sites = {}
        for index = 1, 4 do sites[index] = logger:site(descriptor("capture.n" .. index)) end
        for index = 1, 70 do assert.is_true(sites[index % 4 + 1]:emit({ v = "x" }).ok) end
        local first = capture:peekBatch().value
        assert.equals(64, first:getCount())
        assert.equals(70, capture:status().records)
        local wrong = Batch:new({ first:getRecord(2) })
        assert.equals("stale_log_batch", capture:releaseBatch(wrong).error)
        assert.equals(70, capture:status().records)
        assert.is_true(capture:releaseBatch(first).ok)
        assert.equals(6, capture:status().records)
        assert.equals("stale_log_batch", capture:releaseBatch(first).error)
        assert.equals(64, capture:peekBatch().value.firstSequence)
    end)

    --- Byte-bounded batches can be smaller than the independently bounded record count.
    --- @return nil
    it("stops a batch before its65536byte ceiling without consuming the next record", function()
        local logger = create(128, 262144)
        local declaration, values = descriptor(), {}
        declaration.fields = {}
        for index = 1, 4 do
            declaration.fields["v" .. index] = { type = "string", maxBytes = 1024 }
            values["v" .. index] = string.rep("x", 1000)
        end
        local site = logger:site(declaration)
        for _ = 1, 20 do assert.is_true(site:emit(values).ok) end
        local batch = capture:peekBatch().value
        assert.is_true(batch:getCount() < 20)
        assert.is_true(batch:getBytes() <= 65536)
        assert.is_true(batch:getBytes() + batch:getRecord(1):getScalarBytes() > 65536)
        assert.equals(20, capture:status().records)
        assert.is_true(capture:releaseBatch(batch).ok)
        assert.equals(batch.lastSequence + 1, capture:peekBatch().value.firstSequence)
    end)

    --- Pending capture ownership is not confused with admission to or completion by a real destination.
    --- @return nil
    it("delivers an actual captured batch through the asynchronous memory adapter before explicit release", function()
        local site = create():site(descriptor())
        completions = Completions:new({
            budget = budget, maximumHandles = 8, maximumObservers = 16, callbacksPerUpdate = 4,
        })
        memory = Memory:new({
            budget = budget, clock = clock, completions = completions, streamId = "capture-1",
            maximumRecords = 8, maximumBytes = 65536,
        })
        local started = memory:start()
        assert.is_true(started.ok)
        handles[#handles + 1] = started.value
        assert.is_true(memory:update().ok)
        assert.is_true(started.value:result().ok)
        assert.is_true(site:emit({ v = "through real adapter" }).ok)
        local batch = capture:peekBatch().value
        local written = memory:writeBatch(batch)
        assert.is_true(written.ok)
        handles[#handles + 1] = written.value
        assert.equals("pending", written.value:status())
        assert.equals(1, capture:status().records)
        assert.equals(0, #memory:readPage().value.records)
        assert.is_true(memory:update().ok)
        assert.is_true(written.value:result().ok)
        assert.equals("through real adapter", memory:readPage().value.records[1].fields.v)
        assert.equals(1, capture:status().records)
        assert.is_true(capture:releaseBatch(batch).ok)
        assert.equals(0, capture:status().records)
    end)

    --- Invalid fixed policy cannot silently become the default or acquire a reservation.
    --- @return nil
    it("rejects invalid severity, limits and object-level format options before ownership", function()
        for _, extra in ipairs({
            { level = false }, { maximumRecords = 3 }, { maximumBytes = 1048577 }, { format = "jsonl" },
        }) do
            extra.budget, extra.clock, extra.streamId = budget, clock, "capture-1"
            assert.is_false(pcall(Capture.new, Capture, extra))
        end
        assert.equals(0, clock.reads)
    end)

    --- The maximum sequence is admitted exactly once and never wrapped by draining.
    --- @return nil
    it("permanently exhausts its stream sequence and keeps pending records readable after sealing", function()
        local site = create():site(descriptor())
        capture._nextSequence = Limits.bootstrap():get("sequenceValue")
        assert.is_true(site:emit({ v = "last" }).ok)
        assert.equals("log_sequence_exhausted", site:emit({ v = "never" }).error)
        assert.is_false(site:isEnabled())
        assert.is_true(capture:close().ok)
        assert.equals("logging_closed", site:emit({ v = "closed" }).error)
        assert.equals(Limits.bootstrap():get("sequenceValue"), capture:peekBatch().value.firstSequence)
        assert.equals("log_capture_handles", capture:dispose().error)
        ports[1]:dispose()
        assert.equals("log_capture_pending", capture:dispose().error)
    end)

    --- Borrowed clock code cannot recursively emit, seal or retire its active owner.
    --- @return nil
    it("rejects reentrant work and permanently faults the shared clock on regression", function()
        local site = create():site(descriptor())
        clock.target, clock.site, clock.value = capture, site, 10
        assert.is_true(site:emit({ v = "outer" }).ok)
        for _, result in ipairs(clock.inner) do assert.equals("log_capture_in_use", result.error) end
        clock.target, clock.site, clock.value = nil, nil, 9
        assert.equals("clock_failed", site:emit({ v = "bad" }).error)
        clock.value = 20
        assert.is_false(site:isEnabled())
        assert.equals("clock_failed", site:emit({ v = "still bad" }).error)
    end)

    --- An exception after real queue mutation must never be reported as a known rejection.
    --- @return nil
    it("fences an interrupted admission with unknown outcome while retaining the actual prefix", function()
        local site = create():site(descriptor())
        --- Fails after performing the real storage operation.
        --- @param queue SyncRingBuffer Actual owned queue.
        --- @param record SyncLogRecord Captured immutable value.
        --- @param bytes integer Exact logical cost.
        --- @return SyncResult result Never returned after the injected exception.
        Ring.push = function(queue, record, bytes)
            push(queue, record, bytes)
            error({ opaque = true }, 0)
        end
        assert.equals("log_capture_unknown", site:emit({ v = "retained" }).error)
        assert.equals("closing", capture:status().state)
        assert.equals(1, capture:status().records)
        assert.equals("logging_closed", site:emit({ v = "never duplicated" }).error)
    end)

    --- A partially constructed rate owner remains reachable and budget-charged until real cleanup succeeds.
    --- @return nil
    it("retains a fenced nested rate owner across constructor rollback failure and cleanup retry", function()
        parent = setmetatable(Noop:new({ component = "CaptureFault" }), Fault)
        local logger = create(nil, nil, { logger = parent })
        Fault._failChild, Fault._failDispose = true, true
        assert.has_error(function() logger:site(descriptor()) end)
        assert.equals("log_capture_site_initialization_failed", capture:status().fault)
        logger:dispose()
        assert.equals("log_capture_disposal_failed", capture:dispose().error)
        Fault._failChild, Fault._failDispose = false, false
        assert.is_true(capture:dispose().ok)
        assert.equals("disposed", capture:status().state)
    end)
end)
