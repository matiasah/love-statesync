--- Provides private immutable linked field steps with bounded positional dispatch.

local Class = require("statesync.core.Class")

--- @class SyncCodecField
--- @field private _type SyncWireType Immutable qualified field definition.
--- @field private _read fun(wireType: SyncWireType, reader: SyncByteReader): any Cold-bound read operation.
--- @field private _write fun(wireType: SyncWireType, writer: SyncByteWriter, value: any): boolean, string? Cold-bound write operation.
--- @field private _skip fun(wireType: SyncWireType, reader: SyncByteReader): true? Cold-bound validating skip.
--- @field private _next SyncCodecField? Following immutable step.
--- @field private _fieldMeta table Shared class-method lookup for private value state.
local Field = Class.define("SyncCodecField")
Field._fieldMeta = { __index = Field }

--- Rejects ordinary mutation of plan steps without a global instance registry.
--- @param _self SyncCodecField Target step, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Field.__newindex(_self, _key, _value)
    error("codec_plan_is_immutable", 2)
end

--- Creates one bounded cold step from a previously qualified declaration.
--- @param _self SyncCodecField Class receiver, ignored by the leaf value factory.
--- @param wireType SyncWireType Immutable qualified field domain.
--- @param following SyncCodecField? Next step; defaults to terminal.
--- @return SyncCodecField field Immutable linked plan value.
function Field.new(_self, wireType, following)
    local state = setmetatable({
        _type = wireType, _next = following,
        _read = wireType.read, _write = wireType.write, _skip = wireType.skip,
    }, Field._fieldMeta)
    return setmetatable({}, { __index = state, __newindex = Field.__newindex, __metatable = Field })
end

--- Preserves exact false/nil positions only when the entire decoded suffix remains valid.
--- @param _self SyncCodecField Stateless receiver, ignored.
--- @param reader SyncByteReader Current bounded input.
--- @param value any Current decoded field, including false.
--- @param ... any Following decoded fields.
--- @return any ... Positional values, absent after failure.
function Field._prepend(_self, reader, value, ...)
    if not reader:ok() then return end
    return value, ...
end

--- Holds decoded values in bounded frames rather than allocating a result array.
--- @param reader SyncByteReader Current bounded input.
--- @return any ... Positional values, absent after any field failure.
function Field:read(reader)
    local value = self._read(self._type, reader)
    if not reader:ok() then return end
    if self._next then return self:_prepend(reader, value, self._next:read(reader)) end
    return value
end

--- Validates a complete suffix using nonmaterializing primitive skips.
--- @param reader SyncByteReader Current bounded input.
--- @return boolean skipped Whether every remaining field passed.
function Field:skip(reader)
    if self._skip(self._type, reader) ~= true then return false end
    if self._next then return self._next:skip(reader) end
    return true
end

return Field
