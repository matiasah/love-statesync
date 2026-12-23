--- Provides a nonblocking, size-bounded IPv4 UDP adapter over LuaSocket.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")
local Address = require("statesync.transport.Address")
local Transport = require("statesync.transport.Transport")
local Limits = require("statesync.core.Limits")
local Budget = require("statesync.core.Budget")

--- @class SyncUdpTransport:SyncTransport
--- @field private _socketModule table? Lazily loaded or injected LuaSocket module.
--- @field private _socket any? Owned LuaSocket UDP socket while opening, bound or closing.
--- @field private _maximumDatagramBytes integer Maximum outbound and accepted payload bytes.
--- @field private _budget SyncBudget? Borrowed optional caller accounting owner.
--- @field private _budgetReservation SyncReservation? Two-handle lease retained through socket cleanup.
--- @field private _ioBusy boolean Whether a socket send/receive call is on the stack.
--- @field private _closeInProgress boolean Whether close is fencing reentrant cleanup.
--- @diagnostic disable-next-line: assign-type-mismatch
local UdpTransport = Class.define("SyncUdpTransport", Transport)

--- Invokes one LuaSocket method after verifying the named operation exists.
--- @param object any LuaSocket-compatible UDP socket.
--- @param name string Method name.
--- @param ... any Bounded method arguments.
--- @return any first First adapter result.
--- @return any second Second adapter result.
--- @return any third Third adapter result.
function UdpTransport._dispatch(object, name, ...)
    local operation = object[name]
    if type(operation) ~= "function" then return nil, "unsupported" end
    return operation(object, ...)
end

--- Converts a LuaSocket method exception into a bounded call outcome.
--- @param socketObject any LuaSocket-compatible UDP socket.
--- @param method string Method name.
--- @param ... any Bounded method arguments.
--- @return boolean called Whether invocation completed without throwing.
--- @return any first First adapter result.
--- @return any second Second adapter result.
--- @return any third Third adapter result.
function UdpTransport._invoke(socketObject, method, ...)
    return pcall(UdpTransport._dispatch, socketObject, method, ...)
end

--- Validates dotted-quad IPv4 literals without DNS lookup or coercion.
--- @param value any Candidate host string.
--- @return boolean valid Whether value is a bounded dotted-quad IPv4 address.
function UdpTransport._isIPv4(value)
    if type(value) ~= "string" or #value < 7 or #value > 15 then return false end
    local a, b, c, d = value:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a or #a > 3 or #b > 3 or #c > 3 or #d > 3 then return false end
    local first, second, third, fourth = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
    return first ~= nil and first <= 255 and second ~= nil and second <= 255
        and third ~= nil and third <= 255 and fourth ~= nil and fourth <= 255
end

--- Constructs an unbound adapter; LuaSocket is loaded only when bind is requested.
--- @param self SyncUdpTransport Concrete class receiver.
--- @param options table? Optional size bound, injected LuaSocket module, logger and borrowed budget.
--- @return SyncUdpTransport transport Unbound UDP transport.
function UdpTransport:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_udp_transport_options")
    for key in next, options do
        assert(key == "maximumDatagramBytes" or key == "socketModule" or key == "logger"
            or key == "budget",
            "invalid_udp_transport_option")
    end
    local maximum = options.maximumDatagramBytes
    if maximum == nil then maximum = Limits.bootstrap():get("bootstrapDatagramBytes") end
    assert(type(maximum) == "number" and maximum >= 1
        and maximum <= Limits.bootstrap():get("bootstrapDatagramBytes") and maximum % 1 == 0,
        "invalid_udp_datagram_limit")
    assert(options.socketModule == nil
        or (type(options.socketModule) == "table" and getmetatable(options.socketModule) == nil),
        "invalid_socket_module")
    assert(options.budget == nil or (Class.isInstance(options.budget, Budget)
        and not options.budget._disposed), "invalid_udp_transport_budget")
    local transport = Transport._initialize(self, options.logger)
    transport._socketModule = options.socketModule
    transport._socket = nil
    transport._maximumDatagramBytes = maximum
    transport._budget = options.budget
    transport._budgetReservation = nil
    transport._ioBusy = false
    transport._closeInProgress = false
    return transport
end

--- Reserves an endpoint and socket handle together from an optional borrowed budget.
--- @return boolean reserved Whether the two-handle lifetime lease was admitted.
function UdpTransport:_reserveBudget()
    if self._budget == nil then return true end
    local called, result = pcall(self._budget.reserve, self._budget, { handles = 2 })
    if not called or result == nil or not result.ok then return false end
    self._budgetReservation = result.value
    return true
end

--- Releases the borrowed budget lease without disposing the caller's budget.
--- @return boolean released Whether the reservation owner accepted cleanup.
function UdpTransport:_releaseBudget()
    if self._budgetReservation == nil then return true end
    local called, result = pcall(self._budgetReservation.release, self._budgetReservation)
    if not called or result == nil or not result.ok then return false end
    self._budgetReservation = nil
    return true
end

--- Resolves an injected or optional LuaSocket module without loading it at module import time.
--- @return table? module LuaSocket module, absent when unavailable.
--- @return boolean loaded Whether a module was obtained.
function UdpTransport:_loadSocketModule()
    if self._socketModule then return self._socketModule, true end
    local ok, module = pcall(require, "socket")
    if not ok or type(module) ~= "table" or getmetatable(module) ~= nil then return nil, false end
    self._socketModule = module
    return module, true
end

--- Closes a partially opened socket and preserves the close obligation if cleanup fails.
--- @param reason string Original setup failure code.
--- @return SyncResult result Original failure, with close failure retained for retry.
function UdpTransport:_abortOpen(reason)
    self._closeInProgress = true
    if self._socket ~= nil then
        self._state = "closing"
        local called, closed = UdpTransport._invoke(self._socket, "close")
        if not called or closed == nil or closed == false then
            self._state = "close_failed"
            self._closeInProgress = false
            return Result.failure("socket_cleanup_failed", reason)
        end
        self._socket = nil
    end
    self._localAddress = nil
    if not self:_releaseBudget() then
        self._state = "close_failed"
        self._closeInProgress = false
        return Result.failure("budget_release_failed", reason)
    end
    self._state = "new"
    self._closeInProgress = false
    return Result.failure(reason)
end

--- Creates a nonblocking IPv4 socket and binds it to a numeric local address.
--- @param host string Numeric dotted-quad address or "*" for all local IPv4 interfaces.
--- @param port integer Local port; zero requests an OS-selected ephemeral port.
--- @return SyncResult result Bound address or stable setup failure.
function UdpTransport:bind(host, port)
    if self._disposed or self._state == "closed" then return Result.failure("transport_closed") end
    if self._state ~= "new" then return Result.failure("already_bound") end
    if type(host) ~= "string" or (host ~= "*" and not UdpTransport._isIPv4(host))
        or type(port) ~= "number" or port < 0 or port > 65535 or port % 1 ~= 0 then
        return Result.failure("invalid_bind_address")
    end
    self._state = "opening"
    if not self:_reserveBudget() then
        self._state = "new"
        return Result.failure("budget_capacity")
    end
    local module, loaded = self:_loadSocketModule()
    if not loaded then
        return self:_abortOpen("socket_unavailable")
    end
    local factory = module.udp4
    if type(factory) ~= "function" then factory = module.udp end
    if type(factory) ~= "function" then
        return self:_abortOpen("socket_unavailable")
    end
    local opened, socketObject = pcall(factory)
    if not opened or socketObject == nil then
        return self:_abortOpen("socket_open_failed")
    end
    self._socket = socketObject
    local timeoutCalled, timeoutResult = UdpTransport._invoke(socketObject, "settimeout", 0)
    if not timeoutCalled or timeoutResult == nil or timeoutResult == false then
        return self:_abortOpen("socket_setup_failed")
    end
    local addressCalled, addressResult = UdpTransport._invoke(socketObject, "setsockname", host, port)
    if not addressCalled or addressResult == nil or addressResult == false then
        return self:_abortOpen("socket_bind_failed")
    end
    local localAddressCalled, localHost, localPort = UdpTransport._invoke(socketObject, "getsockname")
    if type(localPort) == "string" and #localPort <= 5 and localPort:match("^%d+$") then
        localPort = tonumber(localPort)
    end
    if not localAddressCalled or not UdpTransport._isIPv4(localHost)
        or type(localPort) ~= "number" or localPort < 1 or localPort > 65535 or localPort % 1 ~= 0 then
        return self:_abortOpen("socket_address_failed")
    end
    self._localAddress = Address:new(localHost, localPort)
    self._state = "bound"
    return Result.success(self._localAddress)
end

--- Submits one bounded UDP datagram to a numeric IPv4 endpoint.
--- @param datagram any Candidate immutable byte string.
--- @param address SyncAddress Numeric IPv4 destination with a nonzero port.
--- @return SyncResult result Sent byte count or stable validation/socket failure.
function UdpTransport:send(datagram, address)
    if self._ioBusy then return Result.failure("reentrant_io") end
    if self._disposed or self._state ~= "bound" then return Result.failure("transport_not_bound") end
    local valid, reason = Transport._validateDatagram(datagram, self._maximumDatagramBytes)
    if not valid then
        self:_count("sendFailures")
        return Result.failure(reason)
    end
    if not Address.isAddress(address) or address.port == 0 or not UdpTransport._isIPv4(address.ip) then
        self:_count("sendFailures")
        return Result.failure("invalid_address")
    end
    self._ioBusy = true
    local called, sent, socketError = UdpTransport._invoke(self._socket, "sendto", datagram, address.ip, address.port)
    self._ioBusy = false
    if not called or sent == nil or sent ~= #datagram then
        self:_count("sendFailures")
        if socketError == "timeout" then return Result.failure("would_block") end
        if socketError == "closed" then return Result.failure("socket_closed") end
        return Result.failure("socket_send_failed")
    end
    self:_count("sentDatagrams")
    return Result.success(sent)
end

--- Receives at most one datagram, asking LuaSocket for one sentinel byte over the limit.
--- @return string? datagram Opaque bytes; nil when the nonblocking socket is empty or fails.
--- @return SyncAddress? address Numeric IPv4 source address when bytes are returned.
--- @return string? reason Stable socket/oversize/address failure; absent on empty or success.
function UdpTransport:receive()
    if self._ioBusy then return nil, nil, "reentrant_io" end
    if self._disposed or self._state ~= "bound" then
        self:_count("receiveFailures")
        return nil, nil, "transport_not_bound"
    end
    self._ioBusy = true
    local called, datagram, host, port = UdpTransport._invoke(
        self._socket, "receivefrom", self._maximumDatagramBytes + 1)
    self._ioBusy = false
    if not called then
        self:_count("receiveFailures")
        return nil, nil, "socket_receive_failed"
    end
    if datagram == nil then
        if host == "timeout" then return nil, nil end
        self:_count("receiveFailures")
        if host == "datagram too large" then
            self:_count("droppedDatagrams")
            return nil, nil, "datagram_too_large"
        end
        if host == "closed" then return nil, nil, "socket_closed" end
        return nil, nil, "socket_receive_failed"
    end
    if type(datagram) ~= "string" then
        self:_count("receiveFailures")
        return nil, nil, "socket_receive_failed"
    end
    if #datagram > self._maximumDatagramBytes then
        self:_count("droppedDatagrams")
        return nil, nil, "datagram_too_large"
    end
    if not UdpTransport._isIPv4(host) or type(port) ~= "number"
        or port < 1 or port > 65535 or port % 1 ~= 0 then
        self:_count("droppedDatagrams")
        return nil, nil, "invalid_peer_address"
    end
    self:_count("receivedDatagrams")
    return datagram, Address:new(host, port)
end

--- Closes the socket, releases its borrowed budget lease and retires its logger.
--- @return SyncResult result Successful idempotent retirement or retryable cleanup failure.
function UdpTransport:close()
    if self._closeInProgress then return Result.failure("reentrant_close") end
    if self._state == "opening" or self._ioBusy then return Result.failure("transport_in_use") end
    self._closeInProgress = true
    if self._socket ~= nil then
        self._state = "closing"
        local called, closed = UdpTransport._invoke(self._socket, "close")
        if not called or closed == nil or closed == false then
            self._state = "close_failed"
            self._closeInProgress = false
            return Result.failure("socket_close_failed")
        end
        self._socket = nil
        self._localAddress = nil
    end
    self._localAddress = nil
    if not self:_releaseBudget() then
        self._state = "close_failed"
        self._closeInProgress = false
        return Result.failure("budget_release_failed")
    end
    self._state = "closed"
    self._socketModule = nil
    local result = self:_retireLogger()
    self._closeInProgress = false
    return result
end

return UdpTransport
