--- Defines the class-based field-codec role without loading optional native providers.

local Class = require("statesync.core.Class")

--- @class SyncWireType
--- @field private _required string[] Required class-owned field-codec operations.
--- @field private _qualifiedModules string[] Exact builtin declaration classes, loaded only during cold qualification.
--- @field protected _nestingDepth integer Number of composite layers; defaults to zero for leaves.
--- @field protected _maximumDecodedItems integer Maximum logical containers/value slots; defaults to one for leaves.
local WireType = Class.define("SyncWireType")
WireType._nestingDepth = 0
WireType._maximumDecodedItems = 1
WireType._qualifiedModules = {
    "statesync.codec.PrimitiveType", "statesync.codec.EnumType", "statesync.codec.FlagsType",
    "statesync.codec.NativeIntegerType", "statesync.codec.FixedType", "statesync.codec.OptionalType",
    "statesync.codec.ArrayType", "statesync.codec.StructType",
}
WireType._required = {
    "read", "write", "skip", "validate", "measure", "getBitBounds", "isByteAligned", "getSignature",
    "getInteger64Requirement",
}

--- Validates identity and concrete class methods without accepting instance callbacks.
--- @param object any Candidate field codec.
--- @return SyncWireType wireType Validated field-codec role.
function WireType.validateRole(object)
    return Class.assertRole(object, WireType, WireType._required)
end

--- Checks exact builtin classes without granting qualification to subclasses or role-only extensions.
--- @param object any Candidate immutable declaration.
--- @return boolean qualified Whether its exact class belongs to the implemented catalogue.
function WireType.isQualified(object)
    if type(object) ~= "table" then return false end
    local typeClass = getmetatable(object)
    for _, module in ipairs(WireType._qualifiedModules) do
        if typeClass == require(module) then return true end
    end
    return false
end

--- Reads the captured bounded composition height without walking runtime values.
--- @return integer depth Composite nesting layers, zero for leaf declarations.
function WireType:getNestingDepth()
    return self._nestingDepth
end

--- Reads a logical decoded-value bound, not an admission token or deep heap estimate.
--- @return integer items Maximum containers/value slots for one decoded field.
function WireType:getMaximumDecodedItems()
    return self._maximumDecodedItems
end

--- Requires one bounded decoded value, with failure recorded on the reader.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @param _reader SyncByteReader Bounded message reader.
--- @return any value Decoded field value.
function WireType.read(_self, _reader)
    error("abstract_wire_type_read", 2)
end

--- Requires complete field admission and explicit writer failure.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @param _writer SyncByteWriter Bounded output owner.
--- @param _value any Candidate field value.
--- @return boolean accepted Whether the complete value was written.
--- @return string? reason Stable failure code.
function WireType.write(_self, _writer, _value)
    error("abstract_wire_type_write", 2)
end

--- Requires read-equivalent rejection without materializing field values.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @param _reader SyncByteReader Bounded message reader.
--- @return true? skipped True on success, absent on failure.
function WireType.skip(_self, _reader)
    error("abstract_wire_type_skip", 2)
end

--- Requires side-effect-free field-domain validation.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @param _value any Candidate field value.
--- @return boolean valid Whether the value belongs to the field domain.
--- @return string? reason Stable validation failure.
function WireType.validate(_self, _value)
    error("abstract_wire_type_validate", 2)
end

--- Requires any frozen host representation constraint before field dispatch.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @return "number"|"cdata"|nil mode Required mode, or nil when unconstrained.
function WireType.getInteger64Requirement(_self)
    error("abstract_wire_type_integer64_requirement", 2)
end

--- Requires validated intrinsic field size without allocating encoded output.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @param _value any Candidate field value.
--- @param _offset integer? Starting low-bit offset for internal alignment; defaults to zero.
--- @return integer? bits Exact intrinsic encoded bits, absent on failure.
--- @return string? reason Stable validation failure.
function WireType.measure(_self, _value, _offset)
    error("abstract_wire_type_measure", 2)
end

--- Requires finite intrinsic bit bounds, excluding outer alignment but including internal barriers.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @param _offset integer? Starting low-bit offset; defaults to zero.
--- @return integer minimumBits Minimum encoded field bits.
--- @return integer maximumBits Maximum encoded field bits.
function WireType.getBitBounds(_self, _offset)
    error("abstract_wire_type_bounds", 2)
end

--- Requires an explicit byte-alignment declaration for plan construction.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @return boolean aligned Whether the field begins at a byte boundary.
function WireType.isByteAligned(_self)
    error("abstract_wire_type_alignment", 2)
end

--- Requires bounded canonical type-description bytes, never executable peer code.
--- @param _self SyncWireType Abstract receiver, ignored.
--- @return string signature Canonical field-type description.
function WireType.getSignature(_self)
    error("abstract_wire_type_signature", 2)
end

return WireType
