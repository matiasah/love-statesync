--- Provides the bounded standalone server composition root for session and world state.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local Peer = require("statesync.session.Peer")
local Session = require("statesync.session.Session")
local Dispatcher = require("statesync.session.Dispatcher")
local TickClock = require("statesync.session.TickClock")
local ServerSystem = require("statesync.session.ServerSystem")
local SystemRegistration = require("statesync.world.SystemRegistration")
local ControlRegistry = require("statesync.world.ControlRegistry")
local GroupAuthenticator = require("statesync.session.GroupAuthenticator")
local Authenticator = require("statesync.session.Authenticator")
local Negotiation = require("statesync.session.Negotiation")
local OperationRequest = require("statesync.session.OperationRequest")
local WorldRegistry = require("statesync.world.WorldRegistry")
local AuthRequest = require("statesync.session.AuthRequest")
local SessionStateClass = require("statesync.session.SessionStateClass")
local SessionStateInitializer = require("statesync.session.SessionStateInitializer")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")

--- @class SyncServerOptions
--- @field budget SyncBudget? Borrowed accounting scope.
--- @field schema SyncSchema? Captured declaration registry.
--- @field port integer? Listening port.
--- @field tickRate number? Fixed ticks per second.
--- @field maximumPeers integer? Maximum joined peers.
--- @field maximumEntities integer? Maximum entities per world.
--- @field worlds table<integer, table>? Ordered world configurations.
--- @field systems table<integer, SyncWorldSystem>? Ordered server/world systems.
--- @field sessionState table? Optional session-state options for each session.
--- @field groupAuthenticator SyncGroupAuthenticator? Opt-in fixed group authenticator.
--- @field authenticator SyncAuthenticator? One-session authenticator.
--- @field sessionStateClass SyncSessionStateClass? Game session-state declaration.
--- @field sessionStateInitializer SyncSessionStateInitializer? Optional initial-value provider.
--- @field transport SyncTransport? Borrowed bound server transport.
--- @field entityClasses table? Explicit entity classes.
--- @field defaultWorld string? Default world name.
--- @field maxLocalSessionsPerConnection integer? Maximum sessions in a group.

--- @class SyncServer
--- @field readonly schema SyncSchema Captured declaration registry.
--- @field readonly world SyncWorld Default authoritative world.
--- @field readonly worlds table<string, SyncWorld> Named world registry.
--- @field readonly peers table<integer, SyncPeer> Live peer handles.
--- @field readonly dispatcher SyncDispatcher Typed operation dispatcher.
--- @field readonly controls SyncControlRegistry Entity-control registry.
--- @field readonly negotiation SyncNegotiation Schema negotiation owner.
--- @field readonly operationRequests SyncOperationRequest Local operation requests.
--- @field readonly worldRegistry SyncWorldRegistry World registry.
--- @field private _budget SyncBudget Owned or borrowed accounting scope.
--- @field private _ownsBudget boolean Whether this root owns its budget.
--- @field private _tick SyncTickClock Fixed session clock.
--- @field private _port integer Listening port.
--- @field private _started boolean Whether startup was admitted.
--- @field private _closed boolean Whether the root is fenced.
--- @field private _maximumPeers integer Peer capacity.
--- @field private _maxLocalSessionsPerConnection integer Maximum sessions per group.
--- @field private _sessionState table? Default session-state options.
--- @field private _sessionStateClass SyncSessionStateClass? Session-state declaration.
--- @field private _sessionStateInitializer SyncSessionStateInitializer? Initial-value provider.
--- @field private _entityClasses table Explicit entity classes.
--- @field private _defaultWorldName string? Configured default world name.
--- @field private _groupAuthenticator SyncGroupAuthenticator? Group authentication provider.
--- @field private _authenticator SyncAuthenticator? Single-session provider.
--- @field private _transport SyncTransport? Owned or borrowed transport.
--- @field private _network SyncMemoryNetwork? Owned or borrowed memory network.
--- @field private _ownsTransport boolean Whether the transport is owned.
--- @field private _peerCount integer Live peer count.
--- @field private _nextPeer integer Next peer identity.
--- @field private _nextSession integer Next session identity.
--- @field private _serverSystems table<integer, table> Ordered server-system registrations.
--- @field private _serverSystemRegistrations table<integer, SyncSystemRegistration> Registration handles.
--- @field private _serverPendingRemovals table<integer, boolean> Queued removals.
--- @field private _serverGeneration integer Next server-system generation.
--- @diagnostic disable-next-line: assign-type-mismatch
local Server = Class.define("SyncServer")

--- Constructs a bounded standalone server root.
--- @param _self SyncServer Unused receiver.
--- @param options SyncServerOptions? Captured server configuration.
--- @return SyncServer server Open server root.
function Server.new(_self, options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_server_options")
    for key in next, options do
        assert(key == "budget" or key == "schema" or key == "port" or key == "tickRate"
            or key == "maximumPeers" or key == "maximumEntities" or key == "worlds"
            or key == "systems" or key == "sessionState" or key == "groupAuthenticator"
            or key == "authenticator" or key == "transport"
            or key == "sessionStateClass" or key == "sessionStateInitializer"
            or key == "entityClasses" or key == "defaultWorld"
            or key == "maxLocalSessionsPerConnection",
            "invalid_server_option")
    end
    local ownsBudget = options.budget == nil
    local budget = options.budget
    if ownsBudget then
        budget = Budget:new({ limits = Limits:new({ items = 2048, bytes = 262144 }) })
    end
    assert(Class.isInstance(budget, Budget), "invalid_server_budget")
    local schema = options.schema
    if schema == nil then
        schema = Schema:new({ budget = budget, maximumMessages = 32, maximumFields = 16,
            maximumEntityClasses = 32, maximumServices = 32, maximumEvents = 32,
            maximumBytes = 65536 })
    end
    assert(Class.isInstance(schema, Schema), "invalid_server_schema")
    local port = options.port or 22122
    assert(type(port) == "number" and port >= 1 and port <= 65535 and port % 1 == 0,
        "invalid_server_port")
    local tickRate = options.tickRate or 30
    local maximumPeers = options.maximumPeers or 32
    assert(type(maximumPeers) == "number" and maximumPeers >= 1
        and maximumPeers <= 1024 and maximumPeers % 1 == 0, "invalid_server_peer_capacity")
    local maxLocalSessions = options.maxLocalSessionsPerConnection or 1
    assert(type(maxLocalSessions) == "number" and maxLocalSessions >= 1
        and maxLocalSessions <= 64 and maxLocalSessions % 1 == 0,
        "invalid_server_local_session_capacity")
    local maximumEntities = options.maximumEntities or 256
    if options.entityClasses ~= nil then
        assert(type(options.entityClasses) == "table"
            and getmetatable(options.entityClasses) == nil,
            "invalid_entity_classes")
    end
    if options.sessionState ~= nil then
        assert(type(options.sessionState) == "table" and getmetatable(options.sessionState) == nil,
            "invalid_server_session_state")
    end
    if options.groupAuthenticator ~= nil then
        pcall(GroupAuthenticator.validate, options.groupAuthenticator)
    end
    if options.authenticator ~= nil then
        pcall(Authenticator.validate, options.authenticator)
    end
    if options.sessionStateClass ~= nil then
        assert(Class.isInstance(options.sessionStateClass, SessionStateClass),
            "invalid_session_state_class")
        assert(options.sessionStateClass:freeze(),
            "session_state_class_freeze_failed")
    end
    if options.sessionStateInitializer ~= nil then
        assert(options.sessionStateClass ~= nil,
            "session_state_initializer_requires_class")
        pcall(SessionStateInitializer.validate, options.sessionStateInitializer)
    end
    local worldConfigs = options.worlds
    if worldConfigs == nil then worldConfigs = { { name = "default" } } end
    assert(type(worldConfigs) == "table" and getmetatable(worldConfigs) == nil
        and #worldConfigs >= 1, "invalid_server_worlds")
    local owner = setmetatable({
        _budget = budget,
        _ownsBudget = ownsBudget,
        _port = port,
        _started = false,
        _closed = false,
        _maximumPeers = maximumPeers,
        _maxLocalSessionsPerConnection = maxLocalSessions,
        _peerCount = 0,
        _nextPeer = 1,
        _nextSession = 1,
        _serverSystems = {},
        _serverSystemRegistrations = {},
        _serverPendingRemovals = {},
        _serverGeneration = 1,
        _sessionState = options.sessionState,
        _sessionStateClass = options.sessionStateClass,
        _sessionStateInitializer = options.sessionStateInitializer,
        _entityClasses = options.entityClasses or {},
        _defaultWorldName = options.defaultWorld,
        _groupAuthenticator = options.groupAuthenticator,
        _authenticator = options.authenticator,
        _transport = options.transport,
        _network = nil,
        _ownsTransport = options.transport == nil,
        peers = {},
        worlds = {},
        schema = schema,
    }, Server)
    if owner._ownsTransport then
        owner._network = MemoryNetwork:new()
        owner._transport = MemoryTransport:new({ network = owner._network })
    end
    owner._tick = TickClock:new({ tickRate = tickRate })
    owner.negotiation = Negotiation:new({ budget = budget, schema = schema })
    owner.dispatcher = Dispatcher:new({ budget = budget, maximumHandlers = 64 })
    owner.operationRequests = OperationRequest:new({ budget = budget,
        maximumRequests = 32, coalesce = true })
    owner.controls = ControlRegistry:new({ budget = budget, maximumGrants = 256 })
    if options.systems ~= nil then
        assert(type(options.systems) == "table" and getmetatable(options.systems) == nil,
            "invalid_server_systems")
        assert(#options.systems <= 64, "server_system_capacity")
        for index = 1, #options.systems do
            local system = ServerSystem.validate(options.systems[index])
            local phase = rawget(system, "phase")
            if phase == nil then phase = "beforeWorlds" end
            assert(phase == "beforeWorlds" or phase == "afterWorlds",
                "invalid_server_system_phase")
            owner._serverGeneration = owner._serverGeneration + 1
            local handle = SystemRegistration:new(owner, owner._serverGeneration, system)
            owner._serverSystems[#owner._serverSystems + 1] = { system = system, phase = phase }
            owner._serverSystemRegistrations[#owner._serverSystemRegistrations + 1] = handle
        end
    end
    if not schema._frozen then
        local frozen = pcall(schema.freeze, schema)
        assert(frozen, "server_schema_freeze_failed")
    end
    for index = 1, #worldConfigs do
        local config = worldConfigs[index]
        assert(type(config) == "table" and getmetatable(config) == nil
            and type(config.name) == "string" and #config.name > 0
            and owner.worlds[config.name] == nil, "invalid_server_world")
        local world = World:new({ budget = budget, name = config.name, schema = schema,
            maximumEntities = config.maximumEntities or maximumEntities,
            systems = config.systems,
            worldEntity = config.worldEntity })
        owner.worlds[config.name] = world
        if index == 1 then owner.world = world end
    end
    local worldOrder = {}
    for index = 1, #worldConfigs do worldOrder[index] = worldConfigs[index].name end
    owner.worldRegistry = WorldRegistry:new(owner.worlds, worldOrder)
    if owner._defaultWorldName ~= nil then
        assert(type(owner._defaultWorldName) == "string",
            "invalid_default_world")
        local defaultWorld = owner.worldRegistry:get(owner._defaultWorldName)
        assert(defaultWorld ~= nil, "unknown_default_world")
        owner.world = defaultWorld
    end
    return owner
end

--- Reads the configured port.
--- @return integer port Configured port.
function Server:getPort()
    return self._port
end

--- Sets the port before startup.
--- @param port integer New listening port.
--- @return SyncServer server This server.
function Server:setPort(port)
    if self._started or self._closed then error("server_started", 2) end
    assert(type(port) == "number" and port >= 1 and port <= 65535 and port % 1 == 0,
        "invalid_server_port")
    self._port = port
    return self
end

--- Admits standalone startup; no transport bind occurs implicitly.
--- @return SyncResult result Admission result carrying this server.
function Server:start()
    if self._closed then return Result.failure("server_closed") end
    if self._started then return Result.failure("server_already_started") end
    if self._transport then
        local bound = self._transport:bind("server", self._port)
        if not bound.ok then return bound end
    end
    self._started = true
    return Result.success(self)
end

--- Joins one bounded peer and session to the default world.
--- @param identity table? Optional immutable identity.
--- @return SyncSession? session Joined session.
--- @return string? reason Admission reason.
function Server:join(identity)
    if not self._started then return nil, "server_not_started" end
    if self._closed then return nil, "server_closed" end
    if self._peerCount >= self._maximumPeers then return nil, "peer_capacity" end
    if self._authenticator then
        local request = AuthRequest:new(identity or {}, 30, 0)
        local called, result = pcall(self._authenticator.authenticate,
            self._authenticator, request)
        if not called then return nil, "auth" end
        local decided = request:getResult(0)
        if decided and not decided.ok then return nil, decided.error end
        if result and Class.isInstance(result, Result) and not result.ok then
            return nil, result.error
        end
        if not request._decided then return nil, "auth_pending" end
        identity = request._identity
    end
    local stateOptions = self._sessionState
    if self._sessionStateClass then
        local values, privacy = {}, {}
        for index = 1, self._sessionStateClass:getAttributeCount() do
            local attribute = self._sessionStateClass:getAttribute(index)
            values[attribute.name] = attribute.defaultValue
            privacy[attribute.name] = attribute.audience
        end
        if self._sessionStateInitializer then
            local initRequest = AuthRequest:new(identity or {}, 30, 0)
            local called = pcall(
                self._sessionStateInitializer.initialize,
                self._sessionStateInitializer,
                initRequest)
            if called then
                local decided = initRequest:getResult(0)
                if decided and decided.ok and type(decided.value) == "table" then
                    for name, value in next, decided.value do
                        values[name] = value
                    end
                end
            end
        end
        stateOptions = { values = values, privacy = privacy }
    end
    local id = self._nextPeer
    local peer = Peer:new({ id = id, identity = identity, world = self.world })
    local session = Session:new({ id = self._nextSession, peer = peer, world = self.world,
        state = stateOptions })
    peer:_addSession(session)
    self._nextPeer, self._nextSession = id + 1, self._nextSession + 1
    self._peerCount = self._peerCount + 1
    self.peers[#self.peers + 1] = peer
    return session
end

--- Returns an independent peer snapshot.
--- @return SyncPeer[] peers Live peer snapshot.
function Server:peersSnapshot()
    local snapshot = {}
    for index = 1, #self.peers do
        if self.peers[index]:isConnected() then snapshot[#snapshot + 1] = self.peers[index] end
    end
    return snapshot
end

--- Admits an opt-in fixed group atomically.
--- @param identities table<integer, table> Ordered requested session identities.
--- @return table<integer, SyncSession>? sessions Admitted independent sessions.
--- @return string? reason Stable authentication or capacity reason.
function Server:joinGroup(identities)
    if not self._started then return nil, "server_not_started" end
    if not self._groupAuthenticator then return nil, "group_authenticator_unavailable" end
    if type(identities) ~= "table" or getmetatable(identities) ~= nil
        or #identities < 1 or #identities > self._maxLocalSessionsPerConnection then
        return nil, "invalid_group_request"
    end
    if self._peerCount + #identities > self._maximumPeers then
        return nil, "peer_capacity"
    end
    local request = AuthRequest:new({ members = identities }, 30, 0)
    local method = rawget(self._groupAuthenticator, "authenticateGroup")
        or rawget(self._groupAuthenticator, "authenticate")
    if not method and Class.isInstance(self._groupAuthenticator, GroupAuthenticator) then
        method = self._groupAuthenticator.authenticateGroup
        if method == GroupAuthenticator.authenticateGroup then
            method = self._groupAuthenticator.authenticate
        end
    end
    local called, result = pcall(method, self._groupAuthenticator, request)
    if not called then return nil, "group_authentication_failed" end
    if not result or not result.ok then
        return nil, result and result.error or "group_authentication_failed"
    end
    local sessions = {}
    for index = 1, #identities do
        local session = self:join(identities[index])
        if not session then
            for admitted = 1, #sessions do sessions[admitted]:close() end
            return nil, "group_admission_failed"
        end
        sessions[#sessions + 1] = session
    end
    return sessions
end

--- Kicks one peer and closes its sessions.
--- @param peer SyncPeer Peer to detach.
--- @param reason string Stable kick reason.
--- @return boolean kicked Whether the peer detached.
--- @return string? reason Stable failure reason.
function Server:kick(peer, reason)
    if not peer or not Class.isInstance(peer, Peer) then return false, "peer_not_found" end
    if type(reason) ~= "string" or #reason == 0 or #reason > 64 then
        return false, "invalid_kick_reason"
    end

    if not peer:isConnected() then return false, "peer_not_connected" end
    if peer._sessions then
        for index = 1, #peer._sessions do
            if peer._sessions[index]:isOpen() then peer._sessions[index]:close() end
        end
    end
    peer:_detach()
    self._peerCount = math.max(0, self._peerCount - 1)
    return true
end

--- Submits and immediately dispatches a local confirmed operation request.
--- @param operation table Operation declaration.
--- @param receiver table Operation receiver.
--- @param ... any Dense operation arguments.
--- @return SyncResult result Admission containing request receipt or dispatch failure.
function Server:request(operation, receiver, ...)
    local arguments = { ... }
    local submitted = self.operationRequests:submit(operation, receiver, arguments)
    if not submitted.ok then return submitted end
    local dispatched, first = self.dispatcher:dispatch(operation, receiver, ...)
    if not dispatched then
        return self.operationRequests:confirm(submitted.value, Result.failure(first))
    end
    local terminal = first
    if not Class.isInstance(terminal, Result) then terminal = Result.success(first) end
    return self.operationRequests:confirm(submitted.value, terminal)
end

--- Resumes a previously detached peer/session under an exact credential.
--- @param session SyncSession Previously detached session.
--- @param credential string Resume credential.
--- @param now number Explicit monotonic observation.
--- @return boolean resumed Whether the session resumed.
--- @return string? reason Stable resume reason.
function Server:resume(session, credential, now)
    if self._closed then return false, "server_closed" end
    if type(session) ~= "table" or not session.resume then
        return false, "invalid_resume_session"
    end
    return session:resume(credential, now)
end

--- Advances fixed ticks and all authoritative worlds.
--- @param dt number Positive finite update delta.
--- @return boolean updated Whether the update completed.
--- @return string? reason Stable update reason.
function Server:update(dt)
    if self._closed then return false, "server_closed" end
    if not self._started then return false, "server_not_started" end
    local ticks, reason = self._tick:update(dt, 32)
    if reason then return false, reason end
    for _ = 1, #ticks do
        for removalIndex = #self._serverPendingRemovals, 1, -1 do
            if self._serverPendingRemovals[removalIndex] then
                self._serverPendingRemovals[removalIndex] = nil
                if self._serverSystemRegistrations[removalIndex] then
                    self._serverSystemRegistrations[removalIndex]:_close()
                    self._serverSystemRegistrations[removalIndex] = false
                end
                self._serverSystems[removalIndex] = false
            end
        end
        for phaseIndex = 1, 2 do
            local phase = phaseIndex == 1 and "beforeWorlds" or "afterWorlds"
            for systemIndex = 1, #self._serverSystems do
                local entry = self._serverSystems[systemIndex]
                if entry and entry.phase == phase then
                    local called = pcall(entry.system.update, entry.system, self, dt)
                    if not called then return false, "server_system_exception" end
                end
            end
            if phaseIndex == 1 then
                for _, world in next, self.worlds do
                    local updated, worldReason = world:update(dt)
                    if not updated then return false, worldReason or "world_update_failed" end
                end
            end
        end
    end
    return true
end

--- Registers a compatible server-wide system for a later tick boundary.
--- @param system SyncServerSystem Server-wide system instance.
--- @return SyncResult result Admission result containing a registration handle.
function Server:addSystem(system)
    if self._closed then return Result.failure("server_closed") end
    local called, validated = pcall(ServerSystem.validate, system)
    if not called then return Result.failure("invalid_server_system") end
    local phase = rawget(validated, "phase")
    if phase == nil then phase = "beforeWorlds" end
    if phase ~= "beforeWorlds" and phase ~= "afterWorlds" then
        return Result.failure("invalid_server_system_phase")
    end
    if #self._serverSystems >= 64 then return Result.failure("server_system_capacity") end
    for index = 1, #self._serverSystems do
        local entry = self._serverSystems[index]
        if entry and entry.system == validated then
            return Result.failure("duplicate_server_system")
        end
    end
    self._serverGeneration = self._serverGeneration + 1
    local handle = SystemRegistration:new(self, self._serverGeneration, validated)
    self._serverSystems[#self._serverSystems + 1] = { system = validated, phase = phase }
    self._serverSystemRegistrations[#self._serverSystemRegistrations + 1] = handle
    return Result.success(handle)
end

--- Queues removal of one exact server-system registration.
--- @param handle SyncSystemRegistration Exact registration handle.
--- @return SyncResult result Removal result.
function Server:removeSystem(handle)
    if self._closed then return Result.failure("server_closed") end
    if not Class.isInstance(handle, SystemRegistration) or handle.owner ~= self
        or not handle:isLive() then
        return Result.failure("invalid_system_registration")
    end
    for index = 1, #self._serverSystemRegistrations do
        if self._serverSystemRegistrations[index] == handle then
            if self._serverPendingRemovals[index] then return Result.failure("system_removal_pending") end
            self._serverPendingRemovals[index] = true
            return Result.success(handle)
        end
    end
    return Result.failure("invalid_system_registration")
end

--- Stops and fences the server.
--- @param reason string? Stable shutdown reason.
--- @return SyncResult result Shutdown admission result.
function Server:stop(reason)
    if self._closed then return Result.failure("server_closed") end
    if type(reason) ~= "string" and reason ~= nil then
        return Result.failure("invalid_server_stop_reason")
    end
    self._closed = true
    for index = 1, #self.peers do self.peers[index]:_detach() end
    for _, world in next, self.worlds do world:dispose() end
    if self.worldRegistry then self.worldRegistry:dispose() end
    self.dispatcher:dispose()
    self.controls:dispose()
    self.operationRequests:dispose()
    self.negotiation:dispose()
    if self._ownsTransport and self._transport then self._transport:close() end
    if self._ownsTransport and self._network then self._network:dispose() end
    if self._ownsBudget then self._budget:dispose() end
    return Result.success(reason or "shutdown")
end

return Server
