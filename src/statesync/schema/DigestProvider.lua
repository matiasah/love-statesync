--- Defines the exclusively borrowed, host-supplied streaming SHA-256 provider role.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncDigestProvider
--- @field protected logger SyncLogger Owned diagnostic handle.
--- @field protected _disposed boolean Whether the provider has retired.
--- @field protected _closing boolean Whether retirement has begun.
--- @field private _retiring boolean Whether diagnostic cleanup is active.
--- @field private _active boolean Whether a verifier exclusively borrows this provider.
--- @field private _required string[] Required class-owned streaming operations.
--- @diagnostic disable-next-line: assign-type-mismatch
local DigestProvider = Class.define("SyncDigestProvider")
DigestProvider._required = { "begin", "update", "finish", "reset" }

--- Initializes a concrete host adapter without starting a hash operation.
--- @param options table? Optional diagnostic parent; defaults to a dedicated no-output handle.
--- @return SyncDigestProvider provider Initialized concrete provider.
function DigestProvider:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_digest_provider_options")
    for key in next, options do assert(key == "logger", "invalid_digest_provider_option") end
    local provider = setmetatable({ _disposed = false, _closing = false, _retiring = false, _active = false }, self)
    Class.assertRole(provider, DigestProvider, DigestProvider._required)
    provider.logger = LoggerFactory.derive(options.logger, self.__type)
    return provider
end

--- Validates a concrete open provider and its dedicated diagnostic handle.
--- @param object any Candidate host provider.
--- @return SyncDigestProvider provider Validated provider.
function DigestProvider.validate(object)
    Class.assertRole(object, DigestProvider, DigestProvider._required)
    assert(rawget(object, "_disposed") == false and rawget(object, "_closing") == false
        and type(rawget(object, "_active")) == "boolean",
        "invalid_digest_provider_state")
    Logger.validate(rawget(object, "logger"))
    return object
end

--- Begins one SHA-256 operation with a fresh provider context.
--- @param _self SyncDigestProvider Abstract receiver.
--- @return boolean started Whether the provider started successfully.
function DigestProvider.begin(_self)
    error("abstract_digest_begin", 2)
end

--- Processes one exact immutable input slice without retaining unaccounted input.
--- @param _self SyncDigestProvider Abstract receiver.
--- @param _bytes string Borrowed complete input.
--- @param _offset integer One-based slice start.
--- @param _length integer Slice bytes.
--- @return boolean accepted Whether the complete slice was consumed.
function DigestProvider.update(_self, _bytes, _offset, _length)
    error("abstract_digest_update", 2)
end

--- Finalizes and returns the raw 32-byte SHA-256 result.
--- @param _self SyncDigestProvider Abstract receiver.
--- @return string? digest Raw SHA-256 digest, absent on failure.
function DigestProvider.finish(_self)
    error("abstract_digest_finish", 2)
end

--- Clears a started or partially started operation and retries any native cleanup.
--- @param _self SyncDigestProvider Abstract receiver.
--- @return boolean reset Whether the context is completely retired.
function DigestProvider.reset(_self)
    error("abstract_digest_reset", 2)
end

--- Acquires exclusive use until the operation has been successfully reset.
--- @return boolean acquired Whether the provider is available.
--- @return string? reason Busy or closed refusal.
function DigestProvider:_acquire()
    if self._disposed or self._closing then return false, "digest_provider_closed" end
    if self._active then return false, "digest_provider_in_use" end
    self._active = true
    return true
end

--- Releases exclusive use after complete operation retirement.
--- @return nil
function DigestProvider:_release()
    assert(self._active, "digest_provider_invariant")
    self._active = false
end

--- Retires the provider's diagnostic handle once no verifier borrows it.
--- @return nil
function DigestProvider:dispose()
    if self._disposed then return end
    if self._active or self._retiring then error("digest_provider_in_use", 2) end
    self._closing, self._retiring = true, true
    local retired = pcall(self.logger.dispose, self.logger)
    self._retiring = false
    if not retired then error("digest_provider_disposal_failed", 2) end
    self._disposed = true
end

return DigestProvider
