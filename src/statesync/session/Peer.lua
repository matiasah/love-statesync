--- Represents one bounded server-side participant.

local Class = require("statesync.core.Class")

--- @class SyncPeerOptions
--- @field id integer Never-reused peer identifier.
--- @field identity table? Bounded immutable identity record.
--- @field world SyncWorld? Initially assigned world.

--- @class SyncPeer
--- @field readonly id integer Peer identifier.
--- @field readonly identity table? Copied immutable identity record.
--- @field world SyncWorld? Active authoritative world.
--- @field private _connected boolean Whether the peer is attached.
--- @field private _sessions table<integer, SyncSession> Attached session handles.
--- @diagnostic disable-next-line: assign-type-mismatch
local Peer = Class.define("SyncPeer")

--- Constructs a participant handle.
--- @param _self SyncPeer Unused receiver.
--- @param options SyncPeerOptions Peer identity and world.
--- @return SyncPeer peer Live peer.
function Peer.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_peer_options")
    for key in next, options do
        assert(key == "id" or key == "identity" or key == "world", "invalid_peer_option")
    end
    assert(type(options.id) == "number" and options.id >= 1 and options.id % 1 == 0,
        "invalid_peer_id")
    local identity
    if options.identity ~= nil then
        assert(type(options.identity) == "table" and getmetatable(options.identity) == nil,
            "invalid_peer_identity")
        identity = {}
        for key, value in next, options.identity do
            assert(type(key) == "string", "invalid_peer_identity")
            identity[key] = value
        end
    end
    return setmetatable({ id = options.id, identity = identity,
        world = options.world, _connected = true, _sessions = {} }, Peer)
end

--- Reports attachment state.
--- @return boolean connected Attached state.
function Peer:isConnected()
    return self._connected
end

--- Detaches this participant.
--- @return nil
function Peer:_detach()
    self._connected = false
end

--- Attaches a session handle to this peer.
--- @param session SyncSession Session handle.
--- @return nil
function Peer:_addSession(session)
    self._sessions[#self._sessions + 1] = session
end

return Peer
