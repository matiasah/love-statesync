--- Defines reserved reusable byte storage without exposing native pointers to callers.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncByteBackend
--- @field protected logger SyncLogger Dedicated storage diagnostic handle.
--- @field protected _storage table<integer, string>|ffi.cdata*|false Owned managed slots/array, false after retirement.
--- @field protected _capacity integer Reserved byte/slot capacity.
--- @field private _reservation SyncReservation? Cold storage reservation.
--- @field private _disposed boolean Whether owned storage has retired.
--- @field private _required string[] Required class-owned storage operations.
local ByteBackend = Class.define("SyncByteBackend")
ByteBackend._required = { "_allocate", "_read", "_write", "_finish" }

--- Initializes already reserved storage before acquiring its dedicated diagnostic handle.
--- @param backend SyncByteBackend Cold concrete backend.
--- @param parent SyncLogger Validated logging parent.
--- @return nil
function ByteBackend._initialize(backend, parent)
    backend:_allocate()
    backend.logger = LoggerFactory.derive(parent, backend.__type)
end

--- Constructs a concrete byte store with one cold capacity reservation.
--- @param options table Budget, positive capacity and optional parent logger.
--- @return SyncByteBackend backend Open reserved storage.
function ByteBackend:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_backend_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "logger", "invalid_backend_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_backend_budget")
    local capacity = options.capacity
    assert(type(capacity) == "number" and capacity >= 1 and capacity % 1 == 0
        and capacity <= Limits.bootstrap():get("codecBufferBytes"), "invalid_backend_capacity")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local backend = setmetatable({ _storage = false, _capacity = capacity, _disposed = false }, self)
    Class.assertRole(backend, ByteBackend, ByteBackend._required)
    local admission = options.budget:reserve({ items = capacity, bytes = capacity })
    assert(admission.ok, "backend_capacity_unavailable")
    backend._reservation = admission.value
    local initialized = pcall(ByteBackend._initialize, backend, parent)
    if not initialized then
        backend._storage = false
        backend._reservation:release()
        backend._reservation = nil
        error("backend_initialization_failed", 2)
    end
    return backend
end

--- Requires concrete cold allocation without exposing an allocator callback.
--- @param _self SyncByteBackend Abstract receiver, ignored.
--- @return nil
function ByteBackend._allocate(_self)
    error("abstract_byte_allocation", 2)
end

--- Requires concrete byte lookup inside an already validated position.
--- @param _self SyncByteBackend Abstract receiver, ignored.
--- @param _index integer One-based position, ignored.
--- @return integer value Stored unsigned byte.
function ByteBackend._read(_self, _index)
    error("abstract_byte_read", 2)
end

--- Requires concrete mutation inside already validated capacity.
--- @param _self SyncByteBackend Abstract receiver, ignored.
--- @param _index integer One-based position, ignored.
--- @param _value integer Unsigned byte, ignored.
--- @return nil
function ByteBackend._write(_self, _index, _value)
    error("abstract_byte_write", 2)
end

--- Requires one final immutable output string from the requested prefix.
--- @param _self SyncByteBackend Abstract receiver, ignored.
--- @param _length integer Validated prefix length, ignored.
--- @return string bytes Snapshot of the prefix.
function ByteBackend._finish(_self, _length)
    error("abstract_byte_finish", 2)
end

--- Checks a public position before any native/table access.
--- @param index any Candidate one-based position.
--- @return boolean valid Whether it is inside reserved storage.
function ByteBackend:_position(index)
    return type(index) == "number" and index >= 1 and index <= self._capacity and index % 1 == 0
end

--- Reads one byte without materializing a slice or advancing any cursor.
--- @param index any Candidate one-based position.
--- @return integer? value Stored byte on success.
--- @return string? reason Stable failure code on failure.
function ByteBackend:readByte(index)
    if self._disposed then return nil, "backend_closed" end
    if not self:_position(index) then return nil, "invalid_byte_position" end
    return self:_read(index)
end

--- Writes one unsigned byte without allocating a token, string or receipt.
--- @param index any Candidate one-based position.
--- @param value any Candidate unsigned byte.
--- @return boolean accepted Whether storage was changed.
--- @return string? reason Stable failure code on failure.
function ByteBackend:writeByte(index, value)
    if self._disposed then return false, "backend_closed" end
    if not self:_position(index) then return false, "invalid_byte_position" end
    if type(value) ~= "number" or value < 0 or value > 255 or value % 1 ~= 0 then return false, "invalid_byte" end
    self:_write(index, value)
    return true
end

--- Snapshots a validated prefix into its explicit immutable output string.
--- @param length any Candidate prefix length, including zero.
--- @return string? bytes Immutable snapshot on success.
--- @return string? reason Stable failure code on failure.
function ByteBackend:finish(length)
    if self._disposed then return nil, "backend_closed" end
    if type(length) ~= "number" or length < 0 or length > self._capacity or length % 1 ~= 0 then
        return nil, "invalid_byte_length"
    end
    return self:_finish(length)
end

--- Reads reserved capacity without touching storage or driving progress.
--- @return integer capacity Reserved bytes.
function ByteBackend:getCapacity()
    return self._capacity
end

--- Drops owned storage and releases only its accounting/diagnostic handles.
--- @return nil
function ByteBackend:dispose()
    if self._disposed then return end
    self.logger:dispose()
    self._storage, self._disposed = false, true
    local reservation = assert(self._reservation, "backend_reservation_missing")
    reservation:release()
    self._reservation = nil
end

return ByteBackend
