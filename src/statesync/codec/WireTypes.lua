--- Exposes immutable wire definitions and parameterized factories as class-owned declarations.

local Class = require("statesync.core.Class")
local PrimitiveType = require("statesync.codec.PrimitiveType")
local EnumType = require("statesync.codec.EnumType")
local FlagsType = require("statesync.codec.FlagsType")
local OptionalType = require("statesync.codec.OptionalType")
local NativeIntegerType = require("statesync.codec.NativeIntegerType")
local FixedType = require("statesync.codec.FixedType")
local ArrayType = require("statesync.codec.ArrayType")
local StructType = require("statesync.codec.StructType")
local WireType = require("statesync.codec.WireType")

--- @class SyncWireTypes
--- @field bool SyncPrimitiveType Packed boolean.
--- @field uint8 SyncPrimitiveType One-byte unsigned integer.
--- @field uint16 SyncPrimitiveType Two-byte unsigned integer.
--- @field uint32 SyncPrimitiveType Four-byte unsigned integer.
--- @field int8 SyncPrimitiveType One-byte signed integer.
--- @field int16 SyncPrimitiveType Two-byte signed integer.
--- @field int32 SyncPrimitiveType Four-byte signed integer.
--- @field uint64 SyncPrimitiveType Eight-byte number-domain unsigned integer.
--- @field int64 SyncPrimitiveType Eight-byte number-domain signed integer.
--- @field varuint SyncPrimitiveType Canonical uint32 LEB128.
--- @field varint SyncPrimitiveType Canonical int32 zigzag LEB128.
--- @field float32 SyncPrimitiveType Canonical finite binary32.
--- @field float64 SyncPrimitiveType Canonical finite binary64.
--- @field string8 SyncPrimitiveType UTF-8 with a one-byte prefix and 255-byte ceiling.
--- @field string16 SyncPrimitiveType UTF-8 with a two-byte prefix and current primitive ceiling.
--- @field string32 SyncPrimitiveType UTF-8 with a four-byte prefix and current primitive ceiling.
--- @field blob16 SyncPrimitiveType Binary with a two-byte prefix and 65535-byte content ceiling.
--- @field blob32 SyncPrimitiveType Binary with a four-byte prefix and 256-KiB content ceiling.
local WireTypes = Class.define("SyncWireTypes")
WireTypes.bool = PrimitiveType:new({ kind = "bool" })
WireTypes.uint8 = PrimitiveType:new({ kind = "unsigned", width = 1 })
WireTypes.uint16 = PrimitiveType:new({ kind = "unsigned", width = 2 })
WireTypes.uint32 = PrimitiveType:new({ kind = "unsigned", width = 4 })
WireTypes.int8 = PrimitiveType:new({ kind = "signed", width = 1 })
WireTypes.int16 = PrimitiveType:new({ kind = "signed", width = 2 })
WireTypes.int32 = PrimitiveType:new({ kind = "signed", width = 4 })
WireTypes.uint64 = PrimitiveType:new({ kind = "uint64" })
WireTypes.int64 = PrimitiveType:new({ kind = "int64" })
WireTypes.varuint = PrimitiveType:new({ kind = "varuint" })
WireTypes.varint = PrimitiveType:new({ kind = "varint" })
WireTypes.float32 = PrimitiveType:new({ kind = "float32" })
WireTypes.float64 = PrimitiveType:new({ kind = "float64" })
WireTypes.string8 = PrimitiveType:new({ kind = "string", width = 1 })
WireTypes.string16 = PrimitiveType:new({ kind = "string", width = 2 })
WireTypes.string32 = PrimitiveType:new({ kind = "string", width = 4 })
WireTypes.blob16 = PrimitiveType:new({ kind = "blob", width = 2 })
WireTypes.blob32 = PrimitiveType:new({ kind = "blob", width = 4 })

--- Declares packed unsigned bits without an implicit byte barrier.
--- @param width integer Packed bits, zero through 48; zero admits only value zero.
--- @return SyncPrimitiveType wireType Immutable unsigned bit domain.
function WireTypes.uintBits(width)
    return PrimitiveType:new({ kind = "bits", width = width })
end

--- Declares a finite packed enum whose names and order participate in its signature.
--- @param names string[] Dense unique nonempty bounded UTF-8 values.
--- @return SyncEnumType wireType Immutable enum declaration.
function WireTypes.enum(names)
    return EnumType:new(names)
end

--- Declares a named packed mask with one bit per copied UTF-8 name.
--- @param names string[] One through 48 distinct bounded names, in low-bit-first order.
--- @return SyncFlagsType wireType Immutable numeric flag-mask declaration.
function WireTypes.flags(names)
    return FlagsType:new(names)
end

--- Declares an exact-endpoint finite quantized grid with optional explicit clamping.
--- @param minimum number Finite lower endpoint.
--- @param maximum number Finite upper endpoint on the reconstruction grid.
--- @param step number Positive finite reliably separated grid increment.
--- @param options table? Plain optional clamp boolean; defaults to false.
--- @return SyncFixedType wireType Immutable packed quantized declaration.
function WireTypes.fixed(minimum, maximum, step, options)
    return FixedType:new(minimum, maximum, step, options)
end

--- Declares a bounded recursively qualified indexed array with canonical count.
--- @param inner SyncWireType Immutable qualified child.
--- @param maximum integer Required maximum element count, zero through 65535 within recursive item limits.
--- @return SyncArrayType wireType Immutable independent array declaration.
function WireTypes.array(inner, maximum)
    return ArrayType:new(inner, maximum)
end

--- Declares a bounded plain map with ordered semantic property names.
--- @param fields table<integer, table> Exact ordered name/type tuples, zero through 64 fields.
--- @return SyncStructType wireType Immutable independent named-map declaration.
function WireTypes.struct(fields)
    return StructType:new(fields)
end

--- Declares explicit nullable qualified values with one packed presence bit.
--- @param inner SyncWireType Exact qualified non-optional library declaration.
--- @return SyncOptionalType wireType Immutable nullable composition.
function WireTypes.optional(inner)
    return OptionalType:new(inner)
end

--- Gives an existing immutable wire definition a canonical local semantic name.
--- @param name string ASCII type identifier of at most 64 bytes.
--- @param inner SyncWireType Exact qualified immutable child declaration.
--- @return SyncNamedWireType wireType Immutable named composition.
function WireTypes.named(name, inner)
    return WireType.named(name, inner)
end

--- Explicitly selects a full uint64_t scalar domain without changing numeric uint64 defaults.
--- @return SyncNativeIntegerType wireType Immutable native unsigned declaration; requires LuaJIT FFI.
function WireTypes.nativeUint64()
    return NativeIntegerType:new(false)
end

--- Explicitly selects a full int64_t scalar domain without changing numeric int64 defaults.
--- @return SyncNativeIntegerType wireType Immutable native signed declaration; requires LuaJIT FFI.
function WireTypes.nativeInt64()
    return NativeIntegerType:new(true)
end

--- Declares exact raw bytes without a length prefix or UTF-8 policy.
--- @param length integer Fixed bytes, zero through the current buffer ceiling.
--- @return SyncPrimitiveType wireType Immutable fixed-byte declaration.
function WireTypes.bytes(length)
    return PrimitiveType:new({ kind = "bytes", width = length })
end

--- Declares a bounded UTF-8 primitive without mutating any predefined alias.
--- @param prefixBytes integer Length-prefix bytes, one, two or four.
--- @param maximumBytes integer Maximum text bytes, including zero for empty-only content.
--- @return SyncPrimitiveType wireType Immutable UTF-8 declaration.
function WireTypes.string(prefixBytes, maximumBytes)
    assert(maximumBytes ~= nil, "missing_primitive_maximum")
    return PrimitiveType:new({ kind = "string", width = prefixBytes, maximum = maximumBytes })
end

--- Declares bounded binary content without mutating any predefined alias.
--- @param prefixBytes integer Length-prefix bytes, one, two or four.
--- @param maximumBytes integer Maximum binary bytes, including zero for empty-only content.
--- @return SyncPrimitiveType wireType Immutable binary declaration.
function WireTypes.blob(prefixBytes, maximumBytes)
    assert(maximumBytes ~= nil, "missing_primitive_maximum")
    return PrimitiveType:new({ kind = "blob", width = prefixBytes, maximum = maximumBytes })
end

return WireTypes
