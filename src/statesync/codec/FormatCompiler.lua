--- Admits independent bounded primitive codec plans without generated code or implicit imports.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Format = require("statesync.codec.Format")
local CompiledCodec = require("statesync.codec.CompiledCodec")

--- @class SyncFormatCompiler
--- @field protected logger SyncLogger Dedicated compiler diagnostic handle.
--- @field private _budget SyncBudget Borrowed parent for transferred plan reservations.
--- @field private _reservation SyncReservation? Owned compiler-slot admission.
--- @field private _disposed boolean Whether compile admission has permanently closed.
--- @field private _inUse boolean Whether constructor extension code or retirement is active.
--- @field private _closed SyncResult Shared closed rejection.
--- @field private _busy SyncResult Shared reentrant rejection.
--- @field private _capacity SyncResult Shared plan admission failure.
--- @field private _tooLarge SyncResult Shared impossible-minimum rejection.
--- @field private _initialization SyncResult Shared safe constructor failure.
--- @field private _done SyncResult Shared retirement success.
--- @field private _retireFailed SyncResult Shared retryable cleanup failure.
local FormatCompiler = Class.define("SyncFormatCompiler")
FormatCompiler._closed = Result.failure("compiler_closed")
FormatCompiler._busy = Result.failure("compiler_in_use")
FormatCompiler._capacity = Result.failure("codec_capacity_unavailable")
FormatCompiler._tooLarge = Result.failure("codec_format_too_large")
FormatCompiler._initialization = Result.failure("codec_initialization_failed")
FormatCompiler._done = Result.success()
FormatCompiler._retireFailed = Result.failure("compiler_dispose_failed")

--- Admits one compiler slot and dedicated handle without creating codecs or byte storage.
--- @param options table Budget and optional parent logger; defaults to the budget logger.
--- @return SyncFormatCompiler compiler Open independent-plan compiler.
function FormatCompiler:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_compiler_options")
    for key in next, options do assert(key == "budget" or key == "logger", "invalid_compiler_option") end
    assert(Class.isInstance(options.budget, Budget), "invalid_compiler_budget")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local compiler = setmetatable({ _budget = options.budget, _disposed = false, _inUse = false }, self)
    assert(Class.isInstance(compiler, FormatCompiler), "invalid_compiler_class")
    local admission = options.budget:reserve({ items = 1 })
    assert(admission.ok, "compiler_capacity_unavailable")
    compiler._reservation = admission.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "FormatCompiler")
    if not initialized then
        compiler._reservation:release()
        compiler._reservation = nil
        error("compiler_initialization_failed", 2)
    end
    compiler.logger = logger
    return compiler
end

--- Transfers one independently owned plan to the caller; no unbounded signature cache exists.
--- @param format SyncFormat Immutable currently qualified primitive definition.
--- @return SyncResult result Caller-owned FormatCodec or finite explicit admission failure.
function FormatCompiler:compile(format)
    if self._disposed then return FormatCompiler._closed end
    if self._inUse then return FormatCompiler._busy end
    assert(Class.isInstance(format, Format), "invalid_format")
    local minimum = format:getSizeBounds()
    if minimum > Limits.bootstrap():get("codecBufferBytes") then return FormatCompiler._tooLarge end
    local admission = self._budget:reserve({ items = format:getFieldCount() + 1 })
    if not admission.ok then return FormatCompiler._capacity end
    self._inUse = true
    local initialized, codec = pcall(CompiledCodec.new, CompiledCodec, format, admission.value, self.logger)
    self._inUse = false
    if not initialized then
        admission.value:release()
        return FormatCompiler._initialization
    end
    return Result.success(codec)
end

--- Retires only the compiler's own handle/slot, never already transferred plans.
--- @return nil
function FormatCompiler:_retire()
    self.logger:dispose()
    self._reservation:release()
    self._reservation = nil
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
