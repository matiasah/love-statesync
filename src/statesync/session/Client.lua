--- Provides the bounded standalone client composition root.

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

--- @class SyncClientOptions
--- @field budget SyncBudget? Borrowed accounting scope.
--- @field schema SyncSchema? Local declared/bound schema.
--- @field tickRate number? Fixed render clock rate.
--- @field network SyncMemoryNetwork? Borrowed in-memory network.
--- @field transport SyncMemoryTransport? Borrowed memory transport.

--- @class SyncClient
--- @field readonly schema SyncSchema? Bound or local schema.
--- @field readonly world nil World mirror until binding is implemented.
--- @field readonly dispatcher SyncDispatcher Typed operation dispatcher.
--- @field readonly negotiation SyncNegotiation? Schema negotiation owner.
--- @field readonly timeSync SyncTimeSync Server tick estimator.
--- @field readonly operationRequests SyncOperationRequest Local operation requests.
--- @field private _budget SyncBudget Owned or borrowed accounting scope.
--- @field private _ownsBudget boolean Whether this root owns its budget.
--- @field private _tick SyncTickClock Fixed render clock.
--- @field private _state string Client lifecycle state.
--- @field private _closed boolean Whether the root is fenced.
--- @field private _network SyncMemoryNetwork? Owned or borrowed memory network.
--- @field private _transport SyncMemoryTransport? Owned or borrowed transport.
--- @field private _ownsTransport boolean Whether the transport is owned.
--- @field private _resumeCredential string? Admitted resume credential.
--- @field readonly sessions table<integer, SyncSession> Locally admitted sessions.
--- @diagnostic disable-next-line: assign-type-mismatch
local Client = Class.define("SyncClient")

--- Constructs a bounded standalone client root.
--- @param _self SyncClient Unused receiver.
--- @param options SyncClientOptions? Local client configuration.
--- @return SyncClient client Open client root.
function Client.new(_self, options)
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
    local tickRate = options.tickRate or 60
    local owner = setmetatable({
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
    }, Client)
    if owner._ownsTransport then
        owner._network = owner._network or MemoryNetwork:new()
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
    return owner
end

--- Begins a local connection attempt without implicit transport I/O.
--- @param host string Peer host.
--- @param port integer Peer port.
--- @param options table? Bounded connection options.
--- @return SyncResult result Admission result carrying this client.
function Client:connect(host, port, options)
    if self._closed then return Result.failure("client_closed") end
    if self._state ~= "idle" and self._state ~= "reconnecting" then
        return Result.failure("client_already_connecting")
    end
    assert(type(host) == "string" and #host > 0, "invalid_client_host")
    assert(type(port) == "number" and port >= 1 and port <= 65535 and port % 1 == 0,
        "invalid_client_port")
    if self._transport then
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
    return Result.success(self)
end

--- Admits a local session handle after the client connection reaches its join boundary.
--- @param identity table? Optional bounded local identity.
--- @param world table? Optional authorized world mirror.
--- @param state table? Optional session-state view.
--- @return SyncResult result Admission result containing a local session.
function Client:join(identity, world, state)
    if self._closed then return Result.failure("client_closed") end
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
    if type(credential) ~= "string" or #credential < 16 or #credential > 256 then
        return Result.failure("invalid_resume_credential")
    end
    if type(now) ~= "number" or now < 0
        or now > Limits.bootstrap():get("clockSeconds") then
        return Result.failure("invalid_resume_time")
    end
    self._resumeCredential = credential
    self._state = "reconnecting"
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
    if type(reason) ~= "string" and reason ~= nil then
        return Result.failure("invalid_client_disconnect_reason")
    end
    self._state = "idle"
    self.world = nil
    for index = 1, #self.sessions do
        self.sessions[index]:close()
    end
    if self._ownsTransport and self._transport then self._transport:close() end
    return Result.success(reason or "disconnect")
end

--- Reads the local lifecycle state.
--- @return string state Current state.
function Client:state()
    return self._state
end

--- Fences and disposes owned client resources.
--- @return SyncResult result Retirement result.
function Client:dispose()
    if self._closed then return Result.success(true) end
    self._closed = true
    self.dispatcher:dispose()
    self.operationRequests:dispose()
    if self.negotiation then self.negotiation:dispose() end
    if self._ownsTransport and self._transport then self._transport:close() end
    if self._ownsBudget then self._budget:dispose() end
    return Result.success(true)
end

return Client
