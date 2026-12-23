--- Provides a bounded deterministic in-process datagram network for local peers and tests.

local Class = require("statesync.core.Class")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local Address = require("statesync.transport.Address")
local Limits = require("statesync.core.Limits")
local Budget = require("statesync.core.Budget")

--- @class SyncMemoryNetwork
--- @field logger SyncLogger Dedicated network diagnostic handle.
--- @field private _endpoints table<string, SyncMemoryTransport> Bound transport lookup.
--- @field private _endpointCount integer Current endpoint count.
--- @field private _maximumEndpoints integer Finite endpoint admission limit.
--- @field private _maximumQueuedDatagrams integer Finite network-wide queue count.
--- @field private _maximumQueuedBytes integer Finite network-wide retained byte count.
--- @field private _maximumDatagramBytes integer Maximum datagram payload.
--- @field private _budget SyncBudget? Child reservation owner, absent after disposal.
--- @field private _rootBudget SyncBudget? Borrowed budget parent or internally owned root.
--- @field private _networkReservation SyncReservation? Lifetime handle for this network.
--- @field private _ownsRootBudget boolean Whether disposal also retires the root budget.
--- @field private _queuedDatagrams integer Current queued packet count.
--- @field private _queuedBytes integer Current retained payload bytes.
--- @field private _droppedDatagrams integer Saturating rejected, unroutable, or retired packet count.
--- @field private _nextEphemeralPort integer Deterministic next ephemeral port candidate.
--- @field private _disposed boolean Whether the network has retired.
--- @field private _counterMaximum integer Saturating counter ceiling.
--- @field private _endpointCeiling integer Hard upper bound for configured endpoints.
--- @field private _queuedDatagramCeiling integer Hard upper bound for queued datagrams.
--- @field private _queuedByteCeiling integer Hard upper bound for retained payload bytes.
--- @field private _ephemeralFirst integer First locally assigned ephemeral port.
--- @field private _ephemeralLast integer Last locally assigned ephemeral port.
--- @field private _disposing boolean Whether an owner cleanup call is active.
--- @field private _closing boolean Whether cleanup failed and operations are fenced.
--- @field private _constructionFailure string? Original reason for a failed constructor rollback.
--- @diagnostic disable-next-line: assign-type-mismatch
local MemoryNetwork = Class.define("SyncMemoryNetwork")
MemoryNetwork._endpointCeiling = Limits.bootstrap():get("transportEndpoints")
MemoryNetwork._queuedDatagramCeiling = Limits.bootstrap():get("transportQueuedDatagrams")
MemoryNetwork._queuedByteCeiling = Limits.bootstrap():get("transportQueuedBytes")
MemoryNetwork._counterMaximum = 281474976710655
MemoryNetwork._ephemeralFirst = 49152
MemoryNetwork._ephemeralLast = MemoryNetwork._ephemeralFirst
    + Limits.bootstrap():get("transportEphemeralPorts") - 1

--- @class SyncMemoryNetworkConstructionFailure
--- @field reason string Stable reason the network constructor could not complete.
--- @field cleanupError string Stable reason constructor rollback did not complete.
--- @field network SyncMemoryNetwork Fenced partial network retained for explicit cleanup retry.
--- @diagnostic disable-next-line: assign-type-mismatch
local ConstructionFailure = Class.define("SyncMemoryNetworkConstructionFailure")

--- Captures the partial owner whose cleanup remains outstanding after constructor rollback.
--- @param _self SyncMemoryNetworkConstructionFailure Concrete class receiver.
--- @param reason string Original stable constructor failure.
--- @param cleanupError string Stable rollback cleanup failure.
--- @param network SyncMemoryNetwork Fenced partial network.
--- @return SyncMemoryNetworkConstructionFailure failure Recoverable cleanup obligation.
function ConstructionFailure:new(reason, cleanupError, network)
    return setmetatable({ reason = reason, cleanupError = cleanupError, network = network }, self)
end

--- Formats a bounded diagnostic without exposing exception objects.
--- @param self SyncMemoryNetworkConstructionFailure Failure value.
--- @return string message Stable construction/rollback summary.
function ConstructionFailure:__tostring()
    return "memory_network_rollback_failed:" .. self.reason .. ":" .. self.cleanupError
end

--- Checks a bounded finite integer option without coercing caller data.
--- @param value any Candidate numeric option.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether the value is a finite integer within range.
function MemoryNetwork._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum
        and value % 1 == 0
end

--- Builds endpoint and datagram ledger budgets under an optional caller budget.
--- @param parent SyncBudget? Borrowed root budget; defaults to a bounded owned root.
--- @param endpoints integer Maximum endpoint count.
--- @param queuedDatagrams integer Maximum queued datagrams.
--- @param queuedBytes integer Maximum retained payload bytes.
--- @param logger SyncLogger? Parent logger for child budget owners.
--- @return SyncBudget? root Root or borrowed parent, absent when root creation failed.
--- @return SyncBudget? child Network-local endpoint/queue accounting owner.
--- @return SyncReservation? reservation Network-lifetime handle.
--- @return boolean ownsRoot Whether the network must dispose the root.
--- @return string? reason Stable failure; acquired owners are returned for rollback retry.
function MemoryNetwork._createLedgers(parent, endpoints, queuedDatagrams, queuedBytes, logger)
    local ownsRoot = parent == nil
    local root = parent
    local reservation, child
    if parent then
        local limits = parent:getLimits()
        if not limits:has("handles") or limits:get("handles") < endpoints + 1
            or not limits:has("items") or limits:get("items") < queuedDatagrams
            or not limits:has("bytes") or limits:get("bytes") < queuedBytes then
            return nil, nil, nil, ownsRoot, "memory_network_budget_capacity"
        end
    end
    if ownsRoot then
        local rootLimits = Limits:new({
            handles = endpoints + 1,
            items = queuedDatagrams,
            bytes = queuedBytes,
        })
        local ok, value = pcall(Budget.new, Budget, {
            limits = rootLimits,
            maximumReservations = endpoints + queuedDatagrams + 1,
            logger = logger,
        })
        if not ok then return nil, nil, nil, ownsRoot, "memory_network_budget_failed" end
        root = value
    end
    local childReservationLimit = endpoints + queuedDatagrams
    if not ownsRoot then
        childReservationLimit = math.min(childReservationLimit, root._maximumReservations - 1)
    end
    if childReservationLimit < 1 then
        return root, nil, nil, ownsRoot, "memory_network_budget_capacity"
    end
    local childLimits = Limits:new({
        handles = endpoints,
        items = queuedDatagrams,
        bytes = queuedBytes,
    })
    local childOk, childValue = pcall(Budget.new, Budget, {
        limits = childLimits,
        parent = root,
        maximumReservations = childReservationLimit,
        logger = logger,
    })
    if not childOk then
        return root, nil, nil, ownsRoot, "memory_network_budget_failed"
    end
    child = childValue
    local reserveCalled, admitted = pcall(root.reserve, root, { handles = 1 })
    if not reserveCalled then
        return root, child, nil, ownsRoot, "memory_network_budget_failed"
    end
    if not admitted.ok then
        return root, child, nil, ownsRoot, "memory_network_budget_capacity"
    end
    reservation = admitted.value
    return root, child, reservation, ownsRoot
end

--- Constructs an isolated network and reserves its lifetime, endpoint, and queue ledgers.
--- @param options table? Limits, optional parent budget and optional logger.
--- @return SyncMemoryNetwork network Empty deterministic network.
function MemoryNetwork:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_memory_network_options")
    for key in next, options do
        assert(key == "logger" or key == "budget" or key == "maximumEndpoints" or key == "maximumQueuedDatagrams"
            or key == "maximumQueuedBytes" or key == "maximumDatagramBytes",
            "invalid_memory_network_option")
    end
    local maximumEndpoints = options.maximumEndpoints
    if maximumEndpoints == nil then maximumEndpoints = MemoryNetwork._endpointCeiling end
    local maximumQueuedDatagrams = options.maximumQueuedDatagrams
    if maximumQueuedDatagrams == nil then maximumQueuedDatagrams = MemoryNetwork._queuedDatagramCeiling end
    local maximumQueuedBytes = options.maximumQueuedBytes
    if maximumQueuedBytes == nil then maximumQueuedBytes = MemoryNetwork._queuedByteCeiling end
    local maximumDatagramBytes = options.maximumDatagramBytes
    if maximumDatagramBytes == nil then maximumDatagramBytes = Limits.bootstrap():get("bootstrapDatagramBytes") end
    assert(MemoryNetwork._integer(maximumEndpoints, 1, MemoryNetwork._endpointCeiling),
        "invalid_memory_endpoint_limit")
    assert(MemoryNetwork._integer(maximumQueuedDatagrams, 0, MemoryNetwork._queuedDatagramCeiling),
        "invalid_memory_queue_limit")
    assert(MemoryNetwork._integer(maximumQueuedBytes, 0, MemoryNetwork._queuedByteCeiling),
        "invalid_memory_queue_limit")
    assert(MemoryNetwork._integer(maximumDatagramBytes, 1, Limits.bootstrap():get("bootstrapDatagramBytes")),
        "invalid_memory_datagram_limit")
    local parentBudget = options.budget
    assert(parentBudget == nil or Class.isInstance(parentBudget, Budget)
        and not parentBudget._disposed, "invalid_memory_network_budget")
    local logger = LoggerFactory.derive(options.logger, self.__type)
    local ledgersCreated, rootBudget, accountingBudget, networkReservation, ownsRoot, reason =
        pcall(MemoryNetwork._createLedgers, parentBudget, maximumEndpoints, maximumQueuedDatagrams,
            maximumQueuedBytes, options.logger)
    if not ledgersCreated then
        rootBudget, accountingBudget, networkReservation = nil, nil, nil
        ownsRoot = parentBudget == nil
        reason = "memory_network_budget_failed"
    end
    local network = setmetatable({
        _endpoints = {}, _endpointCount = 0, _maximumEndpoints = maximumEndpoints,
        _maximumQueuedDatagrams = maximumQueuedDatagrams, _maximumQueuedBytes = maximumQueuedBytes,
        _maximumDatagramBytes = maximumDatagramBytes, _budget = accountingBudget,
        _rootBudget = rootBudget or parentBudget, _networkReservation = networkReservation,
        _ownsRootBudget = ownsRoot,
        _queuedDatagrams = 0, _queuedBytes = 0, _droppedDatagrams = 0,
        _nextEphemeralPort = MemoryNetwork._ephemeralFirst, _disposed = false,
        _disposing = false, _closing = reason ~= nil, _constructionFailure = reason,
    }, self)
    network.logger = logger
    if reason then
        local cleanupCalled, cleanup = pcall(network.dispose, network)
        if not cleanupCalled or cleanup == nil or not cleanup.ok then
            local cleanupError = "cleanup_threw"
            if cleanupCalled and cleanup ~= nil then cleanupError = cleanup.error or cleanupError end
            error(ConstructionFailure:new(reason, cleanupError, network), 2)
        end
        error(reason, 2)
    end
    return network
end

--- Identifies a recoverable partial network thrown when constructor rollback fails.
--- @param value any Candidate value returned by pcall around `MemoryNetwork:new`.
--- @return boolean valid Whether value exposes a recoverable network cleanup obligation.
function MemoryNetwork.isConstructionFailure(value)
    return Class.isInstance(value, ConstructionFailure)
end

--- Releases one reservation and converts provider exceptions to a retryable failure.
--- @param reservation SyncReservation? Capability to release; nil is already retired.
--- @return boolean released Whether the accounting owner accepted the release.
function MemoryNetwork._release(reservation)
    if reservation == nil then return true end
    local called, result = pcall(reservation.release, reservation)
    return called and result ~= nil and result.ok
end

--- Disposes one budget without retaining thrown exception objects.
--- @param budget SyncBudget? Budget owner; nil is already retired.
--- @return boolean disposed Whether the budget retired successfully.
function MemoryNetwork._disposeBudget(budget)
    if budget == nil then return true end
    local called, result = pcall(budget.dispose, budget)
    return called and result ~= nil and result.ok
end

--- Finds and reserves one deterministic ephemeral address in the selected local namespace.
--- @param host string Local endpoint name.
--- @return SyncAddress? address Available endpoint, absent when the namespace is full.
function MemoryNetwork:_ephemeralAddress(host)
    local attempts = MemoryNetwork._ephemeralLast - MemoryNetwork._ephemeralFirst + 1
    for _ = 1, attempts do
        local port = self._nextEphemeralPort
        self._nextEphemeralPort = port == MemoryNetwork._ephemeralLast
            and MemoryNetwork._ephemeralFirst or port + 1
        local address = Address:new(host, port)
        if self._endpoints[address.key] == nil then return address end
    end
    return nil
end

--- Registers one unbound transport and returns its stable local address.
--- @param transport SyncMemoryTransport Unbound transport that borrows this network.
--- @param host string Local endpoint name.
--- @param port integer Requested port; zero selects a deterministic ephemeral port.
--- @return SyncResult result Bound address or stable admission failure.
function MemoryNetwork:_bind(transport, host, port)
    if self._disposed then return Result.failure("network_closed") end
    if self._closing then return Result.failure("network_closing") end
    local address
    if port == 0 then
        address = self:_ephemeralAddress(host)
    else
        address = Address:new(host, port)
    end
    if not address then return Result.failure("endpoint_capacity") end
    if self._endpoints[address.key] ~= nil then return Result.failure("address_in_use") end
    if self._endpointCount >= self._maximumEndpoints then return Result.failure("endpoint_capacity") end
    local admitted = self._budget:reserve({ handles = 1 })
    if not admitted.ok then return Result.failure("endpoint_capacity") end
    transport._endpointReservation = admitted.value
    self._endpoints[address.key] = transport
    self._endpointCount = self._endpointCount + 1
    return Result.success(address)
end

--- Admits a datagram only when its destination and all network-wide queue bounds permit it.
--- @param sender SyncMemoryTransport Bound source transport.
--- @param datagram string Opaque bytes retained by reference until dequeue.
--- @param address SyncAddress Destination endpoint.
--- @return SyncResult result Admitted byte count or explicit unreachable/backpressure failure.
function MemoryNetwork:_send(sender, datagram, address)
    if self._disposed then return Result.failure("network_closed") end
    if self._closing then return Result.failure("network_closing") end
    if sender._network ~= self or sender._localAddress == nil then return Result.failure("transport_not_bound") end
    local destination = self._endpoints[address.key]
    if destination == nil then
        self:_drop()
        return Result.failure("unreachable")
    end
    if destination._state ~= "bound" or destination._disposed then
        self:_drop()
        return Result.failure("destination_closing")
    end
    if #datagram > self._maximumDatagramBytes or #datagram > destination._maximumDatagramBytes then
        self:_drop()
        return Result.failure("datagram_too_large")
    end
    if self._queuedDatagrams >= self._maximumQueuedDatagrams
        or #datagram > self._maximumQueuedBytes - self._queuedBytes then
        self:_drop()
        return Result.failure("queue_full")
    end
    local admitted = self._budget:reserve({ items = 1, bytes = #datagram })
    if not admitted.ok then
        self:_drop()
        return Result.failure("queue_full")
    end
    local inbox = destination._inbox
    inbox.tail = inbox.tail + 1
    inbox.items[inbox.tail] = {
        datagram = datagram, address = sender._localAddress, reservation = admitted.value,
    }
    self._queuedDatagrams = self._queuedDatagrams + 1
    self._queuedBytes = self._queuedBytes + #datagram
    sender:_count("sentDatagrams")
    return Result.success(#datagram)
end

--- Dequeues one datagram and returns its retained byte charge.
--- @param transport SyncMemoryTransport Bound receiver.
--- @return string? datagram Pending bytes, absent when empty.
--- @return SyncAddress? address Source address, absent when empty.
--- @return nil
function MemoryNetwork:_receive(transport)
    local inbox = transport._inbox
    if inbox.head > inbox.tail then return nil, nil end
    local entry = inbox.items[inbox.head]
    if not MemoryNetwork._release(entry.reservation) then
        return nil, nil, "reservation_release_failed"
    end
    inbox.items[inbox.head] = nil
    inbox.head = inbox.head + 1
    if inbox.head > inbox.tail then inbox.head, inbox.tail = 1, 0 end
    self._queuedDatagrams = self._queuedDatagrams - 1
    self._queuedBytes = self._queuedBytes - #entry.datagram
    transport:_count("receivedDatagrams")
    return entry.datagram, entry.address
end

--- Unregisters a transport and releases only its queued receive entries.
--- @param transport SyncMemoryTransport Bound or unbound transport.
--- @return nil
function MemoryNetwork:_unbind(transport)
    local address = transport._localAddress
    local inbox = transport._inbox
    local cleanupFailed = false
    for index = inbox.head, inbox.tail do
        local entry = inbox.items[index]
        if entry then
            if MemoryNetwork._release(entry.reservation) then
                self._queuedDatagrams = self._queuedDatagrams - 1
                self._queuedBytes = self._queuedBytes - #entry.datagram
                self:_drop()
                inbox.items[index] = nil
            else
                cleanupFailed = true
            end
        end
    end
    if cleanupFailed then return Result.failure("reservation_release_failed") end
    if not MemoryNetwork._release(transport._endpointReservation) then
        return Result.failure("reservation_release_failed")
    end
    transport._endpointReservation = nil
    if address and self._endpoints[address.key] == transport then
        self._endpoints[address.key] = nil
        self._endpointCount = self._endpointCount - 1
    end
    inbox.head, inbox.tail = 1, 0
    return Result.success()
end

--- Saturates the unroutable/overflow counter.
--- @return nil
function MemoryNetwork:_drop()
    if self._droppedDatagrams < MemoryNetwork._counterMaximum then
        self._droppedDatagrams = self._droppedDatagrams + 1
    end
end

--- Returns a bounded snapshot of endpoint, queue, and drop accounting.
--- @return table<string, integer> metrics Independent scalar network snapshot.
function MemoryNetwork:getMetrics()
    return {
        endpoints = self._endpointCount,
        queuedDatagrams = self._queuedDatagrams,
        queuedBytes = self._queuedBytes,
        droppedDatagrams = self._droppedDatagrams,
    }
end

--- Retires the network only after all borrowed transports have unbound.
--- @return SyncResult result Successful idempotent retirement or a live-endpoint refusal.
function MemoryNetwork:dispose()
    if self._disposed then return Result.success() end
    if self._disposing then return Result.failure("reentrant_dispose") end
    if self._endpointCount ~= 0 then return Result.failure("network_in_use") end
    if self._queuedDatagrams ~= 0 or self._queuedBytes ~= 0 then
        return Result.failure("network_in_use")
    end
    self._disposing = true
    self._closing = true
    local failure
    if self._budget then
        if MemoryNetwork._disposeBudget(self._budget) then
            self._budget = nil
        else
            failure = "budget_disposal_failed"
        end
    end
    if not failure and not MemoryNetwork._release(self._networkReservation) then
        failure = "network_reservation_release_failed"
    elseif not failure then
        self._networkReservation = nil
    end
    if not failure and self._ownsRootBudget and self._rootBudget then
        if MemoryNetwork._disposeBudget(self._rootBudget) then
            self._rootBudget = nil
        else
            failure = "root_budget_disposal_failed"
        end
    elseif not failure then
        self._rootBudget = nil
    end
    if not failure then
        local ok = pcall(self.logger.dispose, self.logger)
        if not ok then failure = "logger_close_failed" end
    end
    self._disposing = false
    if failure then return Result.failure(failure) end
    self._endpoints = {}
    self._disposed = true
    return Result.success()
end

return MemoryNetwork
