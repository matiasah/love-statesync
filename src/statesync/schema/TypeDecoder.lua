--- Incrementally rebuilds bounded qualified wire types from canonical version-one descriptors.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Utf8 = require("statesync.core.Utf8")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local Ieee754 = require("statesync.codec.Ieee754")
local PrimitiveType = require("statesync.codec.PrimitiveType")
local NativeIntegerType = require("statesync.codec.NativeIntegerType")
local EnumType = require("statesync.codec.EnumType")
local FlagsType = require("statesync.codec.FlagsType")
local OptionalType = require("statesync.codec.OptionalType")
local ArrayType = require("statesync.codec.ArrayType")
local StructType = require("statesync.codec.StructType")
local WireType = require("statesync.codec.WireType")

--- @class SyncTypeDecoderOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field maximumBytes integer? Descriptor byte limit through 65535; defaults to 65535.
--- @field maximumNodes integer? Recursive node ceiling through 4096; defaults to 256.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncTypeDecodeFrame
--- @field first integer First descriptor byte in the original input.
--- @field last integer Last descriptor byte in the original input.
--- @field phase string Current parsing phase.
--- @field kind integer? Version-one descriptor kind.
--- @field position integer? Next name or field position.
--- @field count integer? Declared name or field count.
--- @field index integer? Names or fields already parsed.
--- @field names string[]? Tentative enum or flag names.
--- @field fields table[]? Tentative struct field declarations.
--- @field name string? Pending named wrapper or struct field name.
--- @field childFirst integer? First byte of a pending child descriptor.
--- @field childLast integer? Last byte of a pending child descriptor.
--- @field child SyncWireType? Rebuilt child awaiting a wrapper constructor.
--- @field maximum integer? Declared array count maximum.

--- @class SyncTypeDecoder
--- @field protected logger SyncLogger? Owned diagnostic handle until cleanup.
--- @field private _budget SyncBudget Borrowed result accounting scope.
--- @field private _reservation SyncReservation? Owned fixed decoder-slot admission.
--- @field private _outputReservation SyncReservation? Owned pending output capacity until transfer.
--- @field private _maximumBytes integer Maximum accepted descriptor bytes.
--- @field private _maximumNodes integer Maximum admitted type nodes.
--- @field private _input string? Borrowed immutable descriptor during decoding.
--- @field private _frames table<integer, SyncTypeDecodeFrame|false>? Preallocated bounded parse stack.
--- @field private _depth integer Active stack frame count.
--- @field private _nodes integer Type nodes visited in this decode.
--- @field private _output SyncWireType? Complete result awaiting transfer.
--- @field private _state "idle"|"pending"|"ready"|"failed"|"clearing"|"closed" Lifecycle state.
--- @field private _failure string? Stable failure of the current decode.
--- @field private _busy boolean Whether parsing or retirement is active.
--- @field private _primitiveKinds table<integer, string> Fixed primitive descriptor codes.
--- @diagnostic disable-next-line: assign-type-mismatch
local TypeDecoder = Class.define("SyncTypeDecoder")
TypeDecoder._primitiveKinds = {
    "bool", "unsigned", "signed", "varuint", "varint", "float32", "float64",
    "string", "blob", "bytes", "uint64", "int64", "bits",
}

--- Checks a bounded whole number without coercion.
--- @param value any Candidate number.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether it is a finite integer within the bounds.
function TypeDecoder._inRange(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Initializes the bounded parse stack and derives a diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function TypeDecoder:_initialize(parent)
    for index = 1, Limits.bootstrap():get("codecTypeDepth") + 1 do self._frames[index] = false end
    self.logger = LoggerFactory.derive(parent, "TypeDecoder")
end

--- Constructs an idle decoder with fixed parsing limits and no retained descriptor.
--- Failed constructor rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncTypeDecoderOptions Borrowed budget and optional limits.
--- @return SyncTypeDecoder decoder Open idle decoder.
function TypeDecoder:new(options)
    assert(self == TypeDecoder, "invalid_type_decoder_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_type_decoder_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumBytes" or key == "maximumNodes" or key == "logger",
            "invalid_type_decoder_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_type_decoder_budget")
    local dimensions = budget:getLimits()
    assert(dimensions:has("items") and dimensions:has("bytes"), "type_decoder_budget_requires_items_and_bytes")
    local maximumBytes, maximumNodes = options.maximumBytes, options.maximumNodes
    if maximumBytes == nil then maximumBytes = Limits.bootstrap():get("typeSignatureBytes") end
    if maximumNodes == nil then maximumNodes = 256 end
    assert(TypeDecoder._inRange(maximumBytes, 2, Limits.bootstrap():get("typeSignatureBytes")),
        "invalid_type_decoder_bytes")
    assert(TypeDecoder._inRange(maximumNodes, 1, Limits.bootstrap():get("schemaDescriptorNodes")),
        "invalid_type_decoder_nodes")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _maximumBytes = maximumBytes, _maximumNodes = maximumNodes,
        _frames = {}, _depth = 0, _nodes = 0, _state = "idle", _busy = false,
    }, TypeDecoder)
    local admitted = Budget.reserve(budget, { items = Limits.bootstrap():get("codecTypeDepth") + 2 })
    assert(admitted.ok, "type_decoder_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(TypeDecoder._initialize, owner, parent)
    if not initialized then
        if not pcall(TypeDecoder.dispose, owner) then error(owner, 0) end
        error("type_decoder_initialization_failed", 2)
    end
    return owner
end

--- Starts one descriptor after reserving conservative result and parser capacity.
--- @param bytes any Exact immutable descriptor bytes.
--- @return boolean started Whether decoding began.
--- @return string? reason Closed, busy, invalid descriptor or unavailable capacity.
function TypeDecoder:begin(bytes)
    return self:beginSlice(bytes, 1, type(bytes) == "string" and #bytes or 0)
end

--- Starts a bounded descriptor slice without copying its enclosing immutable string.
--- The caller must separately account for and retain the whole enclosing input.
--- @param bytes any Enclosing immutable byte string.
--- @param offset any One-based descriptor start.
--- @param length any Exact descriptor byte count.
--- @return boolean started Whether decoding began.
--- @return string? reason Closed, busy, invalid descriptor slice or unavailable capacity.
function TypeDecoder:beginSlice(bytes, offset, length)
    if self._state == "closed" then return false, "type_decoder_closed" end
    if self._busy or self._state ~= "idle" then return false, "type_decoder_in_use" end
    if type(bytes) ~= "string" or not TypeDecoder._inRange(offset, 1, #bytes + 1)
        or not TypeDecoder._inRange(length, 2, self._maximumBytes) or length > #bytes - offset + 1 then
        return false, "invalid_type_descriptor"
    end
    self._busy = true
    -- Each node occupies at least its own version and kind bytes.
    local nodes = math.min(self._maximumNodes, math.floor(length / 2))
    local called, admitted = pcall(Budget.reserve, self._budget, {
        items = 64 + nodes * 16 + length * 4,
        bytes = length * (Limits.bootstrap():get("codecTypeDepth") + 3),
    })
    if not called then self._busy = false; error(admitted, 0) end
    if not admitted.ok then self._busy = false; return false, "type_descriptor_capacity_unavailable" end
    self._outputReservation = admitted.value
    self._input, self._depth, self._nodes = bytes, 1, 1
    self._frames[1] = { first = offset, last = offset + length - 1, phase = "start" }
    self._state, self._failure, self._busy = "pending", nil, false
    return true
end

--- Reads an unsigned little-endian field strictly within one descriptor frame.
--- @param frame SyncTypeDecodeFrame Enclosing descriptor bounds.
--- @param position integer One-based field position.
--- @param width integer Byte width through six.
--- @return integer? value Decoded integer, absent when truncated.
function TypeDecoder:_unsigned(frame, position, width)
    if position < frame.first or position + width - 1 > frame.last then return nil end
    return UnsignedLE.decode(self._input, position, width)
end

--- Pushes a completely bounded child slice without recursive Lua calls.
--- @param first integer First child byte.
--- @param last integer Last child byte.
--- @return boolean pushed Whether the child frame was admitted.
--- @return string? reason Descriptor depth, node or slice refusal.
function TypeDecoder:_push(first, last)
    local parent = self._frames[self._depth]
    if first < parent.first or last > parent.last or first > last then return false, "truncated_type_descriptor" end
    if self._depth >= Limits.bootstrap():get("codecTypeDepth") + 1 then
        return false, "type_descriptor_depth_limit"
    end
    if self._nodes >= self._maximumNodes then return false, "type_descriptor_node_limit" end
    self._depth, self._nodes = self._depth + 1, self._nodes + 1
    self._frames[self._depth] = { first = first, last = last, phase = "start" }
    return true
end

--- Verifies reconstructed canonical bytes before transferring a child to its parent.
--- @param wireType SyncWireType Fully reconstructed qualified type.
--- @return string? failure Noncanonical descriptor or parser invariant failure.
function TypeDecoder:_complete(wireType)
    local frame = self._frames[self._depth]
    if wireType:getSignature() ~= self._input:sub(frame.first, frame.last) then
        return "noncanonical_type_descriptor"
    end
    self._frames[self._depth] = false
    self._depth = self._depth - 1
    if self._depth == 0 then
        self._output, self._state = wireType, "ready"
        return
    end
    local parent = self._frames[self._depth]
    if parent.phase == "waiting_child" then
        parent.child, parent.phase = wireType, "build_child"
    elseif parent.phase == "waiting_field" then
        parent.index = parent.index + 1
        parent.fields[parent.index] = { parent.name, wireType }
        parent.position, parent.name, parent.phase = parent.childLast + 1, nil, "fields"
    else
        return "type_decoder_invariant"
    end
end

--- Starts one descriptor node or constructs a fixed-size leaf.
--- @param frame SyncTypeDecodeFrame Active node frame.
--- @return string? failure Stable malformed or unsupported descriptor reason.
function TypeDecoder:_start(frame)
    local first, last = frame.first, frame.last
    if last - first + 1 < 2 then return "truncated_type_descriptor" end
    local version, kind = self._input:byte(first, first + 1)
    if version ~= 1 then return "unsupported_type_descriptor_version" end
    frame.kind = kind
    if kind >= 1 and kind <= 13 then
        if last - first + 1 ~= 10 then return "invalid_type_descriptor" end
        local width, maximum = self:_unsigned(frame, first + 2, 4), self:_unsigned(frame, first + 6, 4)
        local name = TypeDecoder._primitiveKinds[kind]
        local options = { kind = name, width = width }
        if name == "string" or name == "blob" then options.maximum = maximum
        elseif maximum ~= 0 then return "noncanonical_type_descriptor" end
        return self:_complete(PrimitiveType:new(options))
    end
    if kind == 17 or kind == 18 then
        if last - first + 1 ~= 10 then return "invalid_type_descriptor" end
        local available = pcall(require, "ffi")
        if not available then return "native_type_unavailable" end
        return self:_complete(NativeIntegerType:new(kind == 18))
    end
    if kind == 19 then
        if last - first + 1 ~= 27 then return "invalid_type_descriptor" end
        local clamp = self._input:byte(first + 2)
        if clamp ~= 0 and clamp ~= 1 then return "invalid_type_descriptor" end
        local minimum = Ieee754.decode64(self._input, first + 3)
        local maximum = Ieee754.decode64(self._input, first + 11)
        local step = Ieee754.decode64(self._input, first + 19)
        if minimum == nil or maximum == nil or step == nil then return "invalid_type_descriptor" end
        return self:_complete(require("statesync.codec.FixedType"):new(minimum, maximum, step, { clamp = clamp == 1 }))
    end
    if kind == 14 or kind == 16 then
        local count = kind == 14 and self:_unsigned(frame, first + 2, 2) or self:_unsigned(frame, first + 2, 1)
        local ceiling = Limits.bootstrap():get(kind == 14 and "enumValues" or "flagNames")
        if not count or count < 1 or count > ceiling then return "invalid_type_descriptor" end
        frame.count, frame.index, frame.names = count, 0, {}
        frame.position, frame.phase = first + (kind == 14 and 4 or 3), "names"
        return
    end
    if kind == 21 then
        local count = self:_unsigned(frame, first + 2, 1)
        if not count or count > Limits.bootstrap():get("formatFields") then return "invalid_type_descriptor" end
        frame.count, frame.index, frame.fields, frame.position, frame.phase = count, 0, {}, first + 3, "fields"
        return
    end
    if kind == 15 or kind == 20 or kind == 22 then
        local position = first + 2
        if kind == 20 then
            frame.maximum = self:_unsigned(frame, position, 4)
            if frame.maximum == nil then return "truncated_type_descriptor" end
            position = position + 4
        elseif kind == 22 then
            local length = self:_unsigned(frame, position, 2)
            if not length or length == 0 or position + 2 + length - 1 > last then
                return "truncated_type_descriptor"
            end
            if length > 64 then return "invalid_type_descriptor" end
            frame.name = self._input:sub(position + 2, position + 1 + length)
            if not frame.name:match("^[A-Za-z_][A-Za-z0-9_]*$") then return "invalid_type_descriptor" end
            position = position + 2 + length
        end
        local length = self:_unsigned(frame, position, 2)
        if not length or length == 0 then return "truncated_type_descriptor" end
        frame.childFirst, frame.childLast = position + 2, position + 1 + length
        if frame.childLast ~= last then return "invalid_type_descriptor" end
        frame.phase = "waiting_child"
        local pushed, failure = self:_push(frame.childFirst, frame.childLast)
        if not pushed then return failure end
        return
    end
    return "unsupported_type_descriptor_kind"
end

--- Parses one enum/flags name or publishes its complete validated declaration.
--- @param frame SyncTypeDecodeFrame Active named-values frame.
--- @return string? failure Stable malformed input reason.
function TypeDecoder:_names(frame)
    if frame.index == frame.count then
        if frame.position ~= frame.last + 1 then return "invalid_type_descriptor" end
        if frame.kind == 14 then return self:_complete(EnumType:new(frame.names)) end
        return self:_complete(FlagsType:new(frame.names))
    end
    local length = self:_unsigned(frame, frame.position, 1)
    if not length or length == 0 or frame.position + length > frame.last then return "truncated_type_descriptor" end
    if not Utf8.validateSlice(self._input, frame.position + 1, length, Limits.bootstrap():get("enumNameBytes")) then
        return "invalid_type_descriptor"
    end
    frame.index = frame.index + 1
    frame.names[frame.index] = self._input:sub(frame.position + 1, frame.position + length)
    frame.position = frame.position + length + 1
end

--- Parses one struct field header or publishes the complete struct.
--- @param frame SyncTypeDecodeFrame Active struct frame.
--- @return string? failure Stable malformed input reason.
function TypeDecoder:_fields(frame)
    if frame.index == frame.count then
        if frame.position ~= frame.last + 1 then return "invalid_type_descriptor" end
        return self:_complete(StructType:new(frame.fields))
    end
    local position = frame.position
    local length = self:_unsigned(frame, position, 1)
    if not length or length == 0 or position + length > frame.last then return "truncated_type_descriptor" end
    if length > 64 then return "invalid_type_descriptor" end
    local childLength = self:_unsigned(frame, position + length + 1, 2)
    if not childLength or childLength == 0 then return "truncated_type_descriptor" end
    frame.name = self._input:sub(position + 1, position + length)
    if not frame.name:match("^[A-Za-z_][A-Za-z0-9_]*$") then return "invalid_type_descriptor" end
    frame.childFirst, frame.childLast = position + length + 3, position + length + 2 + childLength
    frame.phase = "waiting_field"
    local pushed, failure = self:_push(frame.childFirst, frame.childLast)
    if not pushed then return failure end
end

--- Advances one bounded parser state or constructs one completed wrapper.
--- @return string? failure Stable parsing failure.
function TypeDecoder:_advance()
    local frame = self._frames[self._depth]
    if frame.phase == "start" then return self:_start(frame) end
    if frame.phase == "names" then return self:_names(frame) end
    if frame.phase == "fields" then return self:_fields(frame) end
    if frame.phase == "build_child" then
        if frame.kind == 15 then return self:_complete(OptionalType:new(frame.child)) end
        if frame.kind == 20 then return self:_complete(ArrayType:new(frame.child, frame.maximum)) end
        if frame.kind == 22 then return self:_complete(WireType.named(frame.name, frame.child)) end
    end
    return "type_decoder_invariant"
end

--- Advances at most the requested parser transitions without exposing a partial type.
--- @param maximumWork any Positive transition count through 32.
--- @return "pending"|"ready"|nil state Current state, absent on failure.
--- @return integer|string processed Transitions performed or stable failure reason.
function TypeDecoder:step(maximumWork)
    if self._state == "closed" then return nil, "type_decoder_closed" end
    if self._busy then return nil, "type_decoder_in_use" end
    if self._state == "failed" then return nil, self._failure end
    if not TypeDecoder._inRange(maximumWork, 1, Limits.bootstrap():get("schemaDescriptorWork")) then
        return nil, "invalid_type_decoder_work"
    end
    if self._state == "ready" then return "ready", 0 end
    if self._state ~= "pending" then return nil, "type_decoder_not_started" end
    self._busy = true
    local processed = 0
    while processed < maximumWork and self._state == "pending" do
        local called, failure = pcall(TypeDecoder._advance, self)
        processed = processed + 1
        if not called then failure = "invalid_type_descriptor" end
        if failure then self._state, self._failure = "failed", failure end
    end
    self._busy = false
    if self._state == "failed" then return nil, self._failure end
    return self._state, processed
end

--- Transfers a complete type and its accounting reservation to the consumer.
--- @return SyncWireType? wireType Complete qualified immutable type, absent on refusal.
--- @return SyncReservation|string reservation Transferred output reservation or stable reason.
function TypeDecoder:take()
    if self._state == "closed" then return nil, "type_decoder_closed" end
    if self._busy then return nil, "type_decoder_in_use" end
    if self._state == "failed" then return nil, self._failure end
    if self._state ~= "ready" then return nil, "type_decoder_not_ready" end
    local wireType, reservation = self._output, self._outputReservation
    self._input, self._output, self._outputReservation = nil, nil, nil
    self._depth, self._nodes, self._state = 0, 0, "idle"
    return wireType, reservation
end

--- Drops staged references and releases pending output capacity, preserving failed ownership.
--- @return boolean released Whether the pending result was retired.
function TypeDecoder:_clear()
    self._state = "clearing"
    self._input, self._output = nil, nil
    if self._frames then
        for index = 1, Limits.bootstrap():get("codecTypeDepth") + 1 do self._frames[index] = false end
    end
    self._depth, self._nodes = 0, 0
    if self._outputReservation then
        local called, result = pcall(self._outputReservation.release, self._outputReservation)
        if not called or type(result) ~= "table" or not result.ok then return false end
        self._outputReservation = nil
    end
    self._failure, self._state = nil, "idle"
    return true
end

--- Abandons an unfinished, failed or unclaimed result, with retryable cleanup.
--- @return boolean aborted Whether the pending ownership was retired.
--- @return string? reason Closed, busy or retryable output-release failure.
function TypeDecoder:abort()
    if self._state == "closed" then return false, "type_decoder_closed" end
    if self._busy then return false, "type_decoder_in_use" end
    self._busy = true
    local released = self:_clear()
    self._busy = false
    if not released then return false, "type_decoder_cleanup_failed" end
    return true
end

--- Retires owned diagnostics and fixed parsing capacity after pending output cleanup.
--- @return nil
function TypeDecoder:_retire()
    assert(self:_clear(), "type_decoder_output_release_failed")
    self._state, self._frames = "closed", nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "type_decoder_reservation_release_failed")
        self._reservation = nil
    end
end

--- Fences the decoder and retries retirement without closing its borrowed budget.
--- @return nil
function TypeDecoder:dispose()
    if self._busy then error("type_decoder_in_use", 2) end
    if not self._reservation then return end
    self._busy = true
    local retired = pcall(TypeDecoder._retire, self)
    self._busy = false
    if not retired then self._state = "closed"; error("type_decoder_disposal_failed", 2) end
end

return TypeDecoder
