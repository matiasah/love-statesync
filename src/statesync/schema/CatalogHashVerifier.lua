--- Verifies bounded catalog bytes through an injected streaming SHA-256 provider.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Schema = require("statesync.schema.Schema")
local DigestProvider = require("statesync.schema.DigestProvider")

--- @class SyncCatalogHashVerifierOptions
--- @field bytes string Immutable catalog bytes.
--- @field expectedDigest string Independently obtained raw 32-byte SHA-256 digest.
--- @field provider SyncDigestProvider Exclusive host-supplied streaming SHA-256 provider.
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field maximumBytes integer? Maximum input bytes through 262144; defaults to 65536.
--- @field chunkBytes integer? Maximum bytes per update, 1 through 4096; defaults to 1024.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncCatalogHashVerifier
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned input and metadata admission.
--- @field private _bytes string? Retained immutable input.
--- @field private _expected string? Expected raw digest.
--- @field private _provider SyncDigestProvider? Exclusively borrowed host provider.
--- @field private _acquired boolean Whether provider use is retained.
--- @field private _started boolean Whether operation cleanup is required.
--- @field private _position integer Next unprocessed byte.
--- @field private _chunkBytes integer Maximum bytes processed per update.
--- @field private _phase "begin"|"update"|"finish"|"ready"|"failed"|"closed" Lifecycle state.
--- @field private _failure string? Stable failure before verification.
--- @field private _busy boolean Whether progress or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local CatalogHashVerifier = Class.define("SyncCatalogHashVerifier")

--- Acquires the provider and derives a dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function CatalogHashVerifier:_initialize(parent)
    self.logger = LoggerFactory.derive(parent, "CatalogHashVerifier")
    local acquired, reason = self._provider:_acquire()
    assert(acquired, reason)
    self._acquired = true
end

--- Creates a pending verifier without starting or retaining unaccounted input.
--- Failed constructor rollback throws the fenced owner for an explicit cleanup retry.
--- @param options SyncCatalogHashVerifierOptions Input, expected hash and provider.
--- @return SyncCatalogHashVerifier verifier Pending verifier.
function CatalogHashVerifier:new(options)
    assert(self == CatalogHashVerifier, "invalid_catalog_hash_verifier_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_catalog_hash_verifier_options")
    for key in next, options do
        assert(key == "bytes" or key == "expectedDigest" or key == "provider" or key == "budget"
            or key == "maximumBytes" or key == "chunkBytes" or key == "logger",
            "invalid_catalog_hash_verifier_option")
    end
    local budget, maximumBytes, chunkBytes = options.budget, options.maximumBytes, options.chunkBytes
    if maximumBytes == nil then maximumBytes = 65536 end
    if chunkBytes == nil then chunkBytes = 1024 end
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"), "invalid_catalog_hash_budget")
    assert(Schema._inRange(maximumBytes, 1, Limits.bootstrap():get("schemaDeclarationBytes")),
        "invalid_catalog_hash_maximum")
    assert(Schema._inRange(chunkBytes, 1, 4096), "invalid_catalog_hash_chunk")
    assert(type(options.bytes) == "string" and #options.bytes <= maximumBytes, "invalid_catalog_hash_input")
    assert(type(options.expectedDigest) == "string" and #options.expectedDigest == 32,
        "invalid_catalog_expected_digest")
    DigestProvider.validate(options.provider)
    assert(not options.provider._active, "digest_provider_in_use")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _bytes = options.bytes, _expected = options.expectedDigest, _provider = options.provider,
        _acquired = false, _started = false, _position = 1, _chunkBytes = chunkBytes,
        _phase = "begin", _busy = false,
    }, CatalogHashVerifier)
    local admitted = Budget.reserve(budget, { items = 1, bytes = #options.bytes + 32 })
    assert(admitted.ok, "catalog_hash_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(CatalogHashVerifier._initialize, owner, parent)
    if not initialized then
        if not pcall(CatalogHashVerifier.dispose, owner) then error(owner, 0) end
        error("catalog_hash_initialization_failed", 2)
    end
    return owner
end

--- Advances one bounded provider operation and validates its return type.
--- @return string? failure Stable provider or digest-mismatch reason.
function CatalogHashVerifier:_advance()
    if self._phase == "begin" then
        self._started = true
        if self._provider:begin() ~= true then return "catalog_hash_provider_failed" end
        self._phase = "update"
        return
    end
    if self._phase == "update" then
        if self._position > #self._bytes then self._phase = "finish"; return end
        local length = math.min(self._chunkBytes, #self._bytes - self._position + 1)
        if self._provider:update(self._bytes, self._position, length) ~= true then
            return "catalog_hash_provider_failed"
        end
        self._position = self._position + length
        return
    end
    local digest = self._provider:finish()
    if type(digest) ~= "string" or #digest ~= 32 then return "catalog_hash_provider_failed" end
    if digest ~= self._expected then return "catalog_hash_mismatch" end
    self._phase = "ready"
end

--- Advances a finite number of host digest operations without exposing unverified input.
--- @param maximumWork any Number of transitions, from 1 through schemaDescriptorWork.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string processed Transition count or stable failure reason.
function CatalogHashVerifier:step(maximumWork)
    if self._phase == "closed" then return nil, "catalog_hash_closed" end
    if self._busy then return nil, "catalog_hash_in_use" end
    if self._failure then return nil, self._failure end
    if not Schema._inRange(maximumWork, 1, Limits.bootstrap():get("schemaDescriptorWork")) then
        return nil, "invalid_catalog_hash_work"
    end
    if self._phase == "ready" then return "ready", 0 end
    self._busy = true
    local processed = 0
    while processed < maximumWork and self._phase ~= "ready" do
        local called, failure = pcall(CatalogHashVerifier._advance, self)
        if not called then failure = "catalog_hash_provider_failed" end
        if failure then
            self._phase, self._failure, self._busy = "failed", failure, false
            return nil, failure
        end
        processed = processed + 1
    end
    self._busy = false
    if self._phase == "ready" then return "ready", processed end
    return "pending", processed
end

--- Borrows the catalog only after the computed digest matches the expected digest.
--- @return string? bytes Verified immutable catalog, absent on failure.
--- @return string? reason Pending, failed or closed refusal.
function CatalogHashVerifier:getBytes()
    if self._phase == "closed" then return nil, "catalog_hash_closed" end
    if self._failure then return nil, self._failure end
    if self._phase ~= "ready" then return nil, "catalog_hash_pending" end
    return self._bytes
end

--- Resets the provider before releasing its exclusive borrow and input admission.
--- @return nil
function CatalogHashVerifier:_retire()
    if self._started then
        assert(self._provider:reset() == true, "catalog_hash_provider_reset_failed")
        self._started = false
    end
    if self._acquired then self._provider:_release(); self._acquired = false end
    self._provider, self._bytes, self._expected = nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "catalog_hash_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences verification and retries retirement without disposing borrowed capabilities.
--- @return nil
function CatalogHashVerifier:dispose()
    if self._busy then error("catalog_hash_in_use", 2) end
    if not self._reservation then return end
    self._phase, self._busy = "closed", true
    local retired = pcall(CatalogHashVerifier._retire, self)
    self._busy = false
    if not retired then error("catalog_hash_disposal_failed", 2) end
end

return CatalogHashVerifier
