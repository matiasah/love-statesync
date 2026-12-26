--- Provides the bounded standalone client composition root above the session layer.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Schema = require("statesync.schema.Schema")
local Dispatcher = require("statesync.session.Dispatcher")
local TickClock = require("statesync.session.TickClock")
local Session = require("statesync.session.Session")
local Negotiation = require("statesync.session.Negotiation")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local OperationRequest = require("statesync.session.OperationRequest")
local TimeSync = require("statesync.session.TimeSync")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local ReplicaWorld = require("statesync.replication.ReplicaWorld")

--- @class SyncClientOptions
--- @field budget SyncBudget? Borrowed accounting scope.
--- @field schema SyncSchema? Local declared/bound schema.
--- @field tickRate number? Fixed render clock rate.
--- @field network SyncMemoryNetwork? Borrowed in-memory network.
--- @field transport SyncMemoryTransport? Borrowed memory transport.

--- @class SyncClient
--- @field readonly schema SyncSchema? Bound or local schema.
--- @field readonly world SyncWorld|SyncReplicaWorld|nil Single-session world alias.
--- @field readonly dispatcher SyncDispatcher Typed operation dispatcher.
--- @field readonly negotiation SyncNegotiation? Schema negotiation owner.
--- @field readonly timeSync SyncTimeSync Server tick estimator.
--- @field readonly operationRequests SyncOperationRequest Local operation requests.
--- @field private _budget SyncBudget Owned or borrowed accounting scope.
--- @field private _ownsBudget boolean Whether this root owns its budget.
--- @field private _tick SyncTickClock Fixed render clock.
--- @field private _state string Client lifecycle state.
--- @field private _closed boolean Whether the root is fenced.
--- @field private _disposePending boolean Whether cleanup may be retried.
--- @field private _disconnectPending boolean Whether disconnect cleanup must finish before reconnecting.
--- @field private _connectionIdentity table? Identity of the current local connection attempt.
--- @field private _disposing boolean Whether disposal is already active.
--- @field private _network SyncMemoryNetwork? Owned or borrowed memory network.
--- @field private _transport SyncMemoryTransport? Owned or borrowed transport.
--- @field private _ownsTransport boolean Whether the transport is owned.
--- @field private _ownsNetwork boolean Whether the network is owned.
--- @field private _resumeCredential string? Admitted resume credential.
--- @field private _baselineWorld SyncReplicaWorld? Owned view of a borrowed baseline.
--- @field readonly sessions table<integer, SyncSession> Locally admitted sessions.
--- @diagnostic disable-next-line: assign-type-mismatch
local Client = Class.define("SyncClient")

--- Initializes a client, retaining acquired owners for constructor rollback.
--- @param owner SyncClient Partial client root.
--- @param options SyncClientOptions? Local client configuration.
--- @return nil
function Client._initialize(owner, options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_client_options")
    for key in next, options do
        assert(key == "budget" or key == "schema" or key == "tickRate"
            or key == "network" or key == "transport", "invalid_client_option")
    end
    local ownsBudget = options.budget == nil
    local budget = options.budget
    if ownsBudget then
        budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 262144 }) })
    end
    assert(Class.isInstance(budget, Budget), "invalid_client_budget")
    owner._budget, owner._ownsBudget = budget, ownsBudget
    local tickRate = options.tickRate or 60
    local settings = {
        _budget = budget,
        _ownsBudget = ownsBudget,
        _state = "idle",
        _closed = false,
        sessions = {},
        world = nil,
        schema = options.schema,
        _network = options.network,
        _transport = options.transport,
        _ownsTransport = options.transport == nil,
        _ownsNetwork = options.transport == nil and options.network == nil,
    }
    for key, value in next, settings do owner[key] = value end
    if owner._ownsTransport then
        if not owner._network then
            local created, network = pcall(MemoryNetwork.new, MemoryNetwork)
            if not created then
                if type(network) == "table" and Class.isInstance(network.network, MemoryNetwork) then
                    owner._network = network.network
                end
                error(network, 0)
            end
            owner._network = network
        end
        owner._transport = MemoryTransport:new({ network = owner._network })
    end
    if options.schema then
        owner.negotiation = Negotiation:new({ budget = budget, schema = options.schema })
    end
    owner._tick = TickClock:new({ tickRate = tickRate })
    owner.timeSync = TimeSync:new(0)
    owner.dispatcher = Dispatcher:new({ budget = budget, maximumHandlers = 64 })
    owner.operationRequests = OperationRequest:new({ budget = budget,
        maximumRequests = 32, coalesce = true })
    if options.schema ~= nil then assert(Class.isInstance(options.schema, Schema),
        "invalid_client_schema") end
end

--- Constructs a bounded standalone client root; failed rollback throws the fenced owner.
--- @param _self SyncClient Unused receiver.
--- @param options SyncClientOptions? Local client configuration.
--- @return SyncClient client Open client root.
function Client.new(_self, options)
    local owner = setmetatable({
        _closed = false, _disposePending = false, _disconnectPending = false, _disposing = false, _ownsBudget = false,
        _ownsTransport = false, _ownsNetwork = false, sessions = {},
    }, Client)
    local initialized, failure = pcall(Client._initialize, owner, options)
    if not initialized then
        local called, retired = pcall(Client.dispose, owner)
        if not called or type(retired) ~= "table" or not retired.ok then error(owner, 0) end
        error(failure, 0)
    end
    return owner
end

--- Begins a local connection attempt without implicit transport I/O.
--- @param host string Peer host.
--- @param port integer Peer port.
--- @param options table? Bounded connection options.
--- @return SyncResult result Admission result carrying this client.
function Client:connect(host, port, options)
    if self._closed then return Result.failure("client_closed") end
    if self._disposing then return Result.failure("client_in_use") end
    if self._baselineWorld or self._disconnectPending then return Result.failure("client_cleanup_pending") end
    if self._state ~= "idle" and self._state ~= "reconnecting" then
        return Result.failure("client_already_connecting")
    end
    assert(type(host) == "string" and #host > 0, "invalid_client_host")
    assert(type(port) == "number" and port >= 1 and port <= 65535 and port % 1 == 0,
        "invalid_client_port")
    if self._ownsTransport and not self._transport then
        local created, transport = pcall(MemoryTransport.new, MemoryTransport, { network = self._network })
        if not created then return Result.failure("client_transport_initialization_failed") end
        self._transport = transport
    end
    if self._transport and self._transport._state ~= "bound" then
        local bound = self._transport:bind(host, 0)
        if not bound.ok then return bound end
    end
    if options ~= nil then
        assert(type(options) == "table" and getmetatable(options) == nil,
            "invalid_client_connect_options")
        if options.sessions ~= nil then
            assert(type(options.sessions) == "table" and getmetatable(options.sessions) == nil
                and #options.sessions >= 1 and #options.sessions <= 64,
                "invalid_client_group_sessions")
            self.sessions = {}
            for index = 1, #options.sessions do
                self.sessions[index] = Session:new({
                    id = index,
                    world = nil,
                    state = options.sessions[index].state,
                })
            end
        end
    end
    self._state = "connecting"
    self._connectionIdentity = {}
    return Result.success(self)
end

--- Admits a local session handle after the client connection reaches its join boundary.
--- @param identity table? Optional bounded local identity.
--- @param world table? Optional authorized world mirror.
--- @param state table? Optional session-state view.
--- @return SyncResult result Admission result containing a local session.
function Client:join(identity, world, state)
    if self._closed then return Result.failure("client_closed") end
    if self._disposing then return Result.failure("client_in_use") end
    if self._state ~= "connecting" and self._state ~= "reconnecting" then
        return Result.failure("client_not_connecting")
    end
    if identity ~= nil and (type(identity) ~= "table" or getmetatable(identity) ~= nil) then
        return Result.failure("invalid_client_identity")
    end
    local session = Session:new({
        id = #self.sessions + 1,
        world = world,
        state = state,
    })
    self.sessions[#self.sessions + 1] = session
    self.world = #self.sessions == 1 and world or nil
    self._state = "joined"
    return Result.success(session)
end

--- Locally installs a completed authorized baseline for one session.
--- The caller retains and must keep the baseline open until the client disconnects.
--- This method performs no authentication, negotiation or network I/O.
--- @param identity table? Optional bounded local identity.
--- @param receiver SyncBaselineReceiver Completed borrowed baseline.
--- @return SyncResult result Admission result containing the local session.
function Client:joinBaseline(identity, receiver)
    if self._closed then return Result.failure("client_closed") end
    if self._disposing then return Result.failure("client_in_use") end
    if self._state ~= "connecting" then return Result.failure("client_not_connecting") end
    if #self.sessions ~= 0 or self._baselineWorld then return Result.failure("client_baseline_session_conflict") end
    if identity ~= nil and (type(identity) ~= "table" or getmetatable(identity) ~= nil) then
        return Result.failure("invalid_client_identity")
    end
    if not Class.isInstance(receiver, BaselineReceiver) or not self.schema
        or receiver._schema ~= self.schema then
        return Result.failure("invalid_client_baseline")
    end
    local world, reason = ReplicaWorld:tryNew(self._budget, receiver)
    if not world then return Result.failure(reason) end
    self._baselineWorld = world
    return self:join(identity, world)
end

--- Applies one caller-authenticated state record to the installed baseline world.
--- This method performs no transport, sender authentication or session negotiation.
--- @param codec SyncStateRecord Record codec for this client's bound schema.
--- @param tick integer Authenticated authoritative packet tick.
--- @param bytes string Complete framed state record.
--- @param reader SyncByteReader Exclusively borrowed record reader.
--- @param valueReader SyncByteReader Distinct exclusively borrowed value reader.
--- @return SyncResult result Number of newly applied attributes or a stable refusal.
function Client:applyStateRecord(codec, tick, bytes, reader, valueReader)
    if self._closed then return Result.failure("client_closed") end
    if self._disposing then return Result.failure("client_in_use") end
    if self._state ~= "joined" or not self._baselineWorld then
        return Result.failure("client_baseline_inactive")
    end

    --- Applies an already-authorized ordered spawn to the installed replica world.
    --- This method performs no authentication or network routing.
    --- @param id integer Bounded network identifier.
    --- @param generation integer New entity generation.
    --- @param exposure integer Authorized exposure revision.
    --- @param tick integer Authoritative spawn tick.
    --- @param entityClass SyncEntityClass Frozen class in the client's schema.
    --- @param audience "owner"|"other" Authorized client audience.
    --- @param slots integer[] Complete audience-visible slots.
    --- @param reader SyncByteReader Exclusively borrowed value decoder.
    --- @param bytes string Complete encoded initial values.
    --- @return SyncResult result Success or a stable lifecycle refusal.
    function Client:applyReplicaSpawn(id, generation, exposure, tick, entityClass, audience, slots, reader, bytes)
        if self._closed then return Result.failure("client_closed") end
        if self._disposing then return Result.failure("client_in_use") end
        if self._state ~= "joined" or not self._baselineWorld then
            return Result.failure("client_baseline_inactive")
        end
        self._disposing = true
        local called, applied, reason = pcall(ReplicaWorld.applySpawn, self._baselineWorld,
            id, generation, exposure, tick, entityClass, audience, slots, reader, bytes)
        self._disposing = false
        if not called or not applied then return Result.failure(reason or "client_spawn_apply_failed") end
        return Result.success(true)
    end

    --- Applies an already-authorized ordered despawn to the installed replica world.
    --- This method performs no authentication or network routing.
    --- @param id integer Bounded network identifier.
    --- @param generation integer Current entity generation.
    --- @param exposure integer Installed exposure revision.
    --- @param tick integer Authoritative despawn tick.
    --- @return SyncResult result Success or a stable lifecycle refusal.
    function Client:applyReplicaDespawn(id, generation, exposure, tick)
        if self._closed then return Result.failure("client_closed") end
        if self._disposing then return Result.failure("client_in_use") end
        if self._state ~= "joined" or not self._baselineWorld then
            return Result.failure("client_baseline_inactive")
        end
        self._disposing = true
        local called, applied, reason = pcall(ReplicaWorld.applyDespawn, self._baselineWorld,
            id, generation, exposure, tick)
        self._disposing = false
        if not called or not applied then return Result.failure(reason or "client_despawn_apply_failed") end
        return Result.success(true)
    end
    self._disposing = true
    local called, applied, reason = pcall(ReplicaWorld.applyState, self._baselineWorld,
        codec, tick, bytes, reader, valueReader)
    self._disposing = false
    if not called then return Result.failure("client_state_apply_failed") end
    if applied == nil then return Result.failure(reason or "client_state_apply_failed") end
    return Result.success(applied)
end

--- Advances the client render tick.
--- @param dt number Nonnegative finite delta.
--- @return boolean updated Whether the render clock advanced.
--- @return string? reason Stable refusal.
function Client:update(dt)
    if self._closed then return false, "client_closed" end
    local _, reason = self._tick:update(dt, 64)
    if reason then return false, reason end
    return true
end

--- Begins reconnect admission with an explicit resume credential.
--- @param credential string Resume credential.
--- @param now number Explicit monotonic observation.
--- @return SyncResult result Reconnect admission.
function Client:reconnect(credential, now)
    if self._closed then return Result.failure("client_closed") end
    if self._disposing then return Result.failure("client_in_use") end
    if self._disconnectPending then return Result.failure("client_cleanup_pending") end
    if self._baselineWorld then return Result.failure("client_baseline_active") end
    if type(credential) ~= "string" or #credential < 16 or #credential > 256 then
        return Result.failure("invalid_resume_credential")
    end
    if type(now) ~= "number" or now < 0
        or now > Limits.bootstrap():get("clockSeconds") then
        return Result.failure("invalid_resume_time")
    end
    self._resumeCredential = credential
    self._state = "reconnecting"
    self._connectionIdentity = {}
    return Result.success(credential)
end

--- Returns an estimated server tick for explicit client time.
--- @param clientNow number Monotonic client observation.
--- @return integer? tick Estimated server tick.
--- @return string? reason Stable refusal.
function Client:serverTick(clientNow)
    return self.timeSync:getServerTick(clientNow,
        self._tick and 60 or 60)
end

--- Disconnects and disables automatic reconnect.
--- @param reason string? Stable disconnect reason.
--- @return SyncResult result Disconnect result.
function Client:disconnect(reason)
    if self._closed then return Result.failure("client_closed") end
    if self._disposing then return Result.failure("client_in_use") end
    if type(reason) ~= "string" and reason ~= nil then
        return Result.failure("invalid_client_disconnect_reason")
    end
    self._disconnectPending = true
    self._connectionIdentity = nil
    self._state = "idle"
    self.world = nil
    for index = 1, #self.sessions do
        self.sessions[index]:close()
    end
    if self._baselineWorld then
        self._disposing = true
        local disposed, failure = ReplicaWorld.dispose(self._baselineWorld)
        self._disposing = false
        if not disposed then return Result.failure(failure) end
        self._baselineWorld = nil
    end
    if self._ownsTransport and self._transport then
        self._disposing = true
        local called, closed = pcall(self._transport.close, self._transport)
        self._disposing = false
        if not called or type(closed) ~= "table" or not closed.ok then
            return called and type(closed) == "table" and closed.ok == false and closed
                or Result.failure("client_transport_close_failed")
        end
        self._transport = nil
    end
    self.sessions = {}
    self._disconnectPending = false
    return Result.success(reason or "disconnect")
end

--- Reads the local lifecycle state.
--- @return string state Current state.
function Client:state()
    return self._state
end

--- Fences and disposes owned client resources, allowing failed cleanup to be retried.
--- @return SyncResult result Retirement result.
function Client:dispose()
    if self._disposing then return Result.failure("client_in_use") end
    if self._closed and not self._disposePending then return Result.success(true) end
    self._closed, self._disposing = true, true
    self._connectionIdentity = nil
    self._disposePending = false
    self.world = nil
    for index = 1, #self.sessions do self.sessions[index]:close() end
    if self._baselineWorld then
        local disposed, failure = ReplicaWorld.dispose(self._baselineWorld)
        if not disposed then
            self._disposePending = true
            self._disposing = false
            return Result.failure(failure)
        end
        self._baselineWorld = nil
    end
    for _, name in ipairs({ "dispatcher", "operationRequests", "negotiation" }) do
        local resource = self[name]
        if resource then
            local called, disposed, failure = pcall(resource.dispose, resource)
            if not called or not disposed then
                self._disposePending = true
                self._disposing = false
                return Result.failure(called and failure or "client_disposal_failed")
            end
        end
    end
    if self._ownsTransport and self._transport then
        local called, closed = pcall(self._transport.close, self._transport)
        if not called or type(closed) ~= "table" or not closed.ok then
            self._disposePending = true
            self._disposing = false
            return called and type(closed) == "table" and closed.ok == false and closed
                or Result.failure("client_transport_close_failed")
        end
    end
    if self._ownsNetwork and self._network then
        local called, disposed = pcall(self._network.dispose, self._network)
        if not called or type(disposed) ~= "table" or not disposed.ok then
            self._disposePending = true
            self._disposing = false
            return called and type(disposed) == "table" and disposed.ok == false and disposed
                or Result.failure("client_network_disposal_failed")
        end
    end
    if self._ownsBudget and self._budget then
        local called, disposed = pcall(self._budget.dispose, self._budget)
        if not called or type(disposed) ~= "table" or not disposed.ok then
            self._disposePending = true
            self._disposing = false
            return called and type(disposed) == "table" and disposed.ok == false and disposed
                or Result.failure("client_budget_disposal_failed")
        end
        self._ownsBudget = false
    end
    self._disposing = false
    return Result.success(true)
end

return Client
