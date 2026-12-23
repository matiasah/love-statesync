--- Defines the class-owned role for qualified positional message codecs.

local Class = require("statesync.core.Class")

--- @class SyncFormatCodec
--- @field private _required string[] Class-owned implementations required by the codec port.
local FormatCodec = Class.define("SyncFormatCodec")
FormatCodec._required = { "write", "read", "skip", "validate", "dispose", "getSignature", "getSizeBounds" }

--- Validates identity and class-owned overrides without claiming provider conformance.
--- @generic T
--- @param object T Candidate compiled codec.
--- @return T codec Validated original instance.
function FormatCodec.validateRole(object)
    return Class.assertRole(object, FormatCodec, FormatCodec._required)
end

--- Requires positional encoding into existing bounded storage.
--- @param _self SyncFormatCodec Abstract receiver, ignored.
--- @param _writer SyncByteWriter Selected output owner.
--- @param ... any Positional field values.
--- @return boolean accepted Complete format acceptance.
--- @return string? reason Stable failure.
function FormatCodec.write(_self, _writer)
    error("abstract_format_codec_write", 2)
end

--- Requires all-or-no-values decoding of one byte-aligned format instance.
--- @param _self SyncFormatCodec Abstract receiver, ignored.
--- @param _reader SyncByteReader Bounded enclosing message or packet slice.
--- @return any ... Positional decoded fields, absent on failure.
function FormatCodec.read(_self, _reader)
    error("abstract_format_codec_read", 2)
end

--- Requires read-equivalent validation without materializing field strings.
--- @param _self SyncFormatCodec Abstract receiver, ignored.
--- @param _reader SyncByteReader Bounded enclosing message or packet slice.
--- @return boolean skipped Whether one complete format instance is valid.
function FormatCodec.skip(_self, _reader)
    error("abstract_format_codec_skip", 2)
end

--- Publishes tentative values only after the remaining caller-provided slice ends exactly.
--- @param _self SyncFormatCodec Stateless receiver, ignored.
--- @param reader SyncByteReader Bounded slice after one instance was decoded.
--- @param ... any Tentatively decoded positional values.
--- @return any ... Complete positional values, absent on failure.
function FormatCodec._finishExact(_self, reader, ...)
    if not reader:finish().ok then return end
    return ...
end

--- Adds whole-slice validation without constructing or leaking a tentative result array.
--- @param reader SyncByteReader One exact remaining format slice.
--- @return any ... Exact values only after final padding and no trailing input.
function FormatCodec:readExact(reader)
    return self:_finishExact(reader, self:read(reader))
end

--- Skips one instance and requires that it exhaust the remaining caller-provided slice.
--- @param reader SyncByteReader One exact remaining format slice.
--- @return boolean skipped Whether the complete remaining slice is valid.
function FormatCodec:skipExact(reader)
    return self:skip(reader) and reader:finish().ok
end

--- Requires exact arity, domain and whole-message size validation.
--- @param _self SyncFormatCodec Abstract receiver, ignored.
--- @param ... any Positional field values.
--- @return boolean valid Whether values meet the bound plan.
--- @return integer? fieldIndex Invalid position, or zero for whole-message failures.
--- @return string? reason Stable failure.
function FormatCodec.validate(_self)
    error("abstract_format_codec_validate", 2)
end

--- Requires a stable copied canonical layout signature.
--- @param _self SyncFormatCodec Abstract receiver, ignored.
--- @return string signature Data-only layout identity, not a digest.
function FormatCodec.getSignature(_self)
    error("abstract_format_codec_signature", 2)
end

--- Requires byte bounds that include bit alignment and terminal padding.
--- @param _self SyncFormatCodec Abstract receiver, ignored.
--- @return integer minimumBytes Minimum encoded bytes.
--- @return integer maximumBytes Maximum encoded bytes.
function FormatCodec.getSizeBounds(_self)
    error("abstract_format_codec_bounds", 2)
end

--- Requires explicit owned-plan/logger retirement without closing borrowed owners.
--- @param _self SyncFormatCodec Abstract receiver, ignored.
--- @return SyncResult result Retirement outcome.
function FormatCodec.dispose(_self)
    error("abstract_format_codec_dispose", 2)
end

return FormatCodec
