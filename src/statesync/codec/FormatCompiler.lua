--- Admits bounded codec plans and reuses compiler-local immutable signature plans.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Format = require("statesync.codec.Format")
local CompiledCodec = require("statesync.codec.CompiledCodec")
local maximumCachedPlans = Limits.bootstrap():get("formatPlanCacheEntries")

--- @class SyncFormatCompiler
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _budget SyncBudget Borrowed parent for transferred plan reservations.
--- @field private _reservation SyncReservation? Owned compiler-slot admission.
--- @field private _pendingReservation SyncReservation? Failed plan-construction admission awaiting cleanup.
--- @field private _cacheEntries table<integer, table|false>|false Bounded plans, false until first insertion.
--- @field private _cacheCount integer Number of retained signature plans.
--- @field private _cacheCursor integer Next round-robin replacement slot.
--- @field private _pendingCacheReservation SyncReservation|false Cache admission awaiting safe handoff.
--- @field private _pendingCodec SyncCompiledCodec|false Codec awaiting cleanup after cache failure.
--- @field private _disposed boolean Whether compile admission has permanently closed.
--- @field private _inUse boolean Whether constructor extension code or retirement is active.
--- @field private _closed SyncResult Shared closed rejection.
--- @field private _busy SyncResult Shared reentrant rejection.
--- @field private _capacity SyncResult Shared plan admission failure.
--- @field private _tooLarge SyncResult Shared impossible-minimum rejection.
--- @field private _initialization SyncResult Shared safe constructor failure.
--- @field private _rollbackFailed SyncResult Shared failed plan rollback outcome.
--- @field private _cacheFailed SyncResult Shared fenced cache ownership failure.
--- @field private _done SyncResult Shared retirement success.
--- @field private _retireFailed SyncResult Shared retryable cleanup failure.
local FormatCompiler = Class.define("SyncFormatCompiler")
FormatCompiler._closed = Result.failure("compiler_closed")
FormatCompiler._busy = Result.failure("compiler_in_use")
FormatCompiler._capacity = Result.failure("codec_capacity_unavailable")
FormatCompiler._tooLarge = Result.failure("codec_format_too_large")
FormatCompiler._initialization = Result.failure("codec_initialization_failed")
FormatCompiler._rollbackFailed = Result.failure("codec_rollback_failed")
FormatCompiler._cacheFailed = Result.failure("codec_cache_failed")
FormatCompiler._done = Result.success()
FormatCompiler._retireFailed = Result.failure("compiler_dispose_failed")

--- Checks exact ordered field-type signatures without retaining a duplicate format string.
--- @param format SyncFormat Candidate immutable format.
--- @param entry table Cached field plan and its admitted field count.
--- @return boolean same Whether both plans have the same complete format signature.
function FormatCompiler._samePlan(format, entry)
    if format:getFieldCount() ~= entry.fieldCount then return false end
    local field = entry.first
    for index = 1, entry.fieldCount do
        if not field then return false end
        local _, wireType = format:getField(index)
        if wireType:getSignature() ~= field._type:getSignature() then return false end
        field = field._next
    end
    return field == nil
end

--- Finds a compiler-local reusable field plan by its complete canonical format signature.
--- @param compiler SyncFormatCompiler Live compiler owner.
--- @param format SyncFormat Immutable candidate declaration.
--- @return table? plan Cached plan entry, including a valid nil first field for empty formats.
function FormatCompiler._findCachedPlan(compiler, format)
    local entries = compiler._cacheEntries
    if not entries then return nil end
    for index = 1, maximumCachedPlans do
        local entry = entries[index]
        if entry and FormatCompiler._samePlan(format, entry) then return entry end
    end
end

--- Releases one bounded round-robin cache entry while preserving failed ownership.
--- @param compiler SyncFormatCompiler Live compiler owner.
--- @return boolean evicted Whether one plan was safely removed.
--- @return string? reason Stable cleanup failure; absent when no entry remains.
function FormatCompiler._evictCachedPlan(compiler)
    local entries = compiler._cacheEntries
    if not entries or compiler._cacheCount == 0 then return false end
    for offset = 0, maximumCachedPlans - 1 do
        local index = (compiler._cacheCursor + offset - 1) % maximumCachedPlans + 1
        local entry = entries[index]
        if entry then
            local released, result = pcall(entry.reservation.release, entry.reservation)
            if not released or type(result) ~= "table" or not result.ok then
                return false, "codec_cache_release_failed"
            end
            entries[index] = false
            compiler._cacheCount = compiler._cacheCount - 1
            compiler._cacheCursor = index % maximumCachedPlans + 1
            return true
        end
    end
    return false
end

--- Retains one optional immutable field chain under bounded plan-item admission.
--- @param compiler SyncFormatCompiler Live compiler owner.
--- @param format SyncFormat Immutable declaration that produced the plan.
--- @param first SyncCodecField? Immutable plan head; nil is valid for an empty format.
--- @return boolean cached Whether the compiler retained the plan; capacity may decline caching.
function FormatCompiler._cachePlan(compiler, format, first)
    if FormatCompiler._findCachedPlan(compiler, format) then return true end
    local fieldCount = format:getFieldCount()
    local entries = compiler._cacheEntries
    if not entries then
        entries = {}
        for index = 1, maximumCachedPlans do entries[index] = false end
    end
    if compiler._cacheCount == maximumCachedPlans
    then
        local evicted, reason = FormatCompiler._evictCachedPlan(compiler)
        if not evicted then
            if reason then return nil, reason end
            return false
        end
    end
    local entry = { fieldCount = fieldCount, first = first, reservation = false }
    local admission = compiler._budget:reserve({ items = fieldCount + 1 })
    if not admission.ok then return false end
    compiler._pendingCacheReservation = admission.value
    local index = compiler._cacheCursor
    while entries[index] do index = index % maximumCachedPlans + 1 end
    entry.reservation = admission.value
    entries[index] = entry
    compiler._cacheEntries = entries
    compiler._cacheCount = compiler._cacheCount + 1
    compiler._cacheCursor = index % maximumCachedPlans + 1
    compiler._pendingCacheReservation = false
    return true
end

--- Admits one compiler slot and dedicated handle without creating codecs or byte storage.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options table Budget and optional parent logger; defaults to the budget logger.
--- @return SyncFormatCompiler compiler Open independent-plan compiler.
function FormatCompiler:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_compiler_options")
    for key in next, options do assert(key == "budget" or key == "logger", "invalid_compiler_option") end
    assert(Class.isInstance(options.budget, Budget), "invalid_compiler_budget")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local compiler = setmetatable({
        _budget = options.budget, _cacheEntries = false, _cacheCount = 0, _cacheCursor = 1,
        _pendingCacheReservation = false, _pendingCodec = false,
        _disposed = false, _inUse = false,
    }, self)
    assert(Class.isInstance(compiler, FormatCompiler), "invalid_compiler_class")
    local admission = options.budget:reserve({ items = 1 })
    assert(admission.ok, "compiler_capacity_unavailable")
    compiler._reservation = admission.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "FormatCompiler")
    if not initialized then
        compiler._disposed, compiler._inUse = true, true
        local retired = pcall(FormatCompiler._retire, compiler)
        compiler._inUse = false
        if not retired then error(compiler, 0) end
        error("compiler_initialization_failed", 2)
    end
    compiler.logger = logger
    return compiler
end

--- Returns a caller-owned codec with independently admitted, possibly cached plan steps.
--- @param format SyncFormat Immutable declaration from the qualified type catalogue.
--- @return SyncResult result Caller-owned FormatCodec or explicit admission/rollback failure.
function FormatCompiler:compile(format)
    if self._disposed then return FormatCompiler._closed end
    if self._inUse then return FormatCompiler._busy end
    assert(Class.isInstance(format, Format), "invalid_format")
    local minimum = format:getSizeBounds()
    if minimum > Limits.bootstrap():get("codecBufferBytes") then return FormatCompiler._tooLarge end
    local fieldCount = format:getFieldCount()
    self._inUse = true
    local admission = self._budget:reserve({ items = fieldCount + 1 })
    while not admission.ok and self._cacheCount > 0 do
        local evicted, reason = FormatCompiler._evictCachedPlan(self)
        if not evicted then
            if reason then
                self._disposed, self._inUse = true, false
                return FormatCompiler._cacheFailed
            end
            break
        end
        admission = self._budget:reserve({ items = fieldCount + 1 })
    end
    if not admission.ok then
        self._inUse = false
        return FormatCompiler._capacity
    end
    local cachedPlan = FormatCompiler._findCachedPlan(self, format)
    local initialized, codec = pcall(
        CompiledCodec.new, CompiledCodec, format, admission.value, self.logger, cachedPlan)
    if not initialized then
        self._pendingReservation = admission.value
        local released, result = pcall(admission.value.release, admission.value)
        if not released or type(result) ~= "table" or not result.ok then
            self._disposed, self._inUse = true, false
            return FormatCompiler._rollbackFailed
        end
        self._pendingReservation, self._inUse = nil, false
        return FormatCompiler._initialization
    end
    if not cachedPlan then
        local cacheOk, cached = pcall(FormatCompiler._cachePlan, self, format, codec._first)
        if not cacheOk or cached == nil then
            self._pendingCodec, self._disposed, self._inUse = codec, true, false
            return FormatCompiler._cacheFailed
        end
    end
    self._inUse = false
    return Result.success(codec)
end

--- Retires only the compiler's own handle/slot, never already transferred plans.
--- @return nil
function FormatCompiler:_retire()
    if self._pendingReservation then
        assert(self._pendingReservation:release().ok, "codec_rollback_release_failed")
        self._pendingReservation = nil
    end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._pendingCodec then
        assert(self._pendingCodec:dispose().ok, "codec_cache_rollback_failed")
        self._pendingCodec = false
    end
    if self._cacheEntries then
        for index = 1, maximumCachedPlans do
            local entry = self._cacheEntries[index]
            if entry then
                assert(entry.reservation:release().ok, "codec_cache_release_failed")
                self._cacheEntries[index] = false
                self._cacheCount = self._cacheCount - 1
            end
        end
        self._cacheEntries = nil
        self._cacheCount, self._cacheCursor = 0, 1
    end
    if self._pendingCacheReservation then
        assert(self._pendingCacheReservation:release().ok, "codec_cache_reservation_release_failed")
        self._pendingCacheReservation = false
    end
    if self._reservation then
        assert(self._reservation:release().ok, "compiler_reservation_release_failed")
        self._reservation = nil
    end
end

--- Closes future compilation while caller-owned codecs remain independently live.
--- @return SyncResult result Shared success, in-use rejection or cleanup failure.
function FormatCompiler:dispose()
    if self._inUse then return FormatCompiler._busy end
    if self._reservation == nil then return FormatCompiler._done end
    self._disposed, self._inUse = true, true
    local retired = pcall(FormatCompiler._retire, self)
    self._inUse = false
    if not retired then return FormatCompiler._retireFailed end
    return FormatCompiler._done
end

return FormatCompiler
