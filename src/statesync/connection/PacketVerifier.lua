--- Defines the host-supplied authenticated connected-packet verification role.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncPacketVerifier
--- @field protected logger SyncLogger Owned diagnostic handle.
--- @field protected _disposed boolean Whether the verifier has retired.
--- @field protected _closing boolean Whether retirement has begun.
--- @field private _retiring boolean Whether diagnostic cleanup is active.
--- @field private _active boolean Whether a connection exclusively borrows this verifier.
--- @field private _required string[] Required class-owned verification methods.
--- @diagnostic disable-next-line: assign-type-mismatch
local PacketVerifier = Class.define("SyncPacketVerifier")
PacketVerifier._required = { "getTagBytes", "verify" }

--- Initializes a concrete host adapter without creating or negotiating keys.
--- @param options table? Optional diagnostic parent; defaults to a dedicated no-output handle.
--- @return SyncPacketVerifier verifier Initialized concrete verifier.
function PacketVerifier:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_packet_verifier_options")
    for key in next, options do assert(key == "logger", "invalid_packet_verifier_option") end
    local verifier = setmetatable({ _disposed = false, _closing = false, _retiring = false, _active = false }, self)
    Class.assertRole(verifier, PacketVerifier, PacketVerifier._required)
    verifier.logger = LoggerFactory.derive(options.logger, self.__type)
    return verifier
end

--- Validates an open concrete provider and its dedicated diagnostic handle.
--- @param object any Candidate host provider.
--- @return SyncPacketVerifier verifier Validated provider.
function PacketVerifier.validate(object)
    Class.assertRole(object, PacketVerifier, PacketVerifier._required)
    assert(rawget(object, "_disposed") == false and rawget(object, "_closing") == false
        and type(rawget(object, "_active")) == "boolean", "invalid_packet_verifier_state")
    Logger.validate(rawget(object, "logger"))
    return object
end

--- Returns the negotiated authentication-tag size for this keyed direction.
--- @param _self SyncPacketVerifier Abstract receiver.
--- @return integer bytes Fixed authentication-tag length.
function PacketVerifier.getTagBytes(_self)
    error("abstract_packet_verifier_tag_bytes", 2)
end

--- Authenticates the complete immutable datagram, including its envelope, token and tag.
--- Implementations must not retain the input, block, or publish plaintext before verification.
--- @param _self SyncPacketVerifier Abstract receiver.
--- @param _datagram string Complete borrowed datagram.
--- @return boolean? valid True for an authentic packet, false for a bad tag, nil for provider failure.
function PacketVerifier.verify(_self, _datagram)
    error("abstract_packet_verifier_verify", 2)
end

--- Acquires exclusive use for one established connection direction.
--- @return boolean acquired Whether the verifier is available.
--- @return string? reason Busy or closed refusal.
function PacketVerifier:_acquire()
    if self._disposed or self._closing then return false, "packet_verifier_closed" end
    if self._active then return false, "packet_verifier_in_use" end
    self._active = true
    return true
end

--- Releases exclusive use after the connection has retired.
--- @return nil
function PacketVerifier:_release()
    assert(self._active, "packet_verifier_invariant")
    self._active = false
end

--- Retires the verifier's diagnostics after its connection releases the borrow.
--- @return nil
function PacketVerifier:dispose()
    if self._disposed then return end
    if self._active or self._retiring then error("packet_verifier_in_use", 2) end
    self._closing, self._retiring = true, true
    local retired = pcall(self.logger.dispose, self.logger)
    self._retiring = false
    if not retired then error("packet_verifier_disposal_failed", 2) end
    self._disposed = true
end

return PacketVerifier
