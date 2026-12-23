--- Encodes finite quantized scalars on admitted binary64 grids with explicit clamping semantics.

local Class = require("statesync.core.Class")
local WireType = require("statesync.codec.WireType")
local Ieee754 = require("statesync.codec.Ieee754")

--- @class SyncFixedType:SyncWireType
--- @field private _minimum number Inclusive canonical finite lower endpoint.
--- @field private _maximum number Inclusive canonical finite upper endpoint.
--- @field private _step number Positive finite grid increment.
--- @field private _last integer Largest admitted zero-based grid code.
--- @field private _bits integer Minimal packed code width, zero through 48.
--- @field private _clamp boolean Whether finite outside values select the nearest endpoint.
--- @field private _signature string Canonical version/kind/clamp and three binary64 parameters.
--- @field private _fieldMeta table Shared class-method lookup for private immutable state.
local FixedType = Class.define("SyncFixedType", WireType)
FixedType._fieldMeta = { __index = FixedType }

--- Rejects mutation without retaining a global value registry.
--- @param _self SyncFixedType Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function FixedType.__newindex(_self, _key, _value)
    error("fixed_type_is_immutable", 2)
end

--- Bounds binary64 rounding spacing, including zero and subnormal magnitudes.
--- @param value number Finite nonnegative magnitude.
--- @return number spacing Conservative positive representable spacing.
function FixedType._spacing(value)
    if value == 0 then return 2 ^ -1074 end
    local _, exponent = math.frexp(value)
    return math.max(2 ^ -1074, 2 ^ (exponent - 53))
end

--- Rounds a nonnegative normalized coordinate without the below-half plus-one-half addition trap.
--- @param value number Finite nonnegative normalized coordinate.
--- @return integer rounded Nearest integer, exact half ties toward the greater integer.
function FixedType._nearest(value)
    local whole = math.floor(value)
    if value - whole >= 0.5 then return whole + 1 end
    return whole
end

--- Admits exact endpoints and conservatively separated reconstruction before publishing a grid.
--- @param _self SyncFixedType Class receiver, ignored by the leaf value factory.
--- @param minimum number Finite lower endpoint.
--- @param maximum number Finite upper endpoint, no less than minimum.
--- @param step number Positive finite increment.
--- @param options table? Plain optional clamp boolean; defaults to false.
--- @return SyncFixedType wireType Immutable independent quantized domain.
function FixedType.new(_self, minimum, maximum, step, options)
    assert(Ieee754._finite(minimum) and Ieee754._finite(maximum) and maximum >= minimum,
        "invalid_fixed_range")
    assert(Ieee754._finite(step) and step > 0, "invalid_fixed_step")
    local clamp = false
    if options ~= nil then
        assert(type(options) == "table" and getmetatable(options) == nil, "invalid_fixed_options")
        for key in next, options do assert(key == "clamp", "invalid_fixed_option") end
        if options.clamp ~= nil then
            assert(type(options.clamp) == "boolean", "invalid_fixed_clamp")
            clamp = options.clamp
        end
    end
    if minimum == 0 then minimum = 0 end
    if maximum == 0 then maximum = 0 end
    local last = 0
    if maximum > minimum then
        local span = maximum - minimum
        assert(Ieee754._finite(span), "invalid_fixed_range")
        local normalized = span / step
        assert(Ieee754._finite(normalized) and normalized <= 281474976710655, "fixed_step_limit")
        last = FixedType._nearest(normalized)
        assert(last >= 1 and last <= 281474976710655, "fixed_step_limit")
        local displacement = last * step
        assert(minimum + displacement == maximum, "fixed_endpoint_not_on_grid")
        local spacing = FixedType._spacing(displacement)
            + FixedType._spacing(math.max(math.abs(minimum), math.abs(maximum)))
        assert(step > 8 * spacing, "fixed_precision_limit")
    end
    local bits, capacity = 0, 1
    while capacity <= last do bits, capacity = bits + 1, capacity * 2 end
    local state = setmetatable({
        _minimum = minimum, _maximum = maximum, _step = step,
        _last = last, _bits = bits, _clamp = clamp,
        _signature = string.char(1, 19, clamp and 1 or 0)
            .. assert(Ieee754.encode64(minimum)) .. assert(Ieee754.encode64(maximum))
            .. assert(Ieee754.encode64(step)),
    }, FixedType._fieldMeta)
    return WireType.validateRole(setmetatable({}, {
        __index = state, __newindex = FixedType.__newindex, __metatable = FixedType,
    }))
end

--- Validates finite input without moving a byte owner or normalizing an outside value implicitly.
--- @param value any Candidate Lua number.
--- @return boolean valid Whether it belongs to the declared write domain.
--- @return string? reason Finite-type or explicit out-of-range refusal.
function FixedType:validate(value)
    if not Ieee754._finite(value) then return false, "invalid_fixed_value" end
    if not self._clamp and (value < self._minimum or value > self._maximum) then
        return false, "fixed_out_of_range"
    end
    return true
end

--- Measures an admitted quantized scalar without allocating or progressing I/O.
--- @param value any Candidate Lua number.
--- @param _offset integer? Ignored for packed leaf values; defaults to zero.
--- @return integer? bits Fixed packed width, absent on failure.
--- @return string? reason Domain refusal.
function FixedType:measure(value, _offset)
    local valid, reason = self:validate(value)
    if not valid then return nil, reason end
    return self._bits
end

--- Selects endpoint-first clamping and nearest normalized integral codes for admitted values.
--- @param value number Previously validated finite input.
--- @return integer code Zero-based bounded grid position.
function FixedType:_code(value)
    if value <= self._minimum then return 0 end
    if value >= self._maximum then return self._last end
    local code = FixedType._nearest((value - self._minimum) / self._step)
    return math.min(self._last, math.max(0, code))
end

--- Reconstructs one admitted grid code and canonicalizes arithmetic zero.
--- @param code integer Valid zero-based code.
--- @return number value Finite grid value within the declared endpoints.
function FixedType:_value(code)
    local value = self._minimum + code * self._step
    if value == 0 then return 0 end
    return value
end

--- Reads a complete non-spare code before committing any bit/cursor progress.
--- @param reader SyncByteReader Bounded input owner.
--- @return number? value Reconstructed number, absent on sticky failure.
function FixedType:read(reader)
    local code = reader:readBits(self._bits, self._last)
    if code == nil then return end
    return self:_value(code)
end

--- Validates and quantizes before the packed writer's whole-field preflight.
--- @param writer SyncByteWriter Selected bounded output owner.
--- @param value any Candidate finite input.
--- @return boolean accepted Whether the complete code was written.
--- @return string? reason First sticky writer refusal.
function FixedType:write(writer, value)
    if not writer:ok() then return false, writer:getError() end
    if not self:validate(value) then return writer:reject() end
    return writer:writeBits(self:_code(value), self._bits)
end

--- Applies the same spare-code/slice validation without reconstructing a number.
--- @param reader SyncByteReader Bounded input owner.
--- @return true? skipped True on success, absent on sticky failure.
function FixedType:skip(reader)
    if reader:readBits(self._bits, self._last) == nil then return end
    return true
end

--- Reads the exact packed width without terminal padding.
--- @param _offset integer? Ignored for packed leaf values; defaults to zero.
--- @return integer minimumBits Minimum intrinsic bits.
--- @return integer maximumBits Maximum intrinsic bits.
function FixedType:getBitBounds(_offset)
    return self._bits, self._bits
end

--- Keeps quantized scalars packed with adjacent bit fields.
--- @param _self SyncFixedType Stateless receiver, ignored.
--- @return false aligned No preceding byte barrier.
function FixedType.isByteAligned(_self)
    return false
end

--- Leaves eight-byte integer representation unconstrained.
--- @param _self SyncFixedType Stateless receiver, ignored.
--- @return nil mode No integer64 requirement.
function FixedType.getInteger64Requirement(_self)
    return nil
end

--- Reads canonical finite range/step and explicit clamp metadata.
--- @return string signature Version one, kind 19, clamp byte and three little-endian binary64 values.
function FixedType:getSignature()
    return self._signature
end

--- Reads the exact admitted grid declaration without creating a descriptor table.
--- @return number minimum Lower endpoint.
--- @return number maximum Upper endpoint.
--- @return number step Positive increment.
function FixedType:getRange()
    return self._minimum, self._maximum, self._step
end

--- Reads whether finite outside inputs deliberately select an endpoint.
--- @return boolean clamped Explicit declaration policy.
function FixedType:isClamped()
    return self._clamp
end

return FixedType
