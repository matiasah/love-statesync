--- Exercises address values and bounded in-memory and UDP datagram lifecycles.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local Result = require("statesync.core.Result")
local Address = require("statesync.transport.Address")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local UdpTransport = require("statesync.transport.UdpTransport")

--- @class SpecFakeUdpSocket
--- @field private _state table Shared mutable fake adapter observations.
--- @field private _factoryState table? Next fake socket state selected by its module factory.
--- @diagnostic disable-next-line: assign-type-mismatch
local FakeUdpSocket = Class.define("SpecFakeUdpSocket")
FakeUdpSocket._factoryState = nil

--- @class SpecReentrantLogger:SyncNoopLogger
--- @field private _disposeTarget SyncMemoryNetwork? Network reentered by the next injected cleanup failure.
--- @field private _disposeFailures integer Number of injected logger cleanup failures.
--- @field private _reentrantResult SyncResult? Result of the nested network disposal.
--- @field private _childFailureAt integer Child-derivation call number to fail.
--- @field private _childFailures integer Number of injected child-derivation failures.
--- @field private _childCallCount integer Number of child-derivation calls observed.
--- @diagnostic disable-next-line: assign-type-mismatch
local ReentrantLogger = Class.define("SpecReentrantLogger", NoopLogger)
ReentrantLogger._disposeTarget = nil
ReentrantLogger._disposeFailures = 0
ReentrantLogger._reentrantResult = nil
ReentrantLogger._childFailureAt = 0
ReentrantLogger._childFailures = 0
ReentrantLogger._childCallCount = 0

--- @class SpecFailingReservation
--- @field private _failures integer Number of release calls to reject.
--- @field private _inner SyncReservation? Real reservation released after injected failures.
--- @diagnostic disable-next-line: assign-type-mismatch
local FailingReservation = Class.define("SpecFailingReservation")

--- Derives an independently owned no-op child with the test-only disposal override.
--- @param component string Component scope.
--- @param context table? Additional context.
--- @return SpecReentrantLogger logger Dedicated subclassed child logger.
function ReentrantLogger:child(component, context)
    ReentrantLogger._childCallCount = ReentrantLogger._childCallCount + 1
    if ReentrantLogger._childFailures > 0
        and ReentrantLogger._childCallCount == ReentrantLogger._childFailureAt then
        ReentrantLogger._childFailures = ReentrantLogger._childFailures - 1
        error("injected_logger_child_failure", 2)
    end
    local logger = NoopLogger.child(self, component, context)
    return setmetatable(logger, ReentrantLogger)
end

--- Reenters network disposal once, then raises so the owner must retry cleanup.
--- @return nil
function ReentrantLogger:dispose()
    if ReentrantLogger._disposeFailures > 0 then
        ReentrantLogger._disposeFailures = ReentrantLogger._disposeFailures - 1
        if ReentrantLogger._disposeTarget then
            ReentrantLogger._reentrantResult = ReentrantLogger._disposeTarget:dispose()
        end
        error("injected_logger_cleanup_failure", 2)
    end
    return NoopLogger.dispose(self)
end

--- Constructs a reservation-like test capability that fails a bounded number of releases.
--- @param _self SpecFailingReservation Concrete class receiver.
--- @param failures integer Number of release attempts to reject.
--- @param inner SyncReservation? Reservation to release after injected failures; defaults to none.
--- @return SpecFailingReservation reservation Failure-injecting test capability.
function FailingReservation:new(failures, inner)
    return setmetatable({ _failures = failures, _inner = inner }, self)
end

--- Rejects release while failures remain, then succeeds on later cleanup attempts.
--- @return SyncResult result Injected failure or successful cleanup.
function FailingReservation:release()
    if self._failures > 0 then
        self._failures = self._failures - 1
        return Result.failure("injected_reservation_release_failed")
    end
    if self._inner then return self._inner:release() end
    return Result.success()
end

--- Constructs a fake socket around one test-owned observation record.
--- @param state table Mutable test fixture.
--- @return SpecFakeUdpSocket socket Fake socket object.
function FakeUdpSocket:new(state)
    return setmetatable({ _state = state }, self)
end

--- Provides the LuaSocket module factory entry point used by the adapter.
--- @return SpecFakeUdpSocket socket Newly constructed fake socket.
function FakeUdpSocket.fromModule()
    return FakeUdpSocket:new(assert(FakeUdpSocket._factoryState))
end

--- Records the required zero-timeout nonblocking configuration.
--- @param timeout number Requested timeout.
--- @return integer success LuaSocket-style success result.
function FakeUdpSocket:settimeout(timeout)
    self._state.timeout = timeout
    return 1
end

--- Records a local name bind and resolves the test's ephemeral port deterministically.
--- @param host string Requested local host.
--- @param port integer Requested local port.
--- @return integer success LuaSocket-style success result.
--- @return string? reason Injected bind failure, absent on success.
function FakeUdpSocket:setsockname(host, port)
    if self._state.bindError then return nil, self._state.bindError end
    self._state.boundHost = host == "*" and "127.0.0.1" or host
    self._state.boundPort = port == 0 and 22000 or port
    return 1
end

--- Returns the fake socket's bound numeric IPv4 endpoint.
--- @return string host Bound host.
--- @return integer port Bound port.
function FakeUdpSocket:getsockname()
    return self._state.boundHost, self._state.boundPort
end

--- Captures one submitted opaque datagram or returns an injected stable socket error.
--- @param datagram string Opaque bytes.
--- @param host string Numeric destination.
--- @param port integer Destination port.
--- @return integer? bytes Sent byte count, absent on injected failure.
--- @return string? reason Injected LuaSocket error, absent on success.
function FakeUdpSocket:sendto(datagram, host, port)
    if self._state.transport then
        self._state.reentrantClose = self._state.transport:close()
        self._state.reentrantSend = self._state.transport:send("nested", Address:new(host, port))
    end
    if self._state.sendError then return nil, self._state.sendError end
    self._state.sent[#self._state.sent + 1] = { datagram = datagram, host = host, port = port }
    return #datagram
end

--- Returns one queued test datagram or a LuaSocket timeout indication.
--- @param maximum integer Maximum requested read size.
--- @return string? datagram Next bytes, absent when empty.
--- @return string? host Source host or timeout reason.
--- @return integer? port Source port.
function FakeUdpSocket:receivefrom(maximum)
    self._state.receiveMaximum = maximum
    if self._state.transport then
        local _, _, reason = self._state.transport:receive()
        self._state.reentrantReceiveReason = reason
    end
    local entry = table.remove(self._state.incoming, 1)
    if not entry then return nil, "timeout" end
    return entry.datagram, entry.host, entry.port
end

--- Injects one close failure before succeeding on a later retry.
--- @return integer? success LuaSocket-style close result.
--- @return string? reason Failure reason, absent on success.
function FakeUdpSocket:close()
    if self._state.closeFailures > 0 then
        self._state.closeFailures = self._state.closeFailures - 1
        return nil, "close_failed"
    end
    self._state.closed = true
    return 1
end

--- Creates a new fake adapter state and injects its factory into UdpTransport.
--- @param state table? Optional overrides; defaults to an empty deterministic socket.
--- @param budget SyncBudget? Optional borrowed handle-accounting budget.
--- @return SyncUdpTransport transport Unbound test UDP adapter.
--- @return table state Mutable fake adapter observation record.
local function newUdpTransport(state, budget)
    state = state or {}
    state.sent = state.sent or {}
    state.incoming = state.incoming or {}
    state.closeFailures = state.closeFailures or 0
    FakeUdpSocket._factoryState = state
    local options = { socketModule = { udp4 = FakeUdpSocket.fromModule } }
    if budget then options.budget = budget end
    local transport = UdpTransport:new(options)
    state.transport = transport
    return transport, state
end

--- Retires all UDP resources created by one test, including after assertion failures.
--- @return nil
local function closeUdpOwners(owners)
    for _, owner in ipairs(owners) do
        local result = owner:close()
        assert.is_true(result.ok, result.error)
    end
end

--- Waits for one local UDP socket with a finite integration-test timeout.
--- @param socketModule table Loaded LuaSocket module.
--- @param transport SyncUdpTransport Test endpoint.
--- @return nil
local function waitReadable(socketModule, transport)
    local readable, _, reason = socketModule.select({ transport._socket }, nil, 1)
    assert.is_truthy(readable and readable[1], reason or "udp_loopback_timeout")
end

--- Registers endpoint immutability, memory bounds, UDP behavior and cleanup checks.
--- @return nil
describe("L1 datagram transports", function()
    local udpOwners
    local udpBudgetOwners

    --- Creates an empty UDP cleanup set for the next test.
    --- @return nil
    before_each(function()
        udpOwners = {}
        udpBudgetOwners = {}
    end)

    --- Closes every tracked UDP endpoint and borrowed test budget after each test.
    --- @return nil
    after_each(function()
        closeUdpOwners(udpOwners)
        for _, budget in ipairs(udpBudgetOwners) do
            assert.is_true(budget:dispose().ok)
        end
        ReentrantLogger._disposeTarget = nil
        ReentrantLogger._disposeFailures = 0
        ReentrantLogger._reentrantResult = nil
        ReentrantLogger._childFailureAt = 0
        ReentrantLogger._childFailures = 0
        ReentrantLogger._childCallCount = 0
    end)

    --- Keeps address fields stable and keys unambiguous for IPv4/IPv6-like host text.
    --- @return nil
    it("provides immutable endpoint values", function()
        local ipv4 = Address:new("127.0.0.1", 22122)
        local ipv6 = Address:new("2001:db8::1", 22122)
        assert.equals("127.0.0.1", ipv4.ip)
        assert.equals(22122, ipv4.port)
        assert.equals("127.0.0.1\0" .. "22122", ipv4.key)
        assert.equals("[2001:db8::1]:22122", ipv6:toString())
        assert.is_true(Address.isAddress(ipv4))
        --- Attempts to mutate immutable endpoint state.
        --- @return nil
        local function mutate() ipv4.port = 4 end
        assert.has_error(mutate)
    end)

    --- Preserves opaque bytes and source identity while enforcing network-wide queue bounds.
    --- @return nil
    it("moves datagrams deterministically and applies bounded backpressure", function()
        local network = MemoryNetwork:new({
            maximumEndpoints = 2, maximumQueuedDatagrams = 1,
            maximumQueuedBytes = 4, maximumDatagramBytes = 4,
        })
        local sender = MemoryTransport:new({ network = network })
        local receiver = MemoryTransport:new({ network = network, maximumDatagramBytes = 2 })
        local senderAddress = sender:bind("sender", 0)
        local receiverAddress = receiver:bind("receiver", 23000)
        assert.is_true(senderAddress.ok)
        assert.is_true(receiverAddress.ok)
        assert.equals(49152, senderAddress.value.port)
        assert.equals(23000, receiverAddress.value.port)
        assert.equals("already_bound", sender:bind("sender", 3).error)

        assert.equals("datagram_too_large", sender:send("abc", receiverAddress.value).error)
        assert.equals("invalid_address", sender:send("x", {}).error)
        assert.is_true(sender:send("\0\255", receiverAddress.value).ok)
        assert.equals("queue_full", sender:send("x", receiverAddress.value).error)
        local metrics = network:getMetrics()
        assert.equals(1, metrics.queuedDatagrams)
        assert.equals(2, metrics.queuedBytes)
        local datagram, source = receiver:receive()
        assert.equals("\0\255", datagram)
        assert.equals(senderAddress.value.key, source.key)
        assert.is_nil(select(1, receiver:receive()))
        assert.equals(0, network:getMetrics().queuedDatagrams)

        assert.is_true(sender:send("z", receiverAddress.value).ok)
        assert.is_false(network:dispose().ok)
        assert.is_true(receiver:close().ok)
        assert.equals(0, network:getMetrics().queuedDatagrams)
        assert.equals("unreachable", sender:send("z", receiverAddress.value).error)
        assert.equals(4, network:getMetrics().droppedDatagrams)
        assert.is_true(sender:close().ok)
        assert.is_true(network:dispose().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- Refuses endpoint over-admission, duplicate bindings and operations after retirement.
    --- @return nil
    it("fences endpoint capacity and makes close terminal", function()
        local network = MemoryNetwork:new({ maximumEndpoints = 1 })
        local first = MemoryTransport:new({ network = network })
        local second = MemoryTransport:new({ network = network })
        local address = first:bind("local", 44)
        assert.is_true(address.ok)
        assert.equals("address_in_use", second:bind("local", 44).error)
        assert.equals("endpoint_capacity", second:bind("other", 44).error)
        assert.is_true(first:close().ok)
        assert.equals("transport_closed", first:bind("local", 45).error)
        assert.is_true(second:bind("other", 44).ok)
        assert.is_true(second:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- Charges both queue count and retained bytes and refuses byte overcommitment.
    --- @return nil
    it("enforces aggregate queued-byte limits independently of datagram count", function()
        local network = MemoryNetwork:new({
            maximumEndpoints = 2, maximumQueuedDatagrams = 2,
            maximumQueuedBytes = 3, maximumDatagramBytes = 4,
        })
        local sender = MemoryTransport:new({ network = network })
        local receiver = MemoryTransport:new({ network = network })
        assert.is_true(sender:bind("sender", 10).ok)
        local receiverAddress = receiver:bind("receiver", 11)
        assert.is_true(receiverAddress.ok)
        assert.is_true(sender:send("ab", receiverAddress.value).ok)
        assert.equals("queue_full", sender:send("cd", receiverAddress.value).error)
        assert.equals(1, network:getMetrics().queuedDatagrams)
        assert.equals(2, network:getMetrics().queuedBytes)
        assert.is_true(receiver:close().ok)
        assert.is_true(sender:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- Rejects delivery to an endpoint whose retryable close has fenced its inbox.
    --- @return nil
    it("does not enqueue to a closing endpoint and permits close retry", function()
        local network = MemoryNetwork:new({
            maximumEndpoints = 2, maximumQueuedDatagrams = 2, maximumQueuedBytes = 16,
        })
        local sender = MemoryTransport:new({ network = network })
        local receiver = MemoryTransport:new({ network = network })
        assert.is_true(sender:bind("sender", 20).ok)
        local destination = receiver:bind("receiver", 21)
        assert.is_true(destination.ok)
        local endpointReservation = receiver._endpointReservation
        receiver._endpointReservation = FailingReservation:new(1)

        assert.equals("reservation_release_failed", receiver:close().error)
        assert.equals("closing", receiver._state)
        local metrics = network:getMetrics()
        assert.equals("destination_closing", sender:send("not admitted", destination.value).error)
        assert.equals(metrics.queuedDatagrams, network:getMetrics().queuedDatagrams)
        assert.equals(metrics.queuedBytes, network:getMetrics().queuedBytes)
        assert.equals(1, network:getMetrics().droppedDatagrams)

        receiver._endpointReservation = endpointReservation
        assert.is_true(receiver:close().ok)
        assert.equals("unreachable", sender:send("after close", destination.value).error)
        assert.is_true(sender:close().ok)
        assert.is_true(network:dispose().ok)
    end)

    --- Charges the lifetime handle, endpoint handles, queued item and payload bytes to Budget.
    --- @return nil
    it("reserves shared parent budget and releases it only with endpoint/network cleanup", function()
        local budget = Budget:new({
            limits = Limits:new({ handles = 4, items = 4, bytes = 16 }),
            maximumReservations = 16,
        })
        local network = MemoryNetwork:new({
            budget = budget, maximumEndpoints = 2,
            maximumQueuedDatagrams = 2, maximumQueuedBytes = 16,
        })
        assert.equals(1, budget:getUsage("handles"))
        assert.equals("budget_in_use", budget:dispose().error)
        local sender = MemoryTransport:new({ network = network })
        local receiver = MemoryTransport:new({ network = network })
        assert.is_true(sender:bind("sender", 30).ok)
        local receiverAddress = receiver:bind("receiver", 31)
        assert.is_true(receiverAddress.ok)
        assert.equals(3, budget:getUsage("handles"))

        local fullBytes = budget:reserve({ bytes = 16 })
        assert.is_true(fullBytes.ok)
        assert.equals("queue_full", sender:send("payload", receiverAddress.value).error)
        assert.is_true(fullBytes.value:release().ok)
        assert.is_true(sender:send("payload", receiverAddress.value).ok)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(7, budget:getUsage("bytes"))

        assert.is_true(receiver:close().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
        assert.is_true(sender:close().ok)
        assert.equals(1, budget:getUsage("handles"))
        assert.is_true(network:dispose().ok)
        assert.equals(0, budget:getUsage("handles"))
        assert.is_true(budget:dispose().ok)
    end)

    --- Fences reentrant cleanup and keeps a failed network disposal retryable.
    --- @return nil
    it("retains a failed network cleanup obligation for a later dispose retry", function()
        local parentLogger = NoopLogger:new({ component = "TransportTest" })
        setmetatable(parentLogger, ReentrantLogger)
        local network = MemoryNetwork:new({ logger = parentLogger })
        assert.equals("SpecReentrantLogger", getmetatable(network._budget.logger).__type)
        ReentrantLogger._disposeTarget = network
        ReentrantLogger._disposeFailures = 1
        local first = network:dispose()
        assert.is_false(first.ok)
        assert.equals("budget_disposal_failed", first.error)
        assert.equals("reentrant_dispose", ReentrantLogger._reentrantResult.error)
        assert.equals("network_closing", network:_bind({}, "closed", 41).error)
        assert.is_true(network:dispose().ok)
        assert.is_true(parentLogger:dispose() == nil)
        ReentrantLogger._disposeTarget = nil
        ReentrantLogger._reentrantResult = nil
    end)

    --- Returns a fenced partial network when both construction and rollback cleanup fail.
    --- @return nil
    it("retains root and diagnostic owners after constructor rollback double faults", function()
        local handlesBefore = NoopLogger._liveHandles
        local budgetsBefore = Budget._nodeCount
        local parentLogger = NoopLogger:new({ component = "TransportRollbackTest" })
        setmetatable(parentLogger, ReentrantLogger)
        ReentrantLogger._childFailureAt = 3
        ReentrantLogger._childFailures = 1
        ReentrantLogger._disposeFailures = 1

        local constructed, failure = pcall(MemoryNetwork.new, MemoryNetwork, {
            logger = parentLogger, maximumEndpoints = 1,
            maximumQueuedDatagrams = 1, maximumQueuedBytes = 8,
        })
        assert.is_false(constructed)
        assert.is_true(MemoryNetwork.isConstructionFailure(failure))
        assert.equals("memory_network_budget_failed", failure.reason)
        assert.equals("root_budget_disposal_failed", failure.cleanupError)
        assert.is_true(failure.network._closing)
        assert.is_false(failure.network._disposed)
        assert.is_true(failure.network._ownsRootBudget)
        assert.is_not_nil(failure.network._rootBudget)
        assert.is_nil(failure.network._budget)
        assert.is_nil(failure.network._networkReservation)
        assert.equals(handlesBefore + 3, NoopLogger._liveHandles)
        assert.equals(budgetsBefore + 1, Budget._nodeCount)

        ReentrantLogger._disposeFailures = 0
        ReentrantLogger._childFailures = 0
        assert.is_true(failure.network:dispose().ok)
        assert.is_true(failure.network._disposed)
        assert.is_true(parentLogger:dispose() == nil)
        assert.equals(handlesBefore, NoopLogger._liveHandles)
        assert.equals(budgetsBefore, Budget._nodeCount)
    end)

    --- Preserves the child budget owner when external capacity and cleanup fail together.
    --- @return nil
    it("retains child budget cleanup after constructor admission rollback fails", function()
        local parentLogger = NoopLogger:new({ component = "TransportParentBudgetTest" })
        setmetatable(parentLogger, ReentrantLogger)
        local parentBudget = Budget:new({
            limits = Limits:new({ handles = 2, items = 1, bytes = 8 }),
            maximumReservations = 8, logger = parentLogger,
        })
        local parentHandles = parentBudget:reserve({ handles = 2 })
        assert.is_true(parentHandles.ok)
        ReentrantLogger._disposeFailures = 1

        local constructed, failure = pcall(MemoryNetwork.new, MemoryNetwork, {
            logger = parentLogger, budget = parentBudget, maximumEndpoints = 1,
            maximumQueuedDatagrams = 1, maximumQueuedBytes = 8,
        })
        assert.is_false(constructed)
        assert.is_true(MemoryNetwork.isConstructionFailure(failure))
        assert.equals("memory_network_budget_capacity", failure.reason)
        assert.equals("budget_disposal_failed", failure.cleanupError)
        assert.equals(parentBudget, failure.network._rootBudget)
        assert.is_false(failure.network._ownsRootBudget)
        assert.is_not_nil(failure.network._budget)
        assert.equals(1, parentBudget._childCount)

        ReentrantLogger._disposeFailures = 0
        assert.is_true(failure.network:dispose().ok)
        assert.equals(0, parentBudget._childCount)
        assert.is_true(parentHandles.value:release().ok)
        assert.is_true(parentBudget:dispose().ok)
        assert.is_true(parentLogger:dispose() == nil)
    end)

    --- Uses an injected LuaSocket-compatible adapter to qualify bounded nonblocking UDP calls.
    --- @return nil
    it("uses explicit nonblocking IPv4 sends, sentinel-sized reads, and retryable close", function()
        local transport, state = newUdpTransport({ closeFailures = 1 })
        udpOwners[#udpOwners + 1] = transport
        local bound = transport:bind("*", 0)
        assert.is_true(bound.ok)
        assert.equals(0, state.timeout)
        assert.equals("127.0.0.1", bound.value.ip)
        assert.equals(22000, bound.value.port)
        assert.equals("already_bound", transport:bind("localhost", 4).error)
        local invalidTransport = UdpTransport:new()
        udpOwners[#udpOwners + 1] = invalidTransport
        assert.equals("invalid_bind_address", invalidTransport:bind("localhost", 4).error)
        assert.is_true(invalidTransport:close().ok)
        local destination = Address:new("127.0.0.1", 22122)
        assert.is_true(transport:send("\0\255data", destination).ok)
        assert.equals("\0\255data", state.sent[1].datagram)
        assert.equals(22122, state.sent[1].port)
        assert.equals("transport_in_use", state.reentrantClose.error)
        assert.equals("reentrant_io", state.reentrantSend.error)
        state.sendError = "timeout"
        assert.equals("would_block", transport:send("busy", destination).error)
        state.sendError = nil
        assert.equals("invalid_address", transport:send("x", Address:new("localhost", 3)).error)

        local empty, emptyAddress, emptyReason = transport:receive()
        assert.is_nil(empty)
        assert.is_nil(emptyAddress)
        assert.is_nil(emptyReason)
        state.incoming[1] = { datagram = "ok", host = "127.0.0.1", port = 22123 }
        local received, source = transport:receive()
        assert.equals("ok", received)
        assert.equals("127.0.0.1", source.ip)
        assert.equals("reentrant_io", state.reentrantReceiveReason)
        assert.equals(1201, state.receiveMaximum)
        state.incoming[1] = { datagram = string.rep("x", 1201), host = "127.0.0.1", port = 1 }
        local oversized, _, reason = transport:receive()
        assert.is_nil(oversized)
        assert.equals("datagram_too_large", reason)

        assert.equals("socket_close_failed", transport:close().error)
        assert.is_true(transport:close().ok)
        assert.is_true(state.closed)
        assert.equals("transport_not_bound", transport:send("x", destination).error)
        assert.is_true(transport:close().ok)
    end)

    --- Charges two caller-owned handles through socket cleanup and retries failed release.
    --- @return nil
    it("accounts for UDP endpoint/socket lifetime with a borrowed budget", function()
        local budget = Budget:new({
            limits = Limits:new({ handles = 2 }), maximumReservations = 2,
        })
        udpBudgetOwners[#udpBudgetOwners + 1] = budget
        local transport, state = newUdpTransport({ closeFailures = 1 }, budget)
        udpOwners[#udpOwners + 1] = transport
        assert.equals(0, budget:getUsage("handles"))
        assert.is_true(transport:bind("127.0.0.1", 0).ok)
        assert.equals(2, budget:getUsage("handles"))
        assert.equals(1, budget:getActiveReservations())

        assert.equals("socket_close_failed", transport:close().error)
        assert.equals(2, budget:getUsage("handles"))
        assert.is_nil(state.closed)
        assert.is_true(transport:close().ok)
        assert.is_true(state.closed)
        assert.equals(0, budget:getUsage("handles"))
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Retains the shared reservation if its release fails after the socket has closed.
    --- @return nil
    it("retries UDP budget release after the native socket is already closed", function()
        local budget = Budget:new({
            limits = Limits:new({ handles = 2 }), maximumReservations = 2,
        })
        udpBudgetOwners[#udpBudgetOwners + 1] = budget
        local transport, state = newUdpTransport({}, budget)
        udpOwners[#udpOwners + 1] = transport
        assert.is_true(transport:bind("127.0.0.1", 0).ok)
        local reservation = transport._budgetReservation
        transport._budgetReservation = FailingReservation:new(1, reservation)

        assert.equals("budget_release_failed", transport:close().error)
        assert.is_true(state.closed)
        assert.equals("close_failed", transport._state)
        assert.equals(2, budget:getUsage("handles"))
        assert.is_true(transport:close().ok)
        assert.equals(0, budget:getUsage("handles"))
        assert.is_true(budget:dispose().ok)
    end)

    --- Refuses a socket open without changing caller budget state when two handles do not fit.
    --- @return nil
    it("does not open a UDP socket when its budget cannot admit both handles", function()
        local budget = Budget:new({
            limits = Limits:new({ handles = 1 }), maximumReservations = 1,
        })
        udpBudgetOwners[#udpBudgetOwners + 1] = budget
        local transport, state = newUdpTransport({}, budget)
        udpOwners[#udpOwners + 1] = transport
        assert.equals("budget_capacity", transport:bind("127.0.0.1", 0).error)
        assert.is_nil(state.boundHost)
        assert.equals(0, budget:getUsage("handles"))
        assert.is_true(transport:close().ok)
        assert.is_true(budget:dispose().ok)
    end)

    --- Retains and reports a socket whose rollback close failed during bind.
    --- @return nil
    it("keeps a failed partial-open close retryable", function()
        local budget = Budget:new({
            limits = Limits:new({ handles = 2 }), maximumReservations = 2,
        })
        udpBudgetOwners[#udpBudgetOwners + 1] = budget
        local transport, state = newUdpTransport({
            bindError = "bind_failed", closeFailures = 1,
        }, budget)
        udpOwners[#udpOwners + 1] = transport
        local result = transport:bind("127.0.0.1", 0)
        assert.is_false(result.ok)
        assert.equals("socket_cleanup_failed", result.error)
        assert.equals("socket_bind_failed", result.value)
        assert.equals(2, budget:getUsage("handles"))
        assert.is_true(transport:close().ok)
        assert.is_true(state.closed)
        assert.equals(0, budget:getUsage("handles"))
    end)

    --- Uses an injected loader without socket factories so this result is independent of host packages.
    --- @return nil
    it("reports an unavailable LuaSocket backend through Result", function()
        local transport = UdpTransport:new({ socketModule = {} })
        udpOwners[#udpOwners + 1] = transport
        local result = transport:bind("127.0.0.1", 0)
        assert.is_false(result.ok)
        assert.equals("socket_unavailable", result.error)
        assert.is_true(transport:close().ok)
    end)

    local socketAvailable = pcall(require, "socket")
    if socketAvailable then
        --- Qualifies a real UDP loopback exchange and over-limit receive using installed LuaSocket.
        --- @return nil
        it("exchanges bounded datagrams over real IPv4 loopback", function()
            local socketModule = require("socket")
            local budget = Budget:new({
                limits = Limits:new({ handles = 4 }), maximumReservations = 4,
            })
            udpBudgetOwners[#udpBudgetOwners + 1] = budget
            local server = UdpTransport:new({ maximumDatagramBytes = 8, budget = budget })
            local client = UdpTransport:new({ maximumDatagramBytes = 16, budget = budget })
            udpOwners[#udpOwners + 1] = server
            udpOwners[#udpOwners + 1] = client
            local serverAddress = server:bind("127.0.0.1", 0)
            local clientAddress = client:bind("127.0.0.1", 0)
            assert.is_true(serverAddress.ok, serverAddress.error)
            assert.is_true(clientAddress.ok, clientAddress.error)
            assert.equals(4, budget:getUsage("handles"))

            assert.is_true(client:send("loopback", serverAddress.value).ok)
            waitReadable(socketModule, server)
            local payload, source, receiveReason = server:receive()
            assert.equals("loopback", payload)
            assert.equals(clientAddress.value.key, source.key)
            assert.is_nil(receiveReason)

            assert.is_true(server:send("response", clientAddress.value).ok)
            waitReadable(socketModule, client)
            local response, responseSource = client:receive()
            assert.equals("response", response)
            assert.equals(serverAddress.value.key, responseSource.key)

            assert.is_true(client:send("123456789", serverAddress.value).ok)
            waitReadable(socketModule, server)
            local oversized, _, reason = server:receive()
            assert.is_nil(oversized)
            assert.equals("datagram_too_large", reason)
            assert.is_true(server:close().ok)
            assert.is_true(client:close().ok)
            assert.equals(0, budget:getUsage("handles"))
        end)
    else
        --- Marks real network qualification unavailable without making fake-adapter tests nondeterministic.
        --- @return nil
        it("requires LuaSocket for real IPv4 loopback qualification", function()
            pending("LuaSocket is unavailable in this test environment")
        end)
    end
end)
