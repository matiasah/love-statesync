--- Retains bounded structured log history with explicit overwrite gaps and nonprogressing paged snapshots.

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
local maximum = limits:get("sequenceValue")

--- @class SyncLogHistoryPage
--- @field streamId string Fixed retained stream generation.
--- @field records table[] Caller-owned mutable canonical snapshots, not retained record objects.
--- @field nextSequence integer? Last copied sequence, or the supplied cursor when no records follow.
--- @field oldestSequence integer? Oldest retained sequence; absent for empty history.
--- @field newestSequence integer? Latest admitted sequence; absent before first admission.
--- @field overwritten integer Saturating count of records evicted from completed history.
--- @field overwrittenSaturated boolean Whether exact overwrite counting exceeded the safe counter ceiling.
--- @field gap boolean Whether the cursor precedes the retained sequence floor by more than one.
--- @field hasMore boolean Whether further retained records follow this page.
--- @field bytes integer Logical canonical bytes copied, not encoded/deep/native size.

--- @class SyncLogHistoryStatus
--- @field state "open"|"closing"|"disposed" Local ownership state.
--- @field busy boolean Whether an append, snapshot or cleanup is active.
--- @field streamId string Fixed retained stream generation.
--- @field records integer Current retained record count.
--- @field bytes integer Current retained logical canonical bytes.
--- @field maximumRecords integer Reserved record ceiling.
--- @field maximumBytes integer Reserved logical byte ceiling.
--- @field oldestSequence integer? Oldest retained sequence.
--- @field newestSequence integer? Latest admitted sequence.
--- @field overwritten integer Saturating overwrite count.
--- @field overwrittenSaturated boolean Whether overwrite precision is exhausted.
--- @field fault string? Last safe internal failure code, never a caught object or payload.

--- @class SyncLogHistory
--- @field protected logger SyncLogger? Dedicated diagnostic owner, absent before initialization/after retirement.
--- @field private _streamId string Fixed reviewed stream generation.
--- @field private _maximumRecords integer Reserved completed-history slots.
--- @field private _maximumBytes integer Reserved logical canonical byte capacity.
--- @field private _queue SyncRingBuffer? Owned fixed storage, absent before initialization/after retirement.
--- @field private _capacity SyncReservation? Owned cold component item.
--- @field private _lastSequence integer? Last admitted sequence, never reset or silently wrapped.
--- @field private _overwritten integer Saturating overwritten-record count.
--- @field private _saturated boolean Whether overwrite count precision has been exhausted.
--- @field private _busy boolean Reentrancy guard shared by mutation and snapshot operations.
--- @field private _closing boolean Whether admission has been fenced.
--- @field private _disposed boolean Whether all owned resources retired.
--- @field private _fault string? Safe latched boundary failure.
--- @field private _results table<string, SyncResult> Shared finite runtime outcomes.
local History = Class.define("SyncLogHistory")
History._results = {
    accepted = Result.success(), closed = Result.failure("logging_closed"),
    busy = Result.failure("log_history_in_use"), record = Result.failure("invalid_log_record"),
    batch = Result.failure("invalid_log_record_batch"),
    stream = Result.failure("log_history_stream"), order = Result.failure("log_history_order"),
    capacity = Result.failure("log_history_record_capacity"), page = Result.failure("invalid_log_history_page"),
    pageCapacity = Result.failure("log_history_page_capacity"), failed = Result.failure("log_history_failed"),
    cleanup = Result.failure("log_history_disposal_failed"),
}

--- Checks a finite positive integer within a qualified bound.
--- @param value any Candidate count or logical byte limit.
--- @param ceiling integer Maximum admitted value.
--- @return boolean valid Whether the value is admitted without coercion.
function History._positive(value, ceiling)
    return type(value) == "number" and value >= 1 and value <= ceiling and value % 1 == 0
end

--- Initializes already-admitted owned diagnostic and ring resources without retaining constructor inputs.
--- @param owner SyncLogHistory Cold owner.
--- @param budget SyncBudget Borrowed resource scope.
--- @param parent SyncLogger Validated logging parent.
--- @return nil
function History._initialize(owner, budget, parent)
    owner.logger = LoggerFactory.derive(parent, "LogHistory")
    local ok, queue = pcall(Ring.new, Ring, {
        budget = budget, logger = owner.logger, capacity = owner._maximumRecords, maximumBytes = owner._maximumBytes,
    })
    if not ok then
        if Class.isInstance(queue, Ring) then owner._queue = queue end
        error("log_history_queue_initialization_failed", 2)
    end
    owner._queue = queue
end

--- Reserves fixed history capacity; failed cleanup throws the fenced owner for explicit retry.
--- @param options table Required budget/streamId and optional logger/maximumRecords/maximumBytes.
--- @return SyncLogHistory history Empty dedicated structured-history owner.
function History:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_log_history_options")
    for key in next, options do
        assert(key == "budget" or key == "streamId" or key == "logger" or key == "maximumRecords"
            or key == "maximumBytes", "invalid_log_history_option")
    end
    local budget, streamId, parent = options.budget, options.streamId, options.logger
    local records, bytes = options.maximumRecords, options.maximumBytes
    if records == nil then records = limits:get("logHistoryRecords") end
    if bytes == nil then bytes = limits:get("logHistoryBytes") end
    assert(Class.isInstance(budget, Budget), "invalid_log_history_budget")
    assert(Record._validStream(streamId), "invalid_log_stream")
    assert(History._positive(records, limits:get("logHistoryRecords")), "invalid_log_history_record_limit")
    assert(History._positive(bytes, limits:get("logHistoryBytes")), "invalid_log_history_byte_limit")
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _streamId = streamId, _maximumRecords = records, _maximumBytes = bytes,
        _overwritten = 0, _saturated = false, _busy = false, _closing = false, _disposed = false,
    }, self)
    assert(Class.isInstance(owner, History), "invalid_log_history_class")
    local admission = budget:reserve({ items = 1 })
    assert(admission.ok, "log_history_capacity_unavailable")
    owner._capacity = admission.value
    if not pcall(History._initialize, owner, budget, parent) then
        owner._closing, owner._fault = true, "log_history_initialization_failed"
        if not pcall(History._retire, owner) then error(owner, 0) end
        error("log_history_initialization_failed", 2)
    end
    return owner
end

--- Retains an already admitted record, evicting only this owner's completed history.
--- @param record SyncLogRecord Prevalidated immutable record in increasing local sequence.
--- @param bytes integer Validated logical cost that fits an empty history.
--- @return nil
function History:_retain(record, bytes)
    local queue = assert(self._queue, "log_history_storage_missing")
    while queue:getCount() == self._maximumRecords or bytes > self._maximumBytes - queue:getBytes() do
        assert(queue:pop() ~= nil, "log_history_storage_invalid")
        if self._overwritten < maximum then self._overwritten = self._overwritten + 1
        else self._saturated = true end
    end
    assert(queue:push(record, bytes).ok, "log_history_storage_failed")
    self._lastSequence = record.sequence
end

--- Appends one checked immutable record, evicting only completed history when required.
--- @param record SyncLogRecord Captured sanitized record; no raw values or policy callbacks are accepted.
--- @return SyncResult result History admission, not durable delivery or route lifecycle completion.
function History:_append(record)
    if not Class.isInstance(record, Record) then return History._results.record end
    if record.streamId ~= self._streamId then return History._results.stream end
    if self._lastSequence ~= nil and record.sequence <= self._lastSequence then return History._results.order end
    local bytes = record:getScalarBytes()
    if bytes > self._maximumBytes then return History._results.capacity end
    History._retain(self, record, bytes)
    return History._results.accepted
end

--- Contains unexpected append exceptions without retaining objects or acknowledging a partial operation.
--- @param record SyncLogRecord Candidate immutable record.
--- @return SyncResult result Accepted history retention or explicit unchanged-input/internal failure.
function History:append(record)
    if self._closing then return History._results.closed end
    if self._busy then return History._results.busy end
    self._busy = true
    local ok, result = pcall(History._append, self, record)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_history_append_failed"
        return History._results.failed
    end
    return result
end

--- Preflights the entire immutable batch before any completed-history eviction.
--- @param batch SyncLogRecordBatch Candidate captured batch.
--- @return SyncResult result Complete history admission or unchanged-input rejection.
function History:_appendBatch(batch)
    if not Class.isInstance(batch, Batch) then return History._results.batch end
    if batch.streamId ~= self._streamId then return History._results.stream end
    if self._lastSequence ~= nil and batch.firstSequence <= self._lastSequence then return History._results.order end
    if batch:getMaximumRecordBytes() > self._maximumBytes then return History._results.capacity end
    for index = 1, batch:getCount() do
        local record = batch:getRecord(index)
        History._retain(self, record, record:getScalarBytes())
    end
    return History._results.accepted
end

--- Admits a whole bounded batch with guarded reads and explicit fencing on unexpected partial failure.
--- @param batch SyncLogRecordBatch Immutable ordered structured input.
--- @return SyncResult result Retention admission, never an async/durable/other-route completion guarantee.
function History:appendBatch(batch)
    if self._closing then return History._results.closed end
    if self._busy then return History._results.busy end
    self._busy = true
    local ok, result = pcall(History._appendBatch, self, batch)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_history_batch_failed"
        return History._results.failed
    end
    return result
end

--- Copies a bounded page while all source storage remains guarded against reentrant mutation.
--- @param after integer? Exclusive sequence cursor; nil starts at the retained floor.
--- @param count integer Maximum copied records.
--- @param bytes integer Maximum copied logical bytes.
--- @return SyncResult result Independent canonical page or explicit first-record page-capacity failure.
function History:_snapshot(after, count, bytes)
    local queue = assert(self._queue, "log_history_storage_missing")
    local oldest = queue:peek()
    local floor = oldest and oldest.sequence
    local page = {
        streamId = self._streamId, records = {}, nextSequence = after, oldestSequence = floor,
        newestSequence = self._lastSequence, overwritten = self._overwritten,
        overwrittenSaturated = self._saturated, gap = after ~= nil and floor ~= nil and after < floor - 1,
        hasMore = false, bytes = 0,
    }
    for index = 1, queue:getCount() do
        local record, cost = queue:peekAt(index)
        if after == nil or record.sequence > after then
            if #page.records == count or cost > bytes - page.bytes then
                if #page.records == 0 then return History._results.pageCapacity end
                page.hasMore = true
                break
            end
            page.records[#page.records + 1] = record:toTable()
            page.bytes, page.nextSequence = page.bytes + cost, record.sequence
        end
    end
    return Result.success(page)
end

--- Reads caller-owned bounded snapshots without consuming history or driving clocks/adapters.
--- @param options table? Exclusive afterSequence with required matching streamId, limit and maximumBytes; defaults to floor/64/65536.
--- @return SyncResult result Independent page or explicit validation/capacity/lifecycle failure.
function History:readPage(options)
    if self._closing then return History._results.closed end
    if self._busy then return History._results.busy end
    local after, stream, count, bytes = nil, nil, limits:get("logHistoryPageRecords"), limits:get("logHistoryPageBytes")
    if options ~= nil then
        if type(options) ~= "table" or getmetatable(options) ~= nil then return History._results.page end
        for key in next, options do
            if key ~= "afterSequence" and key ~= "streamId" and key ~= "limit" and key ~= "maximumBytes" then
                return History._results.page
            end
        end
        after, stream = options.afterSequence, options.streamId
        if options.limit ~= nil then count = options.limit end
        if options.maximumBytes ~= nil then bytes = options.maximumBytes end
    end
    if (after ~= nil and (type(after) ~= "number" or after < 0 or after > maximum or after % 1 ~= 0 or stream == nil))
        or (stream ~= nil and not Record._validStream(stream))
        or not History._positive(count, limits:get("logHistoryPageRecords"))
        or not History._positive(bytes, limits:get("logHistoryPageBytes")) then return History._results.page end
    if stream ~= nil and stream ~= self._streamId then return History._results.stream end
    self._busy = true
    local ok, result = pcall(History._snapshot, self, after, count, bytes)
    self._busy = false
    if not ok then
        self._closing, self._fault = true, "log_history_snapshot_failed"
        return History._results.failed
    end
    return result
end

--- Reports cached resource/retention state without sampling time or consuming records.
--- @return SyncLogHistoryStatus status Independent safe status snapshot.
function History:status()
    local queue = self._queue
    local oldest = queue and queue:peek()
    return {
        state = self._disposed and "disposed" or (self._closing and "closing" or "open"), busy = self._busy,
        streamId = self._streamId, records = queue and queue:getCount() or 0, bytes = queue and queue:getBytes() or 0,
        maximumRecords = self._maximumRecords, maximumBytes = self._maximumBytes,
        oldestSequence = oldest and oldest.sequence, newestSequence = self._lastSequence,
        overwritten = self._overwritten, overwrittenSaturated = self._saturated, fault = self._fault,
    }
end

--- Drops owned completed history and retires diagnostics before releasing all cold admission.
--- @return nil
function History:_retire()
    if self._queue then
        while self._queue:getCount() > 0 do self._queue:pop() end
        assert(self._queue:dispose().ok, "log_history_storage_disposal_failed")
        self._queue = nil
    end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._capacity then
        assert(self._capacity:release().ok, "log_history_reservation_release_failed")
        self._capacity = nil
    end
    self._disposed = true
end

--- Fences new work and retries incomplete owned cleanup without closing any borrowed parent.
--- @return SyncResult result Complete retirement, active-operation refusal or retained cleanup failure.
function History:dispose()
    if self._disposed then return History._results.accepted end
    if self._busy then return History._results.busy end
    self._closing, self._busy = true, true
    local ok = pcall(History._retire, self)
    self._busy = false
    if not ok then
        self._fault = "log_history_disposal_failed"
        return History._results.cleanup
    end
    return History._results.accepted
end

return History
