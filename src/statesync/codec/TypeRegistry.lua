--- Registers bounded local names for immutable, already-qualified wire compositions.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local WireType = require("statesync.codec.WireType")

--- @class SyncTypeRegistryOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.
--- @field maximumEntries integer? Entry ceiling from 1 through 256; defaults to 16.
--- @field maximumSignatureBytes integer? Name/signature byte capacity; defaults to 65536.

--- @class SyncTypeRegistryStatus
--- @field state "open"|"closing"|"disposed" Passive lifecycle state.
--- @field count integer Current committed declaration count.
--- @field maximumEntries integer Fixed local declaration ceiling.
--- @field signatureBytes integer Used logical name and signature bytes.
--- @field maximumSignatureBytes integer Fixed local byte capacity.

--- @class SyncTypeRegistryEntry
--- @field name string Registered local name.
--- @field wireType SyncNamedWireType Immutable composed declaration.

--- @class SyncTypeRegistry
--- @field protected logger SyncLogger? Owned diagnostic child.
--- @field private _budget SyncBudget? Borrowed accounting scope.
--- @field private _reservation SyncReservation? Owned fixed entry-slot and signature-byte capacity.
--- @field private _entries table<integer, SyncTypeRegistryEntry|false> Preallocated ordered slots.
--- @field private _maximumEntries integer Fixed local declaration ceiling.
--- @field private _maximumSignatureBytes integer Fixed local name and signature byte ceiling.
--- @field private _signatureBytes integer Logical name and signature bytes retained.
--- @field private _count integer Number of committed entries.
--- @field private _busy boolean Whether registration or cleanup is active.
--- @field private _closing boolean Whether cleanup has fenced registration and lookup.
--- @field private _disposed boolean Whether all owned resources retired.
--- @diagnostic disable-next-line: assign-type-mismatch
local TypeRegistry = Class.define("SyncTypeRegistry")

--- Allocates fixed entry slots before acquiring the diagnostic child.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function TypeRegistry:_initialize(parent)
    for index = 1, self._maximumEntries do self._entries[index] = false end
    self.logger = LoggerFactory.derive(parent, "TypeRegistry")
end

--- Creates a bounded registry borrowing an items-and-bytes budget.
--- Failed constructor rollback throws the fenced owner for explicit disposal retry.
--- @param options SyncTypeRegistryOptions Borrowed budget and optional limits and diagnostics.
--- @return SyncTypeRegistry registry Open empty registry.
function TypeRegistry:new(options)
    assert(self == TypeRegistry, "invalid_type_registry_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_type_registry_options")
    for key in next, options do
        assert(key == "budget" or key == "logger" or key == "maximumEntries"
            or key == "maximumSignatureBytes", "invalid_type_registry_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_type_registry_budget")
    local limits = budget:getLimits()
    assert(limits:has("items") and limits:has("bytes"), "type_registry_budget_requires_items_and_bytes")
    local maximum = options.maximumEntries
    if maximum == nil then maximum = 16 end
    assert(type(maximum) == "number" and maximum >= 1
        and maximum <= Limits.bootstrap():get("codecNamedTypes") and maximum % 1 == 0,
        "invalid_type_registry_capacity")
    local maximumBytes = options.maximumSignatureBytes
    if maximumBytes == nil then maximumBytes = 65536 end
    assert(type(maximumBytes) == "number" and maximumBytes >= 0
        and maximumBytes <= maximum * (Limits.bootstrap():get("typeSignatureBytes") + 64)
        and maximumBytes % 1 == 0, "invalid_type_registry_bytes")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _entries = {}, _maximumEntries = maximum, _count = 0,
        _maximumSignatureBytes = maximumBytes, _signatureBytes = 0,
        _busy = false, _closing = false, _disposed = false,
    }, TypeRegistry)
    local admitted = Budget.reserve(budget, { items = maximum + 1, bytes = maximumBytes })
    assert(admitted.ok, "type_registry_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(TypeRegistry._initialize, owner, parent)
    if not initialized then
        owner._closing, owner._busy = true, true
        local retired = pcall(TypeRegistry._retire, owner)
        owner._busy = false
        if not retired then error(owner, 0) end
        error("type_registry_initialization_failed", 2)
    end
    return owner
end

--- Looks up a name in the fixed insertion-order slots.
--- @param name string Candidate local semantic name.
--- @return SyncTypeRegistryEntry? entry Committed entry, absent when unknown.
function TypeRegistry:_find(name)
    for index = 1, self._count do
        local entry = self._entries[index]
        if entry and entry.name == name then return entry end
    end
end

--- Builds and admits one immutable named composition before committing its slot.
--- @param name string Validated local name.
--- @param inner SyncWireType Qualified immutable child.
--- @return SyncResult result Registered declaration or an explicit refusal.
function TypeRegistry:_register(name, inner)
    if self:_find(name) then return Result.failure("type_name_taken") end
    if self._count >= self._maximumEntries then return Result.failure("type_registry_full") end
    if not WireType.isQualified(inner) then return Result.failure("unqualified_registry_type") end
    local bytes = #name * 2 + 6 + #inner:getSignature()
    if bytes > self._maximumSignatureBytes - self._signatureBytes then
        return Result.failure("type_registry_bytes_full")
    end
    local created, wireType = pcall(WireType.named, name, inner)
    if not created then return Result.failure("type_declaration_failed") end
    if #wireType:getSignature() + #name ~= bytes then return Result.failure("type_declaration_failed") end
    local entry = { name = name, wireType = wireType }
    local success = Result.success(wireType)
    local index = self._count + 1
    self._entries[index] = entry
    self._count = index
    self._signatureBytes = self._signatureBytes + bytes
    return success
end

--- Registers a unique ASCII name without retaining caller-owned option tables or callbacks.
--- @param name string ASCII identifier of at most 64 bytes.
--- @param inner SyncWireType Existing qualified immutable child.
--- @return SyncResult result Registered named type or explicit validation/capacity failure.
function TypeRegistry:register(name, inner)
    if self._closing then return Result.failure("type_registry_closed") end
    if self._busy then return Result.failure("type_registry_in_use") end
    if type(name) ~= "string" or #name > 64 or not name:match("^[A-Za-z_][A-Za-z0-9_]*$") then
        return Result.failure("invalid_named_type_name")
    end
    self._busy = true
    local called, result = pcall(TypeRegistry._register, self, name, inner)
    self._busy = false
    if not called then return Result.failure("type_registry_registration_failed") end
    return result
end

--- Resolves one previously registered name without invoking caller code.
--- @param name string Candidate local semantic name.
--- @return SyncResult result Immutable named declaration or explicit lookup failure.
function TypeRegistry:get(name)
    if self._closing then return Result.failure("type_registry_closed") end
    if self._busy then return Result.failure("type_registry_in_use") end
    if type(name) ~= "string" or #name > 64 or not name:match("^[A-Za-z_][A-Za-z0-9_]*$") then
        return Result.failure("invalid_named_type_name")
    end
    local entry = self:_find(name)
    if not entry then return Result.failure("type_name_not_found") end
    return Result.success(entry.wireType)
end

--- Reads cached registry size and lifecycle state without advancing work.
--- @return SyncTypeRegistryStatus status Independent passive scalar snapshot.
function TypeRegistry:status()
    return {
        state = self._disposed and "disposed" or (self._closing and "closing" or "open"),
        count = self._count, maximumEntries = self._maximumEntries,
        signatureBytes = self._signatureBytes, maximumSignatureBytes = self._maximumSignatureBytes,
    }
end

--- Retires all owned accounting and diagnostics in retryable stages.
--- @return nil
function TypeRegistry:_retire()
    for index = 1, self._maximumEntries do
        self._entries[index] = false
    end
    self._count, self._signatureBytes = 0, 0
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "type_registry_reservation_release_failed")
        self._reservation = nil
    end
    self._budget, self._disposed = nil, true
end

--- Fences new work and retains failed cleanup for explicit retry.
--- @return SyncResult result Successful disposal or retryable failure.
function TypeRegistry:dispose()
    if self._disposed then return Result.success() end
    if self._busy then return Result.failure("type_registry_in_use") end
    self._closing, self._busy = true, true
    local retired = pcall(TypeRegistry._retire, self)
    self._busy = false
    if not retired then return Result.failure("type_registry_disposal_failed") end
    return Result.success()
end

return TypeRegistry
