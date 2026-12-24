--- Defines the host-supplied authentication-tag role for outgoing connected packets.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncPacketSigner
--- @field protected logger SyncLogger Owned diagnostic handle.
--- @field private _disposed boolean Whether the signer has retired.
--- @field private _closing boolean Whether retirement has begun.
--- @field private _retiring boolean Whether diagnostic cleanup is active.
--- @field private _active boolean Whether a connection exclusively borrows this signer.
--- @field private _required string[] Required class-owned signing methods.
--- @diagnostic disable-next-line: assign-type-mismatch
local PacketSigner = Class.define("SyncPacketSigner")
PacketSigner._required = { "getTagBytes", "sign" }

--- Initializes a host adapter without creating or negotiating keys.
--- @param options table? Optional diagnostic parent; defaults to a dedicated no-output handle.
--- @return SyncPacketSigner signer Initialized concrete signer.
function PacketSigner:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_packet_signer_options")
    for key in next, options do assert(key == "logger", "invalid_packet_signer_option") end
    local signer = setmetatable({ _disposed = false, _closing = false, _retiring = false, _active = false }, self)
    Class.assertRole(signer, PacketSigner, PacketSigner._required)
    signer.logger = LoggerFactory.derive(options.logger, self.__type)
    return signer
end

--- Validates an open concrete signer.
--- @param object any Candidate host provider.
--- @return SyncPacketSigner signer Validated provider.
function PacketSigner.validate(object)
    Class.assertRole(object, PacketSigner, PacketSigner._required)
    assert(rawget(object, "_disposed") == false and rawget(object, "_closing") == false
        and type(rawget(object, "_active")) == "boolean", "invalid_packet_signer_state")
    Logger.validate(rawget(object, "logger"))
    return object
end

--- Returns the selected fixed tag length.
--- @param _self SyncPacketSigner Abstract receiver.
--- @return integer bytes Fixed authentication-tag length.
function PacketSigner.getTagBytes(_self)
    error("abstract_packet_signer_tag_bytes", 2)
end

--- Authenticates the complete datagram before its tag.
--- The host must not retain the input, block, or reuse a key/nonce combination.
--- @param _self SyncPacketSigner Abstract receiver.
--- @param _datagram string Complete borrowed datagram excluding the tag.
--- @return string? tag Fixed-size authentication tag, or nil on provider failure.
function PacketSigner.sign(_self, _datagram)
    error("abstract_packet_signer_sign", 2)
end

--- Acquires exclusive use for one established connection direction.
--- @return boolean acquired Whether the signer is available.
--- @return string? reason Busy or closed refusal.
function PacketSigner:_acquire()
    if self._disposed or self._closing then return false, "packet_signer_closed" end
    if self._active then return false, "packet_signer_in_use" end
    self._active = true
    return true
end

--- Releases exclusive use after the connection has retired.
--- @return nil
function PacketSigner:_release()
    assert(self._active, "packet_signer_invariant")
    self._active = false
end

--- Retires the signer's diagnostics after the connection releases its borrow.
--- @return nil
function PacketSigner:dispose()
    if self._disposed then return end
    if self._active or self._retiring then error("packet_signer_in_use", 2) end
    self._closing, self._retiring = true, true
    local retired = pcall(self.logger.dispose, self.logger)
    self._retiring = false
    if not retired then error("packet_signer_disposal_failed", 2) end
    self._disposed = true
end

return PacketSigner
