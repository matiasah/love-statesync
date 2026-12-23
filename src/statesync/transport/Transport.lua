--- Defines the class-based datagram transport contract and shared lifecycle accounting.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")

--- @class SyncTransport
--- @field logger SyncLogger Dedicated component diagnostic handle.
--- @field protected _state "new"|"opening"|"closing"|"bound"|"close_failed"|"closed" Transport lifecycle state.
--- @field protected _localAddress SyncAddress? Bound local address, absent before bind or after close.
--- @field protected _disposed boolean Whether all owned resources and diagnostics are retired.
--- @field protected _metrics table<string, integer> Saturating counters for admitted and failed I/O.
--- @field protected _maximumDatagramBytes integer Maximum outbound and accepted datagram size.
--- @field private _required string[] Required concrete transport operations.
--- @field private _counterMaximum integer Saturating counter ceiling.
--- @diagnostic disable-next-line: assign-type-mismatch
local Transport = Class.define("SyncTransport")
Transport._required = { "bind", "send", "receive", "close" }
Transport._counterMaximum = 281474976710655

--- Constructs common lifecycle state and a dedicated logger for a concrete subclass.
--- @param class SyncClass Concrete transport class.
--- @param parentLogger SyncLogger? Optional parent logger; defaults to a dedicated no-output logger.
--- @return SyncTransport transport Unbound transport instance.
function Transport._initialize(class, parentLogger)
    local transport = setmetatable({
        _state = "new",
        _localAddress = nil,
        _disposed = false,
        _metrics = {
            sentDatagrams = 0, receivedDatagrams = 0, droppedDatagrams = 0,
            sendFailures = 0, receiveFailures = 0,
        },
    }, class)
    Class.assertRole(transport, Transport, Transport._required)
    transport.logger = LoggerFactory.derive(parentLogger, class.__type)
    return transport
end

--- Validates an open implementation before it is retained by another transport owner.
--- @param object any Candidate concrete transport.
--- @return SyncTransport transport Validated transport.
function Transport.validate(object)
    Class.assertRole(object, Transport, Transport._required)
    local state = rawget(object, "_state")
    assert(rawget(object, "_disposed") == false and (state == "new" or state == "bound"),
        "transport_unavailable")
    Logger.validate(rawget(object, "logger"))
    return object
end

--- Requires implementations to bind one local endpoint without blocking.
--- @param _self SyncTransport Abstract receiver, ignored.
--- @param _host string Local host or address.
--- @param _port integer Local port, with zero requesting an ephemeral port.
--- @return SyncResult result Bound address or stable failure.
function Transport.bind(_self, _host, _port)
    error("abstract_transport_bind", 2)
end

--- Requires implementations to enqueue or submit one bounded opaque datagram.
--- @param _self SyncTransport Abstract receiver, ignored.
--- @param _datagram string Immutable datagram bytes.
--- @param _address SyncAddress Destination endpoint.
--- @return SyncResult result Accepted byte count or stable failure.
function Transport.send(_self, _datagram, _address)
    error("abstract_transport_send", 2)
end

--- Requires implementations to return at most one received datagram per call.
--- @param _self SyncTransport Abstract receiver, ignored.
--- @return string? datagram Received opaque bytes; nil when no datagram is pending.
--- @return SyncAddress? address Source endpoint when a datagram is returned.
--- @return string? reason Stable receive failure; absent when empty or successful.
function Transport.receive(_self)
    error("abstract_transport_receive", 2)
end

--- Requires implementations to retire owned I/O resources and diagnostic handles.
--- @param _self SyncTransport Abstract receiver, ignored.
--- @return SyncResult result Successful idempotent retirement or retryable cleanup failure.
function Transport.close(_self)
    error("abstract_transport_close", 2)
end

--- Reads the bound local endpoint without driving I/O or lifecycle progress.
--- @return SyncAddress? address Current local endpoint, absent before bind or after close.
function Transport:getLocalAddress()
    return self._localAddress
end

--- Copies bounded scalar counters so callers cannot mutate transport accounting.
--- @return table<string, integer> metrics Independent counter snapshot.
function Transport:getMetrics()
    local copy = {}
    for name, value in next, self._metrics do copy[name] = value end
    return copy
end

--- Saturates one named operational counter without wrapping.
--- @param name string Existing counter name.
--- @return nil
function Transport:_count(name)
    local value = assert(self._metrics[name], "unknown_transport_counter")
    if value < Transport._counterMaximum then self._metrics[name] = value + 1 end
end

--- Closes a dedicated logger after the concrete adapter has released its I/O resource.
--- @return SyncResult result Successful retirement or a retryable logger-cleanup failure.
function Transport:_retireLogger()
    if self._disposed then return Result.success() end
    local ok = pcall(self.logger.dispose, self.logger)
    if not ok then return Result.failure("logger_close_failed") end
    self._disposed = true
    return Result.success()
end

--- Validates a concrete datagram value and configured transport size limit.
--- @param datagram any Candidate immutable byte string.
--- @param maximum integer Maximum admitted byte count.
--- @return boolean valid Whether the datagram is within the transport limit.
--- @return string? reason Stable validation reason, absent when valid.
function Transport._validateDatagram(datagram, maximum)
    if type(datagram) ~= "string" then return false, "invalid_datagram" end
    if #datagram > maximum then return false, "datagram_too_large" end
    return true
end

return Transport
