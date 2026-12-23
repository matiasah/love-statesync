--- Converts full-range native integer scalars through an owned reusable two-word workspace.

local ffi = require("ffi")
local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Integer64 = require("statesync.codec.Integer64")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncNativeInteger64
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed workspace admission.
--- @field private _storage ffi.cdata*|false Owned mutable union, never returned.
--- @field private _disposed boolean Whether the workspace has retired.
--- @field private _retiring boolean Whether cleanup is active.
--- @field private _storageType ffi.ctype* Shared eight-byte union type.
--- @field private _signedType ffi.ctype* Exact accepted signed scalar type.
--- @field private _unsignedType ffi.ctype* Exact accepted unsigned scalar type.
--- @field private _lowIndex integer Native index of the least-significant uint32 word.
--- @field private _highIndex integer Native index of the most-significant uint32 word.
local NativeInteger64 = Class.define("SyncNativeInteger64")

--- Freezes native types and endian indexes once when this explicit optional module loads.
--- @return nil
function NativeInteger64._createTypes()
    NativeInteger64._storageType = ffi.typeof("union { int64_t signedValue; uint64_t unsignedValue; uint32_t words[2]; }")
    NativeInteger64._signedType = ffi.typeof("int64_t")
    NativeInteger64._unsignedType = ffi.typeof("uint64_t")
    NativeInteger64._lowIndex = ffi.abi("le") and 0 or 1
    NativeInteger64._highIndex = 1 - NativeInteger64._lowIndex
    assert(ffi.sizeof(NativeInteger64._storageType) == 8, "unsupported_integer64_layout")
end

NativeInteger64._createTypes()

--- Initializes owned diagnostics and managed native storage inside constructor rollback.
--- @param owner SyncNativeInteger64 Cold workspace.
--- @param parent SyncLogger Validated logging parent.
--- @return nil
function NativeInteger64._initialize(owner, parent)
    owner.logger = LoggerFactory.derive(parent, "NativeInteger64")
    owner._storage = ffi.new(NativeInteger64._storageType)
end

--- Reserves one fixed native workspace without exposing it or loading a byte backend.
--- Failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options table Budget and optional parent logger.
--- @return SyncNativeInteger64 owner Open reusable workspace.
function NativeInteger64:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_integer64_options")
    for key in next, options do assert(key == "budget" or key == "logger", "invalid_integer64_option") end
    assert(Class.isInstance(options.budget, Budget), "invalid_integer64_budget")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({ _storage = false, _disposed = false, _retiring = false }, self)
    assert(Class.isInstance(owner, NativeInteger64), "invalid_integer64_class")
    local admission = options.budget:reserve({ items = 1, bytes = 8 })
    assert(admission.ok, "integer64_capacity_unavailable")
    owner._reservation = admission.value
    local initialized = pcall(NativeInteger64._initialize, owner, parent)
    if not initialized then
        if not pcall(NativeInteger64.dispose, owner) then error(owner, 0) end
        error("integer64_initialization_failed", 2)
    end
    return owner
end

--- Validates exact native signedness without allocating or borrowing mutable workspace.
--- @param value any Candidate int64_t or uint64_t scalar.
--- @param signed boolean? Whether the exact signed type is required; defaults to false.
--- @return boolean valid Whether it matches the declared native scalar domain.
--- @return string? reason Stable mode/type failure.
function NativeInteger64.validate(value, signed)
    if signed == nil then signed = false end
    if type(signed) ~= "boolean" then return false, "invalid_integer_mode" end
    local expected = signed and NativeInteger64._signedType or NativeInteger64._unsignedType
    if type(value) ~= "cdata" or not ffi.istype(expected, value) then return false, "invalid_integer64" end
    return true
end

--- Copies a strictly typed native scalar into reusable words without creating field cdata.
--- @param value any Candidate int64_t or uint64_t matching the selected signedness.
--- @param signed boolean? Whether the exact signed type is required; defaults to false.
--- @return integer? low Exact unsigned low word, absent after failure.
--- @return integer? high Exact unsigned high word, absent after failure.
--- @return string? reason Stable closed/mode/type failure.
function NativeInteger64:split(value, signed)
    if self._disposed then return nil, nil, "integer64_closed" end
    if signed == nil then signed = false end
    local valid, reason = NativeInteger64.validate(value, signed)
    if not valid then return nil, nil, reason end
    local storage = assert(self._storage, "integer64_storage_missing")
    if signed then storage.signedValue = value else storage.unsignedValue = value end
    return storage.words[NativeInteger64._lowIndex], storage.words[NativeInteger64._highIndex]
end

--- Returns a fresh managed scalar snapshot, never a pointer or alias to mutable workspace.
--- @param low any Candidate exact unsigned low word.
--- @param high any Candidate exact unsigned high word.
--- @param signed boolean? Whether to return int64_t rather than uint64_t; defaults to false.
--- @return ffi.cdata*? value Explicitly allocating full-range scalar snapshot on success.
--- @return string? reason Stable closed/mode/word failure.
function NativeInteger64:join(low, high, signed)
    if self._disposed then return nil, "integer64_closed" end
    if signed == nil then signed = false end
    if type(signed) ~= "boolean" then return nil, "invalid_integer_mode" end
    if not Integer64._word(low) or not Integer64._word(high) then return nil, "invalid_integer_word" end
    local storage = assert(self._storage, "integer64_storage_missing")
    storage.words[NativeInteger64._lowIndex], storage.words[NativeInteger64._highIndex] = low, high
    if signed then return storage.signedValue end
    return storage.unsignedValue
end

--- Retires diagnostic, workspace and accounting in retryable order.
--- @return nil
function NativeInteger64:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    self._storage = false
    if self._reservation then
        assert(self._reservation:release().ok, "integer64_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences use and retries cleanup without claiming synchronous native RSS reclamation.
--- @return nil
function NativeInteger64:dispose()
    if self._retiring then error("integer64_in_use", 2) end
    if not self._reservation then return end
    self._disposed, self._retiring = true, true
    local ok = pcall(NativeInteger64._retire, self)
    self._retiring = false
    if not ok then error("integer64_disposal_failed", 2) end
end

return NativeInteger64
