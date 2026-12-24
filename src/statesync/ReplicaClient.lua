--- Composes fixed-schema loopback development replicas and client-calculated proposals.

local Class = require("statesync.core.Class")
local SnapshotStream = require("statesync.replication.SnapshotStream")
local StaticTopology = require("statesync.replication.StaticTopology")
local DevelopmentEndpoint = require("statesync.session.DevelopmentEndpoint")

--- @class SyncReplicaClientOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field transport SyncTransport Borrowed bound loopback socket.
--- @field server SyncAddress Fixed managing server client endpoint.
--- @field topology SyncStaticTopology Shared authority assignments.
--- @field epoch integer Explicit shared world incarnation.
--- @field id integer Assigned controlled entity id.
--- @field entity SyncEntity Borrowed local proposal entity; movement is game-owned.
--- @field unprotectedDevelopment boolean Explicitly true for this local-only profile.

--- @class SyncReplicaClient
--- @field private _endpoint SyncDevelopmentEndpoint Owned fixed-peer adapter.
--- @field private _streams table<integer, SyncSnapshotStream> Received authority streams.
--- @field private _proposal SyncSnapshotStream Owned outgoing proposal encoder.
--- @field private _topology SyncStaticTopology Borrowed fixed topology.
--- @field private _entity SyncEntity Borrowed local proposal state.
--- @field private _id integer Assigned entity id.
--- @field private _sequence integer Outgoing proposal sequence.
--- @field private _accepted integer Installed authority snapshots.
--- @field private _rejected integer Rejected datagrams.
--- @field private _closed boolean Whether operations are fenced.
local ReplicaClient = Class.define("SyncReplicaClient")

--- Constructs a client without owning movement or opening sockets.
--- @param options SyncReplicaClientOptions Fixed local profile.
--- @return SyncReplicaClient client Unstarted client.
function ReplicaClient:new(options)
    assert(self == ReplicaClient and type(options) == "table", "invalid_replica_client_options")
    assert(Class.isInstance(options.topology, StaticTopology), "invalid_static_topology")
    local authority = assert(options.topology:owner(options.id), "unassigned_replica_client")
    local owner = setmetatable({
        _streams = {}, _topology = options.topology, _entity = options.entity, _id = options.id,
        _sequence = 0, _accepted = 0, _rejected = 0, _closed = false,
    }, ReplicaClient)
    local ok, reason = pcall(ReplicaClient._initialize, owner, options, authority)
    if not ok then
        if not owner:dispose() then error(owner, 0) end
        error(reason, 0)
    end
    return owner
end

--- Allocates fixed receive streams and the outgoing single-entity proposal stream.
--- @param options SyncReplicaClientOptions Validated profile inputs.
--- @param authority integer Managing authority.
--- @return nil
function ReplicaClient:_initialize(options, authority)
    self._endpoint = DevelopmentEndpoint:new(options.transport, { options.server }, options.unprotectedDevelopment)
    for _, entry in ipairs(options.topology:authorities()) do
        self._streams[entry.id] = SnapshotStream:new({
            budget = options.budget, entityClass = options.entity.class, epoch = options.epoch,
            authority = entry.id, firstId = entry.firstId, lastId = entry.lastId,
        })
    end
    self._proposal = SnapshotStream:new({
        budget = options.budget, entityClass = options.entity.class, epoch = options.epoch,
        authority = authority, firstId = options.id, lastId = options.id,
    })
end

--- Sends the game's current proposal; it never calculates movement.
--- @return boolean sent Whether the transport accepted the proposal.
--- @return string? reason Stable encoding, sequence or transport refusal.
function ReplicaClient:send()
    if self._closed then return false, "replica_client_closed" end
    self._sequence = self._sequence + 1
    local bytes, reason = self._proposal:capture({
        { id = self._id, generation = 1, entity = self._entity },
    }, self._sequence)
    if not bytes then return false, reason end
    return self._endpoint:send(bytes, 1)
end

--- Receives bounded snapshots from the configured server.
--- @param maximum integer Maximum datagrams polled, from one through 256.
--- @return boolean updated Whether bounded polling completed without a transport failure.
--- @return string? reason Stable closed, work or transport failure.
function ReplicaClient:update(maximum)
    if self._closed then return false, "replica_client_closed" end
    if not SnapshotStream.integer(maximum, 1, 256) then return false, "invalid_replica_work" end
    for _ = 1, maximum do
        local bytes, _, reason = self._endpoint:receive()
        if reason == "unrecognized_development_source" then
            self._rejected = self._rejected + 1
        elseif reason then
            return false, reason
        elseif not bytes then
            break
        else
            local accepted = false
            for _, stream in pairs(self._streams) do
                local installed, installReason = stream:receive(bytes)
                if SnapshotStream.isResourceFailure(installReason) then return false, installReason end
                if installed then accepted = true; break end
            end
            if accepted then self._accepted = self._accepted + 1
            else self._rejected = self._rejected + 1 end
        end
    end
    return true
end

--- Reads a copied attribute from an authority's installed snapshot.
--- @param id integer Network entity id.
--- @param name string Visible attribute.
--- @return any? value Latest installed value.
--- @return string? reason Absent or closed refusal.
function ReplicaClient:get(id, name)
    if self._closed then return nil, "replica_client_closed" end
    local authority = self._topology:owner(id)
    if not authority then return nil, "unassigned_replica_id" end
    return self._streams[authority]:get(id, name)
end

--- Reads bounded runtime counters without advancing work.
--- @return integer accepted Installed snapshots.
--- @return integer rejected Rejected or stale datagrams.
function ReplicaClient:getStats()
    return self._accepted, self._rejected
end

--- Releases owned streams without closing borrowed sockets or local world state.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Retryable cleanup failure.
function ReplicaClient:dispose()
    self._closed = true
    for id, stream in pairs(self._streams) do
        local disposed, reason = stream:dispose()
        if not disposed then return false, reason end
        self._streams[id] = nil
    end
    if self._proposal then
        local disposed, reason = self._proposal:dispose()
        if not disposed then return false, reason end
        self._proposal = nil
    end
    if self._endpoint then self._endpoint:dispose(); self._endpoint = nil end
    return true
end

return ReplicaClient
