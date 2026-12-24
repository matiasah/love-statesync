--- Composes validated client proposals and fixed-owner server-to-server snapshot replication.

local Class = require("statesync.core.Class")
local World = require("statesync.world.World")
local AtomicScope = require("statesync.world.AtomicScope")
local SnapshotStream = require("statesync.replication.SnapshotStream")
local StaticTopology = require("statesync.replication.StaticTopology")
local ClientWritePolicy = require("statesync.replication.ClientWritePolicy")
local DevelopmentEndpoint = require("statesync.session.DevelopmentEndpoint")

--- @class SyncReplicaPeer
--- @field id integer Controlled network id.
--- @field address SyncAddress Pre-established loopback client endpoint.
--- @field entity SyncEntity Local authoritative entity.

--- @class SyncReplicaLink
--- @field authority integer Remote authority identity.
--- @field address SyncAddress Remote server's separate replication endpoint.

--- @class SyncReplicaServerOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field world SyncWorld Borrowed authoritative world.
--- @field entityClass SyncEntityClass Frozen public declaration.
--- @field topology SyncStaticTopology Fixed ownership configuration.
--- @field authority integer This server's authority id.
--- @field epoch integer Explicit shared world incarnation.
--- @field clients SyncReplicaPeer[] Fixed local controller assignments.
--- @field links SyncReplicaLink[] One separate replication endpoint per other authority.
--- @field clientTransport SyncTransport Borrowed bound loopback client socket.
--- @field linkTransport SyncTransport Borrowed bound loopback replication socket.
--- @field writeAttributes string[] Explicit allowlist of client-writable attributes.
--- @field writePolicy SyncClientWritePolicy Game-owned proposal validator.
--- @field unprotectedDevelopment boolean Explicitly true for this local-only profile.

--- @class SyncReplicaServer
--- @field private _options {authority: integer, topology: SyncStaticTopology} Fixed routing identity.
--- @field private _world SyncWorld Borrowed authoritative world.
--- @field private _clients SyncReplicaPeer[] Copied fixed client assignments.
--- @field private _links SyncReplicaLink[] Copied fixed server assignments.
--- @field private _clientEndpoint SyncDevelopmentEndpoint? Owned fixed-client adapter.
--- @field private _linkEndpoint SyncDevelopmentEndpoint? Owned fixed-server adapter.
--- @field private _streams table<integer, SyncSnapshotStream> Authority receive streams.
--- @field private _proposals SyncSnapshotStream[] Per-client proposal streams.
--- @field private _frames table<integer, string> Latest complete snapshots by authority.
--- @field private _rows SyncSnapshotRow[] Local source rows.
--- @field private _writeNames string[] Explicitly allowlisted writes.
--- @field private _policy SyncClientWritePolicy Borrowed game validator.
--- @field private _lastAccepted number[] Last accepted proposal time per peer.
--- @field private _time number Last active-time observation.
--- @field private _sequence integer Outgoing authority sequence.
--- @field private _accepted integer Accepted client proposals.
--- @field private _rejected integer Rejected input datagrams.
--- @field private _remote integer Installed remote snapshots.
--- @field private _reservation SyncReservation? Owned metadata and retained-frame accounting.
--- @field private _closed boolean Whether operations are fenced.
local ReplicaServer = Class.define("SyncReplicaServer")

--- Constructs fixed-owner replication without opening sockets or moving entities.
--- @param options SyncReplicaServerOptions Explicit local development profile.
--- @return SyncReplicaServer server Bounded replication composition.
function ReplicaServer:new(options)
    assert(self == ReplicaServer and type(options) == "table", "invalid_replica_server_options")
    assert(Class.isInstance(options.world, World), "invalid_replica_world")
    assert(Class.isInstance(options.topology, StaticTopology), "invalid_static_topology")
    assert(options.world.schema == options.entityClass._schema, "replica_schema_mismatch")
    local policy = ClientWritePolicy.validate(options.writePolicy)
    local owner = setmetatable({
        _options = options, _world = options.world, _clients = {}, _links = {}, _streams = {},
        _proposals = {}, _frames = {}, _rows = {}, _writeNames = {}, _policy = policy,
        _lastAccepted = {}, _time = 0, _sequence = 0, _accepted = 0, _rejected = 0,
        _remote = 0, _closed = false,
    }, ReplicaServer)
    local ok, reason = pcall(ReplicaServer._initialize, owner, options)
    if not ok then
        if not owner:dispose() then error(owner, 0) end
        error(reason, 0)
    end
    return owner
end

--- Validates and allocates the finite local topology and its streams.
--- @param options SyncReplicaServerOptions Constructor configuration.
--- @return nil
function ReplicaServer:_initialize(options)
    for _, setting in ipairs({
        { "clients", 32 }, { "links", 7 }, { "writeAttributes", 64 },
    }) do
        local values, count = options[setting[1]], 0
        assert(type(values) == "table" and getmetatable(values) == nil, "invalid_replica_configuration")
        for key in next, values do
            count = count + 1
            assert(count <= setting[2] and SnapshotStream.integer(key, 1, setting[2]),
                "invalid_replica_configuration")
        end
        for index = 1, count do
            assert(rawget(values, index) ~= nil, "invalid_replica_configuration")
        end
    end
    local authorities, localAuthority = options.topology:authorities()
    for _, entry in ipairs(authorities) do
        if entry.id == options.authority then localAuthority = entry end
    end
    assert(localAuthority, "unassigned_replica_authority")
    assert(type(options.clients) == "table" and #options.clients >= 1 and #options.clients <= 32,
        "invalid_replica_clients")
    assert(type(options.links) == "table" and #options.links == #authorities - 1
        and #options.links >= 1, "invalid_replica_links")
    local clientAddresses, linkAddresses, ids, links = {}, {}, {}, {}
    for index, peer in ipairs(options.clients) do
        assert(type(peer) == "table" and options.topology:owner(peer.id) == options.authority
            and not ids[peer.id] and peer.entity.world == self._world
            and peer.entity.class == options.entityClass and peer.entity:isAlive(), "invalid_replica_client")
        for previous = 1, index - 1 do
            assert(self._clients[previous].entity ~= peer.entity, "duplicate_replica_controller")
        end
        ids[peer.id] = true
        self._clients[index] = { id = peer.id, address = peer.address, entity = peer.entity }
        clientAddresses[index] = peer.address
        self._rows[index] = { id = peer.id, generation = 1, entity = peer.entity }
        self._lastAccepted[index] = 0
    end
    table.sort(self._rows, function(left, right) return left.id < right.id end)
    for index, link in ipairs(options.links) do
        assert(link.authority ~= options.authority and not links[link.authority], "invalid_replica_link")
        local known = false
        for _, entry in ipairs(authorities) do if entry.id == link.authority then known = true end end
        assert(known, "unassigned_replica_link")
        links[link.authority] = true
        self._links[index] = { authority = link.authority, address = link.address }
        linkAddresses[index] = link.address
    end
    local localAddress, linkAddress = options.clientTransport:getLocalAddress(), options.linkTransport:getLocalAddress()
    assert(localAddress and linkAddress and localAddress.port ~= linkAddress.port, "replica_endpoints_must_differ")
    local admitted = options.budget:reserve({ items = #options.clients * 8 + #authorities * 4,
        bytes = #authorities * 1200 })
    assert(admitted.ok, admitted.error)
    self._reservation = admitted.value
    self._clientEndpoint = DevelopmentEndpoint:new(
        options.clientTransport, clientAddresses, options.unprotectedDevelopment)
    self._linkEndpoint = DevelopmentEndpoint:new(
        options.linkTransport, linkAddresses, options.unprotectedDevelopment)
    assert(type(options.writeAttributes) == "table" and #options.writeAttributes >= 1
        and #options.writeAttributes <= 64, "invalid_client_write_attributes")
    local seen = {}
    for index, name in ipairs(options.writeAttributes) do
        assert(type(name) == "string" and not seen[name], "invalid_client_write_attribute")
        local found = false
        for slot = 1, options.entityClass:getResolvedAttributeCount() do
            local attribute, _, _, send = options.entityClass:getResolvedAttribute(slot)
            if attribute == name then found = send == "onChange"; break end
        end
        assert(found, "invalid_client_write_attribute")
        seen[name], self._writeNames[index] = true, name
    end
    for _, entry in ipairs(authorities) do
        self._streams[entry.id] = SnapshotStream:new({
            budget = options.budget, entityClass = options.entityClass, epoch = options.epoch,
            authority = entry.id, firstId = entry.firstId, lastId = entry.lastId,
        })
    end
    for index, peer in ipairs(self._clients) do
        self._proposals[index] = SnapshotStream:new({
            budget = options.budget, entityClass = options.entityClass, epoch = options.epoch,
            authority = options.authority, firstId = peer.id, lastId = peer.id,
        })
    end
    self._options = { authority = options.authority, topology = options.topology }
end

--- Validates and commits only explicitly allowlisted proposal attributes.
--- @param index integer Pre-established controller index.
--- @param bytes string Complete source-bound proposal.
--- @return boolean accepted Whether authoritative state was committed.
--- @return string? reason Stable decoding, policy or mutation refusal.
function ReplicaServer:_propose(index, bytes)
    local stream, peer = self._proposals[index], self._clients[index]
    local installed, reason = stream:receive(bytes)
    if not installed then return false, reason end
    if not peer.entity:isAlive() then return false, "entity_gone" end
    local values = {}
    for _, name in ipairs(self._writeNames) do
        local value, valueReason = stream:get(peer.id, name)
        if valueReason then return false, valueReason end
        values[name] = value
    end
    local accepted = self._policy:accept(peer.entity, values, self._time - self._lastAccepted[index])
    if accepted ~= true then return false, "client_write_denied" end
    local scope = AtomicScope:new(self._world)
    for _, name in ipairs(self._writeNames) do
        local staged, stageReason = scope:set(peer.entity, name, values[name])
        if not staged then scope:abort(); return false, stageReason end
    end
    local committed = scope:commit()
    if not committed.ok then return false, committed.error end
    self._lastAccepted[index] = self._time
    return true
end

--- Polls bounded traffic from both isolated endpoints without running movement logic.
--- @param now number Finite nondecreasing active time in seconds.
--- @param maximum integer Maximum datagrams per endpoint, from one through 256.
--- @return boolean updated Whether both endpoints completed their bounded poll.
--- @return string? reason Stable time, work or transport failure.
function ReplicaServer:update(now, maximum)
    if self._closed then return false, "replica_server_closed" end
    if type(now) ~= "number" or now < self._time or now ~= now or now > 4294967296 then
        return false, "invalid_replica_time"
    end
    if not SnapshotStream.integer(maximum, 1, 256) then return false, "invalid_replica_work" end
    self._time = now
    for _ = 1, maximum do
        local bytes, peer, reason = self._clientEndpoint:receive()
        if reason == "unrecognized_development_source" then self._rejected = self._rejected + 1
        elseif reason then return false, reason
        elseif not bytes then break
        else
            local accepted, proposalReason = self:_propose(peer, bytes)
            if SnapshotStream.isResourceFailure(proposalReason) then return false, proposalReason end
            if accepted then self._accepted = self._accepted + 1
            else self._rejected = self._rejected + 1 end
        end
    end
    for _ = 1, maximum do
        local bytes, peer, reason = self._linkEndpoint:receive()
        if reason == "unrecognized_development_source" then self._rejected = self._rejected + 1
        elseif reason then return false, reason
        elseif not bytes then break
        else
            local authority = self._links[peer].authority
            local installed, installReason = self._streams[authority]:receive(bytes)
            if SnapshotStream.isResourceFailure(installReason) then return false, installReason end
            if installed then
                self._frames[authority] = bytes
                self._remote = self._remote + 1
            else self._rejected = self._rejected + 1 end
        end
    end
    return true
end

--- Captures local authority and sends complete current snapshots at the caller's cadence.
--- @return boolean sent Whether every selected datagram was accepted by its transport.
--- @return string? reason Stable snapshot or transport failure.
function ReplicaServer:publish()
    if self._closed then return false, "replica_server_closed" end
    self._sequence = self._sequence + 1
    local authority = self._options.authority
    local rows = {}
    for _, row in ipairs(self._rows) do
        if row.entity:isAlive() then rows[#rows + 1] = row end
    end
    local bytes, reason = self._streams[authority]:capture(rows, self._sequence)
    if not bytes then return false, reason end
    self._frames[authority] = bytes
    for index = 1, #self._links do
        local sent, sendReason = self._linkEndpoint:send(bytes, index)
        if not sent then return false, sendReason end
    end
    for index = 1, #self._clients do
        for _, entry in ipairs(self._options.topology:authorities()) do
            local frame = self._frames[entry.id]
            if frame then
                local sent, sendReason = self._clientEndpoint:send(frame, index)
                if not sent then return false, sendReason end
            end
        end
    end
    return true
end

--- Reads authoritative local state or copied read-only remote state.
--- @param id integer Network entity id.
--- @param name string Public attribute name.
--- @return any? value Current value.
--- @return string? reason Stable absent or closed refusal.
function ReplicaServer:get(id, name)
    if self._closed then return nil, "replica_server_closed" end
    local authority = self._options.topology:owner(id)
    if not authority then return nil, "unassigned_replica_id" end
    if authority == self._options.authority then
        for _, row in ipairs(self._rows) do if row.id == id then return row.entity:get(name) end end
        return nil, "replica_not_found"
    end
    return self._streams[authority]:get(id, name)
end

--- Reads counters without changing state.
--- @return integer accepted Committed client proposals.
--- @return integer rejected Rejected input datagrams.
--- @return integer remote Installed remote authority snapshots.
function ReplicaServer:getStats()
    return self._accepted, self._rejected, self._remote
end

--- Fences the composition and releases owned resources; borrowed worlds and sockets remain live.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Retryable cleanup failure.
function ReplicaServer:dispose()
    self._closed = true
    for key, stream in pairs(self._proposals) do
        local disposed, reason = stream:dispose()
        if not disposed then return false, reason end
        self._proposals[key] = nil
    end
    for key, stream in pairs(self._streams) do
        local disposed, reason = stream:dispose()
        if not disposed then return false, reason end
        self._streams[key] = nil
    end
    if self._clientEndpoint then self._clientEndpoint:dispose(); self._clientEndpoint = nil end
    if self._linkEndpoint then self._linkEndpoint:dispose(); self._linkEndpoint = nil end
    if self._reservation then
        local released = self._reservation:release()
        if not released.ok then return false, released.error end
        self._reservation = nil
    end
    self._frames, self._rows, self._clients, self._links = {}, {}, {}, {}
    return true
end

return ReplicaServer
