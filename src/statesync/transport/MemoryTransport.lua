--- Moves bounded opaque datagrams between endpoints on a MemoryNetwork.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")
local Address = require("statesync.transport.Address")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local Transport = require("statesync.transport.Transport")

--- @class SyncMemoryTransport:SyncTransport
--- @field private _network SyncMemoryNetwork Borrowed in-process routing owner.
--- @field private _inbox table<string, any> Bounded FIFO storage charged to the network.
--- @field private _maximumDatagramBytes integer Maximum outbound and inbound payload bytes.
--- @field private _endpointReservation SyncReservation? Network endpoint lifetime accounting.
--- @field private _closeInProgress boolean Whether close is fencing reentrant cleanup.
--- @diagnostic disable-next-line: assign-type-mismatch
local MemoryTransport = Class.define("SyncMemoryTransport", Transport)

--- Constructs an unbound endpoint that borrows a live MemoryNetwork.
--- @param self SyncMemoryTransport Concrete class receiver.
--- @param options table Network, optional datagram bound and optional logger.
--- @return SyncMemoryTransport transport Unbound endpoint.
function MemoryTransport:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_memory_transport_options")
    for key in next, options do
        assert(key == "network" or key == "maximumDatagramBytes" or key == "logger",
            "invalid_memory_transport_option")
    end
    assert(Class.isInstance(options.network, MemoryNetwork) and not options.network._disposed,
        "invalid_memory_network")
    local maximum = options.maximumDatagramBytes
    if maximum == nil then maximum = options.network._maximumDatagramBytes end
    assert(type(maximum) == "number" and maximum >= 1
        and maximum <= options.network._maximumDatagramBytes and maximum % 1 == 0,
        "invalid_memory_datagram_limit")
    local transport = Transport._initialize(self, options.logger)
    transport._network = options.network
    transport._maximumDatagramBytes = maximum
    transport._inbox = { items = {}, head = 1, tail = 0 }
    transport._endpointReservation = nil
    transport._closeInProgress = false
    return transport
end

--- Binds the endpoint to a unique in-memory host and port.
--- @param host string Local endpoint name.
--- @param port integer Local port; zero selects a deterministic ephemeral port.
--- @return SyncResult result Bound SyncAddress or stable admission failure.
function MemoryTransport:bind(host, port)
    if self._state == "closing" then return Result.failure("transport_closing") end
    if self._disposed or self._state == "closed" then return Result.failure("transport_closed") end
    if self._state ~= "new" then return Result.failure("already_bound") end
    if type(host) ~= "string" or type(port) ~= "number"
        or port < 0 or port > 65535 or port % 1 ~= 0 then
        return Result.failure("invalid_bind_address")
    end
    local validAddress = pcall(Address.new, Address, host, port)
    if not validAddress then return Result.failure("invalid_bind_address") end
    local result = self._network:_bind(self, host, port)
    if result.ok then
        self._localAddress = result.value
        self._state = "bound"
    end
    return result
end

--- Enqueues one opaque datagram after address, size and aggregate-capacity admission.
--- @param datagram any Candidate immutable byte string.
--- @param address SyncAddress Destination endpoint.
--- @return SyncResult result Admitted byte count or explicit validation/backpressure failure.
function MemoryTransport:send(datagram, address)
    if self._state == "closing" then return Result.failure("transport_closing") end
    if self._disposed or self._state ~= "bound" then return Result.failure("transport_not_bound") end
    local valid, reason = Transport._validateDatagram(datagram, self._maximumDatagramBytes)
    if not valid then
        self:_count("sendFailures")
        return Result.failure(reason)
    end
    if not Address.isAddress(address) or address.port == 0 then
        self:_count("sendFailures")
        return Result.failure("invalid_address")
    end
    local result = self._network:_send(self, datagram, address)
    if not result.ok then self:_count("sendFailures") end
    return result
end

--- Dequeues no more than one datagram, returning nil without error when the inbox is empty.
--- @return string? datagram Received opaque bytes; absent when no packet is queued.
--- @return SyncAddress? address Source endpoint when a datagram is returned.
--- @return string? reason Stable failure when closed or unbound.
function MemoryTransport:receive()
    if self._state == "closing" then return nil, nil, "transport_closing" end
    if self._disposed or self._state ~= "bound" then
        self:_count("receiveFailures")
        return nil, nil, "transport_not_bound"
    end
    return self._network:_receive(self)
end

--- Unbinds this endpoint, releases its queued payloads, and retires its logger.
--- @return SyncResult result Successful idempotent retirement or retryable logger failure.
function MemoryTransport:close()
    if self._closeInProgress then return Result.failure("reentrant_close") end
    self._closeInProgress = true
    if self._state ~= "closed" then
        self._state = "closing"
        local called, result = pcall(self._network._unbind, self._network, self)
        if not called or result == nil or not result.ok then
            self._closeInProgress = false
            if not called then return Result.failure("cleanup_failed") end
            return result or Result.failure("cleanup_failed")
        end
        self._localAddress = nil
        self._state = "closed"
    end
    local result = self:_retireLogger()
    self._closeInProgress = false
    return result
end

return MemoryTransport
