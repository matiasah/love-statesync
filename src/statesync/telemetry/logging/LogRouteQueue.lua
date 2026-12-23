--- Retains one bounded ordered route of immutable canonical log records without performing output.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local Ring = require("statesync.core.RingBuffer")
local Record = require("statesync.telemetry.logging.LogRecord")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local limits = Limits.bootstrap()

--- @class SyncLogRouteQueueOptions
--- @field budget SyncBudget Borrowed resource admission scope.
--- @field streamId string Fixed generation shared by all admitted records.
--- @field logger SyncLogger? Diagnostic parent; defaults to the budget logger.
--- @field maximumRecords integer? Pending count ceiling, four through 1024; defaults to 1024.
--- @field maximumBytes integer? Pending logical byte ceiling, one through 1048576; defaults to 1048576.
--- @field maximumBatchRecords integer? Batch count ceiling, one through 64; defaults to 64.
--- @field maximumBatchBytes integer? Batch logical byte ceiling, one through 65536; defaults to 65536.
--- @field maximumRecordBytes integer? Individual logical byte ceiling, at most 8192 and batch bytes; defaults to their minimum.

--- @class SyncLogRouteQueueStatus
--- @field state "open"|"closing"|"disposed" Admission and ownership state.
--- @field records integer Pending records, including any peeked prefix.
--- @field bytes integer Pending logical canonical bytes.
--- @field lastSequence integer? Most recently admitted sequence, retained after draining.
--- @field fault string? Latched safe failure code.

--- @class SyncLogRouteQueue
--- @field protected logger SyncLogger? Dedicated diagnostic owner.
--- @field private _budget SyncBudget? Borrowed accounting scope.
--- @field private _capacity SyncReservation? Fixed component reservation.
--- @field private _queue SyncRingBuffer? Owned bounded pending storage.
--- @field private _streamId string Fixed local generation.
--- @field private _maximumRecords integer Pending slot ceiling.
--- @field private _maximumBytes integer Pending logical-byte ceiling.
--- @field private _batchRecords integer Maximum batch record count.
--- @field private _batchBytes integer Maximum batch logical bytes.
--- @field private _recordBytes integer Maximum individual record logical bytes.
--- @field private _lastSequence integer? Last successfully admitted sequence.
--- @field private _closing boolean Whether admission has permanently closed.
--- @field private _disposed boolean Whether owned cleanup completed.
--- @field private _busy boolean Whether a mutation or cleanup is active.
--- @field private _fault string? Latched safe internal failure.
--- @field private _results table<string, SyncResult> Shared finite outcomes.
--- @diagnostic disable-next-line: assign-type-mismatch
local RouteQueue = Class.define("SyncLogRouteQueue")
RouteQueue._results = {
    accepted = Result.success(), closed = Result.failure("log_route_closed"),
    busy = Result.failure("log_route_in_use"), record = Result.failure("invalid_log_route_record"),
    stream = Result.failure("log_route_stream"), order = Result.failure("log_route_order"),
    capacity = Result.failure("log_route_record_capacity"), full = Result.failure("log_route_full"),
    empty = Result.failure("log_route_empty"), batch = Result.failure("stale_log_batch"),
    pending = Result.failure("log_route_pending"), unknown = Result.failure("log_route_unknown"),
    cleanup = Result.failure("log_route_disposal_failed"), watermark = Result.failure("invalid_log_watermark"),
}

--- Validates a positive integral bounded limit without coercion.
--- @param value any Candidate limit.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether the value is within the supported limit.
function RouteQueue._validLimit(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Validates an optional captured sequence boundary without coercion.
--- @param watermark any Candidate inclusive boundary, or nil for an empty capture.
--- @return boolean valid Whether it is nil or an exact supported sequence.
function RouteQueue._validWatermark(watermark)
    return watermark == nil or (type(watermark) == "number" and watermark >= 0
        and watermark <= limits:get("sequenceValue") and watermark % 1 == 0)
end

--- Captures and validates related pending and destination batch limits together.
--- @param options table Plain already copied route options.
--- @return integer records Pending record ceiling.
--- @return integer bytes Pending logical byte ceiling.
--- @return integer batchRecords Destination batch record ceiling.
--- @return integer batchBytes Destination batch byte ceiling.
--- @return integer recordBytes Destination individual record ceiling.
function RouteQueue._captureLimits(options)
    local records, bytes = options.maximumRecords, options.maximumBytes
    local batchRecords, batchBytes = options.maximumBatchRecords, options.maximumBatchBytes
    if records == nil then records = limits:get("logCaptureRecords") end
    if bytes == nil then bytes = limits:get("logCaptureBytes") end
    if batchRecords == nil then batchRecords = limits:get("logBatchRecords") end
    if batchBytes == nil then batchBytes = limits:get("logBatchBytes") end
    assert(RouteQueue._validLimit(records, 4, limits:get("logCaptureRecords")), "invalid_log_route_record_limit")
    assert(RouteQueue._validLimit(bytes, 1, limits:get("logCaptureBytes")), "invalid_log_route_byte_limit")
    assert(RouteQueue._validLimit(batchRecords, 1, limits:get("logBatchRecords")), "invalid_log_route_batch_records")
    assert(RouteQueue._validLimit(batchBytes, 1, limits:get("logBatchBytes")), "invalid_log_route_batch_bytes")
    local recordBytes = options.maximumRecordBytes
    if recordBytes == nil then recordBytes = math.min(batchBytes, limits:get("logRecordBytes")) end
    assert(RouteQueue._validLimit(recordBytes, 1, math.min(batchBytes, limits:get("logRecordBytes"))),
        "invalid_log_route_record_bytes")
    return records, bytes, batchRecords, batchBytes, recordBytes
end

--- Allocates owned diagnostics and cold queue storage inside the cleanup boundary.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function RouteQueue:_initialize(parent)
    self.logger = LoggerFactory.derive(parent, "LogRouteQueue")
    local ok, queue = pcall(Ring.new, Ring, {
        budget = self._budget, logger = self.logger,
        capacity = self._maximumRecords, maximumBytes = self._maximumBytes,
    })
    if not ok then
        if Class.isInstance(queue, Ring) then self._queue = queue end
        error("log_route_storage_initialization_failed", 2)
    end
    self._queue = queue
end

--- Creates a bounded independent pending route without attaching an adapter or starting I/O.
--- @param options SyncLogRouteQueueOptions Budget, stream and fixed optional bounds.
--- @return SyncLogRouteQueue route Independently owned empty route queue.
function RouteQueue:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_log_route_options")
    for key in next, options do
        assert(key == "budget" or key == "streamId" or key == "logger" or key == "maximumRecords"
            or key == "maximumBytes" or key == "maximumBatchRecords" or key == "maximumBatchBytes"
            or key == "maximumRecordBytes", "invalid_log_route_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget), "invalid_log_route_budget")
    assert(Record._validStream(options.streamId), "invalid_log_stream")
    local records, bytes, batchRecords, batchBytes, recordBytes = RouteQueue._captureLimits(options)
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _streamId = options.streamId, _maximumRecords = records, _maximumBytes = bytes,
        _batchRecords = batchRecords, _batchBytes = batchBytes, _recordBytes = recordBytes,
        _closing = false, _disposed = false, _busy = false,
    }, self)
    assert(Class.isInstance(owner, RouteQueue), "invalid_log_route_class")
    local admission = budget:reserve({ items = 1 })
    assert(admission.ok, "log_route_capacity_unavailable")
    owner._capacity = admission.value
    if not pcall(RouteQueue._initialize, owner, parent) then
        owner._closing, owner._fault = true, "log_route_initialization_failed"
        if not pcall(RouteQueue._retire, owner) then error(owner, 0) end
        error("log_route_initialization_failed", 2)
    end
    return owner
end

--- Preflights and commits a single immutable canonical record while admission is guarded.
--- @param record SyncLogRecord Candidate already sanitized canonical record.
--- @return SyncResult result Explicit admitted or unchanged-queue refusal.
function RouteQueue:_admit(record)
    if not Class.isInstance(record, Record) then return RouteQueue._results.record end
    if record.streamId ~= self._streamId then return RouteQueue._results.stream end
    if self._lastSequence ~= nil and record.sequence <= self._lastSequence then return RouteQueue._results.order end
    local bytes = record:getScalarBytes()
    if bytes > self._recordBytes then return RouteQueue._results.capacity end
    local countLimit, byteLimit = self._maximumRecords, self._maximumBytes
    if record.level ~= "error" then
        countLimit, byteLimit = math.floor(countLimit * 0.75), math.floor(byteLimit * 0.75)
    end
    if self._queue:getCount() >= countLimit or bytes > byteLimit - self._queue:getBytes() then
        return RouteQueue._results.full
    end
    assert(self._queue:push(record, bytes).ok, "log_route_storage_failed")
    self._lastSequence = record.sequence
    return RouteQueue._results.accepted
end

--- Attempts one local route admission without implying delivery or another route's acceptance.
--- @param record SyncLogRecord Candidate immutable canonical record.
--- @return SyncResult result Local admission, explicit refusal, or uncertain fenced failure.
function RouteQueue:admit(record)
    if self._closing then return RouteQueue._results.closed end
    if self._busy then return RouteQueue._results.busy end
    self._busy = true
    local ok, result = pcall(RouteQueue._admit, self, record)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_route_admission_failed"
        return RouteQueue._results.unknown
    end
    return result
end

--- Copies the oldest compatible immutable prefix without releasing pending responsibility.
--- @param watermark integer? Inclusive sequence limit; defaults to no limit.
--- @return SyncLogRecordBatch? batch Nonempty bounded prefix, or nil if no record fits.
function RouteQueue:_peek(watermark)
    local records, bytes = {}, 0
    for index = 1, math.min(self._queue:getCount(), self._batchRecords) do
        local record, cost = self._queue:peekAt(index)
        if watermark ~= nil and record.sequence > watermark then break end
        if cost > self._batchBytes - bytes then break end
        records[#records + 1], bytes = record, bytes + cost
    end
    if #records == 0 then return nil end
    return Batch:new(records)
end

--- Peeks one pending prefix without advancing a destination or acknowledging delivery.
--- @return SyncResult result Immutable prefix or explicit empty, closed or fenced failure.
function RouteQueue:peekBatch()
    if self._disposed or not self._queue then return RouteQueue._results.closed end
    if self._busy then return RouteQueue._results.busy end
    if self._queue:getCount() == 0 then return RouteQueue._results.empty end
    self._busy = true
    local ok, batch = pcall(RouteQueue._peek, self)
    self._busy = false
    if not ok or not batch then
        self._closing, self._fault = true, "log_route_peek_failed"
        return RouteQueue._results.unknown
    end
    return Result.success(batch)
end

--- Verifies an empty bounded observation against the live head inside the route guard.
--- @param watermark integer Inclusive validated sequence boundary.
--- @return SyncLogRecordBatch? batch Exact nonempty prefix, or nil when the head is later.
function RouteQueue:_peekThrough(watermark)
    local batch = RouteQueue._peek(self, watermark)
    if batch == nil then
        local head = self._queue:peek()
        assert(Class.isInstance(head, Record) and head.sequence > watermark, "invalid_log_route_empty")
    else
        assert(Class.isInstance(batch, Batch), "invalid_log_route_batch")
        local count, bytes = batch:getCount(), batch:getBytes()
        assert(type(count) == "number" and count >= 1 and count <= self._batchRecords and count % 1 == 0
            and type(bytes) == "number" and bytes >= 0 and bytes <= self._batchBytes, "invalid_log_route_batch")
        local first, last, actualBytes = nil, nil, 0
        for index = 1, count do
            local record = batch:getRecord(index)
            local queued = self._queue:peekAt(index)
            assert(Class.isInstance(record, Record) and rawequal(record, queued)
                and record.streamId == self._streamId and record.sequence <= watermark
                and (last == nil or record.sequence > last), "invalid_log_route_batch")
            if first == nil then first = record.sequence end
            last, actualBytes = record.sequence, actualBytes + record:getScalarBytes()
        end
        assert(batch.streamId == self._streamId and batch.firstSequence == first
            and batch.lastSequence == last and actualBytes == bytes, "invalid_log_route_batch")
    end
    return batch
end

--- Peeks only records at or below a captured boundary without releasing responsibility.
--- @param watermark integer? Inclusive captured sequence, or nil for an empty capture.
--- @return SyncResult result Bounded prefix, no matching prefix, or explicit failure.
function RouteQueue:peekBatchThrough(watermark)
    if self._disposed or not self._queue then return RouteQueue._results.closed end
    if self._busy then return RouteQueue._results.busy end
    if not RouteQueue._validWatermark(watermark) then return RouteQueue._results.watermark end
    if watermark == nil or self._queue:getCount() == 0 then return RouteQueue._results.empty end
    self._busy = true
    local ok, batch = pcall(RouteQueue._peekThrough, self, watermark)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_route_peek_failed"
        return RouteQueue._results.unknown
    end
    if batch == nil then return RouteQueue._results.empty end
    return Result.success(batch)
end

--- Removes a prefix only after confirming every immutable record identity.
--- @param batch SyncLogRecordBatch Previously observed prefix.
--- @return SyncResult result Exact release or unchanged stale-prefix refusal.
function RouteQueue:_release(batch)
    if not Class.isInstance(batch, Batch) or batch:getCount() > self._queue:getCount() then
        return RouteQueue._results.batch
    end
    for index = 1, batch:getCount() do
        if self._queue:peekAt(index) ~= batch:getRecord(index) then return RouteQueue._results.batch end
    end
    for _ = 1, batch:getCount() do self._queue:pop() end
    return RouteQueue._results.accepted
end

--- Releases local responsibility for an exact prefix after the caller resolves downstream effects.
--- @param batch SyncLogRecordBatch Previously peeked prefix; release is not a delivery acknowledgment.
--- @return SyncResult result Complete release or explicit stale, closed, busy or uncertain failure.
function RouteQueue:releaseBatch(batch)
    if self._disposed or not self._queue then return RouteQueue._results.closed end
    if self._busy then return RouteQueue._results.busy end
    self._busy = true
    local ok, result = pcall(RouteQueue._release, self, batch)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_route_release_failed"
        return RouteQueue._results.unknown
    end
    return result
end

--- Permanently closes admission without discarding pending records.
--- @return SyncResult result Successful seal or reentrant refusal.
function RouteQueue:close()
    if self._busy then return RouteQueue._results.busy end
    self._closing = true
    return RouteQueue._results.accepted
end

--- Reports passive local ownership state without progressing a destination.
--- @return SyncLogRouteQueueStatus status Caller-owned status snapshot.
function RouteQueue:status()
    return {
        state = self._disposed and "disposed" or (self._closing and "closing" or "open"),
        records = self._queue and self._queue:getCount() or 0,
        bytes = self._queue and self._queue:getBytes() or 0,
        lastSequence = self._lastSequence, fault = self._fault,
    }
end

--- Retires owned resources in retryable order without touching borrowed parents.
--- @return nil
function RouteQueue:_retire()
    if self._queue then
        assert(self._queue:dispose().ok, "log_route_queue_disposal_failed")
        self._queue = nil
    end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._capacity then
        assert(self._capacity:release().ok, "log_route_reservation_release_failed")
        self._capacity = nil
    end
    self._budget, self._disposed = nil, true
end

--- Refuses implicit loss and retries cleanup after owned diagnostic failure.
--- @return SyncResult result Success or explicit pending, busy or retryable cleanup refusal.
function RouteQueue:dispose()
    if self._disposed then return RouteQueue._results.accepted end
    if self._busy then return RouteQueue._results.busy end
    if self._queue and self._queue:getCount() > 0 then return RouteQueue._results.pending end
    self._closing, self._busy = true, true
    local ok = pcall(RouteQueue._retire, self)
    self._busy = false
    if not ok then return RouteQueue._results.cleanup end
    return RouteQueue._results.accepted
end

return RouteQueue
