--- Provides a bounded non-evicting FIFO with cold reserved capacity and reusable slots.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")

--- @class SyncRingStorage
--- @field values table<integer, any> Preinitialized reusable value slots.
--- @field costs integer[] Preinitialized accounted byte costs.

--- @class SyncRingBuffer
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _storage SyncRingStorage|false Owned storage, false after retirement.
--- @field private _capacity integer Reserved slot count.
--- @field private _maximumBytes integer Reserved accounted payload capacity.
--- @field private _count integer Current queued items.
--- @field private _bytes integer Current accounted payload bytes.
--- @field private _head integer Next occupied slot.
--- @field private _tail integer Next free slot.
--- @field private _reservation SyncReservation? Cold capacity capability, absent after disposal.
--- @field private _closing boolean Whether cleanup has permanently fenced queue access.
--- @field private _busy boolean Whether owned cleanup is active.
--- @field private _disposed boolean Whether this queue has retired.
--- @field private _results table<string, SyncResult> Shared immutable admission outcomes.
local RingBuffer = Class.define("SyncRingBuffer")
RingBuffer._results = {
    accepted = Result.success(),
    full = Result.failure("queue_full"),
    closed = Result.failure("queue_closed"),
    item = Result.failure("invalid_queue_item"),
    cost = Result.failure("invalid_queue_cost"),
    inUse = Result.failure("queue_in_use"),
    cleanup = Result.failure("queue_disposal_failed"),
}

--- Initializes already reserved storage before acquiring its dedicated logger.
--- @param queue SyncRingBuffer Cold queue being constructed.
--- @param parentLogger SyncLogger Validated logging parent.
--- @return nil
function RingBuffer._initialize(queue, parentLogger)
    local storage = assert(queue._storage, "queue_storage_missing")
    for index = 1, queue._capacity do
        storage.values[index], storage.costs[index] = false, 0
    end
    queue.logger = LoggerFactory.derive(parentLogger, "RingBuffer")
end

--- Reserves all slots/bytes before initializing a queue without runtime eviction.
--- @param options table Budget, capacity, maximumBytes and optional parent logger.
--- @return SyncRingBuffer queue Dedicated bounded FIFO.
function RingBuffer:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_queue_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "maximumBytes" or key == "logger", "invalid_queue_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_queue_budget")
    local capacity, maximumBytes = options.capacity, options.maximumBytes
    assert(type(capacity) == "number" and capacity >= 1 and capacity <= Limits.bootstrap():get("ringItems")
        and capacity % 1 == 0, "invalid_queue_capacity")
    assert(type(maximumBytes) == "number" and maximumBytes >= 0
        and maximumBytes <= 281474976710655 and maximumBytes % 1 == 0, "invalid_queue_byte_limit")
    local parentLogger = options.logger
    if parentLogger == nil then parentLogger = options.budget.logger end
    Logger.validate(parentLogger)
    local queue = setmetatable({
        _storage = { values = {}, costs = {} }, _capacity = capacity, _maximumBytes = maximumBytes,
        _count = 0, _bytes = 0, _head = 1, _tail = 1, _closing = false, _busy = false, _disposed = false,
    }, self)
    assert(Class.isInstance(queue, RingBuffer), "invalid_queue_class")
    local admission = options.budget:reserve({ items = capacity, bytes = maximumBytes })
    assert(admission.ok, "queue_capacity_unavailable")
    queue._reservation = admission.value
    local initialized = pcall(RingBuffer._initialize, queue, parentLogger)
    if not initialized then
        queue._closing = true
        if not pcall(RingBuffer._retire, queue) then error(queue, 0) end
        error("queue_initialization_failed", 2)
    end
    return queue
end

--- Admits a reference without eviction, conversion or allocating a receipt per item.
--- @param value any Non-nil value; callers retain responsibility for mutable payloads.
--- @param bytes integer Accounted bytes, at least the length of a string value.
--- @return SyncResult result Shared success or explicit unchanged-queue failure.
function RingBuffer:push(value, bytes)
    if self._closing then return RingBuffer._results.closed end
    if value == nil then return RingBuffer._results.item end
    if type(bytes) ~= "number" or bytes < 0 or bytes > 281474976710655 or bytes % 1 ~= 0
        or (type(value) == "string" and bytes < #value) then
        return RingBuffer._results.cost
    end
    if self._count == self._capacity or bytes > self._maximumBytes - self._bytes then
        return RingBuffer._results.full
    end
    local storage = assert(self._storage, "queue_storage_missing")
    storage.values[self._tail], storage.costs[self._tail] = value, bytes
    self._tail = self._tail % self._capacity + 1
    self._count, self._bytes = self._count + 1, self._bytes + bytes
    return RingBuffer._results.accepted
end

--- Captures an exclusively owned queue's tail accounting before a guarded append group.
--- @return integer tail Next free slot before the group.
--- @return integer count Occupied slots before the group.
--- @return integer bytes Accounted bytes before the group.
function RingBuffer:_appendCheckpoint()
    return self._tail, self._count, self._bytes
end

--- Restores a guarded append group whose entire possible suffix was initially free.
--- @param tail integer Captured next free slot.
--- @param count integer Captured occupied slot count.
--- @param bytes integer Captured accounted byte count.
--- @param attempts integer Maximum slots the group could have touched.
--- @return nil
function RingBuffer:_rollbackAppends(tail, count, bytes, attempts)
    assert(attempts >= 0 and attempts <= self._capacity - count, "invalid_queue_append_rollback")
    local storage = assert(self._storage, "queue_storage_missing")
    local position = tail
    for _ = 1, attempts do
        storage.values[position], storage.costs[position] = false, 0
        position = position % self._capacity + 1
    end
    self._tail, self._count, self._bytes = tail, count, bytes
end

--- Removes one oldest item and clears its retained reference.
--- @return any value Oldest value, including false, or nil when empty/closed.
--- @return integer? bytes Removed item's accounted bytes, absent when empty/closed.
--- @return string? reason queue_closed after disposal, absent for an empty open queue.
function RingBuffer:pop()
    if self._closing then return nil, nil, "queue_closed" end
    if self._count == 0 then return nil end
    local storage = assert(self._storage, "queue_storage_missing")
    local value, bytes = storage.values[self._head], storage.costs[self._head]
    storage.values[self._head], storage.costs[self._head] = false, 0
    self._head = self._head % self._capacity + 1
    self._count, self._bytes = self._count - 1, self._bytes - bytes
    return value, bytes
end

--- Inspects the oldest item without consuming or progressing the queue.
--- @return any value Oldest value, including false, or nil when empty/closed.
--- @return integer? bytes Oldest item's accounted bytes.
--- @return string? reason queue_closed after disposal.
function RingBuffer:peek()
    if self._closing then return nil, nil, "queue_closed" end
    if self._count == 0 then return nil end
    local storage = assert(self._storage, "queue_storage_missing")
    return storage.values[self._head], storage.costs[self._head]
end

--- Inspects one occupied FIFO-relative slot without consuming or rotating storage.
--- @param index integer One-based index from the oldest occupied slot.
--- @return any value Retained value, including false; absent on invalid/closed access.
--- @return integer? bytes Accounted cost; absent on invalid/closed access.
--- @return string? reason Stable invalid_queue_index or queue_closed failure.
function RingBuffer:peekAt(index)
    if self._closing then return nil, nil, "queue_closed" end
    if type(index) ~= "number" or index < 1 or index > self._count or index % 1 ~= 0 then
        return nil, nil, "invalid_queue_index"
    end
    local storage = assert(self._storage, "queue_storage_missing")
    local position = (self._head + index - 2) % self._capacity + 1
    return storage.values[position], storage.costs[position]
end

--- Reads the queued item count without progress.
--- @return integer count Queued items.
function RingBuffer:getCount()
    return self._count
end

--- Reads accounted queued payload bytes, not a Lua/native heap measurement.
--- @return integer bytes Current accounted bytes.
function RingBuffer:getBytes()
    return self._bytes
end

--- Releases already empty queue resources in retryable ownership order.
--- @return nil
function RingBuffer:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "queue_reservation_release_failed")
        self._reservation = nil
    end
    self._storage, self._disposed = false, true
end

--- Retires only an empty queue, preserving reservations until cleanup succeeds.
--- @return SyncResult result Success, queue_in_use or retryable queue_disposal_failed.
function RingBuffer:dispose()
    if self._disposed then return RingBuffer._results.accepted end
    if self._busy or self._count ~= 0 then return RingBuffer._results.inUse end
    self._closing, self._busy = true, true
    local ok = pcall(RingBuffer._retire, self)
    self._busy = false
    if not ok then return RingBuffer._results.cleanup end
    return RingBuffer._results.accepted
end

return RingBuffer
