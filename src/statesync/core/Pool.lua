--- Provides preadmitted reusable slot capabilities with exact owner and loan-generation fencing.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local maximum = Limits.bootstrap():get("sequenceValue")

--- @class SyncPoolRecord
--- @field owner SyncPool|false Original owner, cleared after successful retirement.
--- @field index integer Immutable one-based caller-storage index.
--- @field generation integer Last issued loan generation, zero before first use.
--- @field borrowed boolean Whether the current generation is outstanding.

--- @class SyncPoolSlot
--- @field private _record SyncPoolRecord Private original-slot state, never reassigned.
--- @field private _fieldMeta table Shared class-method lookup.
local Slot = Class.define("SyncPoolSlot")
Slot._fieldMeta = { __index = Slot }

--- @class SyncPool
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Cold slot/owner admission.
--- @field private _records table<SyncPoolSlot, SyncPoolRecord> Exact owner-local capability index.
--- @field private _free (SyncPoolSlot|false)[] Cold reusable free-slot stack.
--- @field private _capacity integer Reserved slot count.
--- @field private _available integer Current free slots.
--- @field private _borrowed integer Outstanding loans.
--- @field private _nextGeneration integer Next never-reused owner-local loan generation.
--- @field private _closing boolean Whether cleanup has permanently fenced admission.
--- @field private _retiring boolean Whether an owned cleanup callback is active.
--- @field private _disposed boolean Whether all accounting/resources have retired.
--- @field private _results table<string, SyncResult> Shared finite return/retirement outcomes.
local Pool = Class.define("SyncPool")
Pool._results = {
    accepted = Result.success(), closed = Result.failure("pool_closed"),
    slot = Result.failure("invalid_pool_slot"), generation = Result.failure("invalid_pool_generation"),
    stale = Result.failure("stale_pool_lease"), busy = Result.failure("pool_in_use"),
    cleanup = Result.failure("pool_disposal_failed"),
}

--- Initializes already admitted metadata before deriving the sole external owned resource.
--- @param pool SyncPool Cold bounded owner.
--- @param parent SyncLogger Validated logging parent.
--- @return nil
function Pool._initialize(pool, parent)
    for index = 1, pool._capacity do
        local record = { owner = pool, index = index, generation = 0, borrowed = false }
        local slot = Slot._create(record)
        pool._records[slot] = record
        pool._free[pool._capacity - index + 1] = slot
    end
    pool.logger = LoggerFactory.derive(parent, "Pool")
end

--- Reserves cold index storage without creating or retaining feature-owned payloads.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options table Budget, capacity and optional logging parent.
--- @return SyncPool pool Dedicated reusable slot owner.
function Pool:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_pool_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "logger", "invalid_pool_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_pool_budget")
    local capacity = options.capacity
    assert(type(capacity) == "number" and capacity >= 1
        and capacity <= Limits.bootstrap():get("poolItems") and capacity % 1 == 0, "invalid_pool_capacity")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local pool = setmetatable({
        _records = {}, _free = {}, _capacity = capacity, _available = capacity, _borrowed = 0,
        _nextGeneration = 1, _closing = false, _retiring = false, _disposed = false,
    }, self)
    assert(Class.isInstance(pool, Pool), "invalid_pool_class")
    local admission = options.budget:reserve({ items = capacity + 1 })
    assert(admission.ok, "pool_capacity_unavailable")
    pool._reservation = admission.value
    local initialized = pcall(Pool._initialize, pool, parent)
    if not initialized then
        pool._closing, pool._retiring = true, true
        local retired = pcall(Pool._retire, pool)
        pool._retiring = false
        if not retired then error(pool, 0) end
        error("pool_initialization_failed", 2)
    end
    return pool
end

--- Borrows a preexisting slot and a captured scalar generation without allocating a lease.
--- @return SyncPoolSlot? slot Original immutable slot capability, absent on failure.
--- @return integer? generation Captured exact generation; retain it unchanged until return.
--- @return string? reason Stable closed/full/exhausted refusal, absent on success.
function Pool:acquire()
    if self._closing then return nil, nil, "pool_closed" end
    if self._available == 0 then return nil, nil, "pool_exhausted" end
    if self._nextGeneration > maximum then return nil, nil, "pool_generation_exhausted" end
    local slot = self._free[self._available]
    local record = assert(self._records[slot], "pool_slot_invariant")
    local generation = self._nextGeneration
    self._free[self._available] = false
    self._available, self._borrowed = self._available - 1, self._borrowed + 1
    self._nextGeneration = generation + 1
    record.generation, record.borrowed = generation, true
    return slot, generation
end

--- Returns only the exact current loan after its owner has cleared/reclaimed payload storage.
--- @param slot any Original slot capability from this pool.
--- @param generation any Captured generation returned by acquire, not a live resample.
--- @return SyncResult result Shared success or unchanged-pool owner/domain/stale refusal.
function Pool:release(slot, generation)
    if self._closing then return Pool._results.closed end
    local record = type(slot) == "table" and self._records[slot]
    if not record then return Pool._results.slot end
    if type(generation) ~= "number" or generation < 1 or generation > maximum or generation % 1 ~= 0 then
        return Pool._results.generation
    end
    if not record.borrowed or record.generation ~= generation then return Pool._results.stale end
    record.borrowed = false
    self._available, self._borrowed = self._available + 1, self._borrowed - 1
    self._free[self._available] = slot
    return Pool._results.accepted
end

--- Reads reserved capacity after construction or retirement without issuing loans.
--- @return integer capacity Stable original slot count.
function Pool:getCapacity()
    return self._capacity
end

--- Reads currently available slots without promising or progressing admission.
--- @return integer? count Free slots, absent after admission closes.
--- @return string? reason pool_closed after cleanup begins.
function Pool:getAvailable()
    if self._closing then return nil, "pool_closed" end
    return self._available
end

--- Reads outstanding loans without resetting or reclaiming any generation.
--- @return integer count Current borrowed slots.
function Pool:getInUse()
    return self._borrowed
end

--- Retires the diagnostic port before dropping accounting and capability owner references.
--- @return nil
function Pool:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "pool_reservation_release_failed")
    end
    for _, record in next, self._records do record.owner = false end
    self._records, self._free, self._available, self._reservation = {}, {}, 0, nil
    self._disposed = true
end

--- Requires all loans returned and fences failed owned cleanup for explicit retry.
--- @return SyncResult result Success or retained busy/cleanup failure.
function Pool:dispose()
    if self._disposed then return Pool._results.accepted end
    if self._retiring or self._borrowed ~= 0 then return Pool._results.busy end
    self._closing, self._retiring = true, true
    local retired = pcall(Pool._retire, self)
    self._retiring = false
    if not retired then return Pool._results.cleanup end
    return Pool._results.accepted
end

--- Creates one cold immutable capability without a global instance registry.
--- @param record SyncPoolRecord Private original-slot metadata.
--- @return SyncPoolSlot slot Stable capability reused with distinct captured generations.
function Slot._create(record)
    local state = setmetatable({ _record = record }, Slot._fieldMeta)
    return setmetatable({}, { __index = state, __newindex = Slot.__newindex, __metatable = Slot })
end

--- Reads the stable one-based index for separately owned record or struct-of-arrays storage.
--- @return integer index Original slot index, also available after retirement.
function Slot:getIndex()
    return self._record.index
end

--- Tests one captured loan without advancing allocation or reading a replacement generation.
--- @param generation integer Captured scalar generation from acquire.
--- @return boolean borrowed Whether this exact original slot generation remains borrowed.
function Slot:isBorrowed(generation)
    return self._record.borrowed and self._record.generation == generation
end

--- Rejects assignment to slot capabilities rather than exposing mutable lease fields.
--- @param _self SyncPoolSlot Target capability, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Slot.__newindex(_self, _key, _value)
    error("pool_slot_is_immutable", 2)
end

return Pool
