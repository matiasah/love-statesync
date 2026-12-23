--- Exercises deterministic, bounded conditioning around generic datagram transports.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local Result = require("statesync.core.Result")
local Address = require("statesync.transport.Address")
local NetworkConditioner = require("statesync.transport.NetworkConditioner")
local Transport = require("statesync.transport.Transport")
local UdpTransport = require("statesync.transport.UdpTransport")

--- @class SpecConditionerClock:SyncClock
--- @field private _time number Current deterministic monotonic time.
--- @field private _failure string? Optional injected source failure.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SpecConditionerClock", Clock)

--- @class SpecConditionerTransport:SyncTransport
--- @field private _incoming table<integer, table<string, any>> Queued fake upstream receives.
--- @field private _sent table<integer, table<string, any>> Captured successful sends.
--- @field private _receiveCalls integer Total upstream receive attempts.
--- @field private _sendFailures integer Remaining injected send failures.
--- @field private _closeFailures integer Remaining injected close failures.
--- @field private _onBind fun(self: SpecConditionerTransport)? Optional reentrant bind hook.
--- @field private _onSend fun(self: SpecConditionerTransport)? Optional reentrant send hook.
--- @field private _afterSend fun(self: SpecConditionerTransport)? Optional post-submission hook.
--- @field private _bindResult any Optional injected malformed bind result.
--- @field private _sendResult any Optional injected malformed send result.
--- @field private _onReceive fun(self: SpecConditionerTransport)? Optional reentrant receive hook.
--- @field private _maximumDatagramBytes integer Maximum accepted fake payload size.
--- @diagnostic disable-next-line: assign-type-mismatch
local FakeTransport = Class.define("SpecConditionerTransport", Transport)

--- @class SpecConditionerFailingReservation
--- @field private _failures integer Number of release calls to reject.
--- @field private _inner SyncReservation Reservation released after injected failures.
--- @field private _onRelease fun()? Optional one-shot reentrant release hook.
--- @diagnostic disable-next-line: assign-type-mismatch
local FailingReservation = Class.define("SpecConditionerFailingReservation")

--- @class SpecConditionerLogger:SyncNoopLogger
--- @field private _childCalls integer Number of child derivations observed.
--- @field private _failChildAt integer Child call number to reject.
--- @field private _disposeFailures integer Number of injected cleanup failures.
--- @diagnostic disable-next-line: assign-type-mismatch
local FailingLogger = Class.define("SpecConditionerLogger", NoopLogger)
FailingLogger._childCalls = 0
FailingLogger._failChildAt = 0
FailingLogger._disposeFailures = 0

--- Constructs a deterministic monotonic source without sampling it.
--- @param _self SpecConditionerClock Concrete class receiver.
--- @param initial number? Initial time in seconds; defaults to zero.
--- @return SpecConditionerClock clock Owned fake source.
function TestClock:new(initial)
    local clock = Clock.new(self, {})
    clock._time = initial or 0
    clock._failure = nil
    return clock
end

--- Returns the configured source value or explicit stable test failure.
--- @return number? seconds Current monotonic time.
--- @return string? reason Injected failure, absent on success.
function TestClock:now()
    if self._failure then return nil, self._failure end
    return self._time
end

--- Advances deterministic time by a finite nonnegative duration.
--- @param seconds number Elapsed seconds.
--- @return nil
function TestClock:advance(seconds)
    self._time = self._time + seconds
end

--- Constructs an unbound fake with bounded datagram behavior.
--- @param _self SpecConditionerTransport Concrete class receiver.
--- @param options table? Optional maximumDatagramBytes.
--- @return SpecConditionerTransport transport Owned deterministic upstream.
function FakeTransport:new(options)
    options = options or {}
    local transport = Transport._initialize(self, options.logger)
    transport._maximumDatagramBytes = options.maximumDatagramBytes or 64
    transport._incoming, transport._sent = {}, {}
    transport._receiveCalls, transport._sendFailures, transport._closeFailures = 0, 0, 0
    return transport
end

--- Binds one deterministic local address and invokes an optional lifecycle probe.
--- @param host string Local host.
--- @param port integer Local port; zero chooses the fixture port.
--- @return SyncResult result Bound address or stable lifecycle failure.
function FakeTransport:bind(host, port)
    if self._state ~= "new" then return Result.failure("already_bound") end
    local address = Address:new(host, port == 0 and 24000 or port)
    self._localAddress = address
    self._state = "bound"
    if self._onBind then self._onBind(self) end
    if self._bindResult then return self._bindResult end
    return Result.success(address)
end

--- Captures one successful opaque datagram or returns an injected failure.
--- @param datagram string Opaque bytes.
--- @param address SyncAddress Destination endpoint.
--- @return SyncResult result Accepted byte count or stable failure.
function FakeTransport:send(datagram, address)
    if self._state ~= "bound" then return Result.failure("transport_not_bound") end
    if self._onSend then self._onSend(self) end
    if self._sendFailures > 0 then
        self._sendFailures = self._sendFailures - 1
        return Result.failure("injected_send_failure")
    end
    self._sent[#self._sent + 1] = { datagram = datagram, address = address }
    if self._afterSend then self._afterSend(self) end
    if self._sendResult then return self._sendResult end
    return Result.success(#datagram)
end

--- Returns at most one queued input and invokes an optional reentrancy probe.
--- @return string? datagram Next opaque payload.
--- @return SyncAddress? address Source endpoint.
--- @return string? reason Stable receive failure, absent when empty.
function FakeTransport:receive()
    self._receiveCalls = self._receiveCalls + 1
    if self._onReceive then self._onReceive(self) end
    local entry = table.remove(self._incoming, 1)
    if not entry then return nil, nil end
    return entry.datagram, entry.address
end

--- Retires the fake upstream, optionally failing before ownership is released.
--- @return SyncResult result Successful or retryable close failure.
function FakeTransport:close()
    if self._closeFailures > 0 then
        self._closeFailures = self._closeFailures - 1
        return Result.failure("injected_close_failure")
    end
    self._state = "closed"
    self._localAddress = nil
    return self:_retireLogger()
end

--- Constructs a reservation-like capability with retryable release failure.
--- @param _self SpecConditionerFailingReservation Concrete class receiver.
--- @param failures integer Number of release attempts to reject.
--- @param inner SyncReservation Real queue reservation.
--- @return SpecConditionerFailingReservation reservation Failure-injecting wrapper.
function FailingReservation:new(failures, inner)
    return setmetatable({ _failures = failures, _inner = inner }, self)
end

--- Rejects bounded release attempts before releasing the real reservation.
--- @return SyncResult result Injected failure or successful release.
function FailingReservation:release()
    if self._onRelease then
        local callback = self._onRelease
        self._onRelease = nil
        callback()
    end
    if self._failures > 0 then
        self._failures = self._failures - 1
        return Result.failure("injected_release_failure")
    end
    return self._inner:release()
end

--- Derives a test logger and optionally fails one selected ownership acquisition.
--- @param component string Component scope.
--- @param context table? Additional context.
--- @return SpecConditionerLogger logger Dedicated injected child.
function FailingLogger:child(component, context)
    FailingLogger._childCalls = FailingLogger._childCalls + 1
    if FailingLogger._failChildAt > 0
        and FailingLogger._childCalls == FailingLogger._failChildAt then
        error("injected_child_failure", 2)
    end
    local logger = NoopLogger.child(self, component, context)
    return setmetatable(logger, FailingLogger)
end

--- Fails bounded disposal attempts before retiring the real no-output logger.
--- @return nil
function FailingLogger:dispose()
    if FailingLogger._disposeFailures > 0 then
        FailingLogger._disposeFailures = FailingLogger._disposeFailures - 1
        error("injected_logger_cleanup_failure", 2)
    end
    return NoopLogger.dispose(self)
end

--- Creates a bounded caller-owned queue budget.
--- @param items integer Maximum charged packet copies.
--- @param bytes integer Maximum charged payload bytes.
--- @return SyncBudget budget Owned test budget.
local function newBudget(items, bytes)
    return Budget:new({
        limits = Limits:new({ items = items, bytes = bytes }),
        maximumReservations = math.max(1, items),
    })
end

--- Creates and tracks one deterministic wrapper and its borrowed owners.
--- @param owners table Cleanup owner lists.
--- @param options table? Conditioner options except transport, clock and budget.
--- @return SyncNetworkConditioner conditioner Conditioned fake transport.
--- @return SpecConditionerTransport upstream Fake underlying transport.
--- @return SpecConditionerClock clock Borrowed deterministic clock.
--- @return SyncBudget budget Borrowed bounded queue budget.
local function newConditioner(owners, options)
    options = options or {}
    local budget = newBudget(options.testItems or 16, options.testBytes or 256)
    local clock = TestClock:new(options.initialTime)
    local upstream = FakeTransport:new()
    local conditionerOptions = {}
    for key, value in next, options do
        if key ~= "testItems" and key ~= "testBytes" and key ~= "initialTime" then
            conditionerOptions[key] = value
        end
    end
    conditionerOptions.transport = upstream
    conditionerOptions.clock = clock
    conditionerOptions.budget = budget
    conditionerOptions.maximumQueuedDatagrams = conditionerOptions.maximumQueuedDatagrams or 16
    conditionerOptions.maximumQueuedBytes = conditionerOptions.maximumQueuedBytes or 256
    conditionerOptions.maximumWorkPerUpdate = conditionerOptions.maximumWorkPerUpdate or 4
    local conditioner = NetworkConditioner:new(conditionerOptions)
    owners.conditioners[#owners.conditioners + 1] = conditioner
    owners.clocks[#owners.clocks + 1] = clock
    owners.budgets[#owners.budgets + 1] = budget
    return conditioner, upstream, clock, budget
end

--- Retires wrappers, borrowed clocks and budgets after each test.
--- @param owners table Cleanup owner lists.
--- @return nil
local function closeOwners(owners)
    for _, conditioner in ipairs(owners.conditioners) do
        local closed = conditioner:close()
        assert.is_true(closed.ok, closed.error)
    end
    for _, clock in ipairs(owners.clocks) do clock:dispose() end
    for _, budget in ipairs(owners.budgets) do
        local disposed = budget:dispose()
        assert.is_true(disposed.ok, disposed.error)
    end
    for _, transport in ipairs(owners.extraTransports) do
        local closed = transport:close()
        assert.is_true(closed.ok, closed.error)
    end
    for _, logger in ipairs(owners.loggers) do logger:dispose() end
end

--- Registers deterministic scheduling, bounded-work and ownership lifecycle checks.
--- @return nil
describe("NetworkConditioner", function()
    local owners

    --- Resets resource tracking before each conditioner case.
    --- @return nil
    before_each(function()
        owners = {
            conditioners = {}, clocks = {}, budgets = {},
            extraTransports = {}, loggers = {},
        }
        FailingLogger._childCalls, FailingLogger._failChildAt = 0, 0
        FailingLogger._disposeFailures = 0
    end)

    --- Retires every owner even when a test exits through an assertion.
    --- @return nil
    after_each(function()
        FailingLogger._childCalls, FailingLogger._failChildAt = 0, 0
        FailingLogger._disposeFailures = 0
        closeOwners(owners)
    end)

    --- Reorders seeded packets while keeping each update within its finite work budget.
    --- @return nil
    it("applies deterministic reorder and bounded update work", function()
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            seed = 1, delayMilliseconds = 100, reorderPerMillion = 500000,
            reorderWindowMilliseconds = 100, maximumWorkPerUpdate = 1,
        })
        assert.is_true(conditioner:bind("local", 0).ok)
        local destination = Address:new("peer", 25000)
        assert.is_true(conditioner:send("first", destination).ok)
        assert.is_true(conditioner:send("second", destination).ok)
        assert.equals(2, budget:getUsage("items"))
        assert.equals(11, budget:getUsage("bytes"))

        local firstBatch = conditioner:update()
        assert.is_true(firstBatch.ok)
        assert.equals(1, firstBatch.value.work)
        assert.is_true(firstBatch.value.workBudgetExhausted)
        assert.equals("second", upstream._sent[1].datagram)
        assert.equals(1, budget:getUsage("items"))

        clock:advance(0.1)
        local pollBatch = conditioner:update()
        assert.is_true(pollBatch.ok)
        assert.is_true(pollBatch.value.workBudgetExhausted)
        assert.equals(1, upstream._receiveCalls)
        local finalBatch = conditioner:update()
        assert.is_true(finalBatch.ok)
        assert.equals("first", upstream._sent[2].datagram)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().outboundReordered)
    end)

    --- Gives identical seeds identical jitter and enforces the configured timing range.
    --- @return nil
    it("replays seeded jitter from the same clock observation", function()
        local first, _, _, firstBudget = newConditioner(owners, {
            seed = 37, initialTime = 10, delayMilliseconds = 40, jitterMilliseconds = 20,
        })
        local second, _, _, secondBudget = newConditioner(owners, {
            seed = 37, initialTime = 10, delayMilliseconds = 40, jitterMilliseconds = 20,
        })
        assert.is_true(first:bind("first", 1).ok)
        assert.is_true(second:bind("second", 2).ok)
        local destination = Address:new("peer", 25000)
        assert.is_true(first:send("same", destination).ok)
        assert.is_true(second:send("same", destination).ok)
        local firstDue = first._outbound[1].dueAt
        local secondDue = second._outbound[1].dueAt
        assert.equals(firstDue, secondDue)
        assert.is_true(firstDue >= 10.02 and firstDue <= 10.06)
        assert.equals(1, firstBudget:getUsage("items"))
        assert.equals(1, secondBudget:getUsage("items"))
    end)

    --- Accounts outbound and inbound loss/duplication with explicit queue ownership.
    --- @return nil
    it("reports seeded loss and retains duplicate copies until delivered", function()
        local lost, _, _, lostBudget = newConditioner(owners, {
            seed = 5, lossPerMillion = 1000000,
        })
        assert.is_true(lost:bind("lost", 1).ok)
        assert.is_true(lost:send("discard", Address:new("peer", 2)).ok)
        assert.equals(1, lost:getMetrics().outboundLost)
        assert.equals(0, lostBudget:getUsage("items"))

        local conditioner, upstream, _, budget = newConditioner(owners, {
            seed = 9, duplicatePerMillion = 1000000, maximumWorkPerUpdate = 2,
        })
        assert.is_true(conditioner:bind("local", 3).ok)
        local destination = Address:new("peer", 4)
        assert.is_true(conditioner:send("out", destination).ok)
        local outgoing = conditioner:update()
        assert.is_true(outgoing.ok)
        assert.equals(1, #upstream._sent)
        assert.equals(2, budget:getUsage("items"))
        assert.is_true(conditioner:update().ok)
        assert.equals(2, #upstream._sent)
        assert.equals(0, budget:getUsage("items"))

        upstream._incoming[1] = { datagram = "in", address = destination }
        local incoming = conditioner:update()
        assert.is_true(incoming.ok)
        assert.equals(2, budget:getUsage("items"))
        local payload, address = conditioner:receive()
        assert.equals("in", payload)
        assert.equals(destination.key, address.key)
        assert.equals(2, budget:getUsage("items"))
        upstream._incoming[1] = nil
        payload, address = conditioner:receive()
        assert.equals("in", payload)
        assert.equals(destination.key, address.key)
        assert.equals(0, budget:getUsage("items"))
        local metrics = conditioner:getMetrics()
        assert.equals(1, metrics.outboundDuplicates)
        assert.equals(1, metrics.inboundDuplicates)
    end)

    --- Drops only packets above each direction's inclusive threshold without queue admission.
    --- @return nil
    it("applies independent size-dependent loss at exact boundaries", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            outboundDropAboveBytes = 3, inboundDropAboveBytes = 2,
            maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 41).ok)
        local peer = Address:new("peer", 42)
        assert.is_true(conditioner:send("1234", peer).ok)
        assert.equals(0, budget:getUsage("items"))
        assert.is_true(conditioner:send("123", peer).ok)
        upstream._incoming[1] = { datagram = "123", address = peer }
        upstream._incoming[2] = { datagram = "12", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals(1, #upstream._sent)
        assert.equals("123", upstream._sent[1].datagram)
        assert.equals("12", conditioner:receive())
        assert.is_nil(select(1, conditioner:receive()))
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
        local metrics = conditioner:getMetrics()
        assert.equals(1, metrics.outboundSizeDrops)
        assert.equals(1, metrics.inboundSizeDrops)
        assert.equals(2, metrics.droppedDatagrams)
        assert.equals(0, metrics.outboundLost)
        assert.equals(0, metrics.inboundLost)
    end)

    --- Keeps size-dropped packets from consuming the seeded probability stream.
    --- @return nil
    it("does not advance random decisions for size-dropped packets", function()
        local filtered, filteredUpstream = newConditioner(owners, {
            outboundDropAboveBytes = 0, inboundDropAboveBytes = 0, seed = 37, jitterMilliseconds = 10,
        })
        local reference, referenceUpstream = newConditioner(owners, {
            outboundDropAboveBytes = 0, inboundDropAboveBytes = 0, seed = 37, jitterMilliseconds = 10,
        })
        assert.is_true(filtered:bind("first", 43).ok)
        assert.is_true(reference:bind("second", 44).ok)
        local peer = Address:new("peer", 45)
        assert.is_true(filtered:send("x", peer).ok)
        assert.is_true(filtered:send("", peer).ok)
        assert.is_true(reference:send("", peer).ok)
        assert.equals(reference._randomState, filtered._randomState)
        assert.equals(reference._outbound[1].dueAt, filtered._outbound[1].dueAt)
        assert.equals(1, filtered:getMetrics().outboundSizeDrops)
        filteredUpstream._incoming[1] = { datagram = "x", address = peer }
        filteredUpstream._incoming[2] = { datagram = "", address = peer }
        referenceUpstream._incoming[1] = { datagram = "", address = peer }
        assert.is_true(filtered:update().ok)
        assert.is_true(reference:update().ok)
        assert.equals(reference._randomState, filtered._randomState)
        assert.equals(reference._inbound[1].dueAt, filtered._inbound[1].dueAt)
        assert.equals(1, filtered:getMetrics().inboundSizeDrops)
    end)

    --- Gives validation and directional partitions precedence over size-loss accounting.
    --- @return nil
    it("does not count invalid or partitioned packets as size loss", function()
        local conditioner, upstream = newConditioner(owners, {
            outboundDropAboveBytes = 0, inboundDropAboveBytes = 0,
        })
        assert.is_true(conditioner:bind("local", 46).ok)
        local peer = Address:new("peer", 47)
        assert.equals("datagram_too_large", conditioner:send(string.rep("x", 65), peer).error)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:setPartition("inbound", true).ok)
        assert.is_true(conditioner:send("x", peer).ok)
        upstream._incoming[1] = { datagram = "x", address = peer }
        assert.is_true(conditioner:update().ok)
        local metrics = conditioner:getMetrics()
        assert.equals(0, metrics.outboundSizeDrops)
        assert.equals(0, metrics.inboundSizeDrops)
        assert.equals(1, metrics.outboundPartitionDrops)
        assert.equals(1, metrics.inboundPartitionDrops)
    end)

    --- Refuses malformed size thresholds before taking ownership of dependencies.
    --- @return nil
    it("validates size-dependent loss thresholds at construction", function()
        local budget = newBudget(16, 256)
        local clock = TestClock:new()
        local upstream = FakeTransport:new()
        for _, invalid in ipairs({ -1, 0.5, 65, "1" }) do
            assert.has_error(function()
                NetworkConditioner:new({
                    transport = upstream, clock = clock, budget = budget,
                    inboundDropAboveBytes = invalid,
                })
            end, "invalid_conditioner_size_threshold")
        end
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
        assert.is_true(upstream:close().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Scripts use independent finite low-bit-first cycles and copy constructor data.
    --- @return nil
    it("replays finite direction-local loss scripts without retaining their options", function()
        local outbound = { mask = 5, length = 3, cycles = 2 }
        local inbound = { mask = 2, length = 2 }
        local conditioner, upstream, _, budget = newConditioner(owners, {
            outboundLossScript = outbound, inboundLossScript = inbound, maximumWorkPerUpdate = 16,
        })
        outbound.mask, inbound.mask = 0, 0
        assert.is_true(conditioner:bind("local", 48).ok)
        local peer = Address:new("peer", 49)
        for index = 1, 7 do
            assert.is_true(conditioner:send(tostring(index), peer).ok)
        end
        for index = 1, 3 do
            upstream._incoming[index] = { datagram = tostring(index), address = peer }
        end
        assert.is_true(conditioner:update().ok)
        assert.same({ "2", "5", "7" }, {
            upstream._sent[1].datagram, upstream._sent[2].datagram, upstream._sent[3].datagram,
        })
        assert.equals("1", conditioner:receive())
        assert.equals("3", conditioner:receive())
        assert.is_nil(conditioner:receive())
        local metrics = conditioner:getMetrics()
        assert.equals(4, metrics.outboundScriptDrops)
        assert.equals(1, metrics.inboundScriptDrops)
        assert.equals(5, metrics.droppedDatagrams)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Earlier filters do not consume script decisions, and scripted drops consume no seeded rolls.
    --- @return nil
    it("orders scripted decisions after partition and size filters and before random conditioning", function()
        local conditioner, upstream = newConditioner(owners, {
            outboundLossScript = { mask = 1, length = 1 },
            outboundDropAboveBytes = 1, seed = 37,
        })
        assert.is_true(conditioner:bind("local", 53).ok)
        local peer = Address:new("peer", 54)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:send("x", peer).ok)
        assert.is_true(conditioner:setPartition("outbound", false).ok)
        assert.is_true(conditioner:send("xx", peer).ok)
        local randomBefore = conditioner._randomState
        assert.is_true(conditioner:send("x", peer).ok)
        assert.equals(randomBefore, conditioner._randomState)
        assert.is_true(conditioner:send("y", peer).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals("y", upstream._sent[1].datagram)
        local metrics = conditioner:getMetrics()
        assert.equals(1, metrics.outboundPartitionDrops)
        assert.equals(1, metrics.outboundSizeDrops)
        assert.equals(1, metrics.outboundScriptDrops)
    end)

    --- An absent outbound script must not accidentally borrow the inbound script.
    --- @return nil
    it("keeps a disabled direction independent and consumes decisions before queue admission", function()
        local independent = newConditioner(owners, { inboundLossScript = { mask = 1, length = 1 } })
        local peer = Address:new("peer", 55)
        assert.is_true(independent:bind("independent", 56).ok)
        assert.is_true(independent:send("out", peer).ok)
        assert.equals(0, independent:getMetrics().outboundScriptDrops)
        local conditioner = newConditioner(owners, {
            outboundLossScript = { mask = 4, length = 3 }, maximumQueuedDatagrams = 1,
        })
        assert.is_true(conditioner:bind("bounded", 57).ok)
        assert.is_true(conditioner:send("first", peer).ok)
        assert.equals("queue_full", conditioner:send("second", peer).error)
        assert.is_true(conditioner:send("third", peer).ok)
        assert.equals(1, conditioner:getMetrics().outboundScriptDrops)
    end)

    --- The high bit in the maximum-width mask remains exact across the full pattern.
    --- @return nil
    it("applies the forty-eighth scripted decision and then exhausts the pattern", function()
        local conditioner, upstream = newConditioner(owners, {
            outboundLossScript = { mask = 2 ^ 47, length = 48 },
        })
        assert.is_true(conditioner:bind("wide", 58).ok)
        local peer = Address:new("peer", 59)
        for index = 1, 49 do
            assert.is_true(conditioner:send(tostring(index), peer).ok)
            assert.is_true(conditioner:update().ok)
        end
        assert.equals(48, #upstream._sent)
        assert.equals("47", upstream._sent[47].datagram)
        assert.equals("49", upstream._sent[48].datagram)
        assert.equals(1, conditioner:getMetrics().outboundScriptDrops)
    end)

    --- Constructor rejects malformed scripts before retaining the caller's owners.
    --- @return nil
    it("validates scripted loss masks, bounds and options", function()
        local budget, clock, upstream = newBudget(16, 256), TestClock:new(), FakeTransport:new()
        local invalid = {
            {}, { mask = -1, length = 1 }, { mask = 2, length = 1 }, { mask = 0.5, length = 1 },
            { mask = 0, length = 0 }, { mask = 0, length = 49 }, { mask = 0, length = 1, cycles = 0 },
            { mask = 0, length = 1, cycles = 1000001 }, { mask = 0, length = 1, extra = true },
            setmetatable({ mask = 0, length = 1 }, {}),
        }
        for _, script in ipairs(invalid) do
            assert.has_error(function()
                NetworkConditioner:new({
                    transport = upstream, clock = clock, budget = budget, outboundLossScript = script,
                })
            end, "invalid_conditioner_loss_script")
        end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(upstream:close().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Direction-local duplication scripts repeat finitely and retain only copied configuration.
    --- @return nil
    it("replays independent finite duplication scripts and accounts for every copy", function()
        local outbound, inbound = { mask = 1, length = 2, cycles = 2 }, { mask = 2, length = 2 }
        local conditioner, upstream, _, budget = newConditioner(owners, {
            outboundDuplicateScript = outbound, inboundDuplicateScript = inbound, maximumWorkPerUpdate = 32,
        })
        outbound.mask, inbound.mask = 0, 0
        assert.is_true(conditioner:bind("local", 60).ok)
        local peer = Address:new("peer", 61)
        for index = 1, 5 do assert.is_true(conditioner:send(tostring(index), peer).ok) end
        assert.equals(7, budget:getUsage("items"))
        for index = 1, 3 do
            upstream._incoming[index] = { datagram = tostring(index), address = peer }
        end
        assert.is_true(conditioner:update().ok)
        assert.same({ "1", "1", "2", "3", "3", "4", "5" }, {
            upstream._sent[1].datagram, upstream._sent[2].datagram, upstream._sent[3].datagram,
            upstream._sent[4].datagram, upstream._sent[5].datagram, upstream._sent[6].datagram,
            upstream._sent[7].datagram,
        })
        assert.equals("1", conditioner:receive())
        assert.equals("2", conditioner:receive())
        assert.equals("2", conditioner:receive())
        assert.equals("3", conditioner:receive())
        local metrics = conditioner:getMetrics()
        assert.equals(2, metrics.outboundScriptDuplicates)
        assert.equals(1, metrics.inboundScriptDuplicates)
        assert.equals(2, metrics.outboundDuplicates)
        assert.equals(1, metrics.inboundDuplicates)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Earlier filters preserve script position; seeded loss and admission refusal consume decisions.
    --- @return nil
    it("orders duplication decisions around filters, seeded loss and bounded admission", function()
        local peer = Address:new("peer", 62)
        local bounded = newConditioner(owners, {
            outboundDuplicateScript = { mask = 1, length = 1 }, maximumQueuedDatagrams = 1,
            outboundLossScript = { mask = 1, length = 1 }, outboundDropAboveBytes = 1,
        })
        assert.is_true(bounded:bind("bounded", 63).ok)
        assert.is_true(bounded:setPartition("outbound", true).ok)
        assert.is_true(bounded:send("a", peer).ok)
        assert.is_true(bounded:setPartition("outbound", false).ok)
        assert.is_true(bounded:send("xx", peer).ok)
        assert.is_true(bounded:send("a", peer).ok)
        assert.equals("queue_full", bounded:send("b", peer).error)
        assert.is_true(bounded:send("c", peer).ok)
        assert.equals(1, bounded:getMetrics().outboundScriptDuplicates)

        local lost, upstream = newConditioner(owners, {
            seed = 1, lossPerMillion = 500000, outboundDuplicateScript = { mask = 1, length = 1 },
        })
        assert.is_true(lost:bind("lost", 64).ok)
        assert.is_true(lost:send("first", peer).ok)
        assert.is_true(lost:send("second", peer).ok)
        assert.is_true(lost:update().ok)
        assert.equals(1, #upstream._sent)
        assert.equals("second", upstream._sent[1].datagram)
        assert.equals(0, lost:getMetrics().outboundScriptDuplicates)
        assert.equals(1, lost:getMetrics().outboundLost)
    end)

    --- Scripted and random duplication combine into at most one extra copy without extra random rolls.
    --- @return nil
    it("composes scripted and seeded duplication without changing the random stream", function()
        local scripted = newConditioner(owners, {
            seed = 37, duplicatePerMillion = 1000000, outboundDuplicateScript = { mask = 1, length = 1 },
        })
        local seeded = newConditioner(owners, { seed = 37, duplicatePerMillion = 1000000 })
        local peer = Address:new("peer", 65)
        assert.is_true(scripted:bind("scripted", 66).ok)
        assert.is_true(seeded:bind("seeded", 67).ok)
        assert.is_true(scripted:send("packet", peer).ok)
        assert.is_true(seeded:send("packet", peer).ok)
        assert.equals(seeded._randomState, scripted._randomState)
        assert.equals(2, scripted:getMetrics().queuedDatagrams)
        assert.equals(1, scripted:getMetrics().outboundDuplicates)
        assert.equals(1, scripted:getMetrics().outboundScriptDuplicates)
    end)

    --- The same strict script shape applies to duplication without affecting owner admission.
    --- @return nil
    it("rejects malformed duplication scripts before retaining owners", function()
        local budget, clock, upstream = newBudget(16, 256), TestClock:new(), FakeTransport:new()
        local invalid = {
            {}, { mask = 2, length = 1 }, { mask = 0, length = 49 },
            { mask = 0, length = 1, cycles = 0 }, { mask = 0, length = 1, extra = true },
            setmetatable({ mask = 0, length = 1 }, {}),
        }
        for _, script in ipairs(invalid) do
            assert.has_error(function()
                NetworkConditioner:new({
                    transport = upstream, clock = clock, budget = budget, inboundDuplicateScript = script,
                })
            end, "invalid_conditioner_duplicate_script")
        end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(upstream:close().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Timed losses use half-open guarded-clock intervals without consuming ordinal decisions.
    --- @return nil
    it("applies independent timed loss windows at packet admission", function()
        local outbound = { { start = 1, finish = 2 } }
        local inbound = { { start = 1, finish = 2 } }
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            outboundLossWindows = outbound, inboundLossWindows = inbound,
            outboundLossScript = { mask = 2, length = 2 },
            inboundLossScript = { mask = 1, length = 1 }, maximumWorkPerUpdate = 8,
        })
        outbound[1].finish, inbound[1].finish = 3, 3
        local peer = Address:new("peer", 69)
        assert.is_true(conditioner:bind("local", 68).ok)
        assert.is_true(conditioner:send("early", peer).ok)
        assert.is_true(conditioner:update().ok)
        clock:advance(1)
        assert.is_true(conditioner:send("window", peer).ok)
        upstream._incoming[1] = { datagram = "window", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals(1, #upstream._sent)
        assert.equals(0, budget:getUsage("items"))
        clock:advance(1)
        assert.is_true(conditioner:send("ordinal", peer).ok)
        assert.is_true(conditioner:send("late", peer).ok)
        upstream._incoming[1] = { datagram = "ordinal", address = peer }
        upstream._incoming[2] = { datagram = "late", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals("late", upstream._sent[2].datagram)
        assert.equals("late", conditioner:receive())
        assert.is_nil(conditioner:receive())
        local metrics = conditioner:getMetrics()
        assert.equals(1, metrics.outboundWindowDrops)
        assert.equals(1, metrics.inboundWindowDrops)
        assert.equals(1, metrics.outboundScriptDrops)
        assert.equals(1, metrics.inboundScriptDrops)
        assert.equals(4, metrics.droppedDatagrams)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- A later loss window does not retroactively revoke a packet already admitted to the queue.
    --- @return nil
    it("does not apply later windows to already queued sends", function()
        local conditioner, upstream, clock = newConditioner(owners, {
            outboundLossWindows = { { start = 1, finish = 2 }, { start = 2, finish = 3 } },
            delayMilliseconds = 1000, maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 68).ok)
        assert.is_true(conditioner:send("queued", Address:new("peer", 69)).ok)
        clock:advance(1)
        assert.is_true(conditioner:update().ok)
        assert.equals("queued", upstream._sent[1].datagram)
        clock:advance(1)
        assert.is_true(conditioner:send("adjacent", Address:new("peer", 69)).ok)
        assert.equals(1, conditioner:getMetrics().outboundWindowDrops)
    end)

    --- The maximum declaration is accepted and its final interval keeps an exclusive end.
    --- @return nil
    it("accepts forty-eight ordered loss windows", function()
        local windows = {}
        for index = 1, 48 do windows[index] = { start = index, finish = index + 0.5 } end
        local conditioner, upstream, clock = newConditioner(owners, {
            outboundLossWindows = windows, maximumWorkPerUpdate = 4,
        })
        assert.is_true(conditioner:bind("local", 68).ok)
        clock:advance(48)
        assert.is_true(conditioner:send("lost", Address:new("peer", 69)).ok)
        clock:advance(0.5)
        assert.is_true(conditioner:send("kept", Address:new("peer", 69)).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals("kept", upstream._sent[1].datagram)
        assert.equals(1, conditioner:getMetrics().outboundWindowDrops)
    end)

    --- Timed delays override ordinal values while still consuming eligible script positions.
    --- @return nil
    it("applies independent timed delays before scripted delays and seeded reordering", function()
        local outbound = { { start = 1, finish = 2, milliseconds = 1000 } }
        local conditioner, upstream, clock = newConditioner(owners, {
            outboundDelayWindows = outbound,
            inboundDelayWindows = { { start = 1, finish = 2, milliseconds = 500 } },
            outboundDelayScript = { values = { 100, 200 } },
            outboundReorderScript = { mask = 1, length = 1 },
            reorderWindowMilliseconds = 250, maximumWorkPerUpdate = 8,
        })
        outbound[1].milliseconds = 0
        local peer = Address:new("peer", 69)
        assert.is_true(conditioner:bind("local", 68).ok)
        clock:advance(1)
        assert.is_true(conditioner:send("timed", peer).ok)
        upstream._incoming[1] = { datagram = "incoming", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.is_nil(conditioner:receive())
        assert.equals(0, #upstream._sent)
        clock:advance(0.5)
        assert.is_true(conditioner:update().ok)
        assert.equals("incoming", conditioner:receive())
        assert.equals(0, #upstream._sent)
        clock:advance(0.25)
        assert.is_true(conditioner:update().ok)
        assert.equals("timed", upstream._sent[1].datagram)
        clock:advance(0.25)
        assert.is_true(conditioner:send("scripted", peer).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals(1, #upstream._sent)
        clock:advance(0.25)
        assert.is_true(conditioner:update().ok)
        assert.equals("scripted", upstream._sent[2].datagram)
        local metrics = conditioner:getMetrics()
        assert.equals(1, metrics.outboundWindowDelays)
        assert.equals(1, metrics.inboundWindowDelays)
        assert.equals(1, metrics.outboundScriptDelays)
        assert.equals(1, metrics.outboundScriptReorders)
    end)

    --- Seeded loss occurs before a timed override can increment its applied counter.
    --- @return nil
    it("does not count timed delays for seeded packet loss", function()
        local conditioner, upstream = newConditioner(owners, {
            outboundDelayWindows = { { start = 0, finish = 1, milliseconds = 0 } },
            lossPerMillion = 1000000,
        })
        assert.is_true(conditioner:bind("local", 68).ok)
        assert.is_true(conditioner:send("lost", Address:new("peer", 69)).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals(0, #upstream._sent)
        assert.equals(1, conditioner:getMetrics().outboundLost)
        assert.equals(0, conditioner:getMetrics().outboundWindowDelays)
    end)

    --- Invalid windows are rejected before acquiring budget or diagnostic ownership.
    --- @return nil
    it("rejects malformed, unordered and overlapping timed loss windows", function()
        local budget, clock, upstream = newBudget(16, 256), TestClock:new(), FakeTransport:new()
        local invalid = {
            {}, { { start = -1, finish = 1 } }, { { start = 1, finish = 1 } },
            { { start = 0 / 0, finish = 1 } }, { { start = 0, finish = math.huge } },
            { { start = 1, finish = 3 }, { start = 2, finish = 4 } },
            { { start = 2, finish = 3 }, { start = 0, finish = 1 } },
            { { start = 0, finish = 1, extra = true } },
            { [1] = { start = 0, finish = 1 }, [3] = { start = 2, finish = 3 } },
            { setmetatable({ start = 0, finish = 1 }, {}) },
        }
        local tooMany = {}
        for index = 1, 49 do tooMany[index] = { start = index, finish = index + 1 } end
        invalid[#invalid + 1] = tooMany
        for _, windows in ipairs(invalid) do
            assert.has_error(function()
                NetworkConditioner:new({
                    transport = upstream, clock = clock, budget = budget, outboundLossWindows = windows,
                })
            end, "invalid_conditioner_loss_windows")
        end
        for _, milliseconds in ipairs({ -1, 0.5, 60001, math.huge, 0 / 0, false }) do
            assert.has_error(function()
                NetworkConditioner:new({
                    transport = upstream, clock = clock, budget = budget,
                    inboundDelayWindows = { { start = 0, finish = 1, milliseconds = milliseconds } },
                })
            end, "invalid_conditioner_delay_windows")
        end
        assert.has_error(function()
            NetworkConditioner:new({
                transport = upstream, clock = clock, budget = budget,
                outboundDelayWindows = { { start = 0, finish = 1 } },
            })
        end, "invalid_conditioner_delay_windows")
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(upstream:close().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- A scripted send rejection leaves the queued copy and its pacing credit intact for retry.
    --- @return nil
    it("injects finite upstream send errors without submitting or losing queued packets", function()
        local script = { mask = 1, length = 1 }
        local conditioner, upstream, _, budget = newConditioner(owners, {
            sendErrorScript = script, outboundBytesPerSecond = 1, outboundBurstBytes = 64,
            maximumWorkPerUpdate = 1,
        })
        script.mask = 0
        assert.is_true(conditioner:bind("local", 68).ok)
        assert.is_true(conditioner:send("x", Address:new("peer", 69)).ok)
        local failure = conditioner:update()
        assert.equals("upstream_send_failed", failure.error)
        assert.equals("scripted_send_error", failure.value)
        assert.equals(0, #upstream._sent)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(64, conditioner._outboundRate.credit)
        assert.is_true(conditioner:update().ok)
        assert.equals("x", upstream._sent[1].datagram)
        assert.equals(63, conditioner._outboundRate.credit)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().scriptedSendErrors)
        assert.equals(1, conditioner:getMetrics().upstreamSendFailures)
    end)

    --- Post-submission uncertainty retains both copies, fences retries and spends pacing credit.
    --- @return nil
    it("injects uncertain successful submissions without replaying duplicate copies", function()
        local script = { mask = 2, length = 2 }
        local conditioner, upstream, _, budget = newConditioner(owners, {
            sendErrorScript = { mask = 1, length = 1 }, sendUncertainScript = script,
            duplicatePerMillion = 1000000, maximumDatagramBytes = 4,
            outboundBytesPerSecond = 1, outboundBurstBytes = 4, maximumWorkPerUpdate = 1,
        })
        script.mask = 0
        assert.is_true(conditioner:bind("local", 68).ok)
        assert.is_true(conditioner:send("data", Address:new("peer", 69)).ok)
        assert.equals("upstream_send_failed", conditioner:update().error)
        upstream._sendFailures = 1
        assert.equals("upstream_send_failed", conditioner:update().error)
        assert.equals(4, conditioner._outboundRate.credit)
        assert.equals("upstream_send_uncertain", conditioner:update().error)
        assert.equals(0, conditioner._outboundRate.credit)
        assert.equals(1, #upstream._sent)
        assert.equals(2, budget:getUsage("items"))
        assert.equals("conditioner_closing", conditioner:update().error)
        assert.equals(1, #upstream._sent)
        assert.equals(1, conditioner:getMetrics().scriptedSendUncertain)
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(2, conditioner:getMetrics().droppedOnClose)
    end)

    --- A selected definite upstream rejection consumes its script decision without fencing.
    --- @return nil
    it("does not turn a rejected submission into an uncertain one", function()
        local conditioner, upstream = newConditioner(owners, {
            sendUncertainScript = { mask = 1, length = 1 }, maximumWorkPerUpdate = 1,
        })
        assert.is_true(conditioner:bind("local", 68).ok)
        assert.is_true(conditioner:send("x", Address:new("peer", 69)).ok)
        upstream._sendFailures = 1
        assert.equals("upstream_send_failed", conditioner:update().error)
        assert.is_true(conditioner:update().ok)
        assert.equals(1, #upstream._sent)
        assert.equals(0, conditioner:getMetrics().scriptedSendUncertain)
    end)

    --- A scripted receive error consumes no upstream datagram and leaves subsequent polls usable.
    --- @return nil
    it("injects finite upstream receive errors before polling", function()
        local conditioner, upstream = newConditioner(owners, {
            receiveErrorScript = { mask = 1, length = 1 }, maximumWorkPerUpdate = 4,
        })
        local peer = Address:new("peer", 70)
        assert.is_true(conditioner:bind("local", 71).ok)
        upstream._incoming[1] = { datagram = "packet", address = peer }
        local failure = conditioner:update()
        assert.equals("upstream_receive_failed", failure.error)
        assert.equals("scripted_receive_error", failure.value)
        assert.equals(0, upstream._receiveCalls)
        assert.equals(1, #upstream._incoming)
        assert.is_true(conditioner:update().ok)
        assert.equals("packet", conditioner:receive())
        assert.equals(1, conditioner:getMetrics().scriptedReceiveErrors)
        assert.equals(1, conditioner:getMetrics().upstreamReceiveFailures)
    end)

    --- Fault masks are validated before the conditioner acquires owned resources.
    --- @return nil
    it("rejects malformed upstream error scripts", function()
        local budget, clock, upstream = newBudget(16, 256), TestClock:new(), FakeTransport:new()
        assert.has_error(function()
            NetworkConditioner:new({
                transport = upstream, clock = clock, budget = budget,
                sendErrorScript = { mask = 2, length = 1 },
            })
        end, "invalid_conditioner_error_script")
        assert.has_error(function()
            NetworkConditioner:new({
                transport = upstream, clock = clock, budget = budget,
                sendUncertainScript = { mask = 2, length = 1 },
            })
        end, "invalid_conditioner_error_script")
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(upstream:close().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Scripts select independent packets for bounded early release in each direction.
    --- @return nil
    it("replays finite direction-local reorder scripts", function()
        local outbound, inbound = { mask = 2, length = 2 }, { mask = 2, length = 2 }
        local conditioner, upstream, clock = newConditioner(owners, {
            outboundReorderScript = outbound, inboundReorderScript = inbound,
            delayMilliseconds = 100, reorderWindowMilliseconds = 100, maximumWorkPerUpdate = 16,
        })
        outbound.mask, inbound.mask = 0, 0
        local peer = Address:new("peer", 72)
        assert.is_true(conditioner:bind("local", 73).ok)
        for index = 1, 3 do
            assert.is_true(conditioner:send(tostring(index), peer).ok)
            upstream._incoming[index] = { datagram = tostring(index), address = peer }
        end
        assert.is_true(conditioner:update().ok)
        assert.equals("2", upstream._sent[1].datagram)
        assert.equals("2", conditioner:receive())
        assert.is_nil(conditioner:receive())
        clock:advance(0.1)
        assert.is_true(conditioner:update().ok)
        assert.equals("1", upstream._sent[2].datagram)
        assert.equals("3", upstream._sent[3].datagram)
        assert.equals("1", conditioner:receive())
        assert.equals("3", conditioner:receive())
        local metrics = conditioner:getMetrics()
        assert.equals(1, metrics.outboundScriptReorders)
        assert.equals(1, metrics.inboundScriptReorders)
        assert.equals(1, metrics.outboundReordered)
        assert.equals(1, metrics.inboundReordered)
    end)

    --- A zero effective window is not counted, and scripted selection consumes no extra random rolls.
    --- @return nil
    it("combines reorder scripts with seeded decisions without inventing an effective reorder", function()
        local scripted = newConditioner(owners, {
            seed = 37, delayMilliseconds = 100, reorderPerMillion = 1000000,
            reorderWindowMilliseconds = 100, outboundReorderScript = { mask = 1, length = 1 },
        })
        local seeded = newConditioner(owners, {
            seed = 37, delayMilliseconds = 100, reorderPerMillion = 1000000, reorderWindowMilliseconds = 100,
        })
        local ineffective = newConditioner(owners, { outboundReorderScript = { mask = 1, length = 1 } })
        local peer = Address:new("peer", 74)
        assert.is_true(scripted:bind("scripted", 75).ok)
        assert.is_true(seeded:bind("seeded", 76).ok)
        assert.is_true(ineffective:bind("ineffective", 77).ok)
        assert.is_true(scripted:send("packet", peer).ok)
        assert.is_true(seeded:send("packet", peer).ok)
        assert.is_true(ineffective:send("packet", peer).ok)
        assert.equals(seeded._randomState, scripted._randomState)
        assert.equals(1, scripted:getMetrics().outboundScriptReorders)
        assert.equals(1, scripted:getMetrics().outboundReordered)
        assert.equals(0, ineffective:getMetrics().outboundScriptReorders)
        assert.equals(0, ineffective:getMetrics().outboundReordered)
    end)

    --- Reorder scripts use the same validated finite mask format.
    --- @return nil
    it("rejects malformed reorder scripts before owner acquisition", function()
        local budget, clock, upstream = newBudget(16, 256), TestClock:new(), FakeTransport:new()
        assert.has_error(function()
            NetworkConditioner:new({
                transport = upstream, clock = clock, budget = budget,
                outboundReorderScript = { mask = 0, length = 0 },
            })
        end, "invalid_conditioner_reorder_script")
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(upstream:close().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Delay sequences are copied, direction-local, finite and applied before early release.
    --- @return nil
    it("replays bounded delay overrides independently in both directions", function()
        local outbound, inbound = { values = { 100, 0 }, cycles = 2 }, { values = { 50, 0 } }
        local conditioner, upstream, clock = newConditioner(owners, {
            outboundDelayScript = outbound, inboundDelayScript = inbound,
            delayMilliseconds = 200, maximumWorkPerUpdate = 32,
        })
        outbound.values[1], inbound.values[1] = 0, 0
        local peer = Address:new("peer", 78)
        assert.is_true(conditioner:bind("local", 79).ok)
        for index = 1, 5 do assert.is_true(conditioner:send(tostring(index), peer).ok) end
        for index = 1, 3 do
            upstream._incoming[index] = { datagram = tostring(index), address = peer }
        end
        assert.is_true(conditioner:update().ok)
        assert.equals("2", upstream._sent[1].datagram)
        assert.equals("4", upstream._sent[2].datagram)
        assert.equals("2", conditioner:receive())
        clock:advance(0.05)
        assert.is_true(conditioner:update().ok)
        assert.equals("1", conditioner:receive())
        clock:advance(0.05)
        assert.is_true(conditioner:update().ok)
        assert.equals("1", upstream._sent[3].datagram)
        assert.equals("3", upstream._sent[4].datagram)
        clock:advance(0.1)
        assert.is_true(conditioner:update().ok)
        assert.equals("5", upstream._sent[5].datagram)
        assert.equals("3", conditioner:receive())
        assert.equals(4, conditioner:getMetrics().outboundScriptDelays)
        assert.equals(2, conditioner:getMetrics().inboundScriptDelays)
    end)

    --- Delay scripts consume eligible decisions before seeded loss and preserve the seeded stream.
    --- @return nil
    it("applies scripted delay before reordering without changing seeded rolls", function()
        local scripted = newConditioner(owners, {
            seed = 37, delayMilliseconds = 200, jitterMilliseconds = 20,
            outboundDelayScript = { values = { 50 } },
            outboundReorderScript = { mask = 1, length = 1 }, reorderWindowMilliseconds = 100,
        })
        local reference = newConditioner(owners, { seed = 37, delayMilliseconds = 200, jitterMilliseconds = 20 })
        local peer = Address:new("peer", 80)
        assert.is_true(scripted:bind("scripted", 81).ok)
        assert.is_true(reference:bind("reference", 82).ok)
        assert.is_true(scripted:send("packet", peer).ok)
        assert.is_true(reference:send("packet", peer).ok)
        assert.equals(reference._randomState, scripted._randomState)
        assert.equals(0, scripted._outbound[1].dueAt)
        assert.equals(1, scripted:getMetrics().outboundScriptDelays)
        assert.equals(1, scripted:getMetrics().outboundScriptReorders)
        local lost, upstream = newConditioner(owners, {
            seed = 1, lossPerMillion = 500000, outboundDelayScript = { values = { 100 } },
        })
        assert.is_true(lost:bind("lost", 83).ok)
        assert.is_true(lost:send("first", peer).ok)
        assert.is_true(lost:send("second", peer).ok)
        assert.is_true(lost:update().ok)
        assert.equals("second", upstream._sent[1].datagram)
        assert.equals(0, lost:getMetrics().outboundScriptDelays)
    end)

    --- Delay declarations reject sparse, malformed or out-of-range values before acquisition.
    --- @return nil
    it("validates delay-script structure, lengths and finite values", function()
        local budget, clock, upstream = newBudget(16, 256), TestClock:new(), FakeTransport:new()
        local invalid = {
            {}, { values = {} }, { values = { -1 } }, { values = { 60001 } },
            { values = { 0.5 } }, { values = { [1] = 0, [3] = 1 } },
            { values = { 0 }, cycles = 0 }, { values = { 0 }, extra = true },
            { values = setmetatable({ 0 }, {}) },
        }
        for _, script in ipairs(invalid) do
            assert.has_error(function()
                NetworkConditioner:new({
                    transport = upstream, clock = clock, budget = budget, inboundDelayScript = script,
                })
            end, "invalid_conditioner_delay_script")
        end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(upstream:close().ok)
        clock:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- A rejected queued admission still consumes its already-selected delay decision.
    --- @return nil
    it("advances delay scripts across queue refusal without retaining the rejected packet", function()
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            outboundDelayScript = { values = { 5, 10 } }, maximumQueuedDatagrams = 1,
        })
        local peer = Address:new("peer", 84)
        assert.is_true(conditioner:bind("local", 85).ok)
        assert.is_true(conditioner:send("first", peer).ok)
        assert.equals("queue_full", conditioner:send("second", peer).error)
        assert.equals(1, budget:getUsage("items"))
        clock:advance(0.005)
        assert.is_true(conditioner:update().ok)
        assert.is_true(conditioner:send("third", peer).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals("first", upstream._sent[1].datagram)
        assert.equals("third", upstream._sent[2].datagram)
        assert.equals(2, conditioner:getMetrics().outboundScriptDelays)
    end)

    --- Enforces independent all-peer directional controls without retaining partitioned input.
    --- @return nil
    it("applies independent partitions immediately and restores unpartitioned traffic", function()
        local conditioner, upstream, _, budget = newConditioner(owners)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:bind("local", 51).ok)
        local peer = Address:new("peer", 52)
        assert.is_true(conditioner:send("lost", peer).ok)
        assert.equals(0, budget:getUsage("items"))
        upstream._incoming[1] = { datagram = "incoming", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals("incoming", conditioner:receive())
        assert.equals(0, #upstream._sent)
        assert.is_true(conditioner:getMetrics().outboundPartition)

        assert.is_true(conditioner:setPartition("inbound", true).ok)
        assert.is_true(conditioner:setPartition("outbound", false).ok)
        assert.is_true(conditioner:send("outgoing", peer).ok)
        upstream._incoming[1] = { datagram = "lost", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals("outgoing", upstream._sent[1].datagram)
        assert.is_nil(select(1, conditioner:receive()))
        assert.equals(0, budget:getUsage("items"))
        local metrics = conditioner:getMetrics()
        assert.equals(1, metrics.outboundPartitionDrops)
        assert.equals(1, metrics.inboundPartitionDrops)
        assert.is_false(metrics.outboundPartition)
        assert.is_true(metrics.inboundPartition)

        assert.is_true(conditioner:setPartition("inbound", false).ok)
        assert.is_true(conditioner:getMetrics().inboundPartitionDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_false(conditioner:getMetrics().inboundPartitionDraining)
        upstream._incoming[1] = { datagram = "resumed", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals("resumed", conditioner:receive())
    end)

    --- Invalidates delayed duplicate queues even when a partition is healed before pumping.
    --- @return nil
    it("never revives queued packets after a partition is healed", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            delayMilliseconds = 1000, duplicatePerMillion = 1000000,
            maximumWorkPerUpdate = 1,
        })
        assert.is_true(conditioner:bind("local", 53).ok)
        local peer = Address:new("peer", 54)
        assert.is_true(conditioner:send("out", peer).ok)
        upstream._incoming[1] = { datagram = "in", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals(4, budget:getUsage("items"))
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:setPartition("inbound", true).ok)
        assert.is_true(conditioner:setPartition("outbound", false).ok)
        assert.is_true(conditioner:setPartition("inbound", false).ok)
        assert.equals(4, budget:getUsage("items"))
        local first = conditioner:update()
        assert.is_true(first.ok)
        assert.equals(1, first.value.work)
        assert.equals(2, budget:getUsage("items"))
        local second = conditioner:update()
        assert.is_true(second.ok)
        assert.equals(1, second.value.work)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, #upstream._sent)
        assert.is_nil(select(1, conditioner:receive()))
        local metrics = conditioner:getMetrics()
        assert.equals(2, metrics.outboundPartitionDrops)
        assert.equals(2, metrics.inboundPartitionDrops)
    end)

    --- Preserves heap ordering while eventually retiring invalidated later-deadline entries.
    --- @return nil
    it("reclaims stale entries after a newer earlier-deadline head", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            seed = 1, delayMilliseconds = 100, reorderPerMillion = 500000,
            reorderWindowMilliseconds = 100, maximumWorkPerUpdate = 1,
        })
        assert.is_true(conditioner:bind("local", 71).ok)
        local peer = Address:new("peer", 72)
        assert.is_true(conditioner:send("old", peer).ok)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:setPartition("outbound", false).ok)
        assert.is_true(conditioner:send("new", peer).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals("new", upstream._sent[1].datagram)
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:update().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().outboundPartitionDrops)
    end)

    --- Bypasses probabilistic conditioning and byte credit for deliberate partition drops.
    --- @return nil
    it("does not consume random rolls or bandwidth credit for partition drops", function()
        local conditioner, upstream = newConditioner(owners, {
            maximumDatagramBytes = 4, outboundBytesPerSecond = 4, outboundBurstBytes = 4,
            inboundBytesPerSecond = 4, inboundBurstBytes = 4,
            duplicatePerMillion = 1000000, maximumWorkPerUpdate = 4,
        })
        assert.is_true(conditioner:bind("local", 73).ok)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:setPartition("inbound", true).ok)
        local randomBefore = conditioner._randomState
        assert.is_true(conditioner:send("data", Address:new("peer", 74)).ok)
        upstream._incoming[1] = { datagram = "data", address = Address:new("peer", 74) }
        assert.is_true(conditioner:update().ok)
        assert.equals(randomBefore, conditioner._randomState)
        assert.equals(4, conditioner._outboundRate.credit)
        assert.equals(4, conditioner._inboundRate.credit)
        assert.equals(1, conditioner:getMetrics().outboundPartitionDrops)
        assert.equals(1, conditioner:getMetrics().inboundPartitionDrops)
    end)

    --- Reports one stale inbound drop and retains charges on a failed reservation release.
    --- @return nil
    it("retries stale inbound cleanup without delivering or losing ownership", function()
        local conditioner, upstream, _, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 55).ok)
        upstream._incoming[1] = { datagram = "queued", address = Address:new("peer", 56) }
        assert.is_true(conditioner:update().ok)
        local entry = conditioner._inbound[1]
        entry.reservation = FailingReservation:new(1, entry.reservation)
        assert.is_true(conditioner:setPartition("inbound", true).ok)
        assert.is_true(conditioner:setPartition("inbound", false).ok)
        local _, _, reason = conditioner:receive()
        assert.equals("reservation_release_failed", reason)
        assert.equals(1, budget:getUsage("items"))
        _, _, reason = conditioner:receive()
        assert.equals("partition_dropped", reason)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().inboundPartitionDrops)
    end)

    --- Retries invalidated outbound entries without calling the wrapped sender.
    --- @return nil
    it("retries outbound partition cleanup inside the finite update budget", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            maximumWorkPerUpdate = 1,
        })
        assert.is_true(conditioner:bind("local", 69).ok)
        assert.is_true(conditioner:send("queued", Address:new("peer", 70)).ok)
        local entry = conditioner._outbound[1]
        entry.reservation = FailingReservation:new(1, entry.reservation)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:setPartition("outbound", false).ok)
        assert.equals("reservation_release_failed", conditioner:update().error)
        assert.equals(1, budget:getUsage("items"))
        local retry = conditioner:update()
        assert.is_true(retry.ok)
        assert.equals(1, retry.value.work)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, #upstream._sent)
        assert.equals(1, conditioner:getMetrics().outboundPartitionDrops)
    end)

    --- Honors partition toggles reentered by an upstream provider during an in-flight call.
    --- @return nil
    it("invalidates remaining copies and received packets across reentrant transitions", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            duplicatePerMillion = 1000000, maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 57).ok)
        local peer = Address:new("peer", 58)
        assert.is_true(conditioner:send("out", peer).ok)
        upstream._afterSend = function()
            upstream._afterSend = nil
            assert.is_true(conditioner:setPartition("outbound", true).ok)
            assert.is_true(conditioner:setPartition("outbound", false).ok)
        end
        upstream._incoming[1] = { datagram = "in", address = peer }
        upstream._onReceive = function()
            upstream._onReceive = nil
            assert.is_true(conditioner:setPartition("inbound", true).ok)
            assert.is_true(conditioner:setPartition("inbound", false).ok)
        end
        assert.is_true(conditioner:update().ok)
        assert.equals(1, #upstream._sent)
        assert.is_nil(select(1, conditioner:receive()))
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().outboundPartitionDrops)
        assert.equals(1, conditioner:getMetrics().inboundPartitionDrops)
    end)

    --- Keeps an in-flight inbound poll partitioned even if the provider heals it mid-call.
    --- @return nil
    it("drops a poll that began while inbound was partitioned", function()
        local conditioner, upstream = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 59).ok)
        assert.is_true(conditioner:setPartition("inbound", true).ok)
        upstream._incoming[1] = { datagram = "old", address = Address:new("peer", 60) }
        upstream._onReceive = function()
            upstream._onReceive = nil
            assert.is_true(conditioner:setPartition("inbound", false).ok)
        end
        assert.is_true(conditioner:update().ok)
        assert.is_nil(select(1, conditioner:receive()))
        assert.equals(1, conditioner:getMetrics().inboundPartitionDrops)
    end)

    --- Drains upstream backlog after healing without assuming packet arrival timestamps.
    --- @return nil
    it("bounds inbound healing until a post-partition empty poll", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            maximumWorkPerUpdate = 1,
        })
        assert.is_true(conditioner:bind("local", 65).ok)
        local peer = Address:new("peer", 66)
        assert.is_true(conditioner:setPartition("inbound", true).ok)
        upstream._incoming[1] = { datagram = "during", address = peer }
        assert.is_true(conditioner:setPartition("inbound", false).ok)
        upstream._incoming[2] = { datagram = "after", address = peer }
        assert.is_true(conditioner:getMetrics().inboundPartitionDraining)
        local first = conditioner:update()
        assert.equals(1, first.value.work)
        assert.is_true(conditioner:getMetrics().inboundPartitionDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_true(conditioner:getMetrics().inboundPartitionDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_false(conditioner:getMetrics().inboundPartitionDraining)
        assert.equals(2, conditioner:getMetrics().inboundPartitionDrops)
        assert.equals(0, budget:getUsage("items"))
        upstream._incoming[1] = { datagram = "new", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals("new", conditioner:receive())
    end)

    --- Requires an empty poll begun after the most recent partition transition.
    --- @return nil
    it("does not clear healing on an empty poll spanning another partition", function()
        local conditioner, upstream = newConditioner(owners, { maximumWorkPerUpdate = 1 })
        assert.is_true(conditioner:bind("local", 67).ok)
        assert.is_true(conditioner:setPartition("inbound", true).ok)
        assert.is_true(conditioner:setPartition("inbound", false).ok)
        upstream._onReceive = function()
            upstream._onReceive = nil
            assert.is_true(conditioner:setPartition("inbound", true).ok)
            assert.is_true(conditioner:setPartition("inbound", false).ok)
        end
        assert.is_true(conditioner:update().ok)
        assert.is_true(conditioner:getMetrics().inboundPartitionDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_false(conditioner:getMetrics().inboundPartitionDraining)
    end)

    --- Preserves generation fencing across reentrant budget admission and release callbacks.
    --- @return nil
    it("fences queued admissions and final receives across budget callbacks", function()
        local conditioner, upstream, _, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 61).ok)
        local peer = Address:new("peer", 62)
        budget._request = function(self, request)
            assert.is_true(conditioner:setPartition("outbound", true).ok)
            assert.is_true(conditioner:setPartition("outbound", false).ok)
            return Budget._request(self, request)
        end
        assert.is_true(conditioner:send("old", peer).ok)
        budget._request = nil
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:update().ok)
        assert.equals(0, #upstream._sent)
        assert.equals(0, budget:getUsage("items"))

        upstream._incoming[1] = { datagram = "in", address = peer }
        assert.is_true(conditioner:update().ok)
        local entry = conditioner._inbound[1]
        local reservation = FailingReservation:new(0, entry.reservation)
        reservation._onRelease = function()
            assert.is_true(conditioner:setPartition("inbound", true).ok)
            assert.is_true(conditioner:setPartition("inbound", false).ok)
        end
        entry.reservation = reservation
        local _, _, reason = conditioner:receive()
        assert.equals("partition_dropped", reason)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().inboundPartitionDrops)
    end)

    --- Bounds transitions and retains cleanup rights through clock and close failures.
    --- @return nil
    it("validates partition controls and retains cleanup after clock and close faults", function()
        local conditioner, _, clock, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 63).ok)
        assert.equals("invalid_partition", conditioner:setPartition("peer", true).error)
        assert.equals("invalid_partition", conditioner:setPartition("inbound", 1).error)
        conditioner._outboundPartitionEpoch = NetworkConditioner._maximumSequence
        assert.equals("partition_epoch_exhausted", conditioner:setPartition("outbound", true).error)
        assert.is_false(conditioner:getMetrics().outboundPartition)
        conditioner._outboundPartitionEpoch = 0
        assert.is_true(conditioner:send("queued", Address:new("peer", 64)).ok)
        assert.is_true(conditioner:interrupt().ok)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.equals(1, conditioner._outboundPartitionEpoch)
        assert.is_true(conditioner:resume().ok)
        clock._failure = "injected_clock_fault"
        assert.equals("clock_failed", conditioner:update().error)
        assert.is_true(conditioner:setPartition("outbound", false).ok)
        assert.is_true(conditioner:setPartition("inbound", true).ok)
        assert.is_true(conditioner:setPartition("inbound", false).ok)
        assert.equals("clock_failed", conditioner:update().error)
        assert.is_true(conditioner:getMetrics().inboundPartitionDraining)
        assert.equals("clock_failed", conditioner:send("x", Address:new("peer", 64)).error)
        local entry = conditioner._outbound[1]
        entry.reservation = FailingReservation:new(1, entry.reservation)
        assert.equals("queue_cleanup_failed", conditioner:close().error)
        assert.equals("conditioner_closing", conditioner:setPartition("outbound", true).error)
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:close().ok)
        assert.equals("transport_closed", conditioner:setPartition("outbound", true).error)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Charges bounded peer identities and retains inactive policies until wrapper close.
    --- @return nil
    it("bounds and accounts peer policies independently of packet queues", function()
        local conditioner, _, _, budget = newConditioner(owners, {
            maximumPeerPolicies = 1, testItems = 4, testBytes = 32,
        })
        local first, second = Address:new("first", 1), Address:new("second", 2)
        assert.is_false(conditioner:getPeerPartition(first).value.registered)
        assert.is_true(conditioner:setPeerPartition(first, "outbound", false).ok)
        assert.equals(0, budget:getUsage("items"))
        assert.is_true(conditioner:setPeerPartition(first, "outbound", true).ok)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(#first.key, budget:getUsage("bytes"))
        assert.is_true(conditioner:setPeerPartition(first, "inbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(first, "outbound", false).ok)
        assert.is_true(conditioner:setPeerPartition(first, "inbound", false).ok)
        assert.equals("peer_policy_capacity", conditioner:setPeerPartition(second, "inbound", true).error)
        assert.equals(1, conditioner:getMetrics().peerPolicies)
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
    end)

    --- Respects shared caller-budget contention and rejects malformed peer policies.
    --- @return nil
    it("rejects peer admission without enough shared capacity", function()
        local conditioner, _, _, budget = newConditioner(owners, {
            maximumPeerPolicies = 2, testItems = 1, testBytes = 16,
        })
        local peer = Address:new("peer", 1)
        assert.equals("invalid_partition", conditioner:setPeerPartition({}, "outbound", true).error)
        assert.equals("invalid_partition",
            conditioner:setPeerPartition(Address:new("peer", 0), "outbound", true).error)
        assert.equals("invalid_partition", conditioner:setPeerPartition(peer, "sideways", true).error)
        local forged = setmetatable({}, {
            __metatable = Address,
            --- Rejects inspection of an untrusted forged endpoint.
            --- @return nil
            __index = function() error("invalid_address") end,
        })
        assert.equals("invalid_partition", conditioner:setPeerPartition(forged, "outbound", true).error)
        assert.equals("invalid_partition", conditioner:getPeerPartition(forged).error)
        assert.is_false(conditioner._policyAdmitting)
        local held = budget:reserve({ items = 1 })
        assert.is_true(held.ok)
        assert.equals("peer_policy_capacity", conditioner:setPeerPartition(peer, "inbound", true).error)
        assert.is_false(conditioner:getPeerPartition(peer).value.registered)
        assert.is_true(held.value:release().ok)
        assert.is_true(conditioner:setPeerPartition(peer, "inbound", true).ok)
        assert.equals(1, budget:getUsage("items"))

        local disabled = newConditioner(owners, { maximumPeerPolicies = 0 })
        assert.equals("peer_policy_capacity", disabled:setPeerPartition(peer, "inbound", true).error)
        local tiny, _, _, tinyBudget = newConditioner(owners, { testBytes = 1 })
        assert.equals("peer_policy_capacity", tiny:setPeerPartition(peer, "inbound", true).error)
        assert.equals(0, tinyBudget:getUsage("items"))
        assert.equals(0, tinyBudget:getUsage("bytes"))
    end)

    --- Partitions only the selected peer, with an inbound empty-poll healing barrier.
    --- @return nil
    it("isolates selected peers and drains only the healed peer until an empty poll", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            maximumWorkPerUpdate = 1,
        })
        assert.is_true(conditioner:bind("local", 75).ok)
        local blocked, healthy = Address:new("blocked", 76), Address:new("healthy", 77)
        local same = Address:new("blocked", 76)
        assert.is_true(conditioner:setPeerPartition(blocked, "outbound", true).ok)
        assert.is_true(conditioner:send("lost", same).ok)
        assert.is_true(conditioner:send("good", healthy).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals("good", upstream._sent[1].datagram)
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:setPeerPartition(blocked, "inbound", true).ok)
        upstream._incoming[1] = { datagram = "lost", address = same }
        upstream._incoming[2] = { datagram = "good", address = healthy }
        assert.is_true(conditioner:update().ok)
        assert.is_true(conditioner:update().ok)
        assert.equals("good", conditioner:receive())
        assert.is_true(conditioner:setPeerPartition(blocked, "inbound", false).ok)
        assert.is_true(conditioner:getPeerPartition(same).value.inboundDraining)
        upstream._incoming[1] = { datagram = "healthy", address = healthy }
        upstream._incoming[2] = { datagram = "discard", address = same }
        assert.is_true(conditioner:update().ok)
        assert.equals("healthy", conditioner:receive())
        assert.is_true(conditioner:getPeerPartition(same).value.inboundDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_true(conditioner:getPeerPartition(same).value.inboundDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_false(conditioner:getPeerPartition(same).value.inboundDraining)
        upstream._incoming[1] = { datagram = "resumed", address = same }
        assert.is_true(conditioner:update().ok)
        assert.equals("resumed", conditioner:receive())
        assert.equals(1, budget:getUsage("items"))
    end)

    --- Invalidates only matching queued duplicates, including after both directions heal.
    --- @return nil
    it("invalidates matching queued peer epochs without dropping other peers", function()
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            delayMilliseconds = 1000, duplicatePerMillion = 1000000, maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 78).ok)
        local first, second = Address:new("first", 79), Address:new("second", 80)
        assert.is_true(conditioner:send("a", first).ok)
        assert.is_true(conditioner:send("b", second).ok)
        upstream._incoming[1] = { datagram = "a", address = first }
        upstream._incoming[2] = { datagram = "b", address = second }
        assert.is_true(conditioner:update().ok)
        assert.equals(8, budget:getUsage("items"))
        assert.is_true(conditioner:setPeerPartition(first, "outbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(first, "inbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(first, "outbound", false).ok)
        assert.is_true(conditioner:setPeerPartition(first, "inbound", false).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals(5, budget:getUsage("items"))
        assert.equals(2, conditioner:getMetrics().outboundPartitionDrops)
        assert.equals(2, conditioner:getMetrics().inboundPartitionDrops)
        clock:advance(1)
        assert.is_true(conditioner:update().ok)
        assert.equals(2, #upstream._sent)
        assert.equals("b", upstream._sent[1].datagram)
        assert.equals("b", conditioner:receive())
        assert.equals("b", conditioner:receive())
        assert.equals(1, budget:getUsage("items"))
    end)

    --- Keeps peer policies and global directional partitions independently effective.
    --- @return nil
    it("composes all-peer and peer partitions without reviving either policy", function()
        local conditioner, upstream = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 81).ok)
        local peer, healthy = Address:new("peer", 82), Address:new("healthy", 83)
        assert.is_true(conditioner:setPeerPartition(peer, "outbound", true).ok)
        assert.is_true(conditioner:setPartition("outbound", true).ok)
        assert.is_true(conditioner:setPartition("outbound", false).ok)
        assert.is_true(conditioner:send("drop", peer).ok)
        assert.is_true(conditioner:send("pass", healthy).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals(1, #upstream._sent)
        assert.equals("pass", upstream._sent[1].datagram)

        assert.is_true(conditioner:setPartition("inbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(peer, "inbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(peer, "inbound", false).ok)
        assert.is_true(conditioner:setPartition("inbound", false).ok)
        upstream._incoming[1] = { datagram = "drain", address = healthy }
        assert.is_true(conditioner:update().ok)
        assert.is_nil(select(1, conditioner:receive()))
        assert.is_false(conditioner:getMetrics().inboundPartitionDraining)
        assert.is_false(conditioner:getPeerPartition(peer).value.inboundDraining)
        upstream._incoming[1] = { datagram = "pass", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals("pass", conditioner:receive())
    end)

    --- Fences nested admissions and closure while a policy reservation is being created.
    --- @return nil
    it("fences reentrant peer-policy admission without losing the staged owner", function()
        local conditioner, _, _, budget = newConditioner(owners)
        local peer, nested = Address:new("peer", 84), Address:new("nested", 85)
        local nestedResult, closeResult, updateResult
        budget._request = function(self, request)
            budget._request = nil
            nestedResult = conditioner:setPeerPartition(nested, "outbound", true)
            closeResult = conditioner:close()
            updateResult = conditioner:update()
            return Budget._request(self, request)
        end
        assert.is_true(conditioner:setPeerPartition(peer, "outbound", true).ok)
        assert.equals("peer_partition_in_use", nestedResult.error)
        assert.equals("conditioner_in_use", closeResult.error)
        assert.equals("conditioner_in_use", updateResult.error)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().peerPolicies)
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Captures peer epochs across packet-admission callbacks before a policy exists.
    --- @return nil
    it("invalidates packet admissions spanning reentrant peer-policy transitions", function()
        local conditioner, upstream, _, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 86).ok)
        local peer = Address:new("peer", 87)
        budget._request = function(self, request)
            budget._request = nil
            assert.is_true(conditioner:setPeerPartition(peer, "outbound", true).ok)
            assert.is_true(conditioner:setPeerPartition(peer, "outbound", false).ok)
            return Budget._request(self, request)
        end
        assert.is_true(conditioner:send("stale", peer).ok)
        assert.equals(2, budget:getUsage("items"))
        assert.is_true(conditioner:update().ok)
        assert.equals(0, #upstream._sent)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().outboundPartitionDrops)
    end)

    --- Fences inbound queue admission when a peer transition occurs during its budget request.
    --- @return nil
    it("invalidates inbound admissions spanning a peer-policy transition", function()
        local conditioner, upstream, _, budget = newConditioner(owners, { maximumWorkPerUpdate = 1 })
        assert.is_true(conditioner:bind("local", 108).ok)
        local peer = Address:new("peer", 109)
        upstream._incoming[1] = { datagram = "stale", address = peer }
        budget._request = function(self, request)
            budget._request = nil
            assert.is_true(conditioner:setPeerPartition(peer, "inbound", true).ok)
            assert.is_true(conditioner:setPeerPartition(peer, "inbound", false).ok)
            return Budget._request(self, request)
        end
        assert.is_true(conditioner:update().ok)
        assert.equals(2, budget:getUsage("items"))
        local _, _, reason = conditioner:receive()
        assert.equals("partition_dropped", reason)
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:getPeerPartition(peer).value.inboundDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_false(conditioner:getPeerPartition(peer).value.inboundDraining)
    end)

    --- Captures immutable peer values even if a forged endpoint later changes its fields.
    --- @return nil
    it("does not let mutable forged addresses evade queued peer invalidation", function()
        local conditioner, upstream, _, budget = newConditioner(owners, { delayMilliseconds = 1000 })
        assert.is_true(conditioner:bind("local", 105).ok)
        local first, second = Address:new("first", 106), Address:new("second", 107)
        local current = first
        local forged = setmetatable({}, {
            __metatable = Address,
            --- Returns the fixture's currently selected address field.
            --- @param _self table Fake address proxy.
            --- @param key string Requested address field.
            --- @return any value Current test address field.
            __index = function(_self, key) return current[key] end,
        })
        assert.is_true(conditioner:send("out", forged).ok)
        upstream._incoming[1] = { datagram = "in", address = forged }
        assert.is_true(conditioner:update().ok)
        current = second
        assert.is_true(conditioner:setPeerPartition(first, "outbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(first, "inbound", true).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals(0, #upstream._sent)
        assert.is_nil(select(1, conditioner:receive()))
        assert.equals(1, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().outboundPartitionDrops)
        assert.equals(1, conditioner:getMetrics().inboundPartitionDrops)
    end)

    --- Conservatively fences unknown source identity during reentrant upstream polling.
    --- @return nil
    it("requires a fresh empty poll after reentrant peer changes", function()
        local conditioner, upstream = newConditioner(owners, { maximumWorkPerUpdate = 1 })
        assert.is_true(conditioner:bind("local", 88).ok)
        local changed, other = Address:new("changed", 89), Address:new("other", 90)
        upstream._incoming[1] = { datagram = "uncertain", address = other }
        upstream._onReceive = function()
            upstream._onReceive = nil
            assert.is_true(conditioner:setPeerPartition(changed, "inbound", true).ok)
            assert.is_true(conditioner:setPeerPartition(changed, "inbound", false).ok)
        end
        assert.is_true(conditioner:update().ok)
        assert.is_nil(select(1, conditioner:receive()))
        assert.is_true(conditioner:getPeerPartition(changed).value.inboundDraining)
        upstream._incoming[1] = { datagram = "other", address = other }
        assert.is_true(conditioner:update().ok)
        assert.equals("other", conditioner:receive())
        assert.is_true(conditioner:getPeerPartition(changed).value.inboundDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_false(conditioner:getPeerPartition(changed).value.inboundDraining)
    end)

    --- Does not satisfy an inbound healing barrier with an empty poll spanning another peer change.
    --- @return nil
    it("keeps peer healing pending across an empty poll with a concurrent peer transition", function()
        local conditioner, upstream = newConditioner(owners, { maximumWorkPerUpdate = 1 })
        assert.is_true(conditioner:bind("local", 100).ok)
        local healed, other = Address:new("healed", 101), Address:new("other", 102)
        assert.is_true(conditioner:setPeerPartition(healed, "inbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(healed, "inbound", false).ok)
        upstream._onReceive = function()
            upstream._onReceive = nil
            assert.is_true(conditioner:setPeerPartition(other, "outbound", true).ok)
        end
        assert.is_true(conditioner:update().ok)
        assert.is_true(conditioner:getPeerPartition(healed).value.inboundDraining)
        assert.is_true(conditioner:update().ok)
        assert.is_false(conditioner:getPeerPartition(healed).value.inboundDraining)
    end)

    --- Allows one already-submitted copy while invalidating a reentrant partition's remaining copies.
    --- @return nil
    it("does not resend duplicate copies after an in-flight peer partition", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            duplicatePerMillion = 1000000, maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 103).ok)
        local peer = Address:new("peer", 104)
        assert.is_true(conditioner:send("dup", peer).ok)
        upstream._afterSend = function()
            upstream._afterSend = nil
            assert.is_true(conditioner:setPeerPartition(peer, "outbound", true).ok)
            assert.is_true(conditioner:setPeerPartition(peer, "outbound", false).ok)
        end
        assert.is_true(conditioner:update().ok)
        assert.equals(1, #upstream._sent)
        assert.equals(1, conditioner:getMetrics().outboundPartitionDrops)
        assert.equals(1, budget:getUsage("items"))
    end)

    --- Preserves the healing barrier when polling fails or a clock fault latches.
    --- @return nil
    it("retains a healed peer barrier through polling and clock failures", function()
        local conditioner, upstream, clock, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 98).ok)
        local peer = Address:new("peer", 99)
        assert.is_true(conditioner:setPeerPartition(peer, "inbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(peer, "inbound", false).ok)
        upstream._onReceive = function() error("injected_receive_failure") end
        assert.equals("upstream_receive_failed", conditioner:update().error)
        assert.is_true(conditioner:getPeerPartition(peer).value.inboundDraining)
        upstream._onReceive = nil
        clock._failure = "injected_clock_failure"
        assert.equals("clock_failed", conditioner:update().error)
        assert.is_true(conditioner:getPeerPartition(peer).value.inboundDraining)
        local policy = conditioner._peerPolicies[peer.key]
        policy.reservation = FailingReservation:new(1, policy.reservation)
        assert.equals("peer_policy_cleanup_failed", conditioner:close().error)
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Rechecks matching policy generations after a final inbound reservation release.
    --- @return nil
    it("never delivers a peer packet across a reentrant release partition", function()
        local conditioner, upstream, _, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 91).ok)
        local peer = Address:new("peer", 92)
        upstream._incoming[1] = { datagram = "queued", address = peer }
        assert.is_true(conditioner:update().ok)
        local entry = conditioner._inbound[1]
        local reservation = FailingReservation:new(0, entry.reservation)
        reservation._onRelease = function()
            assert.is_true(conditioner:setPeerPartition(peer, "inbound", true).ok)
            assert.is_true(conditioner:setPeerPartition(peer, "inbound", false).ok)
        end
        entry.reservation = reservation
        local _, _, reason = conditioner:receive()
        assert.equals("partition_dropped", reason)
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:getPeerPartition(peer).value.inboundDraining)
        assert.equals(1, conditioner:getMetrics().inboundPartitionDrops)
    end)

    --- Retains policy reservations and fences changes when teardown must be retried.
    --- @return nil
    it("retries peer-policy cleanup in insertion order without losing accounting", function()
        local conditioner, _, _, budget = newConditioner(owners)
        local first, second = Address:new("first", 93), Address:new("second", 94)
        assert.is_true(conditioner:setPeerPartition(first, "outbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(second, "inbound", true).ok)
        local policy = conditioner._peerPolicies[second.key]
        policy.reservation = FailingReservation:new(1, policy.reservation)
        assert.equals("peer_policy_cleanup_failed", conditioner:close().error)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(#second.key, budget:getUsage("bytes"))
        assert.equals(1, conditioner:getMetrics().peerPolicies)
        assert.equals("conditioner_closing",
            conditioner:setPeerPartition(second, "inbound", false).error)
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getUsage("bytes"))
        assert.equals("transport_closed", conditioner:getPeerPartition(second).error)
    end)

    --- Preserves an admitted policy even if index commit fails before or after publication.
    --- @return nil
    it("retains staged policy cleanup ownership across commit and release double faults", function()
        for _, publish in ipairs({ false, true }) do
            local conditioner, _, _, budget = newConditioner(owners)
            local peer = Address:new("partial", 97)
            conditioner._commitPeerPolicy = function(self, policy, policies, order)
                if publish then
                    NetworkConditioner._commitPeerPolicy(self, policy, policies, order)
                else
                    self._peerPolicies = policies
                end
                error("injected_policy_commit_failure")
            end
            assert.equals("conditioner_operation_failed",
                conditioner:setPeerPartition(peer, "inbound", true).error)
            assert.is_false(conditioner._policyAdmitting)
            assert.is_true(conditioner:getMetrics().peerPolicyPending)
            assert.equals(1, budget:getUsage("items"))
            conditioner._pendingPolicy.reservation = FailingReservation:new(
                1, conditioner._pendingPolicy.reservation)
            assert.equals("peer_policy_cleanup_failed", conditioner:close().error)
            assert.equals(1, budget:getUsage("items"))
            assert.is_true(conditioner:close().ok)
            assert.equals(0, budget:getUsage("items"))
            assert.equals(0, budget:getUsage("bytes"))
            assert.equals(0, conditioner:getMetrics().peerPolicies)
            assert.is_nil(conditioner._peerPolicies[peer.key])
        end
    end)

    --- Stops before nonwrapping peer revisions or directional generations are exhausted.
    --- @return nil
    it("rejects exhausted peer epochs and revisions without changing policy", function()
        local conditioner, _, _, budget = newConditioner(owners)
        local peer, other = Address:new("peer", 95), Address:new("other", 96)
        assert.is_true(conditioner:setPeerPartition(peer, "outbound", true).ok)
        assert.is_true(conditioner:setPeerPartition(peer, "outbound", false).ok)
        conditioner._peerPolicies[peer.key].outboundEpoch = NetworkConditioner._maximumSequence
        assert.equals("partition_epoch_exhausted",
            conditioner:setPeerPartition(peer, "outbound", true).error)
        assert.is_false(conditioner:getPeerPartition(peer).value.outbound)
        conditioner._peerRevision = NetworkConditioner._maximumSequence
        assert.equals("peer_partition_revision_exhausted",
            conditioner:setPeerPartition(other, "inbound", true).error)
        assert.is_false(conditioner:getPeerPartition(other).value.registered)
        assert.equals(1, budget:getUsage("items"))
    end)

    --- Shapes outbound copies while allowing inbound polling and preserving queue reservations.
    --- @return nil
    it("caps outbound payload bytes with a finite burst and fair inbound polling", function()
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            maximumDatagramBytes = 4, outboundBytesPerSecond = 4, outboundBurstBytes = 4,
            maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 31).ok)
        local peer = Address:new("peer", 32)
        assert.is_true(conditioner:send("aaaa", peer).ok)
        assert.is_true(conditioner:send("bbbb", peer).ok)
        assert.is_true(conditioner:send("cccc", peer).ok)
        upstream._incoming[1] = { datagram = "in", address = peer }
        local first = conditioner:update()
        assert.is_true(first.ok)
        assert.is_true(first.value.outboundBandwidthBlocked)
        assert.equals(1, #upstream._sent)
        assert.equals("in", conditioner:receive())
        assert.equals(2, budget:getUsage("items"))
        clock:advance(0.5)
        assert.is_true(conditioner:update().value.outboundBandwidthBlocked)
        assert.equals(1, #upstream._sent)
        clock:advance(0.5)
        assert.is_true(conditioner:update().ok)
        assert.equals("bbbb", upstream._sent[2].datagram)
        assert.equals(1, budget:getUsage("items"))
        clock:advance(100)
        assert.is_true(conditioner:update().ok)
        assert.equals("cccc", upstream._sent[3].datagram)
        assert.equals(0, budget:getUsage("items"))
        assert.is_true(conditioner:getMetrics().outboundBandwidthDeferrals >= 2)
    end)

    --- Enforces independent inbound delivery credit for each duplicated packet copy.
    --- @return nil
    it("caps inbound delivery per duplicate and refills only on update", function()
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            maximumDatagramBytes = 4, inboundBytesPerSecond = 4, inboundBurstBytes = 4,
            duplicatePerMillion = 1000000, maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 33).ok)
        upstream._incoming[1] = { datagram = "data", address = Address:new("peer", 34) }
        assert.is_true(conditioner:update().ok)
        assert.equals("data", conditioner:receive())
        assert.equals(2, budget:getUsage("items"))
        local payload, _, reason = conditioner:receive()
        assert.is_nil(payload)
        assert.equals("bandwidth_limited", reason)
        clock:advance(1)
        payload, _, reason = conditioner:receive()
        assert.is_nil(payload)
        assert.equals("bandwidth_limited", reason)
        assert.is_true(conditioner:update().ok)
        assert.equals("data", conditioner:receive())
        assert.equals(0, budget:getUsage("items"))
        assert.equals(2, conditioner:getMetrics().inboundBandwidthDeferrals)
    end)

    --- Refills inbound and outbound buckets independently from the same observation.
    --- @return nil
    it("keeps the two directional byte rates independent", function()
        local conditioner, upstream, clock = newConditioner(owners, {
            maximumDatagramBytes = 4, maximumWorkPerUpdate = 8,
            outboundBytesPerSecond = 4, outboundBurstBytes = 4,
            inboundBytesPerSecond = 8, inboundBurstBytes = 4,
        })
        assert.is_true(conditioner:bind("local", 43).ok)
        local peer = Address:new("peer", 44)
        assert.is_true(conditioner:send("one!", peer).ok)
        assert.is_true(conditioner:send("two!", peer).ok)
        upstream._incoming[1] = { datagram = "in01", address = peer }
        upstream._incoming[2] = { datagram = "in02", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals("in01", conditioner:receive())
        assert.equals(1, #upstream._sent)
        clock:advance(0.5)
        assert.is_true(conditioner:update().value.outboundBandwidthBlocked)
        assert.equals("in02", conditioner:receive())
        assert.equals(1, #upstream._sent)
        clock:advance(0.5)
        assert.is_true(conditioner:update().ok)
        assert.equals("two!", upstream._sent[2].datagram)
    end)

    --- Charges every outbound duplicate and replenishes no more than one burst while interrupted.
    --- @return nil
    it("charges outbound duplicates independently and preserves the burst across interruption", function()
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            maximumDatagramBytes = 4, outboundBytesPerSecond = 4, outboundBurstBytes = 4,
            duplicatePerMillion = 1000000, maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 39).ok)
        assert.is_true(conditioner:send("data", Address:new("peer", 40)).ok)
        assert.is_true(conditioner:update().value.outboundBandwidthBlocked)
        assert.equals(1, #upstream._sent)
        assert.equals(2, budget:getUsage("items"))
        assert.is_true(conditioner:interrupt().ok)
        clock:advance(100)
        assert.equals("conditioner_interrupted", conditioner:update().error)
        assert.equals(0, conditioner._outboundRate.credit)
        assert.is_true(conditioner:resume().ok)
        assert.is_true(conditioner:update().ok)
        assert.equals(2, #upstream._sent)
        assert.equals(0, budget:getUsage("items"))
        assert.is_true(conditioner:send("next", Address:new("peer", 40)).ok)
        assert.is_true(conditioner:update().value.outboundBandwidthBlocked)
        assert.equals(2, #upstream._sent)
    end)

    --- Allows empty datagrams without byte credit while continuing to bound packet work.
    --- @return nil
    it("treats zero-length datagrams as zero payload-byte cost", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            maximumDatagramBytes = 4, outboundBytesPerSecond = 1, outboundBurstBytes = 4,
            inboundBytesPerSecond = 1, inboundBurstBytes = 4, maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 41).ok)
        local peer = Address:new("peer", 42)
        assert.is_true(conditioner:send("data", peer).ok)
        assert.is_true(conditioner:send("", peer).ok)
        upstream._incoming[1] = { datagram = "data", address = peer }
        upstream._incoming[2] = { datagram = "", address = peer }
        assert.is_true(conditioner:update().ok)
        assert.equals(2, #upstream._sent)
        assert.equals("", upstream._sent[2].datagram)
        assert.equals("data", conditioner:receive())
        assert.equals("", conditioner:receive())
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Refuses malformed or impossible bandwidth options before acquiring wrapper ownership.
    --- @return nil
    it("requires complete finite rate and datagram-sized burst options", function()
        local upstream, clock, budget = FakeTransport:new(), TestClock:new(), newBudget(4, 64)
        owners.extraTransports[#owners.extraTransports + 1] = upstream
        owners.clocks[#owners.clocks + 1] = clock
        owners.budgets[#owners.budgets + 1] = budget
        local invalid = {
            { outboundBytesPerSecond = 4 }, { inboundBurstBytes = 4 },
            { outboundBytesPerSecond = 0, outboundBurstBytes = 4 },
            { outboundBytesPerSecond = 4, outboundBurstBytes = 3 },
            { inboundBytesPerSecond = 1.5, inboundBurstBytes = 4 },
            { inboundBytesPerSecond = Limits.bootstrap():get("sequenceValue") + 1, inboundBurstBytes = 4 },
            { inboundBytesPerSecond = math.huge, inboundBurstBytes = 4 },
            { inboundBytesPerSecond = 4, inboundBurstBytes = 1048577 },
        }
        for _, options in ipairs(invalid) do
            options.transport, options.clock, options.budget = upstream, clock, budget
            options.maximumDatagramBytes = 4
            assert.has_error(function() NetworkConditioner:new(options) end)
        end
        assert.equals("new", upstream._state)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Shapes traffic well above the independent queue-byte ceiling.
    --- @return nil
    it("refills deterministically at a rate above the queue-byte limit", function()
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            maximumDatagramBytes = 4, maximumWorkPerUpdate = 8,
            outboundBytesPerSecond = 67108864, outboundBurstBytes = 4,
        })
        assert.is_true(conditioner:bind("local", 45).ok)
        local peer = Address:new("peer", 46)
        assert.is_true(conditioner:send("full", peer).ok)
        assert.is_true(conditioner:send("ab", peer).ok)
        assert.is_true(conditioner:send("cd", peer).ok)
        assert.is_true(conditioner:update().value.outboundBandwidthBlocked)
        assert.equals(1, #upstream._sent)
        clock:advance(2 ^ -25)
        assert.is_true(conditioner:update().value.outboundBandwidthBlocked)
        assert.equals("ab", upstream._sent[2].datagram)
        assert.equals(1, budget:getUsage("items"))
        clock:advance(2 ^ -25)
        assert.is_true(conditioner:update().ok)
        assert.equals("cd", upstream._sent[3].datagram)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Checks fractional credit and safe long-idle saturation at the exact rate ceiling.
    --- @return nil
    it("supports the maximum exact rate without unbounded refill arithmetic", function()
        local rate = Limits.bootstrap():get("sequenceValue")
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            maximumDatagramBytes = 4, maximumWorkPerUpdate = 8,
            outboundBytesPerSecond = rate, outboundBurstBytes = 4,
            inboundBytesPerSecond = rate, inboundBurstBytes = 4,
        })
        assert.is_true(conditioner:bind("local", 47).ok)
        local peer = Address:new("peer", 48)
        assert.is_true(conditioner:send("full", peer).ok)
        assert.is_true(conditioner:send("x", peer).ok)
        upstream._incoming[1] = { datagram = "full", address = peer }
        upstream._incoming[2] = { datagram = "x", address = peer }
        assert.is_true(conditioner:update().value.outboundBandwidthBlocked)
        assert.equals("full", conditioner:receive())
        local _, _, reason = conditioner:receive()
        assert.equals("bandwidth_limited", reason)

        clock:advance(2 ^ -49)
        assert.is_true(conditioner:update().value.outboundBandwidthBlocked)
        assert.is_true(conditioner._outboundRate.credit > 0)
        assert.is_true(conditioner._outboundRate.credit < 1)
        assert.is_true(conditioner._inboundRate.credit > 0)
        assert.is_true(conditioner._inboundRate.credit < 1)
        assert.equals(1, #upstream._sent)
        clock:advance(2 ^ -48)
        assert.is_true(conditioner:update().ok)
        assert.equals("x", upstream._sent[2].datagram)
        assert.equals("x", conditioner:receive())
        assert.equals(0, budget:getUsage("items"))

        assert.is_true(conditioner:send("last", peer).ok)
        clock._time = Limits.bootstrap():get("clockSeconds")
        assert.is_true(conditioner:update().ok)
        assert.equals("last", upstream._sent[3].datagram)
        assert.equals(0, conditioner._outboundRate.credit)
        assert.equals(4, conditioner._inboundRate.credit)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Refunds definite rejections while never replaying an uncertain capped submission.
    --- @return nil
    it("refunds definite send failures and fences uncertain capped sends", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            maximumDatagramBytes = 4, outboundBytesPerSecond = 1, outboundBurstBytes = 4,
        })
        assert.is_true(conditioner:bind("local", 35).ok)
        local peer = Address:new("peer", 36)
        assert.is_true(conditioner:send("data", peer).ok)
        upstream._sendFailures = 1
        assert.equals("upstream_send_failed", conditioner:update().error)
        assert.equals(4, conditioner._outboundRate.credit)
        assert.equals(1, budget:getUsage("items"))
        upstream._afterSend = function() error("submitted_then_failed") end
        assert.equals("upstream_send_uncertain", conditioner:update().error)
        assert.equals(0, conditioner._outboundRate.credit)
        assert.equals("conditioner_closing", conditioner:update().error)
        assert.equals(1, #upstream._sent)
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Keeps capped queues owned through a clock fault and retryable close.
    --- @return nil
    it("never refills a capped queue after a clock fault and retries cleanup", function()
        local conditioner, upstream, clock, budget = newConditioner(owners, {
            maximumDatagramBytes = 4, outboundBytesPerSecond = 4, outboundBurstBytes = 4,
        })
        assert.is_true(conditioner:bind("local", 37).ok)
        local peer = Address:new("peer", 38)
        assert.is_true(conditioner:send("one!", peer).ok)
        assert.is_true(conditioner:send("two!", peer).ok)
        assert.is_true(conditioner:update().ok)
        assert.equals(1, #upstream._sent)
        clock._failure = "injected_clock_fault"
        assert.equals("clock_failed", conditioner:update().error)
        clock._failure = nil
        clock:advance(10)
        assert.equals("clock_failed", conditioner:update().error)
        assert.equals(1, #upstream._sent)
        local entry = conditioner._outbound[1]
        entry.reservation = FailingReservation:new(1, entry.reservation)
        assert.equals("queue_cleanup_failed", conditioner:close().error)
        assert.equals(1, budget:getUsage("items"))
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Fences failed reservation release without dropping an admitted packet or its accounting.
    --- @return nil
    it("retains queued budget ownership after failed cleanup and retries close", function()
        local conditioner, _, _, budget = newConditioner(owners, {
            maximumQueuedDatagrams = 1, maximumQueuedBytes = 3,
            testItems = 1, testBytes = 3,
        })
        assert.is_true(conditioner:bind("local", 5).ok)
        assert.is_true(conditioner:send("abc", Address:new("peer", 6)).ok)
        assert.equals("queue_full", conditioner:send("x", Address:new("peer", 6)).error)
        local entry = conditioner._outbound[1]
        entry.reservation = FailingReservation:new(1, entry.reservation)

        assert.equals("queue_cleanup_failed", conditioner:close().error)
        assert.equals(1, conditioner:getMetrics().queuedDatagrams)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(3, budget:getUsage("bytes"))
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, conditioner:getMetrics().droppedOnClose)
    end)

    --- Retains failed sends, supports interruption/resume, and retries owned transport close.
    --- @return nil
    it("handles upstream faults, interruption and retryable transport cleanup", function()
        local conditioner, upstream, _, budget = newConditioner(owners, {
            duplicatePerMillion = 1000000, maximumWorkPerUpdate = 8,
        })
        assert.is_true(conditioner:bind("local", 7).ok)
        assert.is_true(conditioner:send("x", Address:new("peer", 8)).ok)
        upstream._sendFailures = 1
        local failed = conditioner:update()
        assert.equals("upstream_send_failed", failed.error)
        assert.equals(1, conditioner:getMetrics().upstreamSendFailures)
        assert.equals(2, budget:getUsage("items"))

        local nestedClose
        upstream._onSend = function()
            nestedClose = conditioner:close()
            assert.is_true(conditioner:interrupt().ok)
        end
        local interrupted = conditioner:update()
        assert.is_true(interrupted.ok)
        assert.is_true(interrupted.value.interrupted)
        assert.equals("conditioner_in_use", nestedClose.error)
        assert.equals(1, #upstream._sent)
        assert.equals(2, budget:getUsage("items"))
        assert.equals("conditioner_interrupted", conditioner:update().error)
        assert.equals("conditioner_interrupted",
            conditioner:send("blocked", Address:new("peer", 8)).error)
        assert.is_true(conditioner:resume().ok)
        upstream._onSend = nil
        assert.is_true(conditioner:update().ok)
        assert.equals(2, #upstream._sent)
        assert.equals(0, budget:getUsage("items"))

        upstream._onReceive = function() error("injected_receive_failure") end
        assert.equals("upstream_receive_failed", conditioner:update().error)
        assert.equals(1, conditioner:getMetrics().upstreamReceiveFailures)
        upstream._onReceive = nil

        upstream._closeFailures = 1
        assert.equals("upstream_close_failed", conditioner:close().error)
        assert.equals("close_failed", conditioner._state)
        assert.is_true(conditioner:close().ok)
        assert.equals("closed", upstream._state)
        assert.is_nil(conditioner:getLocalAddress())
    end)

    --- Prevents close from racing a reentrant bind callback and resurrecting a retired wrapper.
    --- @return nil
    it("fences reentrant close while binding the wrapped transport", function()
        local conditioner, upstream = newConditioner(owners)
        local nestedClose
        upstream._onBind = function()
            nestedClose = conditioner:close()
        end
        assert.is_true(conditioner:bind("local", 9).ok)
        assert.equals("conditioner_in_use", nestedClose.error)
        assert.equals("bound", conditioner._state)
        assert.is_true(conditioner:close().ok)
        assert.is_nil(conditioner:getLocalAddress())
    end)

    --- Returns and retries a partial owner when clock setup and logger cleanup both fail.
    --- @return nil
    it("retains a partial cleanup owner after constructor rollback fails", function()
        local parentLogger = NoopLogger:new({ component = "ConditionerConstructionTest" })
        setmetatable(parentLogger, FailingLogger)
        owners.loggers[#owners.loggers + 1] = parentLogger
        FailingLogger._childCalls, FailingLogger._failChildAt = 0, 2
        FailingLogger._disposeFailures = 1
        local upstream = FakeTransport:new()
        owners.extraTransports[#owners.extraTransports + 1] = upstream
        local clock, budget = TestClock:new(), newBudget(4, 64)
        owners.clocks[#owners.clocks + 1] = clock
        owners.budgets[#owners.budgets + 1] = budget

        local cached = package.loaded["statesync.transport.NetworkConditioner"]
        package.loaded["statesync.transport.NetworkConditioner"] = nil
        local loaded, fresh = pcall(require, "statesync.transport.NetworkConditioner")
        package.loaded["statesync.transport.NetworkConditioner"] = cached
        assert.is_true(loaded)
        local constructed, failure = pcall(fresh.new, fresh, {
            transport = upstream, clock = clock, budget = budget, logger = parentLogger,
        })
        assert.is_false(constructed)
        assert.is_true(fresh.isConstructionFailure(failure))
        assert.equals("conditioner_clock_initialization_failed", failure.reason)
        assert.is_not_nil(failure.conditioner)
        assert.is_nil(failure.conditioner._transport)
        assert.is_false(failure.conditioner._disposed)

        FailingLogger._failChildAt, FailingLogger._disposeFailures = 0, 0
        assert.is_true(failure.conditioner:close().ok)
        assert.is_true(upstream._state == "new")
        FailingLogger._childCalls = 0
    end)

    --- Fences an uncertain submission and never retries a datagram sent before an exception.
    --- @return nil
    it("quarantines uncertain sends without duplicate submission", function()
        local conditioner, upstream, _, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 12).ok)
        assert.is_true(conditioner:send("once", Address:new("peer", 13)).ok)
        upstream._afterSend = function() error("submitted_then_failed") end
        assert.equals("upstream_send_uncertain", conditioner:update().error)
        assert.equals(1, #upstream._sent)
        assert.equals("conditioner_closing", conditioner:update().error)
        assert.equals("conditioner_closing", conditioner:resume().error)
        assert.equals(1, #upstream._sent)
        assert.equals(1, budget:getUsage("items"))
        local entry = conditioner._outbound[1]
        entry.reservation = FailingReservation:new(1, entry.reservation)
        assert.equals("queue_cleanup_failed", conditioner:close().error)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(1, #upstream._sent)
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Treats malformed submission success as uncertain rather than retryable.
    --- @return nil
    it("fences malformed upstream send results", function()
        local throwingResult = setmetatable({}, {
            __metatable = Result,
            --- Rejects inspection of an untrusted forged result.
            --- @return nil
            __index = function() error("malformed_result") end,
        })
        for _, malformed in ipairs({ Result.success(0), { ok = true, value = 4 }, throwingResult }) do
            local conditioner, upstream = newConditioner(owners)
            assert.is_true(conditioner:bind("local", 14).ok)
            assert.is_true(conditioner:send("once", Address:new("peer", 15)).ok)
            upstream._sendResult = malformed
            assert.equals("upstream_send_uncertain", conditioner:update().error)
            assert.equals(1, #upstream._sent)
            assert.equals("conditioner_closing", conditioner:update().error)
        end
    end)

    --- Rejects repeated bind after a provider has bound then thrown or returned malformed data.
    --- @return nil
    it("fences uncertain bind results and retains the upstream for close", function()
        local outcomes = {
            "throw", { ok = true, value = "not_an_address" },
            Result.success("not_an_address"), Result.success(Address:new("local", 0)),
            Result.failure("injected_partial_bind"),
            setmetatable({}, {
                __metatable = Result,
                --- Rejects inspection of an untrusted forged result.
                --- @return nil
                __index = function() error("malformed_result") end,
            }),
        }
        for _, malformed in ipairs(outcomes) do
            local conditioner, upstream = newConditioner(owners)
            if malformed == "throw" then
                upstream._onBind = function() error("bound_then_failed") end
            else
                upstream._bindResult = malformed
            end
            local expected = malformed == outcomes[5]
                and "injected_partial_bind" or "upstream_bind_uncertain"
            assert.equals(expected, conditioner:bind("local", 16).error)
            assert.equals("bound", upstream._state)
            assert.equals("conditioner_closing", conditioner:bind("local", 16).error)
            assert.is_true(conditioner:close().ok)
            assert.equals("closed", upstream._state)
        end
    end)

    --- Leaves an uncertain borrowed endpoint with its caller instead of closing it implicitly.
    --- @return nil
    it("preserves borrowed upstream ownership after an uncertain bind", function()
        local conditioner, upstream = newConditioner(owners, { ownsTransport = false })
        owners.extraTransports[#owners.extraTransports + 1] = upstream
        upstream._onBind = function() error("bound_then_failed") end
        assert.equals("upstream_bind_uncertain", conditioner:bind("local", 27).error)
        assert.is_true(conditioner:close().ok)
        assert.equals("bound", upstream._state)
    end)

    --- Permits the exact clock horizon and refuses later outbound or inbound deadlines.
    --- @return nil
    it("rejects deadlines beyond the guarded clock horizon", function()
        local horizon = Limits.bootstrap():get("clockSeconds")
        local exact, exactUpstream, exactClock, exactBudget = newConditioner(owners, {
            initialTime = horizon - 0.125, delayMilliseconds = 125,
        })
        assert.is_true(exact:bind("exact", 17).ok)
        assert.is_true(exact:send("ok", Address:new("peer", 18)).ok)
        assert.equals(horizon, exact._outbound[1].dueAt)
        exactClock:advance(0.125)
        assert.is_true(exact:update().ok)
        assert.equals(1, #exactUpstream._sent)
        assert.equals(0, exactBudget:getUsage("items"))

        local late, upstream, _, budget = newConditioner(owners, {
            initialTime = horizon - 0.125, delayMilliseconds = 126,
        })
        assert.is_true(late:bind("late", 19).ok)
        local peer = Address:new("peer", 20)
        assert.equals("deadline_out_of_range", late:send("late", peer).error)
        assert.equals(0, budget:getUsage("items"))
        upstream._incoming[1] = { datagram = "late", address = peer }
        assert.equals("deadline_out_of_range", late:update().error)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(1, late:getMetrics().droppedDatagrams)
    end)

    --- Preserves both previous heap entries and staged charges on a failed heap insertion.
    --- @return nil
    it("retains staged budget ownership after a partial heap insertion exception", function()
        for _, inbound in ipairs({ false, true }) do
            local conditioner, upstream, _, budget = newConditioner(owners, {
                delayMilliseconds = 100,
            })
            assert.is_true(conditioner:bind("local", 21).ok)
            local peer = Address:new("peer", 22)
            assert.is_true(conditioner:send("prior", peer).ok)
            if inbound then upstream._incoming[1] = { datagram = "incoming", address = peer } end
            local original = NetworkConditioner._heapPush
            NetworkConditioner._heapPush = function(heap, entry)
                heap[1] = entry
                error("injected_partial_heap_insertion")
            end
            local called, result = pcall(function()
                if inbound then return conditioner:update() end
                return conditioner:send("second", peer)
            end)
            NetworkConditioner._heapPush = original
            assert.is_true(called)
            assert.equals("conditioner_operation_failed", result.error)
            assert.equals("prior", conditioner._outbound[1].datagram)
            assert.is_not_nil(conditioner._pending)
            assert.equals(2, budget:getUsage("items"))
            conditioner._pending.reservation = FailingReservation:new(1, conditioner._pending.reservation)
            assert.equals("queue_cleanup_failed", conditioner:close().error)
            assert.equals(2, budget:getUsage("items"))
            assert.is_true(conditioner:close().ok)
            assert.equals(0, budget:getUsage("items"))
            assert.equals(0, budget:getUsage("bytes"))
        end
    end)

    --- Clears operation guards and fences unexpected clock or post-send internal exceptions.
    --- @return nil
    it("fences unexpected operation exceptions without stuck guards or replay", function()
        local conditioner, upstream, _, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 23).ok)
        assert.is_true(conditioner:send("once", Address:new("peer", 24)).ok)
        conditioner._countOutcome = function() error("injected_post_send_fault") end
        assert.equals("conditioner_operation_failed", conditioner:update().error)
        conditioner._countOutcome = nil
        assert.is_false(conditioner._updating)
        assert.equals(1, #upstream._sent)
        assert.equals("conditioner_closing", conditioner:update().error)
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))

        local clockFault = newConditioner(owners)
        assert.is_true(clockFault:bind("clock", 25).ok)
        clockFault._sampleTime = function() error("injected_time_exception") end
        assert.equals("conditioner_operation_failed",
            clockFault:send("x", Address:new("peer", 26)).error)
        clockFault._sampleTime = nil
        assert.is_false(clockFault._admitting)
        assert.is_true(clockFault:close().ok)

        local updateClockFault = newConditioner(owners)
        assert.is_true(updateClockFault:bind("clock", 28).ok)
        updateClockFault._sampleTime = function() error("injected_time_exception") end
        assert.equals("conditioner_operation_failed", updateClockFault:update().error)
        updateClockFault._sampleTime = nil
        assert.is_false(updateClockFault._updating)
        assert.is_true(updateClockFault:close().ok)
    end)

    --- Retains remaining heap owners if removal fails after a reservation has been released.
    --- @return nil
    it("retries cleanup after a partial heap removal exception", function()
        local conditioner, _, _, budget = newConditioner(owners)
        assert.is_true(conditioner:bind("local", 29).ok)
        local peer = Address:new("peer", 30)
        assert.is_true(conditioner:send("first", peer).ok)
        assert.is_true(conditioner:send("second", peer).ok)
        local original = NetworkConditioner._heapPop
        NetworkConditioner._heapPop = function(heap)
            heap[1] = nil
            error("injected_partial_heap_removal")
        end
        local called, result = pcall(conditioner.close, conditioner)
        NetworkConditioner._heapPop = original
        assert.is_true(called)
        assert.equals("conditioner_cleanup_failed", result.error)
        assert.is_false(conditioner._closeInProgress)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(2, conditioner:getMetrics().queuedDatagrams)
        assert.is_true(conditioner:close().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, conditioner:getMetrics().queuedDatagrams)
        assert.equals(2, conditioner:getMetrics().droppedOnClose)
    end)

    local socketAvailable = pcall(require, "socket")
    if socketAvailable then
        --- Moves an opaque packet through conditioned real IPv4 UDP loopback.
        --- @return nil
        it("conditions a real LuaSocket IPv4 loopback datagram", function()
            local socketModule = require("socket")
            local budget = Budget:new({
                limits = Limits:new({ handles = 4, items = 16, bytes = 1024 }),
                maximumReservations = 32,
            })
            owners.budgets[#owners.budgets + 1] = budget
            local clientClock, serverClock = TestClock:new(), TestClock:new()
            owners.clocks[#owners.clocks + 1] = clientClock
            owners.clocks[#owners.clocks + 1] = serverClock
            local clientSocket = UdpTransport:new({ budget = budget })
            local serverSocket = UdpTransport:new({ budget = budget })
            local client = NetworkConditioner:new({
                transport = clientSocket, clock = clientClock, budget = budget,
            })
            local server = NetworkConditioner:new({
                transport = serverSocket, clock = serverClock, budget = budget,
            })
            owners.conditioners[#owners.conditioners + 1] = client
            owners.conditioners[#owners.conditioners + 1] = server
            local serverAddress = assert(server:bind("127.0.0.1", 0).value)
            assert.is_true(client:bind("127.0.0.1", 0).ok)
            assert.is_true(client:send("conditioned", serverAddress).ok)
            assert.is_true(client:update().ok)

            local readable, _, reason = socketModule.select({ serverSocket._socket }, nil, 1)
            assert.is_truthy(readable and readable[1], reason or "conditioned_loopback_timeout")
            assert.is_true(server:update().ok)
            local payload, source = server:receive()
            assert.equals("conditioned", payload)
            assert.is_true(Address.isAddress(source))
            assert.equals(0, budget:getUsage("items"))
        end)

        --- Exercises exact peer isolation and healing over actual IPv4 loopback sockets.
        --- @return nil
        it("partitions and heals a real LuaSocket peer", function()
            local socketModule = require("socket")
            local budget = Budget:new({
                limits = Limits:new({ handles = 4, items = 16, bytes = 1024 }),
                maximumReservations = 32,
            })
            owners.budgets[#owners.budgets + 1] = budget
            local clientClock, serverClock = TestClock:new(), TestClock:new()
            owners.clocks[#owners.clocks + 1] = clientClock
            owners.clocks[#owners.clocks + 1] = serverClock
            local clientSocket = UdpTransport:new({ budget = budget })
            local serverSocket = UdpTransport:new({ budget = budget })
            local client = NetworkConditioner:new({
                transport = clientSocket, clock = clientClock, budget = budget,
            })
            local server = NetworkConditioner:new({
                transport = serverSocket, clock = serverClock, budget = budget,
            })
            owners.conditioners[#owners.conditioners + 1] = client
            owners.conditioners[#owners.conditioners + 1] = server
            local serverAddress = assert(server:bind("127.0.0.1", 0).value)
            local clientAddress = assert(client:bind("127.0.0.1", 0).value)
            assert.is_true(server:setPeerPartition(clientAddress, "inbound", true).ok)
            assert.is_true(client:send("lost", serverAddress).ok)
            assert.is_true(client:update().ok)
            local readable, _, reason = socketModule.select({ serverSocket._socket }, nil, 1)
            assert.is_truthy(readable and readable[1], reason or "peer_partition_loopback_timeout")
            assert.is_true(server:update().ok)
            assert.is_nil(select(1, server:receive()))
            assert.equals(1, server:getMetrics().inboundPartitionDrops)
            assert.is_true(server:setPeerPartition(clientAddress, "inbound", false).ok)
            assert.is_true(server:update().ok)
            assert.is_false(server:getPeerPartition(clientAddress).value.inboundDraining)
            assert.is_true(client:send("resumed", serverAddress).ok)
            assert.is_true(client:update().ok)
            readable, _, reason = socketModule.select({ serverSocket._socket }, nil, 1)
            assert.is_truthy(readable and readable[1], reason or "peer_partition_loopback_timeout")
            assert.is_true(server:update().ok)
            assert.equals("resumed", server:receive())
        end)
    else
        --- Marks actual socket qualification unavailable without affecting fake transport cases.
        --- @return nil
        it("requires LuaSocket for conditioned real loopback qualification", function()
            pending("LuaSocket is unavailable in this test environment")
        end)
    end
end)
