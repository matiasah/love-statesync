--- Restricts explicitly unprotected fixed-peer development traffic to IPv4 loopback.

local Class = require("statesync.core.Class")
local Transport = require("statesync.transport.Transport")
local Address = require("statesync.transport.Address")

--- @class SyncDevelopmentEndpoint
--- @field private _transport SyncTransport Borrowed bound transport.
--- @field private _peers SyncAddress[] Fixed borrowed peer addresses.
--- @field private _closed boolean Whether endpoint access is fenced.
local DevelopmentEndpoint = Class.define("SyncDevelopmentEndpoint")

--- Constructs an explicitly unprotected loopback-only endpoint.
--- @param transport SyncTransport Already bound IPv4 loopback transport.
--- @param peers SyncAddress[] Nonempty fixed peer list, at most 32.
--- @param unprotectedDevelopment boolean Must explicitly be true.
--- @return SyncDevelopmentEndpoint endpoint Borrowed transport adapter.
function DevelopmentEndpoint:new(transport, peers, unprotectedDevelopment)
    assert(self == DevelopmentEndpoint and unprotectedDevelopment == true, "development_profile_required")
    Transport.validate(transport)
    local address = transport:getLocalAddress()
    assert(address and address.ip == "127.0.0.1", "development_requires_loopback")
    assert(type(peers) == "table" and getmetatable(peers) == nil, "invalid_development_peers")
    local copied, count = {}, 0
    for key in next, peers do
        count = count + 1
        assert(type(key) == "number" and key >= 1 and key <= 32 and key % 1 == 0
            and count <= 32, "invalid_development_peers")
    end
    assert(count > 0, "invalid_development_peers")
    for index = 1, count do
        local peer = peers[index]
        assert(Address.isAddress(peer) and peer.ip == "127.0.0.1" and peer.port > 0
            and peer.key ~= address.key, "development_requires_loopback")
        for previous = 1, index - 1 do
            assert(copied[previous].key ~= peer.key, "duplicate_development_peer")
        end
        copied[index] = peer
    end
    return setmetatable({ _transport = transport, _peers = copied, _closed = false }, DevelopmentEndpoint)
end

--- Sends one frame to a configured peer.
--- @param bytes string Complete bounded payload.
--- @param index integer One-based peer index.
--- @return boolean accepted Whether transport accepted the complete datagram.
--- @return string? reason Stable transport or profile failure.
function DevelopmentEndpoint:send(bytes, index)
    if self._closed then return false, "development_endpoint_closed" end
    if type(index) ~= "number" or index % 1 ~= 0 or not self._peers[index] then
        return false, "unknown_development_peer"
    end
    local result = self._transport:send(bytes, self._peers[index])
    return result.ok, result.error
end

--- Polls exactly one datagram and checks its source against the fixed peer list.
--- @return string? bytes Complete datagram from an admitted source.
--- @return integer? peer One-based configured peer index.
--- @return string? reason Transport failure or rejected source; nil for empty.
function DevelopmentEndpoint:receive()
    if self._closed then return nil, nil, "development_endpoint_closed" end
    local bytes, source, reason = self._transport:receive()
    if not bytes then return nil, nil, reason end
    for index, peer in ipairs(self._peers) do
        if source.key == peer.key then return bytes, index end
    end
    return nil, nil, "unrecognized_development_source"
end

--- Retires the adapter without closing the borrowed transport.
--- @return boolean disposed Whether retirement completed.
function DevelopmentEndpoint:dispose()
    self._closed, self._peers = true, {}
    return true
end

return DevelopmentEndpoint
