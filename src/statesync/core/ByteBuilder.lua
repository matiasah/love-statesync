--- Defines the bounded byte-building port shared by codecs and diagnostic encoders without I/O.

local Class = require("statesync.core.Class")

--- @class SyncByteBuilder
--- @field private _required string[] Required class-owned bounded-building operations.
--- @diagnostic disable-next-line: assign-type-mismatch
local ByteBuilder = Class.define("SyncByteBuilder")
ByteBuilder._required = { "checkCapacity", "getBitOffset", "writeBytes", "reject", "getError" }

--- Validates nominal ancestry and class-owned operations without qualifying storage or resource guarantees.
--- @param object any Candidate concrete bounded builder.
--- @return SyncByteBuilder builder Validated original builder.
function ByteBuilder.validate(object)
    return Class.assertRole(object, ByteBuilder, ByteBuilder._required)
end

--- Rejects construction of an abstract output port.
--- @param _self SyncByteBuilder Abstract receiver, ignored.
--- @return SyncByteBuilder builder Never returned.
function ByteBuilder.new(_self)
    error("abstract_byte_builder", 2)
end

--- Requires whole-extent preflight without advancing output or allocating more capacity.
--- @param _self SyncByteBuilder Abstract receiver, ignored.
--- @param _length any Nonnegative whole byte extent, ignored by the role.
--- @return boolean available Never returned by the role.
--- @return string? reason Stable sticky rejection, absent on success.
function ByteBuilder.checkCapacity(_self, _length)
    error("abstract_byte_builder_check_capacity", 2)
end

--- Requires passive inspection of pending bits without flushing or finalizing output.
--- @param _self SyncByteBuilder Abstract receiver, ignored.
--- @return integer offset Pending low bits from zero through seven, never returned by the role.
function ByteBuilder.getBitOffset(_self)
    error("abstract_byte_builder_get_bit_offset", 2)
end

--- Requires complete raw-byte append or explicit sticky failure without partial-field publication.
--- @param _self SyncByteBuilder Abstract receiver, ignored.
--- @param _bytes any Candidate raw string, ignored by the role.
--- @return boolean accepted Never returned by the role.
--- @return string? reason Stable sticky rejection, absent on success.
function ByteBuilder.writeBytes(_self, _bytes)
    error("abstract_byte_builder_write_bytes", 2)
end

--- Requires poisoning failed output so it cannot be finalized until explicitly reset by its owner.
--- @param _self SyncByteBuilder Abstract receiver, ignored.
--- @return false rejected Never returned by the role.
--- @return string reason First sticky error.
function ByteBuilder.reject(_self)
    error("abstract_byte_builder_reject", 2)
end

--- Requires passive inspection of the first stable failure without formatting rejected values.
--- @param _self SyncByteBuilder Abstract receiver, ignored.
--- @return string? reason Sticky failure, absent while valid.
function ByteBuilder.getError(_self)
    error("abstract_byte_builder_get_error", 2)
end

return ByteBuilder
