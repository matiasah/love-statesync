--- Schedules bounded progress of a caller-authorized established endpoint on server ticks.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local GuardedClock = require("statesync.core.GuardedClock")
local Server = require("statesync.Server")
local ServerSystem = require("statesync.session.ServerSystem")
local EstablishedEndpoint = require("statesync.connection.EstablishedEndpoint")

--- @class SyncEstablishedEndpointSystemOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field server SyncServer Active server invoking this system.
--- @field endpoint SyncEstablishedEndpoint Caller-authorized established endpoint.
--- @field clock SyncGuardedClock Borrowed shared monotonic active-time clock.
--- @field maximumDatagrams integer Maximum input polls per tick, from 1 through 256.
--- @field maximumConnections integer Maximum connection updates per tick.
--- @field connectionWork integer Maximum operations per connection, from 1 through 32.

--- @class SyncEstablishedEndpointSystem:SyncServerSystem
--- @field phase "beforeWorlds" Server scheduling phase.
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _server SyncServer? Borrowed server until disposal.
--- @field private _endpoint SyncEstablishedEndpoint? Exclusively driven endpoint.
--- @field private _clock SyncGuardedClock? Borrowed monotonic clock.
--- @field private _maximumDatagrams integer Maximum input polls per tick.
--- @field private _maximumConnections integer Maximum connection updates per tick.
--- @field private _connectionWork integer Maximum operations per connection.
--- @field private _received integer? Last completed input poll count.
--- @field private _dropped integer? Last completed rejected datagram count.
--- @field private _advanced integer? Last completed connection update count.
--- @field private _drained boolean? Whether the last input poll reached an empty transport.
--- @field private _failure string? Sticky terminal scheduler failure.
--- @field private _closed boolean Whether cleanup began.
--- @field private _busy boolean Whether update or cleanup is active.
local EstablishedEndpointSystem = Class.define("SyncEstablishedEndpointSystem", ServerSystem)

--- Exclusively borrows a configured endpoint and its common clock.
--- @param options SyncEstablishedEndpointSystemOptions Server, endpoint and finite work limits.
--- @return SyncEstablishedEndpointSystem system Open scheduled endpoint driver.
function EstablishedEndpointSystem:new(options)
    assert(self == EstablishedEndpointSystem and type(options) == "table" and getmetatable(options) == nil,
        "invalid_established_endpoint_system_options")
    for key in next, options do
        assert(key == "budget" or key == "server" or key == "endpoint" or key == "clock"
            or key == "maximumDatagrams" or key == "maximumConnections" or key == "connectionWork",
            "invalid_established_endpoint_system_option")
    end
    local budget, server, endpoint, clock = options.budget, options.server, options.endpoint, options.clock
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_established_endpoint_system_budget")
    assert(Class.isInstance(server, Server) and server._started and not server._closed,
        "invalid_established_endpoint_system_server")
    assert(Class.isInstance(endpoint, EstablishedEndpoint) and not endpoint._closed and not endpoint._failed
        and not endpoint._busy and not endpoint._systemOwner, "invalid_established_endpoint_system_endpoint")
    assert(Class.isInstance(clock, GuardedClock) and not clock._closing
        and not clock._disposed and not clock:getFault(), "invalid_established_endpoint_system_clock")
    assert(EstablishedEndpoint._integer(options.maximumDatagrams, 1, 256)
        and EstablishedEndpoint._integer(options.maximumConnections, 1, endpoint._capacity)
        and EstablishedEndpoint._integer(options.connectionWork, 1, 32),
        "invalid_established_endpoint_system_work")
    local admitted = Budget.reserve(budget, { items = 1 })
    assert(admitted.ok, "established_endpoint_system_capacity_unavailable")
    local system = setmetatable({
        phase = "beforeWorlds", _reservation = admitted.value, _server = server,
        _endpoint = endpoint, _clock = clock, _maximumDatagrams = options.maximumDatagrams,
        _maximumConnections = options.maximumConnections, _connectionWork = options.connectionWork,
        _closed = false, _busy = false,
    }, EstablishedEndpointSystem)
    endpoint._systemOwner = system
    return system
end

--- Samples time and drives one bounded endpoint update.
--- @param server SyncServer Active server scheduler.
--- @param _dt number Fixed tick duration, unused by the endpoint.
--- @return boolean updated Whether the bounded update succeeded.
function EstablishedEndpointSystem:update(server, _dt)
    if self._closed or self._busy or self._failure then return false end
    if server ~= self._server then self._failure = "endpoint_system_foreign_server"; return false end
    self._busy = true
    local called, updated, received, dropped, advanced, drained = pcall(EstablishedEndpointSystem._update, self, server)
    self._busy = false
    if not called then self._failure = "endpoint_system_failed"; return false end
    if not updated then
        self._failure = type(received) == "string" and received or "endpoint_system_failed"
        return false
    end
    if not EstablishedEndpoint._integer(received, 0, self._maximumDatagrams)
        or not EstablishedEndpoint._integer(dropped, 0, received)
        or not EstablishedEndpoint._integer(advanced, 0, self._maximumConnections)
        or type(drained) ~= "boolean" then
        self._failure = "endpoint_system_invalid_progress"
        return false
    end
    self._received, self._dropped, self._advanced, self._drained = received, dropped, advanced, drained
    return true
end

--- Performs the guarded time observation and one endpoint update.
--- @param server SyncServer Server whose lifecycle fences endpoint progress.
--- @return boolean updated Whether endpoint progress succeeded.
--- @return integer|string received Datagrams polled or a stable refusal.
--- @return integer? dropped Rejected datagrams.
--- @return integer? advanced Connections advanced.
--- @return boolean? drained Whether a transport poll confirmed no queued datagram.
function EstablishedEndpointSystem:_update(server)
    local clock = assert(self._clock, "endpoint_system_clock_missing")
    local endpoint = assert(self._endpoint, "endpoint_system_endpoint_missing")
    local now, reason = clock:now()
    if not now then return false, reason end
    if server._closed or not server._started then return false, "endpoint_system_server_inactive" end
    if endpoint._systemOwner ~= self then return false, "endpoint_system_ownership_lost" end
    local updated, received, dropped, advanced, drained =
        endpoint:update(now, self._maximumDatagrams, self._maximumConnections, self._connectionWork, self)
    if server._closed or not server._started then return false, "endpoint_system_server_inactive" end
    if endpoint._systemOwner ~= self then return false, "endpoint_system_ownership_lost" end
    return updated, received, dropped, advanced, drained
end

--- Reports the most recent completed endpoint update without advancing it.
--- @return integer? received Datagrams polled, absent before a successful update.
--- @return integer? dropped Rejected datagrams.
--- @return integer? advanced Connections advanced.
--- @return boolean? drained Whether an empty input queue was observed.
function EstablishedEndpointSystem:getLastProgress()
    return self._received, self._dropped, self._advanced, self._drained
end

--- Reads the terminal scheduler failure without advancing work.
--- @return string? reason Stable failure, absent while healthy.
function EstablishedEndpointSystem:getFailure()
    return self._failure
end

--- Releases scheduling metadata without unregistering connections or closing borrowed owners.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Busy, ownership loss or retryable accounting failure.
function EstablishedEndpointSystem:dispose()
    if self._closed and not self._reservation then return true end
    if self._busy then return false, "endpoint_system_in_use" end
    self._closed, self._busy = true, true
    local endpoint = assert(self._endpoint, "endpoint_system_endpoint_missing")
    if endpoint._systemOwner ~= self then
        self._busy = false
        return false, "endpoint_system_ownership_lost"
    end
    if self._reservation then
        local called, result = pcall(self._reservation.release, self._reservation)
        if not called or type(result) ~= "table" or not result.ok then
            self._busy = false
            return false, (called and type(result) == "table" and result.error)
                or "endpoint_system_disposal_failed"
        end
        self._reservation = nil
    end
    endpoint._systemOwner = nil
    self._server, self._endpoint, self._clock, self._busy = nil, nil, nil, false
    return true
end

return EstablishedEndpointSystem
