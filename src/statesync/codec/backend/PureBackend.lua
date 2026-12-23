--- Provides reusable portable byte slots using a fixed shared single-byte string alphabet.

local Class = require("statesync.core.Class")
local ByteBackend = require("statesync.codec.backend.ByteBackend")

--- @class SyncPureBackend:SyncByteBackend
--- @field protected _storage table<integer, string>|false Owned preinitialized byte slots.
--- @field private _characters table<integer, string> Fixed 256-byte alphabet shared in this Lua state.
local PureBackend = Class.define("SyncPureBackend", ByteBackend)

--- Constructs the fixed bootstrap alphabet once, not once per backend or write.
--- @return table<integer, string> characters Shared single-byte strings indexed from zero.
function PureBackend._createAlphabet()
    local characters = {}
    for value = 0, 255 do characters[value] = string.char(value) end
    return characters
end

PureBackend._characters = PureBackend._createAlphabet()

--- Preinitializes all reusable byte slots during cold construction.
--- @return nil
function PureBackend:_allocate()
    local storage = {}
    for index = 1, self._capacity do storage[index] = PureBackend._characters[0] end
    self._storage = storage
end

--- Reads one validated slot without creating a substring.
--- @param index integer Validated one-based position.
--- @return integer value Stored unsigned byte.
function PureBackend:_read(index)
    return self._storage[index]:byte()
end

--- Reuses a shared byte string rather than allocating for a numeric byte.
--- @param index integer Validated one-based position.
--- @param value integer Validated unsigned byte.
--- @return nil
function PureBackend:_write(index, value)
    self._storage[index] = PureBackend._characters[value]
end

--- Constructs only the final prefix string from reusable slots.
--- @param length integer Validated prefix length.
--- @return string bytes Independent immutable prefix.
function PureBackend:_finish(length)
    return table.concat(self._storage, "", 1, length)
end

return PureBackend
