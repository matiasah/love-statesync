--- Provides explicitly selected LuaJIT byte arrays with checked access and final string copies.

local ffi = require("ffi")
local Class = require("statesync.core.Class")
local ByteBackend = require("statesync.codec.backend.ByteBackend")

--- @class SyncFfiBackend:SyncByteBackend
--- @field protected _storage ffi.cdata*|false Owned zero-initialized uint8_t array.
--- @field private _arrayType ffi.ctype* Shared variable-length native byte-array type.
local FfiBackend = Class.define("SyncFfiBackend", ByteBackend)
FfiBackend._arrayType = ffi.typeof("uint8_t[?]")

--- Allocates the bounded native buffer only during cold construction.
--- @return nil
function FfiBackend:_allocate()
    self._storage = ffi.new(FfiBackend._arrayType, self._capacity)
end

--- Reads one validated native byte without exposing its pointer.
--- @param index integer Validated one-based position.
--- @return integer value Stored unsigned byte.
function FfiBackend:_read(index)
    return tonumber(self._storage[index - 1])
end

--- Mutates one validated native byte without per-write cdata allocation.
--- @param index integer Validated one-based position.
--- @param value integer Validated unsigned byte.
--- @return nil
function FfiBackend:_write(index, value)
    self._storage[index - 1] = value
end

--- Copies the requested prefix into its final independent immutable Lua string.
--- @param length integer Validated prefix length.
--- @return string bytes Independent immutable prefix.
function FfiBackend:_finish(length)
    return ffi.string(self._storage, length)
end

return FfiBackend
