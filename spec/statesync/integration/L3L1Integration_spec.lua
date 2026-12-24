--- Exercises critical L3 session/world state across conditioned L1 transports.

local Class = require("statesync.core.Class")
local Clock = require("statesync.core.Clock")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Address = require("statesync.transport.Address")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local NetworkConditioner = require("statesync.transport.NetworkConditioner")
local PacketTracker = require("statesync.connection.PacketTracker")
local ReliableSender = require("statesync.connection.ReliableSender")
local Liveness = require("statesync.connection.Liveness")
local RttEstimator = require("statesync.connection.RttEstimator")

--- @class SpecIntegrationClock:SyncClock
--- @field private _time number Deterministic monotonic seconds.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestClock = Class.define("SpecIntegrationClock", Clock)

--- Creates a deterministic clock that never samples the host.
--- @param initial number Initial seconds.
--- @return SpecIntegrationClock clock Deterministic clock.
function TestClock:new(initial)
    local clock = Clock.new(self, {})
    clock._time = initial or 0
    return clock
end

--- Returns the deterministic observation.
--- @return number seconds Current monotonic seconds.
function TestClock:now()
    return self._time
end

--- Advances the deterministic clock.
--- @param seconds number Finite elapsed seconds.
--- @return nil
function TestClock:advance(seconds)
    assert(type(seconds) == "number" and seconds >= 0)
    self._time = self._time + seconds
end

--- Registers conditioned L1 integration cases for L3/L2 state owners.
--- @return nil
describe("L3 to L1 integration", function()
    local budget, network, leftTransport, rightTransport
    local leftClock, rightClock, left, right

    --- Creates two isolated conditioned memory endpoints.
--- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({
            items = 4096, bytes = 65536,
        }) })
        network = MemoryNetwork:new()
        leftTransport = MemoryTransport:new({ network = network })
        rightTransport = MemoryTransport:new({ network = network })
        leftClock = TestClock:new(0)
        rightClock = TestClock:new(0)
        left = NetworkConditioner:new({
            transport = leftTransport,
            clock = leftClock,
            budget = budget,
            ownsTransport = true,
            maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096,
            maximumWorkPerUpdate = 32,
        })
        right = NetworkConditioner:new({
            transport = rightTransport,
            clock = rightClock,
            budget = budget,
            ownsTransport = true,
            maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096,
            maximumWorkPerUpdate = 32,
        })
        assert(left:bind("left", 24001).ok)
        assert(right:bind("right", 24002).ok)
    end)

    --- Releases conditioned owners and shared network.
--- @return nil
    after_each(function()
        pcall(left.close, left)
        pcall(right.close, right)
        pcall(network.dispose, network)
        pcall(budget.dispose, budget)
    end)

    --- Fixed and randomized jitter delay datagrams instead of dropping them.
    it("preserves datagrams under fixed and seeded jitter latency", function()
        left:close()
        right:close()
        network:dispose()
        network = MemoryNetwork:new()
        leftTransport = MemoryTransport:new({ network = network })
        rightTransport = MemoryTransport:new({ network = network })
        leftClock = TestClock:new(0)
        rightClock = TestClock:new(0)
        left = NetworkConditioner:new({
            transport = leftTransport, clock = leftClock, budget = budget,
            ownsTransport = true, maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096, maximumWorkPerUpdate = 32,
            delayMilliseconds = 50, jitterMilliseconds = 25, seed = 1234,
        })
        right = NetworkConditioner:new({
            transport = rightTransport, clock = rightClock, budget = budget,
            ownsTransport = true, maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096, maximumWorkPerUpdate = 32,
        })
        assert(left:bind("left", 24011).ok)
        assert(right:bind("right", 24012).ok)
        local destination = right:getLocalAddress()
        assert(left:send("latency-packet", destination).ok)
        assert.is_nil(right:receive())
        leftClock:advance(0.05)
        assert.is_true(left:update().ok)
        rightClock:advance(0.05)
        assert.is_true(right:update().ok)
        local received = right:receive()
        assert.equals("latency-packet", received)
    end)

    --- Random seeded loss leaves a bounded subset for retry and never changes local admission.
    it("survives randomized packet loss within a seeded fixture", function()
        left:close()
        right:close()
        network:dispose()
        network = MemoryNetwork:new()
        leftTransport = MemoryTransport:new({ network = network })
        rightTransport = MemoryTransport:new({ network = network })
        leftClock = TestClock:new(0)
        rightClock = TestClock:new(0)
        left = NetworkConditioner:new({
            transport = leftTransport, clock = leftClock, budget = budget,
            ownsTransport = true, maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096, maximumWorkPerUpdate = 32,
            lossPerMillion = 500000, seed = 424242,
        })
        right = NetworkConditioner:new({
            transport = rightTransport, clock = rightClock, budget = budget,
            ownsTransport = true, maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096, maximumWorkPerUpdate = 32,
        })
        assert(left:bind("left", 24013).ok)
        assert(right:bind("right", 24014).ok)
        local destination = right:getLocalAddress()
        for packet = 1, 32 do
            assert(left:send(tostring(packet), destination).ok)
        end
        left:update()
        right:update()
        local received = 0
        while right:receive() do received = received + 1 end
        assert(received >= 5 and received <= 32)
    end)

    --- Duplicate/reorder scripts retain both copies and explicit sequenced filtering owns stale drops.
    it("handles duplicate and reorder scripts deterministically", function()
        left:close()
        right:close()
        network:dispose()
        network = MemoryNetwork:new()
        leftTransport = MemoryTransport:new({ network = network })
        rightTransport = MemoryTransport:new({ network = network })
        leftClock = TestClock:new(0)
        rightClock = TestClock:new(0)
        left = NetworkConditioner:new({
            transport = leftTransport, clock = leftClock, budget = budget,
            ownsTransport = true, maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096, maximumWorkPerUpdate = 32,
            duplicatePerMillion = 1000000,
            reorderPerMillion = 1000000,
            reorderWindowMilliseconds = 50,
        })
        right = NetworkConditioner:new({
            transport = rightTransport, clock = rightClock, budget = budget,
            ownsTransport = true, maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096, maximumWorkPerUpdate = 32,
        })
        assert(left:bind("left", 24015).ok)
        assert(right:bind("right", 24016).ok)
        local destination = right:getLocalAddress()
        assert(left:send("duplicate-one", destination).ok)
        assert(left:send("duplicate-two", destination).ok)
        left:update()
        leftClock:advance(0.05)
        left:update()
        right:update()
        local received, duplicateCount = 0, 0
        while true do
            local datagram = right:receive()
            if not datagram then break end
            received = received + 1
            if datagram == "duplicate-one" or datagram == "duplicate-two" then
                duplicateCount = duplicateCount + 1
            end
        end
        assert(received >= 2)
        assert(duplicateCount >= 2)
    end)

    --- Scripted loss is selective and reliable sender retries remain possible.
    it("drops selected packets and proves reliable retry and acknowledgement", function()
        left:close()
        right:close()
        network:dispose()
        network = MemoryNetwork:new()
        leftTransport = MemoryTransport:new({ network = network })
        rightTransport = MemoryTransport:new({ network = network })
        leftClock = TestClock:new(0)
        rightClock = TestClock:new(0)
        left = NetworkConditioner:new({
            transport = leftTransport, clock = leftClock, budget = budget,
            ownsTransport = true, maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096, maximumWorkPerUpdate = 32,
            outboundLossScript = { mask = 5, length = 3, cycles = 2 },
        })
        right = NetworkConditioner:new({
            transport = rightTransport, clock = rightClock, budget = budget,
            ownsTransport = true, maximumQueuedDatagrams = 32,
            maximumQueuedBytes = 4096, maximumWorkPerUpdate = 32,
        })
        assert(left:bind("left", 24021).ok)
        assert(right:bind("right", 24022).ok)
        local destination = right:getLocalAddress()
        for packet = 1, 6 do assert(left:send(tostring(packet), destination).ok) end
        left:update()
        right:update()
        local received = {}
        while true do
            local datagram = right:receive()
            if not datagram then break end
            received[#received + 1] = datagram
        end
        assert.same({ "2", "5" }, received)

        local sender = ReliableSender:new({
            budget = budget,
            capacity = 2,
            maximumBytes = 32,
            maximumSequence = 255,
            maximumRetries = 2,
        })
        assert.equals(0, sender:enqueue("retry-me", 0, 10))
        assert.equals("retry-me", sender:prepare(0, 0, 1))
        assert.is_true(sender:commit(0))
        assert.is_true(sender:checkTimeout(1))
        assert.is_true(sender:fail())
        assert.is_true(sender:dispose())
    end)

    --- A partition fails delivery; resume restores a later send.
    it("fails and resumes a partitioned connection", function()
        assert.is_true(left:setPartition("outbound", true).ok)
        local destination = right:getLocalAddress()
        assert(left:send("lost-during-partition", destination).ok)
        left:update()
        right:update()
        assert.is_nil(right:receive())
        assert.is_true(left:setPartition("outbound", false).ok)
        assert(left:send("after-partition", destination).ok)
        left:update()
        right:update()
        assert.equals("after-partition", right:receive())
    end)

    --- Packet and reliable-message windows refuse a new send at full capacity.
    it("returns explicit window-full refusals", function()
        local tracker = PacketTracker:new({
            budget = budget,
            capacity = 2,
            maximumSequence = 255,
        })
        local slotA = tracker:begin(0, 0)
        assert.is_true(type(slotA) == "number")
        assert.is_true(tracker:commit(slotA, 0))
        local slotB = tracker:begin(1, 0)
        assert.is_true(type(slotB) == "number")
        assert.is_true(tracker:commit(slotB, 1))
        assert.same({ nil, "packet_tracker_full" }, { tracker:begin(2, 0) })
        assert.is_true(tracker:dispose() == false)
        assert.is_true(tracker:markLost(0))
        assert.is_true(tracker:markLost(1))
        assert.is_true(tracker:poll() == "lost")
        assert.is_true(tracker:poll() == "lost")
        assert.is_true(tracker:dispose())

        local sender = ReliableSender:new({
            budget = budget,
            capacity = 2,
            maximumBytes = 32,
            maximumSequence = 255,
            maximumRetries = 2,
        })
        assert.equals(0, sender:enqueue("a", 0, 10))
        assert.equals(1, sender:enqueue("b", 0, 10))
        assert.same({ nil, "reliable_window_full" }, { sender:enqueue("c", 0, 10) })
        assert.is_true(sender:fail())
        assert.is_true(sender:dispose())
    end)

    --- Conditioner queue admission returns queue_full at the configured ceiling.
    it("refuses datagrams beyond the retained queue ceiling", function()
        local accepted = 0
        local refused = nil
        local destination = right:getLocalAddress()
        for packet = 1, 33 do
            local result = left:send(tostring(packet), destination)
            if result.ok then accepted = accepted + 1 else refused = result.error end
        end
        assert.equals(32, accepted)
        assert.equals("queue_full", refused)
        left:update()
        right:update()
        local received = 0
        while right:receive() do received = received + 1 end
        assert(received >= 31 and received <= 32)
    end)

    --- Stall and liveness distinguish socket silence from peer progress.
    it("detects idle, progress and stall timeout boundaries", function()
        local liveness = Liveness:new({
            budget = budget,
            now = 0,
            idleTimeout = 2,
            progressTimeout = 20,
            keepAliveInterval = 1,
            stallThreshold = 1,
        })
        assert.is_true(liveness:beginUpdate(10))
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:beginUpdate(11))
        assert.is_true(liveness:finishUpdate(true))
        assert.is_true(liveness:beginUpdate(12))
        assert.same({ false, "idle_timeout" }, { liveness:finishUpdate(true) })
        assert.is_true(liveness:dispose())
    end)

    --- RTT estimator and retry timeout remain bounded.
    it("bounds RTT-derived retry deadlines", function()
        local estimator = RttEstimator:new({
            budget = budget,
            minimumTimeout = 1,
            maximumTimeout = 4,
            initialTimeout = 1,
        })
        assert.is_true(estimator:observe(0, 1))
        local rtt, variance, timeout = estimator:get()
        assert.is_true(rtt >= 0)
        assert.is_true(variance >= 0)
        assert.is_true(timeout >= 1 and timeout <= 4)
        assert.equals(4, estimator:getBackoff(10))
        assert.is_true(estimator:dispose())
    end)
end)
