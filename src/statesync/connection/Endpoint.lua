--- Composes transport receive routing with pre-established connection owners.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Address = require("statesync.transport.Address")
local Transport = require("statesync.transport.Transport")
local EstablishedEndpoint = require("statesync.connection.EstablishedEndpoint")

--- @class SyncEndpointOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field transport SyncTransport Bound or borrowed datagram transport.
--- @field capacity integer Maximum registered established connections.
--- @field logger SyncLogger? Borrowed diagnostic parent.

--- @class SyncEndpoint
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned endpoint admission.
--- @field private _transport SyncTransport Borrowed transport.
--- @field private _router SyncEstablishedEndpoint Bounded established packet router.
--- @field private _localAddress SyncAddress? Bound local endpoint.
--- @field private _closed boolean Whether use is fenced.
--- @field private _retiring boolean Whether cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local Endpoint = Class.define("SyncEndpoint")

--- Constructs a bounded connection endpoint without binding or reading a transport.
--- @param options SyncEndpointOptions Borrowed transport and bounded router capacity.
--- @return SyncEndpoint endpoint Open endpoint.
function Endpoint:new(options)
    assert(self == Endpoint, "invalid_endpoint_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_endpoint_options")
    for key in next, options do
        assert(key == "budget" or key == "transport" or key == "capacity" or key == "logger",
            "invalid_endpoint_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_endpoint_budget")
    assert(Class.isInstance(options.transport, Transport), "invalid_endpoint_transport")
    assert(type(options.capacity) == "number" and options.capacity >= 1 and options.capacity <= 256
        and options.capacity % 1 == 0, "invalid_endpoint_capacity")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({ _transport = options.transport, _closed = false, _retiring = false }, Endpoint)
    local admitted = Budget.reserve(options.budget, { items = 1 })
    assert(admitted.ok, "endpoint_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "Endpoint")
    if not initialized then
        local retired, disposed = pcall(Endpoint.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("endpoint_initialization_failed", 2)
    end
    owner.logger = logger
    local routerCreated, router = pcall(EstablishedEndpoint.new, EstablishedEndpoint,
        { budget = options.budget, transport = options.transport, capacity = options.capacity })
    if not routerCreated then
        Endpoint.dispose(owner)
        error("endpoint_router_initialization_failed", 2)
    end
    owner._router = router
    return owner
end

--- Binds the borrowed transport and records the local immutable address.
--- @param host string Transport bind host.
--- @param port integer Transport bind port.
--- @return table result Transport Result value.
function Endpoint:bind(host, port)
    if self._closed then return require("statesync.core.Result").failure("endpoint_closed") end
    if self._localAddress then return require("statesync.core.Result").failure("endpoint_already_bound") end
    local result = self._transport:bind(host, port)
    if result.ok then self._localAddress = result.value end
    return result
end

--- Registers an explicitly established connection with the endpoint router.
--- @param connection SyncEstablishedConnection Pre-established connection owner.
--- @return boolean registered Whether routing admission succeeded.
--- @return string? reason Stable router refusal.
function Endpoint:register(connection)
    if self._closed then return false, "endpoint_closed" end
    return self._router:register(connection)
end

--- Removes an explicitly established connection when router obligations drain.
--- @param connection SyncEstablishedConnection Registered connection owner.
--- @return boolean unregistered Whether removal succeeded.
--- @return string? reason Stable router refusal.
function Endpoint:unregister(connection)
    if self._closed then return false, "endpoint_closed" end
    return self._router:unregister(connection)
end

--- Drives bounded transport receive drain and established connection updates.
--- @param now number Nondecreasing active-time observation.
--- @param maximumDatagrams integer Maximum datagrams to drain.
--- @param maximumConnections integer Maximum connection slots to scan.
--- @param connectionWork integer Maximum work units per connection.
--- @return boolean updated Whether the bounded update completed.
--- @return integer? received Number of datagrams routed.
--- @return integer? dropped Number of datagrams rejected or unrouted.
--- @return integer? advanced Number of connection advances.
--- @return boolean? drained Whether the receive drain reached its barrier.
--- @return string? reason Stable update refusal.
function Endpoint:update(now, maximumDatagrams, maximumConnections, connectionWork)
    if self._closed then
        return false, nil, nil, nil, nil, "endpoint_closed"
    end
    local updated, received, dropped, advanced, drained = self._router:update(
        now, maximumDatagrams, maximumConnections, connectionWork)
    if not updated then
        return false, nil, nil, nil, nil, received
    end
    return true, received, dropped, advanced, drained
end

--- Returns the immutable local address after a successful bind.
--- @return SyncAddress? address Local endpoint, absent while unbound.
--- @return string? reason Stable endpoint lifecycle refusal.
function Endpoint:getLocalAddress()
    if self._closed then return nil, "endpoint_closed" end
    return self._localAddress
end

--- Closes the endpoint transport and router resources.
--- @return table result Transport close result or stable endpoint failure.
function Endpoint:close()
    if self._closed then return require("statesync.core.Result").failure("endpoint_closed") end
    if self._retiring then return require("statesync.core.Result").failure("endpoint_in_use") end
    self._retiring = true
    local routerClosed = false
    if self._router then
        routerClosed = self._router:dispose()
    end
    if not routerClosed then
        self._retiring = false
        return require("statesync.core.Result").failure("endpoint_close_pending")
    end
    local result = self._transport:close()
    if not result.ok then
        self._retiring = false
        return result
    end
    self._closed = true
    self._retiring = false
    self._localAddress = nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "endpoint_reservation_release_failed")
        self._reservation = nil
    end
    return result
end

return Endpoint
