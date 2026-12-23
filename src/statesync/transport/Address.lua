--- Provides immutable host-and-port values shared by datagram transports.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")

--- @class SyncAddress
--- @field ip string Host address or in-memory endpoint name.
--- @field port integer Port in the inclusive range 0..65535.
--- @field key string Stable binary-safe lookup key.
--- @field private _fieldMeta table Shared lookup for private immutable state.
--- @field private _bootstrapMaximum integer Maximum host-name bytes.
--- @diagnostic disable-next-line: assign-type-mismatch
local Address = Class.define("SyncAddress")
Address._bootstrapMaximum = Limits.bootstrap():get("transportAddressBytes")
Address._fieldMeta = { __index = Address }

--- Rejects assignment to an immutable address.
--- @param _self SyncAddress Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Address.__newindex(_self, _key, _value)
    error("address_is_immutable", 2)
end

--- Constructs an immutable endpoint without resolving names or performing I/O.
--- @param _self SyncAddress Class receiver, ignored by the value factory.
--- @param ip string Numeric address or local in-memory name, at most 255 printable ASCII bytes.
--- @param port integer Port from zero through 65535; zero is useful only while binding.
--- @return SyncAddress address Immutable endpoint.
function Address.new(_self, ip, port)
    assert(type(ip) == "string" and #ip > 0 and #ip <= Address._bootstrapMaximum, "invalid_address_ip")
    for index = 1, #ip do
        local byte = ip:byte(index)
        assert(byte >= 33 and byte <= 126, "invalid_address_ip")
    end
    assert(type(port) == "number" and port >= 0 and port <= 65535 and port % 1 == 0,
        "invalid_address_port")
    local key = ip .. "\0" .. tostring(port)
    local state = setmetatable({ ip = ip, port = port, key = key }, Address._fieldMeta)
    return setmetatable({}, {
        __index = state,
        __newindex = Address.__newindex,
        __metatable = Address,
    })
end

--- Tests address identity without invoking caller metamethods.
--- @param value any Candidate endpoint.
--- @return boolean valid Whether the value is an Address instance.
function Address.isAddress(value)
    return Class.isInstance(value, Address)
end

--- Validates and returns an existing immutable endpoint.
--- @param value any Candidate endpoint.
--- @return SyncAddress address Validated endpoint.
function Address.validate(value)
    assert(Address.isAddress(value), "invalid_address")
    return value
end

--- Returns a display-safe bracketed host-and-port representation.
--- @return string text Host and port, with IPv6 literals bracketed.
function Address:toString()
    if self.ip:find(":", 1, true) then
        return "[" .. self.ip .. "]:" .. tostring(self.port)
    end
    return self.ip .. ":" .. tostring(self.port)
end

return Address
