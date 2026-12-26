--- Routes bounded transport datagrams to explicitly registered established connections.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Transport = require("statesync.transport.Transport")
local Envelope = require("statesync.connection.RoutingEnvelope")
local ReliableSender = require("statesync.connection.ReliableSender")
local EstablishedConnection = require("statesync.connection.EstablishedConnection")

--- @class SyncEstablishedEndpointOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field transport SyncTransport Borrowed bound transport.
--- @field capacity integer Maximum registered connections, from 1 through 256.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncEstablishedEndpoint
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned connection-slot accounting.
--- @field private _transport SyncTransport? Borrowed bound transport.
--- @field private _connections table<integer, SyncEstablishedConnection|false>? Fixed registered slots.
--- @field private _capacity integer Maximum registered connections.
--- @field private _count integer Number of live registrations.
--- @field private _cursor integer Next registered slot considered for update.
--- @field private _time number Last accepted nondecreasing active-time observation.
--- @field private _systemOwner table? Exclusive optional server-system driver.
--- @field private _failed boolean Whether an unexpected internal failure fenced further updates.
--- @field private _closed boolean Whether final cleanup has begun.
--- @field private _busy boolean Whether update or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local EstablishedEndpoint = Class.define("SyncEstablishedEndpoint")

--- Creates a bounded routing owner around an already bound transport.
--- Constructor cleanup failure throws the fenced owner for an explicit retry.
--- @param options SyncEstablishedEndpointOptions Borrowed transport and finite capacity.
--- @return SyncEstablishedEndpoint endpoint Open endpoint with no connections.
function EstablishedEndpoint:new(options)
    assert(self == EstablishedEndpoint, "invalid_established_endpoint_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_established_endpoint_options")
    for key in next, options do
        assert(key == "budget" or key == "transport" or key == "capacity" or key == "logger",
            "invalid_established_endpoint_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed and budget:getLimits():has("items"),
        "invalid_established_endpoint_budget")
    Transport.validate(options.transport)
    assert(options.transport._state == "bound", "invalid_established_endpoint_transport")
    assert(type(options.capacity) == "number" and options.capacity >= 1 and options.capacity <= 256
        and options.capacity % 1 == 0, "invalid_established_endpoint_capacity")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _transport = options.transport, _connections = {}, _capacity = options.capacity,
        _count = 0, _cursor = 1, _time = 0, _failed = false, _closed = false, _busy = false,
    }, EstablishedEndpoint)
    local admitted = Budget.reserve(budget, { items = options.capacity + 1 })
    assert(admitted.ok, "established_endpoint_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(EstablishedEndpoint._initialize, owner, parent) then
        if not pcall(EstablishedEndpoint.dispose, owner) then error(owner, 0) end
        error("established_endpoint_initialization_failed", 2)
    end
    return owner
end

--- Preallocates connection slots and derives the endpoint diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function EstablishedEndpoint:_initialize(parent)
    for index = 1, self._capacity do self._connections[index] = false end
    self.logger = LoggerFactory.derive(parent, "EstablishedEndpoint")
end

--- Registers one already authenticated and configured connection direction pair.
--- @param connection any Candidate established connection.
--- @return boolean registered Whether the connection was registered.
--- @return string? reason Invalid, duplicate, busy, closed or capacity refusal.
function EstablishedEndpoint:register(connection)
    if self._closed or self._failed then return false, "established_endpoint_closed" end
    if self._busy then return false, "established_endpoint_in_use" end
    if not Class.isInstance(connection, EstablishedConnection) or connection._closed or connection._failed
        or connection._busy or connection._endpoint or connection._sender._transport ~= self._transport then
        return false, "invalid_established_endpoint_connection"
    end
    if self._count == self._capacity then return false, "established_endpoint_full" end
    local token = connection._receiver._token
    local free
    for index = 1, self._capacity do
        local other = self._connections[index]
        if other then
            if other._receiver._token == token then return false, "duplicate_established_endpoint_token" end
        elseif not free then free = index end
    end
    if not free then return false, "established_endpoint_invariant" end
    self._connections[free], connection._endpoint = connection, self
    self._count = self._count + 1
    return true
end

--- Removes one quiescent connection without closing its borrowed owners.
--- @param connection any Previously registered connection.
--- @return boolean removed Whether the registration was released.
--- @return string? reason Missing, busy, pending obligations or closed refusal.
function EstablishedEndpoint:unregister(connection)
    if self._closed then return false, "established_endpoint_closed" end
    if self._busy then return false, "established_endpoint_in_use" end
    if not Class.isInstance(connection, EstablishedConnection) or connection._endpoint ~= self then
        return false, "established_endpoint_not_registered"
    end
    if connection._busy or connection._pendingOutcome or connection._pendingOwner ~= nil
        or connection._ackDue or connection._observedCount ~= 0 or connection._observer
        or connection._receiver._packets._pending or connection._sender._sequence ~= nil
        or connection._sender._tracker._freeCount ~= connection._sender._tracker._capacity
        or connection._sender._references._count ~= 0 then return false, "established_connection_in_use" end
    for index = 1, connection._ownerCount do
        local owner = connection._owners[index]
        if owner._count ~= 0 or owner._pending ~= nil then return false, "established_connection_in_use" end
    end
    for index = 1, self._capacity do
        if self._connections[index] == connection then
            self._connections[index], connection._endpoint = false, nil
            self._count = self._count - 1
            return true
        end
    end
    return false, "established_endpoint_invariant"
end

--- Compares one bounded routing token without copying untrusted datagram bytes.
--- @param datagram string Complete candidate datagram.
--- @param offset integer One-based routing-token offset.
--- @param length integer Routing-token bytes.
--- @param token string Selected immutable token.
--- @return boolean matches Whether every token byte matches.
function EstablishedEndpoint._matches(datagram, offset, length, token)
    if length ~= #token then return false end
    for index = 1, length do
        if datagram:byte(offset + index - 1) ~= token:byte(index) then return false end
    end
    return true
end

--- Routes one bounded datagram without acting on its protected fields.
--- @param datagram string Complete candidate datagram.
--- @param source any Candidate remote address.
--- @return boolean? accepted True for admitted packets, false for dropped packets, nil on terminal failure.
--- @return string? reason Terminal or retryable rollback failure.
function EstablishedEndpoint:_dispatch(datagram, source)
    local kind, offset, length = Envelope.inspect(datagram)
    if kind ~= "connected" then return false end
    for index = 1, self._capacity do
        local connection = self._connections[index]
        if connection and EstablishedEndpoint._matches(datagram, offset, length, connection._receiver._token) then
            local accepted, status = connection:receive(datagram, source, self._time)
            if accepted then return true end
            if status == "packet_rollback_failed" then
                local aborted, reason = connection:abortReceive()
                if not aborted then return nil, reason end
            end
            if connection._failed then return nil, status end
            return false
        end
    end
    return false
end

--- Polls bounded transport input and fairly advances a bounded number of registered connections.
--- The caller supplies one shared compensated active-time domain for these connections.
--- @param now any Finite nondecreasing active-time observation.
--- @param maximumDatagrams any Maximum transport polls, from 1 through 256.
--- @param maximumConnections any Maximum connection updates, from 1 through endpoint capacity.
--- @param connectionWork any Maximum work per connection, from 1 through 32.
--- @param owner table? Exclusive driver identity, absent for direct use.
--- @return boolean updated Whether the bounded update completed.
--- @return integer|string received Datagrams polled, or a stable refusal.
--- @return integer? dropped Datagrams rejected or not routed.
--- @return integer? advanced Connections advanced.
--- @return boolean? drained Whether a transport poll confirmed no queued datagram.
function EstablishedEndpoint:update(now, maximumDatagrams, maximumConnections, connectionWork, owner)
    if self._closed or self._failed then return false, "established_endpoint_closed" end
    if self._busy or (self._systemOwner and self._systemOwner ~= owner) then
        return false, "established_endpoint_in_use"
    end
    if not ReliableSender._clock(now) or now < self._time then return false, "invalid_established_endpoint_time" end
    if not EstablishedEndpoint._integer(maximumDatagrams, 1, 256)
        or not EstablishedEndpoint._integer(maximumConnections, 1, self._capacity)
        or not EstablishedEndpoint._integer(connectionWork, 1, 32) then
        return false, "invalid_established_endpoint_work"
    end
    self._busy = true
    local called, updated, received, dropped, advanced, drained =
        pcall(EstablishedEndpoint._update, self, now, maximumDatagrams, maximumConnections, connectionWork)
    self._busy = false
    if not called then self._failed = true; return false, "established_endpoint_internal_error" end
    return updated, received, dropped, advanced, drained
end

--- Tests a bounded positive integer without coercion.
--- @param value any Candidate number.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether the value is a bounded integer.
function EstablishedEndpoint._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Performs one bounded input drain followed by round-robin connection progress.
--- @param now number Monotonic active-time observation.
--- @param maximumDatagrams integer Maximum transport polls.
--- @param maximumConnections integer Maximum connection updates.
--- @param connectionWork integer Maximum per-connection work.
--- @return boolean updated Whether the update completed.
--- @return integer|string received Datagrams polled or refusal.
--- @return integer? dropped Rejected datagrams.
--- @return integer? advanced Connections advanced.
--- @return boolean? drained Whether an empty transport poll was observed.
function EstablishedEndpoint:_update(now, maximumDatagrams, maximumConnections, connectionWork)
    self._time = now
    local received, dropped, advanced = 0, 0, 0
    local drained = false
    for index = 1, self._capacity do
        local connection = self._connections[index]
        if connection and connection._receiver._packets._pending then
            local recovered, reason = connection:abortReceive()
            if not recovered then return false, reason end
        end
    end
    for _ = 1, maximumDatagrams do
        local datagram, source, reason = self._transport:receive()
        if datagram == nil then
            if reason ~= nil then return false, reason end
            drained = true
            break
        end
        if type(datagram) ~= "string" or #datagram > self._transport._maximumDatagramBytes then
            return false, "invalid_transport_datagram"
        end
        received = received + 1
        local accepted, failure = self:_dispatch(datagram, source)
        if accepted == nil then return false, failure end
        if not accepted then dropped = dropped + 1 end
    end
    local scanned = 0
    while scanned < self._capacity and advanced < maximumConnections do
        local index = self._cursor
        self._cursor = index % self._capacity + 1
        scanned = scanned + 1
        local connection = self._connections[index]
        if connection then
            local updated, reason = connection:update(now, connectionWork)
            if not updated then return false, reason end
            advanced = advanced + 1
        end
    end
    return true, received, dropped, advanced, drained
end

--- Retires the endpoint after every registration is removed.
--- @return nil
function EstablishedEndpoint:dispose()
    if self._busy or self._systemOwner or self._count ~= 0 then error("established_endpoint_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._busy = true, true
    local retired = pcall(EstablishedEndpoint._retire, self)
    self._busy = false
    if not retired then error("established_endpoint_disposal_failed", 2) end
end

--- Releases fixed slots and accounting without closing the transport.
--- @return nil
function EstablishedEndpoint:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "established_endpoint_reservation_release_failed")
        self._reservation = nil
    end
    self._transport, self._connections = nil, nil
end

return EstablishedEndpoint
