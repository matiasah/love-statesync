--- Defines the class-based field-codec role without loading optional native providers.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local qualified = setmetatable({}, { __mode = "k" })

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

--- @class SyncNamedWireType:SyncWireType
--- @field private _inner SyncWireType Exact qualified immutable composed value.
--- @field protected _nestingDepth integer Child depth plus one named-composition layer.
--- @field protected _maximumDecodedItems integer Child decoded bound; naming adds no value container.
--- @field private _integer64Requirement "number"|"cdata"|nil Captured child representation constraint.
--- @field private _signature string Canonical named-composition descriptor.
--- @field private _read fun(self:SyncWireType,reader:SyncByteReader):any Captured child read.
--- @field private _write fun(self:SyncWireType,writer:SyncByteWriter,value:any):boolean,string? Captured child write.
--- @field private _skip fun(self:SyncWireType,reader:SyncByteReader):true? Captured child skip.
--- @field private _validate fun(self:SyncWireType,value:any):boolean,string? Captured child validation.
--- @field private _measure fun(self:SyncWireType,value:any,offset:integer?):integer?,string? Captured child measurement.
--- @field private _getBitBounds fun(self:SyncWireType,offset:integer?):integer,integer Captured child bounds.
--- @field private _aligned boolean Captured child byte-alignment requirement.
--- @field private _fieldMeta table Shared class-method lookup for private immutable state.
--- @diagnostic disable-next-line: assign-type-mismatch
local NamedType = Class.define("SyncNamedWireType", WireType)
NamedType._fieldMeta = { __index = NamedType }

--- Rejects mutation of a named composition.
--- @param _self SyncNamedWireType Target immutable value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function NamedType.__newindex(_self, _key, _value)
    error("named_type_is_immutable", 2)
end

--- Captures one qualified child under a bounded semantic name.
--- @param _self SyncNamedWireType Class receiver, ignored by the immutable factory.
--- @param name string ASCII type identifier of at most 64 bytes.
--- @param inner SyncWireType Exact qualified immutable child declaration.
--- @return SyncNamedWireType wireType Immutable named composition.
function NamedType.new(_self, name, inner)
    assert(type(name) == "string" and #name <= 64
        and name:match("^[A-Za-z_][A-Za-z0-9_]*$"), "invalid_named_type_name")
    assert(WireType.isQualified(inner), "unqualified_named_type")
    local depth = inner:getNestingDepth() + 1
    local limits = Limits.bootstrap()
    assert(depth <= limits:get("codecTypeDepth"), "codec_type_depth_limit")
    local childSignature = inner:getSignature()
    assert(#name + #childSignature + 6 <= limits:get("typeSignatureBytes"),
        "named_type_signature_limit")
    local aligned = inner:isByteAligned()
    local state = setmetatable({
        _inner = inner, _nestingDepth = depth,
        _maximumDecodedItems = inner:getMaximumDecodedItems(),
        _integer64Requirement = inner:getInteger64Requirement(),
        _read = inner.read, _write = inner.write, _skip = inner.skip,
        _validate = inner.validate, _measure = inner.measure, _getBitBounds = inner.getBitBounds,
        _aligned = aligned,
        _signature = string.char(1, 22) .. assert(UnsignedLE.encode(#name, 2)) .. name
            .. assert(UnsignedLE.encode(#childSignature, 2)) .. childSignature,
    }, NamedType._fieldMeta)
    return WireType._qualify(setmetatable({}, {
        __index = state, __newindex = NamedType.__newindex, __metatable = NamedType,
    }))
end

--- Preserves the child's decoded value without creating per-operation storage.
--- @param reader SyncByteReader Bounded message reader.
--- @return any value Decoded child value.
function NamedType:read(reader)
    local value = self._read(self._inner, reader)
    return value
end

--- Delegates the child's complete field write.
--- @param writer SyncByteWriter Bounded output owner.
--- @param value any Candidate child value.
--- @return boolean accepted Whether the complete child value was written.
--- @return string? reason Stable writer failure.
function NamedType:write(writer, value)
    local accepted, reason = self._write(self._inner, writer, value)
    return accepted, reason
end

--- Delegates read-equivalent validating skip without materializing the child.
--- @param reader SyncByteReader Bounded message reader.
--- @return true? skipped True on success, absent on failure.
function NamedType:skip(reader)
    local skipped = self._skip(self._inner, reader)
    return skipped
end

--- Validates the child's value domain without allocation or owner mutation.
--- @param value any Candidate child value.
--- @return boolean valid Whether the value belongs to the child domain.
--- @return string? reason Stable validation failure.
function NamedType:validate(value)
    local valid, reason = self._validate(self._inner, value)
    return valid, reason
end

--- Measures the child at the same bit offset.
--- @param value any Candidate child value.
--- @param offset integer? Starting low-bit offset; defaults to zero.
--- @return integer? bits Exact intrinsic child bits, absent on failure.
--- @return string? reason Stable validation failure.
function NamedType:measure(value, offset)
    local bits, reason = self._measure(self._inner, value, offset)
    return bits, reason
end

--- Reads the child's minimum and maximum intrinsic bit bounds.
--- @param offset integer? Starting low-bit offset; defaults to zero.
--- @return integer minimumBits Minimum intrinsic child bits.
--- @return integer maximumBits Maximum intrinsic child bits.
function NamedType:getBitBounds(offset)
    local minimum, maximum = self._getBitBounds(self._inner, offset)
    return minimum, maximum
end

--- Preserves the child's outer byte-alignment requirement.
--- @return boolean aligned Whether the child begins on a byte boundary.
function NamedType:isByteAligned()
    return self._aligned
end

--- Returns the captured named-composition descriptor.
--- @return string signature Version one, kind 22, semantic name and length-delimited child descriptor.
function NamedType:getSignature()
    return self._signature
end

--- Preserves a child's numeric/native integer64 requirement.
--- @return "number"|"cdata"|nil mode Captured child representation constraint.
function NamedType:getInteger64Requirement()
    local mode = self._integer64Requirement
    return mode
end

--- Creates a local named composition of an existing qualified immutable type.
--- @param name string ASCII type identifier of at most 64 bytes.
--- @param inner SyncWireType Exact qualified immutable child declaration.
--- @return SyncNamedWireType wireType Immutable named composition.
function WireType.named(name, inner)
    return NamedType:new(name, inner)
end

--- Checks exact library-owned named compositions without accepting subclasses.
--- @param object any Candidate immutable declaration.
--- @return boolean named Whether the object is an exact named composition.
function WireType.isNamed(object)
    return type(object) == "table" and qualified[object] == NamedType
end

--- Validates identity and concrete class methods without accepting instance callbacks.
--- @param object any Candidate field codec.
--- @return SyncWireType wireType Validated field-codec role.
function WireType.validateRole(object)
    return Class.assertRole(object, WireType, WireType._required)
end

--- Marks a constructed library value after validating its concrete role and class.
--- This private Lua-state convention is not a security boundary against local code.
--- @param object SyncWireType Newly constructed immutable declaration.
--- @return SyncWireType wireType The registered declaration.
function WireType._qualify(object)
    WireType.validateRole(object)
    local typeClass = getmetatable(object)
    local known = typeClass == NamedType
    if not known then
        for _, module in ipairs(WireType._qualifiedModules) do
            if typeClass == require(module) then known = true; break end
        end
    end
    assert(known, "unqualified_wire_type_class")
    qualified[object] = typeClass
    return object
end

--- Checks exact library-constructed values without trusting a protected-metatable label.
--- @param object any Candidate immutable declaration.
--- @return boolean qualified Whether this identity was registered by a builtin constructor.
function WireType.isQualified(object)
    return type(object) == "table" and qualified[object] ~= nil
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
