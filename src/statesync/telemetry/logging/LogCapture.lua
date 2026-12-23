--- Owns active scoped logging admissions and a bounded non-evicting canonical-record handoff.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Declaration = require("statesync.core.LogDeclaration")
local Context = require("statesync.core.LogContext")
local Privacy = require("statesync.core.LogPrivacy")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Ring = require("statesync.core.RingBuffer")
local Bucket = require("statesync.core.TokenBucket")
local Record = require("statesync.telemetry.logging.LogRecord")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Fanout = require("statesync.telemetry.logging.LogFanout")
local CaptureLogger = require("statesync.telemetry.logging.CaptureLogger")
local limits = Limits.bootstrap()

--- @class SyncCaptureEntry
--- @field declaration SyncLogDeclaration Immutable family-wide metadata.
--- @field bucket SyncTokenBucket? Shared rate owner, absent during initialization/retirement.

--- @class SyncLogCaptureOptions
--- @field budget SyncBudget Borrowed items/bytes admission scope.
--- @field clock SyncClock Borrowed qualified monotonic source.
--- @field streamId string Reviewed fixed local generation identity.
--- @field privacy SyncLogPrivacy? Immutable policy; defaults to hard exclusions only.
--- @field logger SyncLogger? Parent diagnostics; defaults to the budget logger.
--- @field level "debug"|"info"|"warn"|"error"? Fixed threshold; defaults to info.
--- @field maximumRecords integer? Four through 1024 pending slots; defaults to 1024.
--- @field maximumBytes integer? One through 1048576 logical bytes; defaults to 1048576.
--- @field fanout SyncLogFanout? Exclusive borrowed route owner; defaults to standalone capture.

--- @class SyncLogCaptureStatus
--- @field state "open"|"closing"|"disposed" Local ownership state.
--- @field records integer Retained pending records.
--- @field bytes integer Retained logical canonical bytes.
--- @field handles integer Independently owned logger ports.
--- @field nextSequence integer Next admission sequence, possibly exhausted.
--- @field fault string? Latched safe internal failure code.
--- @field lifecycleClaimed boolean Whether an exclusive lifecycle identity is retained.
--- @field retiring boolean Whether disposal is in progress or requires retry.

--- @class SyncLogCapture
--- @field protected logger SyncLogger? Dedicated out-of-band diagnostics.
--- @field private _budget SyncBudget? Borrowed resource scope, absent after retirement.
--- @field private _source SyncClock? Borrowed source, never retired by capture.
--- @field private _clock SyncGuardedClock? Owned capture observation guard.
--- @field private _privacy SyncLogPrivacy Immutable policy.
--- @field private _streamId string Fixed generation identity.
--- @field private _level integer Current severity threshold.
--- @field private _maximumRecords integer Cold queue slot ceiling.
--- @field private _maximumBytes integer Cold logical queue byte ceiling.
--- @field private _entries table<string, SyncCaptureEntry> Bounded interned metadata and rate owners.
--- @field private _entryCount integer Total registered names, never reclaimed before disposal.
--- @field private _handles integer Live independent logger ports.
--- @field private _nextSequence integer Next admission sequence, possibly exhausted.
--- @field private _queue SyncRingBuffer? Owned non-evicting storage.
--- @field private _fanout SyncLogFanout? Borrowed route owner, absent for standalone capture.
--- @field private _fanoutAttached boolean Whether this capture holds the exclusive route binding.
--- @field private _lifecycle table? Borrowed exact lifecycle identity, absent while unclaimed.
--- @field private _capacity SyncReservation? Cold metadata/component admission.
--- @field private _busy boolean Shared mutation/ownership guard.
--- @field private _closing boolean Whether new records and ports are fenced.
--- @field private _disposed boolean Whether owned cleanup completed.
--- @field private _retiring boolean Whether partial disposal requires retry.
--- @field private _fault string? Safe latched internal failure.
--- @field private _levels table<string, integer> Fixed neutral severity ordering.
--- @field private _results table<string, SyncResult> Shared finite runtime outcomes.
local Capture = Class.define("SyncLogCapture")
Capture._levels = { debug = 1, info = 2, warn = 3, error = 4 }
Capture._results = {
    accepted = Result.success(), filtered = Result.failure("log_filtered"),
    closed = Result.failure("logging_closed"), busy = Result.failure("log_capture_in_use"),
    full = Result.failure("log_capture_full"), clock = Result.failure("clock_failed"),
    exhausted = Result.failure("log_sequence_exhausted"), values = Result.failure("invalid_log_values"),
    failed = Result.failure("log_capture_failed"), cleanup = Result.failure("log_capture_disposal_failed"),
    pending = Result.failure("log_capture_pending"), handles = Result.failure("log_capture_handles"),
    empty = Result.failure("log_capture_empty"), batch = Result.failure("stale_log_batch"),
    unknown = Result.failure("log_capture_unknown"),
    routed = Result.failure("log_capture_routed"),
    limited = Result.failure("rate_limited"),
    recordCapacity = Result.failure("log_capture_record_capacity"),
    lifecycle = Result.failure("log_capture_lifecycle_owned"),
    lifecycleIdentity = Result.failure("invalid_log_capture_lifecycle"),
}

--- Initializes already reserved cold storage and dedicated diagnostic ownership.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function Capture:_initialize(parent)
    if self._fanout then
        Fanout._attach(self._fanout, self)
        self._fanoutAttached = true
        if self._fanout._lastSequence ~= nil then self._nextSequence = self._fanout._lastSequence + 1 end
    end
    self.logger = LoggerFactory.derive(parent, "LogCapture")
    self._clock = GuardedClock:new({ source = self._source, logger = self.logger })
    if not self._fanout then
        local ok, queue = pcall(Ring.new, Ring, {
            budget = self._budget, logger = self.logger,
            capacity = self._maximumRecords, maximumBytes = self._maximumBytes,
        })
        if not ok then
            if Class.isInstance(queue, Ring) then self._queue = queue end
            error("log_capture_queue_initialization_failed", 2)
        end
        self._queue = queue
    end
end

--- Reserves capture capacity without sampling time, starting output or freezing format configuration.
--- @param options SyncLogCaptureOptions Fixed capacity, clock, identity and optional policy.
--- @return SyncLogCapture capture Dedicated empty capture owner.
function Capture:new(options)
    Declaration.plain(options)
    for key in next, options do
        assert(key == "budget" or key == "clock" or key == "streamId" or key == "privacy"
            or key == "logger" or key == "level" or key == "maximumRecords"
            or key == "maximumBytes" or key == "fanout", "invalid_log_capture_option")
    end
    local budget, source = options.budget, Clock.validate(options.clock)
    assert(Class.isInstance(budget, Budget), "invalid_log_capture_budget")
    assert(Record._validStream(options.streamId), "invalid_log_stream")
    local fanout = options.fanout
    if fanout ~= nil then
        assert(Class.isInstance(fanout, Fanout), "invalid_log_capture_fanout")
        assert(fanout._budget == budget and fanout._streamId == options.streamId, "log_fanout_scope_mismatch")
        assert(not fanout._closing and not fanout._busy and not fanout._captureOwner, "log_fanout_unavailable")
        assert(options.maximumRecords == nil and options.maximumBytes == nil, "invalid_routed_capture_limits")
    end
    local level = options.level
    if level == nil then level = "info" end
    assert(Declaration.isLevel(level), "invalid_log_level")
    local records, bytes = options.maximumRecords, options.maximumBytes
    if records == nil then records = limits:get("logCaptureRecords") end
    if bytes == nil then bytes = limits:get("logCaptureBytes") end
    assert(type(records) == "number" and records >= 4 and records <= limits:get("logCaptureRecords")
        and records % 1 == 0, "invalid_log_capture_record_limit")
    assert(type(bytes) == "number" and bytes >= 1 and bytes <= limits:get("logCaptureBytes")
        and bytes % 1 == 0, "invalid_log_capture_byte_limit")
    local privacy = options.privacy
    if privacy == nil then privacy = Privacy:new({}) end
    assert(Class.isInstance(privacy, Privacy), "invalid_log_privacy")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _source = source, _privacy = privacy, _streamId = options.streamId,
        _level = Capture._levels[level], _maximumRecords = records, _maximumBytes = bytes,
        _entries = {}, _entryCount = 0, _handles = 0, _nextSequence = 0,
        _fanout = fanout, _fanoutAttached = false, _busy = false, _closing = false, _disposed = false,
        _retiring = false,
    }, self)
    assert(Class.isInstance(owner, Capture), "invalid_log_capture_class")
    local admission = budget:reserve({ items = 1 + limits:get("logFamilyDescriptors"),
        bytes = limits:get("logDescriptorBytes") * limits:get("logFamilyDescriptors") })
    assert(admission.ok, "log_capture_capacity_unavailable")
    owner._capacity = admission.value
    if not pcall(Capture._initialize, owner, parent) then
        owner._closing, owner._fault = true, "log_capture_initialization_failed"
        if not pcall(Capture._retire, owner) then error(owner, 0) end
        error("log_capture_initialization_failed", 2)
    end
    return owner
end

--- Checks exact claimed lifecycle identity or the legacy unclaimed convention.
--- @param identity table? Candidate lifecycle identity; nil selects the unclaimed API.
--- @return boolean authorized Whether this caller may close or dispose the capture.
function Capture:_lifecycleAuthorized(identity)
    if self._lifecycle then return rawequal(self._lifecycle, identity) end
    return identity == nil
end

--- Claims exclusive close and disposal control without taking ownership of logger ports.
--- @param identity table Opaque borrowed lifecycle identity.
--- @return SyncResult result Claim, ownership, reentrancy, closed-state or fault evidence.
function Capture:claimLifecycle(identity)
    if self._disposed or self._retiring then return Capture._results.closed end
    if self._busy or (self._fanout and self._fanout._busy) then return Capture._results.busy end
    if type(identity) ~= "table" then return Capture._results.lifecycleIdentity end
    if self._lifecycle then
        if rawequal(self._lifecycle, identity) then return Capture._results.accepted end
        return Capture._results.lifecycle
    end
    if self._closing or (self._fanout and self._fanout._closing) then return Capture._results.closed end
    if self._fault or (self._clock and self._clock._fault) or (self._fanout and self._fanout._fault) then
        return Capture._results.unknown
    end
    self._lifecycle = identity
    return Capture._results.accepted
end

--- Releases the exact lifecycle identity unless retryable disposal has started.
--- @param identity table Exact currently claimed identity.
--- @return SyncResult result Release or retained-ownership refusal.
function Capture:releaseLifecycle(identity)
    if self._disposed then return Capture._results.closed end
    if self._busy or (self._fanout and self._fanout._busy) then return Capture._results.busy end
    if not self._lifecycle or not rawequal(self._lifecycle, identity) then return Capture._results.lifecycle end
    if self._retiring then return Capture._results.pending end
    self._lifecycle = nil
    return Capture._results.accepted
end

--- Allocates a validated independent port without retaining parents or game objects.
--- @param scope string Complete component path.
--- @param context SyncLogContext Flattened immutable context.
--- @return SyncCaptureLogger logger Active scoped handle.
function Capture:_logger(scope, context)
    assert(not self._closing and (not self._fanout or not self._fanout._closing), "logging_closed")
    assert(not self._busy, "log_capture_in_use")
    self._busy = true
    local ok, logger = pcall(Capture._makeLogger, self, scope, context)
    self._busy = false
    if not ok then error(logger, 0) end
    return logger
end

--- Validates and admits a port while the owner guard excludes allocation-time reentrancy.
--- @param scope string Complete component path.
--- @param context SyncLogContext Flattened immutable context.
--- @return SyncCaptureLogger logger Dedicated admitted port.
function Capture:_makeLogger(scope, context)
    assert(Record._validComponent(scope), "invalid_log_component")
    self._privacy:checkContext(context)
    assert(self._handles < limits:get("logCaptureLoggers"), "log_handle_capacity")
    return CaptureLogger._new(self, scope, context)
end

--- Creates a root scoped logger and captures its complete immutable context.
--- @param component string Fixed ASCII component segment.
--- @param context table? Initial scalar context; defaults to none.
--- @return SyncCaptureLogger logger Independently owned root port.
function Capture:getLogger(component, context)
    Declaration.validateName(component, false)
    return self:_logger(component, Context:new({ values = context }))
end

--- Interns one declaration with one aggregate rate owner across all scoped handles.
--- @param descriptor table Exact static declaration.
--- @return SyncCaptureEntry entry Shared declaration and rate owner.
function Capture:_register(descriptor)
    assert(not self._closing and (not self._fanout or not self._fanout._closing), "logging_closed")
    assert(not self._busy, "log_capture_in_use")
    self._busy = true
    local ok, entry = pcall(Capture._intern, self, descriptor)
    self._busy = false
    if not ok then error(entry, 0) end
    return entry
end

--- Captures metadata and retains any fenced partial rate owner for explicit cleanup retry.
--- @param descriptor table Exact static declaration.
--- @return SyncCaptureEntry entry Shared declaration and rate owner.
function Capture:_intern(descriptor)
    local declaration = Declaration:new(descriptor)
    self._privacy:checkDeclaration(declaration)
    local existing = self._entries[declaration.name]
    assert(not existing or existing.declaration:matches(declaration), "conflicting_log_site")
    if existing then return existing end
    assert(self._entryCount < limits:get("logFamilyDescriptors"), "log_descriptor_capacity")
    local entry = { declaration = declaration }
    self._entries[declaration.name] = entry
    self._entryCount = self._entryCount + 1
    local ok, bucket = pcall(Bucket.new, Bucket, {
        budget = self._budget, clock = self._clock, logger = self.logger, capacity = 20, rate = 10,
    })
    if not ok then
        if Class.isInstance(bucket, Bucket) then entry.bucket = bucket end
        self._closing, self._fault = true, "log_capture_site_initialization_failed"
        error("log_capture_site_initialization_failed", 2)
    end
    entry.bucket = bucket
    return entry
end

--- Reads cached severity/count availability without promising byte/rate admission or sampling time.
--- @param declaration SyncLogDeclaration Validated metadata.
--- @return boolean enabled Whether a capture attempt can currently be useful.
function Capture:_enabled(declaration)
    if self._closing or self._busy or self._nextSequence > limits:get("sequenceValue") then return false end
    if self._clock:getFault() then return false end
    if Capture._levels[declaration.level] < self._level then return false end
    if self._fanout then return Fanout._enabled(self._fanout, declaration.level) end
    local ceiling = self._maximumRecords
    if declaration.level ~= "error" then ceiling = math.floor(ceiling * 0.75) end
    local bytes = self._maximumBytes
    if declaration.level ~= "error" then bytes = math.floor(bytes * 0.75) end
    return self._queue:getCount() < ceiling and self._queue:getBytes() < bytes
end

--- Captures owned scalars, checks exact count/bytes and burns shared cached rate credit before enqueue.
--- @param entry SyncCaptureEntry Shared admitted site.
--- @param scope string Fixed component path.
--- @param context SyncLogContext Immutable inherited context.
--- @param values table? Declared values; defaults to none.
--- @return SyncResult result Capture admission, never output or durable acceptance.
function Capture:_capture(entry, scope, context, values)
    local now = self._clock:now()
    if now == nil then return Capture._results.clock end
    local updated = entry.bucket:update()
    if not updated then return Capture._results.clock end
    if entry.bucket:getAvailable() < 1 then return Capture._results.limited end
    local fields, fieldBytes = entry.declaration:captureValues(values)
    if fields == nil then return Capture._results.values end
    local bytes = Record._measureBase(self._streamId, entry.declaration, scope, context, fieldBytes)
    if bytes > limits:get("logRecordBytes") then return Capture._results.recordCapacity end
    if self._queue then
        local ceiling = self._maximumBytes
        if entry.declaration.level ~= "error" then ceiling = math.floor(ceiling * 0.75) end
        if bytes > ceiling - self._queue:getBytes() then return Capture._results.full end
    end
    local record = Record:new({
        streamId = self._streamId, sequence = self._nextSequence, declaration = entry.declaration,
        component = scope, context = context, values = fields, privacy = self._privacy, monotonicSeconds = now,
    })
    local routed
    if self._fanout then
        routed = Fanout._admitFrom(self._fanout, self, record)
        if not routed.ok then
            if routed.error == "log_fanout_unknown" then
                self._closing, self._fault = true, "log_capture_fanout_unknown"
                self._nextSequence = self._nextSequence + 1
            end
            return routed
        end
    end
    local consumed, reason = entry.bucket:tryConsume(1)
    if not consumed then
        if routed then
            self._closing, self._fault = true, "log_capture_rate_commit_failed"
            self._nextSequence = self._nextSequence + 1
            return Result.failure("log_capture_unknown", routed.value)
        end
        return Result.failure(reason)
    end
    if self._queue then assert(self._queue:push(record, record:getScalarBytes()).ok, "log_capture_storage_failed") end
    self._nextSequence = self._nextSequence + 1
    return routed or Capture._results.accepted
end

--- Guards synchronous active capture and contains opaque failures without retaining error objects.
--- @param entry SyncCaptureEntry Shared admitted site.
--- @param scope string Fixed component path.
--- @param context SyncLogContext Immutable inherited context.
--- @param values table? Declared values; defaults to none.
--- @return SyncResult result Explicit capture outcome.
function Capture:_emit(entry, scope, context, values)
    if self._closing then return Capture._results.closed end
    if self._busy then return Capture._results.busy end
    if Capture._levels[entry.declaration.level] < self._level then return Capture._results.filtered end
    if self._clock:getFault() then return Capture._results.clock end
    if self._nextSequence > limits:get("sequenceValue") then return Capture._results.exhausted end
    if self._fanout and self._fanout._closing then return Capture._results.closed end
    if self._fanout and self._fanout._busy then return Capture._results.busy end
    if not self:_enabled(entry.declaration) then return Capture._results.full end
    self._busy = true
    local ok, result = pcall(Capture._capture, self, entry, scope, context, values)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_capture_admission_failed"
        return Capture._results.unknown
    end
    return result
end

--- Copies the oldest bounded immutable batch without consuming or claiming downstream acceptance.
--- @return SyncResult result Immutable batch or empty/busy/closed failure.
function Capture:peekBatch()
    if self._disposed then return Capture._results.closed end
    if self._fanout then return Capture._results.routed end
    if self._busy then return Capture._results.busy end
    if self._queue:getCount() == 0 then return Capture._results.empty end
    self._busy = true
    local ok, batch = pcall(Capture._peek, self)
    self._busy = false
    if not ok then return Capture._results.failed end
    return Result.success(batch)
end

--- Builds a bootstrap-bounded prefix using immutable record references only.
--- @return SyncLogRecordBatch batch Nonempty copied prefix.
function Capture:_peek()
    local records, bytes = {}, 0
    for index = 1, math.min(self._queue:getCount(), limits:get("logBatchRecords")) do
        local record, cost = self._queue:peekAt(index)
        if cost > limits:get("logBatchBytes") - bytes then break end
        records[#records + 1], bytes = record, bytes + cost
    end
    return Batch:new(records)
end

--- Releases only an exact current prefix after the caller has explicitly taken responsibility.
--- @param batch SyncLogRecordBatch Previously peeked prefix; release is not a delivery acknowledgment.
--- @return SyncResult result Exact-prefix release, or unchanged stale/busy/closed failure.
function Capture:releaseBatch(batch)
    if self._disposed then return Capture._results.closed end
    if self._fanout then return Capture._results.routed end
    if self._busy then return Capture._results.busy end
    self._busy = true
    local ok, result = pcall(Capture._releaseBatch, self, batch)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_capture_release_failed"
        return Capture._results.unknown
    end
    return result
end

--- Preflights the complete identity prefix before releasing any queue ownership.
--- @param batch SyncLogRecordBatch Candidate immutable prefix.
--- @return SyncResult result Complete release or unchanged stale-prefix failure.
function Capture:_releaseBatch(batch)
    if not Class.isInstance(batch, Batch) or batch:getCount() > self._queue:getCount() then
        return Capture._results.batch
    end
    for index = 1, batch:getCount() do
        if self._queue:peekAt(index) ~= batch:getRecord(index) then return Capture._results.batch end
    end
    for _ = 1, batch:getCount() do self._queue:pop() end
    return Capture._results.accepted
end

--- Permanently seals admission while keeping pending records readable and releasable.
--- @param identity table? Exact claimed lifecycle identity, or nil while unclaimed.
--- @return SyncResult result Successful seal or reentrant refusal.
function Capture:close(identity)
    if self._disposed then return Capture._results.accepted end
    if self._retiring then return Capture._results.closed end
    if self._busy then return Capture._results.busy end
    if not Capture._lifecycleAuthorized(self, identity) then return Capture._results.lifecycle end
    self._closing = true
    return Capture._results.accepted
end

--- Reads a passive caller-owned local status without advancing time or exposing retained records.
--- @return SyncLogCaptureStatus status Caller-owned passive local observations.
function Capture:status()
    local records, bytes = 0, 0
    if self._queue then records, bytes = self._queue:getCount(), self._queue:getBytes()
    elseif self._fanout then records, bytes = Fanout._totals(self._fanout) end
    local closing = self._closing or (self._fanout and self._fanout._closing)
    return {
        state = self._disposed and "disposed" or (closing and "closing" or "open"),
        records = records, bytes = bytes,
        handles = self._handles, nextSequence = self._nextSequence,
        fault = self._fault or (self._fanout and self._fanout._fault) or (self._clock and self._clock:getFault()),
        lifecycleClaimed = self._lifecycle ~= nil, retiring = self._retiring,
    }
end

--- Retires only owned resources in retryable order, leaving borrowed budget/source alive.
--- @return nil
function Capture:_retire()
    for _, entry in next, self._entries do
        if entry.bucket then
            assert(entry.bucket:dispose().ok, "log_capture_bucket_disposal_failed")
            entry.bucket = nil
        end
    end
    self._entries, self._entryCount = {}, 0
    if self._queue then
        assert(self._queue:dispose().ok, "log_capture_queue_disposal_failed")
        self._queue = nil
    end
    if self._clock then self._clock:dispose(); self._clock = nil end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._capacity then
        assert(self._capacity:release().ok, "log_capture_reservation_release_failed")
        self._capacity = nil
    end
    if self._fanoutAttached then
        Fanout._detach(self._fanout, self)
        self._fanoutAttached = false
    end
    self._fanout = nil
    self._source = nil
    self._budget = nil
    self._lifecycle, self._retiring, self._disposed = nil, false, true
end

--- Refuses to discard live ports or pending records and retries failed owned cleanup explicitly.
--- @param identity table? Exact claimed lifecycle identity, or nil while unclaimed.
--- @return SyncResult result Complete disposal or explicit pending/handle/busy/cleanup refusal.
function Capture:dispose(identity)
    if self._disposed then return Capture._results.accepted end
    if self._busy then return Capture._results.busy end
    if not Capture._lifecycleAuthorized(self, identity) then return Capture._results.lifecycle end
    if self._handles > 0 then return Capture._results.handles end
    if self._queue and self._queue:getCount() > 0 then return Capture._results.pending end
    self._closing, self._busy, self._retiring = true, true, true
    local ok = pcall(Capture._retire, self)
    self._busy = false
    if not ok then return Capture._results.cleanup end
    return Capture._results.accepted
end

return Capture
