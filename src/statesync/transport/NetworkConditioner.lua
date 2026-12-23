--- Adds seeded, scripted, timing, byte-rate and partition conditions to bounded datagrams.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Address = require("statesync.transport.Address")
local Transport = require("statesync.transport.Transport")

--- @class SyncNetworkConditionerConstructionFailure
--- @field reason string Stable conditioner construction failure code.
--- @field conditioner SyncNetworkConditioner? Partial owner when logger cleanup also failed.
--- @diagnostic disable-next-line: assign-type-mismatch
local ConstructionFailure = Class.define("SyncNetworkConditionerConstructionFailure")

--- @class SyncConditionerByteRate
--- @field rate integer Payload bytes replenished per second.
--- @field burst integer Maximum and initial payload-byte credit.
--- @field credit number Current byte credit including fractional replenishment.
--- @field last number|false Previous update's guarded time, false before the first.

--- @class SyncConditionerPeerPolicy
--- @field address SyncAddress Immutable accounted peer endpoint.
--- @field reservation SyncReservation|false|nil Policy lifetime admission, nil after release.
--- @field outbound boolean Whether outgoing packets to this peer are blocked.
--- @field inbound boolean Whether incoming packets from this peer are blocked.
--- @field outboundEpoch integer Nonwrapping outbound invalidation generation.
--- @field inboundEpoch integer Nonwrapping inbound invalidation generation.
--- @field healRevision integer Latest inbound healing barrier revision.
--- @field slot integer Stable insertion-order slot.
--- @field registered boolean Whether committed accounting includes this owner.

--- @class SyncConditionerScript
--- @field mask integer Packed low-bit-first decisions.
--- @field length integer Decisions in one cycle, from one through 48.
--- @field remaining integer Complete or partial cycles left.
--- @field position integer Zero-based decision within the current cycle.

--- @class SyncConditionerDelayScript
--- @field values integer[] Copied delay values in milliseconds.
--- @field length integer Number of values in one cycle.
--- @field remaining integer Complete or partial cycles left.
--- @field position integer Zero-based decision within the current cycle.

--- @class SyncConditionerLossWindow
--- @field start number Inclusive guarded clock time in seconds.
--- @field finish number Exclusive guarded clock time in seconds.

--- @class SyncConditionerDelayWindow:SyncConditionerLossWindow
--- @field milliseconds integer Fixed delay override during the window.

--- Creates a typed construction failure retaining an owner only when cleanup must be retried.
--- @param _self SyncNetworkConditionerConstructionFailure Concrete class receiver.
--- @param reason string Stable construction failure code.
--- @param conditioner SyncNetworkConditioner? Partial owner with retryable resources.
--- @return SyncNetworkConditionerConstructionFailure failure Failure details.
function ConstructionFailure:new(reason, conditioner)
    return setmetatable({ reason = reason, conditioner = conditioner }, self)
end

--- @class SyncNetworkConditioner:SyncTransport
--- @field private _transport SyncTransport? Wrapped transport; owned unless configured as borrowed.
--- @field private _ownsTransport boolean Whether close retires the wrapped transport.
--- @field private _clock SyncGuardedClock? Owned guard around the borrowed monotonic source.
--- @field private _budget SyncBudget? Borrowed budget for all retained packet copies.
--- @field private _outbound table<integer, table<string, any>> Min-heap of delayed outgoing datagrams.
--- @field private _inbound table<integer, table<string, any>> Min-heap of delayed incoming datagrams.
--- @field private _pending table<string, any>|false Admitted event not yet committed to a heap.
--- @field private _outboundRate SyncConditionerByteRate|false Optional outbound byte gate.
--- @field private _inboundRate SyncConditionerByteRate|false Optional inbound delivery byte gate.
--- @field private _outboundPartition boolean Whether new outbound packets are partitioned.
--- @field private _inboundPartition boolean Whether new inbound packets are partitioned.
--- @field private _inboundPartitionDrain boolean Whether healing awaits a post-partition empty poll.
--- @field private _outboundPartitionEpoch integer Nonwrapping outbound packet invalidation generation.
--- @field private _inboundPartitionEpoch integer Nonwrapping inbound packet invalidation generation.
--- @field private _peerPolicies table<string, SyncConditionerPeerPolicy> Address-keyed policy owners.
--- @field private _peerOrder table<integer, SyncConditionerPeerPolicy|false> Policy insertion order.
--- @field private _pendingPolicy SyncConditionerPeerPolicy|false Admitted but uncommitted policy.
--- @field private _maximumPeerPolicies integer Finite local policy owner ceiling.
--- @field private _peerPolicyCount integer Number of policy slots allocated over wrapper lifetime.
--- @field private _peerPolicyLive integer Number of live policy reservations.
--- @field private _peerCloseIndex integer Next policy owner to retire during close.
--- @field private _peerRevision integer Nonwrapping policy-transition generation.
--- @field private _peerEmptyRevision integer Latest qualified empty-poll generation.
--- @field private _policyAdmitting boolean Whether a peer-policy transition is in progress.
--- @field private _currentTime number|false Last guarded time sample, false before the first.
--- @field private _randomState integer Park-Miller state, never shared with global random state.
--- @field private _nextSequence integer Stable heap tie-break sequence.
--- @field private _maximumQueuedDatagrams integer Local maximum retained packet copies.
--- @field private _maximumQueuedBytes integer Local maximum reserved payload bytes.
--- @field private _maximumDatagramBytes integer Maximum opaque datagram size.
--- @field private _maximumWorkPerUpdate integer Maximum upstream I/O/accounting operations per update.
--- @field private _delayMilliseconds integer Fixed one-way baseline delay.
--- @field private _jitterMilliseconds integer Maximum symmetric seeded jitter.
--- @field private _lossPerMillion integer Per-packet drop probability in millionths.
--- @field private _outboundDropAboveBytes integer Outbound payload size above which packets are lost.
--- @field private _inboundDropAboveBytes integer Inbound payload size above which packets are lost.
--- @field private _outboundLossScript SyncConditionerScript|false Fixed outbound packet loss script.
--- @field private _inboundLossScript SyncConditionerScript|false Fixed inbound packet loss script.
--- @field private _outboundLossWindows SyncConditionerLossWindow[]|false Fixed outbound timed loss windows.
--- @field private _inboundLossWindows SyncConditionerLossWindow[]|false Fixed inbound timed loss windows.
--- @field private _outboundDelayWindows SyncConditionerDelayWindow[]|false Fixed outbound timed delay windows.
--- @field private _inboundDelayWindows SyncConditionerDelayWindow[]|false Fixed inbound timed delay windows.
--- @field private _outboundDuplicateScript SyncConditionerScript|false Fixed outbound duplication script.
--- @field private _inboundDuplicateScript SyncConditionerScript|false Fixed inbound duplication script.
--- @field private _outboundReorderScript SyncConditionerScript|false Fixed outbound early-release script.
--- @field private _inboundReorderScript SyncConditionerScript|false Fixed inbound early-release script.
--- @field private _outboundDelayScript SyncConditionerDelayScript|false Fixed outbound delay script.
--- @field private _inboundDelayScript SyncConditionerDelayScript|false Fixed inbound delay script.
--- @field private _sendErrorScript SyncConditionerScript|false Fixed upstream-send attempt fault script.
--- @field private _sendUncertainScript SyncConditionerScript|false Fixed post-submission uncertainty script.
--- @field private _receiveErrorScript SyncConditionerScript|false Fixed upstream-receive poll fault script.
--- @field private _duplicatePerMillion integer Per-packet extra-copy probability in millionths.
--- @field private _reorderPerMillion integer Per-packet early-release probability in millionths.
--- @field private _reorderWindowMilliseconds integer Maximum seeded early-release adjustment.
--- @field private _queuedDatagrams integer Reserved packet-copy slots across both queues.
--- @field private _queuedBytes integer Reserved payload bytes across both queues.
--- @field private _conditionMetrics table<string, integer> Saturating outcomes specific to conditioning.
--- @field private _updating boolean Whether bounded update work is active.
--- @field private _admitting boolean Whether send admission/time sampling is active.
--- @field private _receiving boolean Whether one queued receive is being retired.
--- @field private _binding boolean Whether the upstream bind operation is active.
--- @field private _preferSend boolean Whether a due outbound send wins the next fair I/O choice.
--- @field private _interrupted boolean Whether packet work is explicitly paused.
--- @field private _closeInProgress boolean Whether cleanup is fencing reentrant close.
--- @field private _maximumSequence integer Lifetime heap tie-break ceiling.
--- @field private _disposed boolean Whether wrapper resources have retired.
--- @field private _randomModulus integer Park-Miller modulus.
--- @field private _randomMultiplier integer Park-Miller multiplier.
--- @field private _probabilityScale integer Per-million probability scale.
--- @field private _maximumDelayMilliseconds integer Hard configured delay/jitter ceiling.
--- @diagnostic disable-next-line: assign-type-mismatch
local NetworkConditioner = Class.define("SyncNetworkConditioner", Transport)
NetworkConditioner._maximumSequence = 281474976710655
NetworkConditioner._randomModulus = 2147483647
NetworkConditioner._randomMultiplier = 48271
NetworkConditioner._probabilityScale = 1000000
NetworkConditioner._maximumDelayMilliseconds = 60000

--- Identifies a recoverable partial owner returned by failed construction cleanup.
--- @param value any Candidate thrown construction value.
--- @return boolean valid Whether value retains a conditioner cleanup owner.
function NetworkConditioner.isConstructionFailure(value)
    return Class.isInstance(value, ConstructionFailure)
end

--- Checks a bounded finite integer option without coercion.
--- @param value any Candidate numeric option.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether value is an integer in the requested range.
function NetworkConditioner._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum
        and value % 1 == 0
end

--- Copies a bounded packet-ordinal pattern without retaining caller data.
--- @param script table? Plain mask, length and optional cycles; nil disables the script.
--- @param errorCode string Stable rejection code for this script kind.
--- @return SyncConditionerScript|false selection Independent script, or false when disabled.
function NetworkConditioner._copyScript(script, errorCode)
    if script == nil then return false end
    assert(type(script) == "table" and getmetatable(script) == nil, errorCode)
    for key in next, script do
        assert(key == "mask" or key == "length" or key == "cycles", errorCode)
    end
    local length, cycles = script.length, script.cycles
    if cycles == nil then cycles = 1 end
    assert(NetworkConditioner._integer(length, 1, 48)
        and NetworkConditioner._integer(cycles, 1, 1000000)
        and NetworkConditioner._integer(script.mask, 0, 2 ^ length - 1),
        errorCode)
    return { mask = script.mask, length = length, remaining = cycles, position = 0 }
end

--- Consumes one eligible packet decision without advancing the seeded random stream.
--- @param script SyncConditionerScript|false Direction-local script.
--- @return boolean selected Whether this decision selects the packet.
function NetworkConditioner._scriptDecision(script)
    if not script or script.remaining == 0 then return false end
    local selected = math.floor(script.mask / 2 ^ script.position) % 2 == 1
    script.position = script.position + 1
    if script.position == script.length then
        script.position = 0
        script.remaining = script.remaining - 1
    end
    return selected
end

--- Copies ordered, non-overlapping absolute-time windows without retaining caller data.
--- @param windows table? Plain dense array of time windows, or nil to disable.
--- @param delay boolean Whether each window requires a millisecond delay.
--- @return SyncConditionerLossWindow[]|SyncConditionerDelayWindow[]|false selection Independent windows or false.
function NetworkConditioner._copyWindows(windows, delay)
    if windows == nil then return false end
    local code = delay and "invalid_conditioner_delay_windows" or "invalid_conditioner_loss_windows"
    assert(type(windows) == "table" and getmetatable(windows) == nil, code)
    local length = #windows
    assert(NetworkConditioner._integer(length, 1, 48), code)
    for key in next, windows do
        assert(NetworkConditioner._integer(key, 1, length), code)
    end
    local copy, previousFinish = {}, 0
    local horizon = Limits.bootstrap():get("clockSeconds")
    for index = 1, length do
        local window = windows[index]
        assert(type(window) == "table" and getmetatable(window) == nil, code)
        for key in next, window do
            assert(key == "start" or key == "finish" or (delay and key == "milliseconds"), code)
        end
        local start, finish = window.start, window.finish
        assert(type(start) == "number" and type(finish) == "number"
            and start >= previousFinish and start < finish and finish <= horizon, code)
        if delay then
            assert(NetworkConditioner._integer(window.milliseconds, 0,
                NetworkConditioner._maximumDelayMilliseconds), code)
            copy[index] = { start = start, finish = finish, milliseconds = window.milliseconds }
        else
            copy[index] = { start = start, finish = finish }
        end
        previousFinish = finish
    end
    return copy
end

--- Copies a finite dense sequence of per-packet delay overrides.
--- @param script table? Plain values array and optional cycles; nil disables scripted delay.
--- @return SyncConditionerDelayScript|false selection Independent script, or false when disabled.
function NetworkConditioner._copyDelayScript(script)
    if script == nil then return false end
    local code = "invalid_conditioner_delay_script"
    assert(type(script) == "table" and getmetatable(script) == nil, code)
    for key in next, script do assert(key == "values" or key == "cycles", code) end
    local values, cycles = script.values, script.cycles
    if cycles == nil then cycles = 1 end
    assert(type(values) == "table" and getmetatable(values) == nil
        and NetworkConditioner._integer(cycles, 1, 1000000), code)
    local length = #values
    assert(NetworkConditioner._integer(length, 1, 48), code)
    local copy = {}
    for key, value in next, values do
        assert(NetworkConditioner._integer(key, 1, length)
            and NetworkConditioner._integer(value, 0, NetworkConditioner._maximumDelayMilliseconds), code)
    end
    for index = 1, length do
        assert(NetworkConditioner._integer(values[index], 0, NetworkConditioner._maximumDelayMilliseconds), code)
        copy[index] = values[index]
    end
    return { values = copy, length = length, remaining = cycles, position = 0 }
end

--- Consumes one delay override without consuming a seeded random roll.
--- @param script SyncConditionerDelayScript|false Direction-local delay sequence.
--- @return integer? milliseconds Next override, or nil after exhaustion.
function NetworkConditioner._delayDecision(script)
    if not script or script.remaining == 0 then return nil end
    local milliseconds = script.values[script.position + 1]
    script.position = script.position + 1
    if script.position == script.length then
        script.position = 0
        script.remaining = script.remaining - 1
    end
    return milliseconds
end

--- Validates and constructs an optional bounded payload-byte rate gate.
--- @param rate any Configured integer bytes per second, or nil when disabled.
--- @param burst any Configured integer byte burst, or nil when disabled.
--- @param minimumBurst integer Maximum permitted datagram size.
--- @return SyncConditionerByteRate|false gate New full gate, or false when disabled.
function NetworkConditioner._byteRate(rate, burst, minimumBurst)
    if rate == nil and burst == nil then return false end
    local rateCeiling = Limits.bootstrap():get("sequenceValue")
    local burstCeiling = Limits.bootstrap():get("transportQueuedBytes")
    assert(NetworkConditioner._integer(rate, 1, rateCeiling)
        and NetworkConditioner._integer(burst, minimumBurst, burstCeiling),
        "invalid_conditioner_bandwidth")
    return { rate = rate, burst = burst, credit = burst, last = false }
end

--- Refills a gate from the update's trusted observation without reading another clock.
--- @param gate SyncConditionerByteRate|false Optional direction gate.
--- @param now number Guarded nondecreasing update time in seconds.
--- @return nil
function NetworkConditioner._refillByteRate(gate, now)
    if not gate then return end
    if gate.last then
        local elapsed = now - gate.last
        local missing = gate.burst - gate.credit
        if elapsed >= missing / gate.rate then
            gate.credit = gate.burst
        else
            gate.credit = math.min(gate.burst, gate.credit + elapsed * gate.rate)
        end
    end
    gate.last = now
end

--- Orders scheduled packets by deadline, then by a never-wrapped insertion sequence.
--- @param left table<string, any> First queued event.
--- @param right table<string, any> Second queued event.
--- @return boolean before Whether left has the earlier stable heap position.
function NetworkConditioner._before(left, right)
    return left.dueAt < right.dueAt
        or (left.dueAt == right.dueAt and left.sequence < right.sequence)
end

--- Inserts one bounded event into a binary min-heap.
--- @param heap table<integer, table<string, any>> Owned event heap.
--- @param entry table<string, any> Fully admitted event.
--- @return nil
function NetworkConditioner._heapPush(heap, entry)
    local index = #heap + 1
    heap[index] = entry
    while index > 1 do
        local parent = math.floor(index / 2)
        if not NetworkConditioner._before(entry, heap[parent]) then break end
        heap[index] = heap[parent]
        index = parent
    end
    heap[index] = entry
end

--- Removes one minimum event from a nonempty binary min-heap.
--- @param heap table<integer, table<string, any>> Owned event heap.
--- @return table<string, any> entry Former minimum event.
function NetworkConditioner._heapPop(heap)
    local first = heap[1]
    local last = table.remove(heap)
    if #heap > 0 then
        local index = 1
        while true do
            local left = index * 2
            if left > #heap then break end
            local right = left + 1
            local child = right <= #heap and NetworkConditioner._before(heap[right], heap[left])
                and right or left
            if not NetworkConditioner._before(heap[child], last) then break end
            heap[index] = heap[child]
            index = child
        end
        heap[index] = last
    end
    return first
end

--- Releases one event capability without losing it when the budget rejects cleanup.
--- @param reservation SyncReservation? Retained queue charge; nil is already released.
--- @return boolean released Whether the budget accepted release.
function NetworkConditioner._release(reservation)
    if reservation == nil then return true end
    local called, result = pcall(reservation.release, reservation)
    return called and result ~= nil and result.ok
end

--- Constructs a wrapper that borrows its clock and budget, and owns its transport by default.
--- @param self SyncNetworkConditioner Concrete class receiver.
--- @param options table Transport, clock, budget, seed, finite queue/work bounds and conditions.
--- @return SyncNetworkConditioner conditioner Unbound or already-bound conditioned transport.
function NetworkConditioner:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_conditioner_options")
    for key in next, options do
        assert(key == "transport" or key == "clock" or key == "budget" or key == "logger"
            or key == "ownsTransport" or key == "seed" or key == "maximumDatagramBytes"
            or key == "maximumQueuedDatagrams" or key == "maximumQueuedBytes"
            or key == "maximumWorkPerUpdate" or key == "delayMilliseconds"
            or key == "jitterMilliseconds" or key == "lossPerMillion"
            or key == "duplicatePerMillion" or key == "reorderPerMillion"
            or key == "reorderWindowMilliseconds"
            or key == "outboundBytesPerSecond" or key == "outboundBurstBytes"
            or key == "inboundBytesPerSecond" or key == "inboundBurstBytes"
            or key == "outboundDropAboveBytes" or key == "inboundDropAboveBytes"
            or key == "outboundLossScript" or key == "inboundLossScript"
            or key == "outboundLossWindows" or key == "inboundLossWindows"
            or key == "outboundDelayWindows" or key == "inboundDelayWindows"
            or key == "outboundDuplicateScript" or key == "inboundDuplicateScript"
            or key == "outboundReorderScript" or key == "inboundReorderScript"
            or key == "outboundDelayScript" or key == "inboundDelayScript"
            or key == "sendErrorScript" or key == "sendUncertainScript" or key == "receiveErrorScript"
            or key == "maximumPeerPolicies",
            "invalid_conditioner_option")
    end
    local transport = Transport.validate(options.transport)
    if transport._state == "bound" then
        assert(Address.isAddress(transport._localAddress)
            and transport._localAddress.port ~= 0, "invalid_conditioner_bound_address")
    end
    local source = Clock.validate(options.clock)
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_conditioner_budget")
    local budgetLimits = options.budget:getLimits()
    assert(budgetLimits:has("items") and budgetLimits:has("bytes"),
        "conditioner_budget_requires_items_and_bytes")

    local maximumDatagramBytes = options.maximumDatagramBytes
    if maximumDatagramBytes == nil then maximumDatagramBytes = transport._maximumDatagramBytes end
    assert(NetworkConditioner._integer(transport._maximumDatagramBytes, 1,
        Limits.bootstrap():get("bootstrapDatagramBytes"))
        and NetworkConditioner._integer(maximumDatagramBytes, 1,
        Limits.bootstrap():get("bootstrapDatagramBytes"))
        and maximumDatagramBytes <= transport._maximumDatagramBytes,
        "invalid_conditioner_datagram_limit")
    local outboundDropAboveBytes = options.outboundDropAboveBytes
    if outboundDropAboveBytes == nil then outboundDropAboveBytes = maximumDatagramBytes end
    local inboundDropAboveBytes = options.inboundDropAboveBytes
    if inboundDropAboveBytes == nil then inboundDropAboveBytes = maximumDatagramBytes end
    assert(NetworkConditioner._integer(outboundDropAboveBytes, 0, maximumDatagramBytes)
        and NetworkConditioner._integer(inboundDropAboveBytes, 0, maximumDatagramBytes),
        "invalid_conditioner_size_threshold")
    local outboundLossScript = NetworkConditioner._copyScript(options.outboundLossScript,
        "invalid_conditioner_loss_script")
    local inboundLossScript = NetworkConditioner._copyScript(options.inboundLossScript,
        "invalid_conditioner_loss_script")
    local outboundLossWindows = NetworkConditioner._copyWindows(options.outboundLossWindows, false)
    local inboundLossWindows = NetworkConditioner._copyWindows(options.inboundLossWindows, false)
    local outboundDelayWindows = NetworkConditioner._copyWindows(options.outboundDelayWindows, true)
    local inboundDelayWindows = NetworkConditioner._copyWindows(options.inboundDelayWindows, true)
    local outboundDuplicateScript = NetworkConditioner._copyScript(options.outboundDuplicateScript,
        "invalid_conditioner_duplicate_script")
    local inboundDuplicateScript = NetworkConditioner._copyScript(options.inboundDuplicateScript,
        "invalid_conditioner_duplicate_script")
    local outboundReorderScript = NetworkConditioner._copyScript(options.outboundReorderScript,
        "invalid_conditioner_reorder_script")
    local inboundReorderScript = NetworkConditioner._copyScript(options.inboundReorderScript,
        "invalid_conditioner_reorder_script")
    local outboundDelayScript = NetworkConditioner._copyDelayScript(options.outboundDelayScript)
    local inboundDelayScript = NetworkConditioner._copyDelayScript(options.inboundDelayScript)
    local sendErrorScript = NetworkConditioner._copyScript(options.sendErrorScript,
        "invalid_conditioner_error_script")
    local sendUncertainScript = NetworkConditioner._copyScript(options.sendUncertainScript,
        "invalid_conditioner_error_script")
    local receiveErrorScript = NetworkConditioner._copyScript(options.receiveErrorScript,
        "invalid_conditioner_error_script")
    local outboundRate = NetworkConditioner._byteRate(
        options.outboundBytesPerSecond, options.outboundBurstBytes, maximumDatagramBytes)
    local inboundRate = NetworkConditioner._byteRate(
        options.inboundBytesPerSecond, options.inboundBurstBytes, maximumDatagramBytes)
    local maximumQueuedDatagrams = options.maximumQueuedDatagrams
    if maximumQueuedDatagrams == nil then
        maximumQueuedDatagrams = Limits.bootstrap():get("transportQueuedDatagrams")
    end
    local maximumQueuedBytes = options.maximumQueuedBytes
    if maximumQueuedBytes == nil then maximumQueuedBytes = Limits.bootstrap():get("transportQueuedBytes") end
    local maximumWorkPerUpdate = options.maximumWorkPerUpdate
    if maximumWorkPerUpdate == nil then maximumWorkPerUpdate = 32 end
    assert(NetworkConditioner._integer(maximumQueuedDatagrams, 1,
        Limits.bootstrap():get("transportQueuedDatagrams")), "invalid_conditioner_queue_limit")
    assert(NetworkConditioner._integer(maximumQueuedBytes, 0,
        Limits.bootstrap():get("transportQueuedBytes")), "invalid_conditioner_queue_limit")
    assert(NetworkConditioner._integer(maximumWorkPerUpdate, 1,
        Limits.bootstrap():get("transportQueuedDatagrams")), "invalid_conditioner_work_limit")
    local maximumPeerPolicies = options.maximumPeerPolicies
    if maximumPeerPolicies == nil then maximumPeerPolicies = Limits.bootstrap():get("transportEndpoints") end
    assert(NetworkConditioner._integer(maximumPeerPolicies, 0,
        Limits.bootstrap():get("transportEndpoints")), "invalid_conditioner_peer_policy_limit")

    local delayMilliseconds = options.delayMilliseconds
    if delayMilliseconds == nil then delayMilliseconds = 0 end
    local jitterMilliseconds = options.jitterMilliseconds
    if jitterMilliseconds == nil then jitterMilliseconds = 0 end
    local lossPerMillion = options.lossPerMillion
    if lossPerMillion == nil then lossPerMillion = 0 end
    local duplicatePerMillion = options.duplicatePerMillion
    if duplicatePerMillion == nil then duplicatePerMillion = 0 end
    local reorderPerMillion = options.reorderPerMillion
    if reorderPerMillion == nil then reorderPerMillion = 0 end
    local reorderWindowMilliseconds = options.reorderWindowMilliseconds
    if reorderWindowMilliseconds == nil then reorderWindowMilliseconds = 0 end
    assert(NetworkConditioner._integer(delayMilliseconds, 0,
        NetworkConditioner._maximumDelayMilliseconds), "invalid_conditioner_delay")
    assert(NetworkConditioner._integer(jitterMilliseconds, 0,
        NetworkConditioner._maximumDelayMilliseconds), "invalid_conditioner_jitter")
    assert(NetworkConditioner._integer(lossPerMillion, 0,
        NetworkConditioner._probabilityScale), "invalid_conditioner_probability")
    assert(NetworkConditioner._integer(duplicatePerMillion, 0,
        NetworkConditioner._probabilityScale), "invalid_conditioner_probability")
    assert(NetworkConditioner._integer(reorderPerMillion, 0,
        NetworkConditioner._probabilityScale), "invalid_conditioner_probability")
    assert(NetworkConditioner._integer(reorderWindowMilliseconds, 0,
        NetworkConditioner._maximumDelayMilliseconds), "invalid_conditioner_reorder_window")
    local seed = options.seed
    if seed == nil then seed = 1 end
    assert(NetworkConditioner._integer(seed, 1, NetworkConditioner._randomModulus - 1),
        "invalid_conditioner_seed")
    local ownsTransport = options.ownsTransport
    if ownsTransport == nil then ownsTransport = true end
    assert(type(ownsTransport) == "boolean", "invalid_conditioner_ownership")

    local conditioner = Transport._initialize(self, options.logger)
    conditioner._transport = transport
    conditioner._ownsTransport = ownsTransport
    conditioner._budget = options.budget
    conditioner._clock = nil
    conditioner._outbound, conditioner._inbound, conditioner._pending = {}, {}, false
    conditioner._outboundRate, conditioner._inboundRate = outboundRate, inboundRate
    conditioner._outboundPartition, conditioner._inboundPartition = false, false
    conditioner._inboundPartitionDrain = false
    conditioner._outboundPartitionEpoch, conditioner._inboundPartitionEpoch = 0, 0
    conditioner._peerPolicies, conditioner._peerOrder, conditioner._pendingPolicy = {}, {}, false
    conditioner._maximumPeerPolicies, conditioner._peerPolicyCount = maximumPeerPolicies, 0
    conditioner._peerPolicyLive, conditioner._peerCloseIndex = 0, 1
    conditioner._peerRevision, conditioner._peerEmptyRevision, conditioner._policyAdmitting = 0, 0, false
    conditioner._currentTime = false
    conditioner._randomState = seed
    conditioner._nextSequence = 1
    conditioner._maximumQueuedDatagrams = maximumQueuedDatagrams
    conditioner._maximumQueuedBytes = maximumQueuedBytes
    conditioner._maximumDatagramBytes = maximumDatagramBytes
    conditioner._maximumWorkPerUpdate = maximumWorkPerUpdate
    conditioner._delayMilliseconds = delayMilliseconds
    conditioner._jitterMilliseconds = jitterMilliseconds
    conditioner._lossPerMillion = lossPerMillion
    conditioner._outboundDropAboveBytes = outboundDropAboveBytes
    conditioner._inboundDropAboveBytes = inboundDropAboveBytes
    conditioner._outboundLossScript, conditioner._inboundLossScript = outboundLossScript, inboundLossScript
    conditioner._outboundLossWindows, conditioner._inboundLossWindows = outboundLossWindows, inboundLossWindows
    conditioner._outboundDelayWindows, conditioner._inboundDelayWindows = outboundDelayWindows, inboundDelayWindows
    conditioner._outboundDuplicateScript, conditioner._inboundDuplicateScript =
        outboundDuplicateScript, inboundDuplicateScript
    conditioner._outboundReorderScript, conditioner._inboundReorderScript =
        outboundReorderScript, inboundReorderScript
    conditioner._outboundDelayScript, conditioner._inboundDelayScript = outboundDelayScript, inboundDelayScript
    conditioner._sendErrorScript, conditioner._receiveErrorScript = sendErrorScript, receiveErrorScript
    conditioner._sendUncertainScript = sendUncertainScript
    conditioner._duplicatePerMillion = duplicatePerMillion
    conditioner._reorderPerMillion = reorderPerMillion
    conditioner._reorderWindowMilliseconds = reorderWindowMilliseconds
    conditioner._queuedDatagrams, conditioner._queuedBytes = 0, 0
    conditioner._conditionMetrics = {
        outboundLost = 0, inboundLost = 0, outboundDuplicates = 0, inboundDuplicates = 0,
        outboundReordered = 0, inboundReordered = 0, queueRejected = 0,
        workBudgetExhaustions = 0, droppedOnClose = 0, outboundAttempts = 0,
        inboundAdmissions = 0, upstreamSendFailures = 0, upstreamReceiveFailures = 0,
        outboundBandwidthDeferrals = 0, inboundBandwidthDeferrals = 0,
        outboundPartitionDrops = 0, inboundPartitionDrops = 0,
        outboundSizeDrops = 0, inboundSizeDrops = 0,
        outboundScriptDrops = 0, inboundScriptDrops = 0,
        outboundWindowDrops = 0, inboundWindowDrops = 0,
        outboundWindowDelays = 0, inboundWindowDelays = 0,
        outboundScriptDuplicates = 0, inboundScriptDuplicates = 0,
        outboundScriptReorders = 0, inboundScriptReorders = 0,
        outboundScriptDelays = 0, inboundScriptDelays = 0,
        scriptedSendErrors = 0, scriptedSendUncertain = 0, scriptedReceiveErrors = 0,
    }
    conditioner._updating, conditioner._admitting, conditioner._receiving = false, false, false
    conditioner._binding = false
    conditioner._preferSend, conditioner._interrupted = true, false
    conditioner._closeInProgress = false
    local clockCreated, guardedClock = pcall(GuardedClock.new, GuardedClock, {
        source = source, logger = conditioner.logger,
    })
    if not clockCreated then
        conditioner._transport, conditioner._ownsTransport, conditioner._budget = nil, false, nil
        local retired = conditioner:_retireLogger()
        if retired.ok then error("conditioner_clock_initialization_failed", 2) end
        error(ConstructionFailure:new("conditioner_clock_initialization_failed", conditioner), 0)
    end
    conditioner._clock = guardedClock
    if transport._state == "bound" then
        conditioner._state = "bound"
        conditioner._localAddress = transport._localAddress
    end

    return conditioner
end

--- Advances the private Park-Miller generator and returns a millionth-scale outcome roll.
--- @return integer roll Deterministic integer in the range 0..999999.
function NetworkConditioner:_randomRoll()
    self._randomState = (self._randomState * NetworkConditioner._randomMultiplier)
        % NetworkConditioner._randomModulus
    return math.floor((self._randomState - 1) * NetworkConditioner._probabilityScale
        / (NetworkConditioner._randomModulus - 1))
end

--- Finds the window containing a guarded sample without modifying the declaration.
--- @generic W:SyncConditionerLossWindow
--- @param windows W[]|false Ordered half-open windows.
--- @param now number Current guarded clock sample in seconds.
--- @return W? window Matching window, absent outside all windows.
function NetworkConditioner._findWindow(windows, now)
    if not windows then return nil end
    for index = 1, #windows do
        local window = windows[index]
        if now < window.start then return nil end
        if now < window.finish then return window end
    end
    return nil
end

--- Produces seeded loss, scripted/seeded duplication, jitter and reordering outcomes.
--- @param now number Guarded monotonic timestamp in seconds.
--- @param direction "outbound"|"inbound" Counter namespace.
--- @return boolean lost Whether the packet is deliberately discarded.
--- @return integer copies Number of queued copies when retained.
--- @return number dueAt Absolute monotonic release time.
function NetworkConditioner:_condition(now, direction)
    local script = self._inboundDuplicateScript
    if direction == "outbound" then script = self._outboundDuplicateScript end
    local scriptedDuplicate = NetworkConditioner._scriptDecision(script)
    script = self._inboundReorderScript
    if direction == "outbound" then script = self._outboundReorderScript end
    local scriptedReorder = NetworkConditioner._scriptDecision(script)
    local delayScript = self._inboundDelayScript
    if direction == "outbound" then delayScript = self._outboundDelayScript end
    local scriptedDelay = NetworkConditioner._delayDecision(delayScript)
    local lossRoll = self:_randomRoll()
    local duplicateRoll = self:_randomRoll()
    local jitterRoll = self:_randomRoll()
    local reorderRoll = self:_randomRoll()
    if lossRoll < self._lossPerMillion then
        self:_countOutcome(direction .. "Lost")
        self:_count("droppedDatagrams")
        return true, 0, now
    end

    local copies = (scriptedDuplicate or duplicateRoll < self._duplicatePerMillion) and 2 or 1
    if scriptedDuplicate then self:_countOutcome(direction .. "ScriptDuplicates") end
    if copies == 2 then self:_countOutcome(direction .. "Duplicates") end
    local jitterRange = self._jitterMilliseconds * 2 + 1
    local jitter = math.floor(jitterRoll * jitterRange
        / NetworkConditioner._probabilityScale) - self._jitterMilliseconds
    local delay = math.max(0, self._delayMilliseconds + jitter)
    local windows = self._inboundDelayWindows
    if direction == "outbound" then windows = self._outboundDelayWindows end
    local window = NetworkConditioner._findWindow(windows, now)
    if window then
        delay = window.milliseconds
        self:_countOutcome(direction .. "WindowDelays")
    elseif scriptedDelay ~= nil then
        delay = scriptedDelay
        self:_countOutcome(direction .. "ScriptDelays")
    end
    local reorderedDelay = math.max(0, delay - self._reorderWindowMilliseconds)
    local reordered = (scriptedReorder or reorderRoll < self._reorderPerMillion) and reorderedDelay < delay
    if reordered then
        delay = reorderedDelay
        self:_countOutcome(direction .. "Reordered")
        if scriptedReorder then self:_countOutcome(direction .. "ScriptReorders") end
    end
    local delaySeconds = delay / 1000
    if delaySeconds > Limits.bootstrap():get("clockSeconds") - now then
        return false, copies, math.huge
    end
    return false, copies, now + delaySeconds
end

--- Drops packets exceeding a direction's fixed payload threshold before seeded decisions.
--- @param datagram string Validated opaque payload.
--- @param direction "outbound"|"inbound" Counter and threshold namespace.
--- @return boolean dropped Whether the size rule discarded this packet.
function NetworkConditioner:_dropOversized(datagram, direction)
    local threshold = direction == "outbound" and self._outboundDropAboveBytes
        or self._inboundDropAboveBytes
    if #datagram <= threshold then return false end
    self:_countOutcome(direction .. "SizeDrops")
    self:_count("droppedDatagrams")
    return true
end

--- Drops a packet within a configured absolute-clock window without consuming script decisions.
--- @param now number Current guarded clock sample in seconds.
--- @param direction "outbound"|"inbound" Counter and window namespace.
--- @return boolean dropped Whether the current time selects this packet.
function NetworkConditioner:_dropWindow(now, direction)
    local windows = self._inboundLossWindows
    if direction == "outbound" then windows = self._outboundLossWindows end
    if not NetworkConditioner._findWindow(windows, now) then return false end
    self:_countOutcome(direction .. "WindowDrops")
    self:_count("droppedDatagrams")
    return true
end

--- Applies the next direction-local scripted loss decision after partition and size checks.
--- @param direction "outbound"|"inbound" Counter and script namespace.
--- @return boolean dropped Whether the script discarded this packet.
function NetworkConditioner:_dropScripted(direction)
    local script = self._inboundLossScript
    if direction == "outbound" then script = self._outboundLossScript end
    if not NetworkConditioner._scriptDecision(script) then return false end
    self:_countOutcome(direction .. "ScriptDrops")
    self:_count("droppedDatagrams")
    return true
end

--- Samples the owned guard once and caches the trusted monotonic value.
--- @return number? now Valid nondecreasing observation, absent after a source failure.
--- @return string? reason Stable clock failure, absent on success.
function NetworkConditioner:_sampleTime()
    local clock = assert(self._clock, "conditioner_clock_missing")
    local now = clock:now()
    if now == nil then return nil, "clock_failed" end
    self._currentTime = now
    return now
end

--- Admits a packet event atomically against local bounds and its caller-owned budget.
--- @param heap table<integer, table<string, any>> Destination event heap.
--- @param datagram string Opaque admitted bytes.
--- @param address SyncAddress Peer address.
--- @param copies integer Number of retained packet copies.
--- @param dueAt number Absolute release time.
--- @param direction "outbound"|"inbound" Event direction.
--- @param partitionEpoch integer Directional generation captured before admission.
--- @param peerEpoch integer Peer-specific generation captured before admission.
--- @return boolean admitted Whether all requested copies were admitted.
--- @return string? reason Stable queue/sequence refusal, absent on admission.
function NetworkConditioner:_enqueue(heap, datagram, address, copies, dueAt, direction, partitionEpoch, peerEpoch)
    local chargeBytes = #datagram * copies
    if dueAt > Limits.bootstrap():get("clockSeconds") then
        return false, "deadline_out_of_range"
    end
    if self._nextSequence > NetworkConditioner._maximumSequence then
        return false, "conditioner_sequence_exhausted"
    end
    if copies > self._maximumQueuedDatagrams - self._queuedDatagrams
        or chargeBytes > self._maximumQueuedBytes - self._queuedBytes then
        return false, "queue_full"
    end
    local staged = {}
    for index = 1, #heap do staged[index] = heap[index] end
    local entry = {
        datagram = datagram, address = address, dueAt = dueAt, sequence = self._nextSequence,
        copiesRemaining = copies, chargeDatagrams = copies, chargeBytes = chargeBytes,
        direction = direction, partitionEpoch = partitionEpoch, peerEpoch = peerEpoch, reservation = false,
    }
    local called, admission = pcall(Budget.reserve, self._budget, {
        items = copies, bytes = chargeBytes,
    })
    if not called or admission == nil or not admission.ok then return false, "queue_full" end
    entry.reservation = admission.value
    self._pending = entry
    self._queuedDatagrams = self._queuedDatagrams + copies
    self._queuedBytes = self._queuedBytes + chargeBytes
    NetworkConditioner._heapPush(staged, entry)
    if direction == "outbound" then self._outbound = staged else self._inbound = staged end
    self._pending = false
    self._nextSequence = self._nextSequence + 1
    return true
end

--- Removes an event after its reservation has been released.
--- @param heap table<integer, table<string, any>> Owning event heap.
--- @param entry table<string, any> Expected heap minimum.
--- @return nil
function NetworkConditioner:_removeEntry(heap, entry)
    assert(heap[1] == entry, "conditioner_heap_owner_mismatch")
    local staged = {}
    for index = 1, #heap do staged[index] = heap[index] end
    NetworkConditioner._heapPop(staged)
    if heap == self._outbound then self._outbound = staged else self._inbound = staged end
    self._queuedDatagrams = self._queuedDatagrams - entry.chargeDatagrams
    self._queuedBytes = self._queuedBytes - entry.chargeBytes
end

--- Saturates one condition-specific counter without wrapping.
--- @param name string Existing condition counter name.
--- @return nil
function NetworkConditioner:_countOutcome(name)
    local value = assert(self._conditionMetrics[name], "unknown_conditioner_counter")
    if value < Transport._counterMaximum then self._conditionMetrics[name] = value + 1 end
end

--- Counts one deliberate directional partition drop without changing random state.
--- @param direction "outbound"|"inbound" Drop counter namespace.
--- @return nil
function NetworkConditioner:_countPartitionDrop(direction)
    self:_countOutcome(direction .. "PartitionDrops")
    self:_count("droppedDatagrams")
end

--- Reads a peer-specific directional generation without creating a policy owner.
--- @param address SyncAddress Peer endpoint.
--- @param direction "outbound"|"inbound" Direction to inspect.
--- @return integer epoch Current peer generation, zero without a policy.
function NetworkConditioner:_peerEpoch(address, direction)
    local policy = self._peerPolicies[address.key]
    if not policy then return 0 end
    if direction == "outbound" then return policy.outboundEpoch end
    return policy.inboundEpoch
end

--- Checks a peer policy and its conservative inbound healing barrier.
--- @param address SyncAddress Peer endpoint.
--- @param direction "outbound"|"inbound" Direction to inspect.
--- @return boolean blocked Whether the peer's traffic must be dropped.
function NetworkConditioner:_peerBlocked(address, direction)
    local policy = self._peerPolicies[address.key]
    if not policy then return false end
    if direction == "outbound" then return policy.outbound end
    return policy.inbound or policy.healRevision > self._peerEmptyRevision
end

--- Tests whether a queued event belongs to a now-invalid directional generation.
--- @param entry table<string, any> Queued event.
--- @param direction "outbound"|"inbound" Event direction.
--- @return boolean stale Whether the event must never be delivered.
function NetworkConditioner:_partitionStale(entry, direction)
    if direction == "outbound" then
        return self._outboundPartition or entry.partitionEpoch ~= self._outboundPartitionEpoch
            or entry.peerEpoch ~= self:_peerEpoch(entry.address, direction)
            or self:_peerBlocked(entry.address, direction)
    end
    return self._inboundPartition or entry.partitionEpoch ~= self._inboundPartitionEpoch
        or entry.peerEpoch ~= self:_peerEpoch(entry.address, direction)
        or self:_peerBlocked(entry.address, direction)
end

--- Retires one invalidated event without losing its reservation on failed release.
--- @param heap table<integer, table<string, any>> Event heap.
--- @param entry table<string, any> Heap minimum to discard.
--- @param direction "outbound"|"inbound" Drop counter namespace.
--- @return boolean removed Whether its reservation and heap entry were retired.
function NetworkConditioner:_discardPartitionEntry(heap, entry, direction)
    if not NetworkConditioner._release(entry.reservation) then return false end
    entry.reservation = nil
    while entry.copiesRemaining > 0 do
        self:_countPartitionDrop(direction)
        entry.copiesRemaining = entry.copiesRemaining - 1
    end
    self:_removeEntry(heap, entry)
    return true
end

--- Immediately sets a local all-peer directional partition without sampling time or polling.
--- @param direction "outbound"|"inbound" Direction to isolate.
--- @param blocked boolean Whether that direction is partitioned.
--- @return SyncResult result Success or explicit validation, lifecycle or generation failure.
function NetworkConditioner:setPartition(direction, blocked)
    if self._disposed or self._state == "closed" then return Result.failure("transport_closed") end
    if self._state == "closing" or self._state == "close_failed" then
        return Result.failure("conditioner_closing")
    end
    if (direction ~= "outbound" and direction ~= "inbound") or type(blocked) ~= "boolean" then
        return Result.failure("invalid_partition")
    end
    local current
    if direction == "outbound" then current = self._outboundPartition
    else current = self._inboundPartition end
    if current == blocked then return Result.success() end
    local epoch = direction == "outbound" and self._outboundPartitionEpoch or self._inboundPartitionEpoch
    if blocked then
        if epoch >= NetworkConditioner._maximumSequence then
            return Result.failure("partition_epoch_exhausted")
        end
        epoch = epoch + 1
    end
    if direction == "outbound" then
        self._outboundPartition, self._outboundPartitionEpoch = blocked, epoch
    else
        self._inboundPartition, self._inboundPartitionEpoch = blocked, epoch
        if not blocked then self._inboundPartitionDrain = true end
    end
    return Result.success()
end

--- Commits an admitted policy and its bounded staged indexes.
--- @param policy SyncConditionerPeerPolicy Admitted policy owner.
--- @param policies table<string, SyncConditionerPeerPolicy> Staged address index.
--- @param order table<integer, SyncConditionerPeerPolicy|false> Staged insertion order.
--- @return nil
function NetworkConditioner:_commitPeerPolicy(policy, policies, order)
    self._peerPolicies, self._peerOrder = policies, order
    self._peerPolicyCount = self._peerPolicyCount + 1
    self._peerPolicyLive = self._peerPolicyLive + 1
    policy.registered = true
end

--- Applies a validated peer transition, staging an accounted owner on first use.
--- @param address SyncAddress Valid peer endpoint.
--- @param direction "outbound"|"inbound" Direction to change.
--- @param blocked boolean Desired isolation state.
--- @return SyncResult result Transition outcome.
function NetworkConditioner:_setPeerPartition(address, direction, blocked)
    local key = address.key
    local policy = self._peerPolicies[key]
    if not policy and not blocked then return Result.success() end
    if policy and policy[direction] == blocked then return Result.success() end
    if self._peerRevision >= NetworkConditioner._maximumSequence then
        return Result.failure("peer_partition_revision_exhausted")
    end
    local epochName = direction == "outbound" and "outboundEpoch" or "inboundEpoch"
    if blocked and policy and policy[epochName] >= NetworkConditioner._maximumSequence then
        return Result.failure("partition_epoch_exhausted")
    end
    if not policy then
        if self._peerPolicyCount >= self._maximumPeerPolicies then
            return Result.failure("peer_policy_capacity")
        end
        policy = {
            address = address, reservation = false, outbound = false, inbound = false,
            outboundEpoch = 0, inboundEpoch = 0, healRevision = 0,
            slot = self._peerPolicyCount + 1, registered = false,
        }
        local stagedPolicies, stagedOrder = {}, {}
        for existingKey, existingPolicy in next, self._peerPolicies do
            stagedPolicies[existingKey] = existingPolicy
        end
        for index = 1, self._peerPolicyCount do stagedOrder[index] = self._peerOrder[index] end
        stagedPolicies[key] = policy
        stagedOrder[self._peerPolicyCount + 1] = policy
        local called, admission = pcall(Budget.reserve, self._budget, {
            items = 1, bytes = #key,
        })
        if not called or not admission or not admission.ok then
            return Result.failure("peer_policy_capacity")
        end
        policy.reservation = admission.value
        self._pendingPolicy = policy
        self:_commitPeerPolicy(policy, stagedPolicies, stagedOrder)
        self._pendingPolicy = false
    end
    self._peerRevision = self._peerRevision + 1
    if blocked then policy[epochName] = policy[epochName] + 1 end
    policy[direction] = blocked
    if direction == "inbound" and not blocked then policy.healRevision = self._peerRevision end
    return Result.success()
end

--- Copies a structurally valid peer value into the library's immutable address representation.
--- @param candidate any Candidate peer endpoint.
--- @return SyncAddress? address Valid copied endpoint, absent on validation failure.
function NetworkConditioner._normalizePeer(candidate)
    if not Address.isAddress(candidate) then return nil end
    local ip, port, key = candidate.ip, candidate.port, candidate.key
    local created, address = pcall(Address.new, Address, ip, port)
    if not created or address.port == 0 or address.key ~= key then return nil end
    return address
end

--- Immediately sets a finite, budgeted directional policy for one address.
--- @param address any Peer endpoint with a nonzero port.
--- @param direction "outbound"|"inbound" Direction to isolate.
--- @param blocked boolean Whether that peer direction is partitioned.
--- @return SyncResult result Success or explicit capacity, lifecycle or generation failure.
function NetworkConditioner:setPeerPartition(address, direction, blocked)
    if self._disposed or self._state == "closed" then return Result.failure("transport_closed") end
    if self._state == "closing" or self._state == "close_failed" then
        return Result.failure("conditioner_closing")
    end
    if self._policyAdmitting then return Result.failure("peer_partition_in_use") end
    if (direction ~= "outbound" and direction ~= "inbound") or type(blocked) ~= "boolean" then
        return Result.failure("invalid_partition")
    end
    self._policyAdmitting = true
    local valid, normalized = pcall(NetworkConditioner._normalizePeer, address)
    if not valid or not normalized then
        self._policyAdmitting = false
        return Result.failure("invalid_partition")
    end
    local called, result = pcall(self._setPeerPartition, self, normalized, direction, blocked)
    self._policyAdmitting = false
    if called then return result end
    self._state = "close_failed"
    return Result.failure("conditioner_operation_failed")
end

--- Copies a peer's logical partition flags and inbound healing state without sampling time.
--- @param address any Peer endpoint with a nonzero port.
--- @return SyncResult result Independent state snapshot or explicit lifecycle/validation failure.
function NetworkConditioner:getPeerPartition(address)
    if self._disposed or self._state == "closed" then return Result.failure("transport_closed") end
    if self._state == "closing" or self._state == "close_failed" then
        return Result.failure("conditioner_closing")
    end
    if self._policyAdmitting then return Result.failure("peer_partition_in_use") end
    self._policyAdmitting = true
    local valid, normalized = pcall(NetworkConditioner._normalizePeer, address)
    self._policyAdmitting = false
    if not valid or not normalized then return Result.failure("invalid_partition") end
    local policy = self._peerPolicies[normalized.key]
    return Result.success({
        registered = policy ~= nil,
        outbound = policy and policy.outbound or false,
        inbound = policy and policy.inbound or false,
        inboundDraining = policy and policy.healRevision > self._peerEmptyRevision or false,
    })
end

--- Classifies a completed provider call without retrying malformed or ambiguous outcomes.
--- @param transport SyncTransport Wrapped provider.
--- @param entry table<string, any> Due queued event.
--- @return string outcome Accepted, rejected or uncertain submission.
--- @return string? reason Stable explicit provider rejection when available.
function NetworkConditioner._attemptSend(transport, entry)
    local sent = transport:send(entry.datagram, entry.address)
    if not Class.isInstance(sent, Result) or (sent.ok ~= true and sent.ok ~= false)
        or (sent.ok and sent.value ~= #entry.datagram) then
        return "uncertain"
    end
    if not sent.ok then return "rejected", sent.error end
    return "accepted"
end

--- Binds the wrapper through its underlying transport without changing bind semantics.
--- @param host string Local host or address.
--- @param port integer Local port; zero requests an ephemeral port.
--- @return SyncResult result Underlying bound address or stable transport failure.
function NetworkConditioner:_bind(host, port)
    if self._state == "closing" or self._state == "close_failed" then
        return Result.failure("conditioner_closing")
    end
    if self._disposed or self._state == "closed" then return Result.failure("transport_closed") end
    if self._state ~= "new" then return Result.failure("already_bound") end
    self._state = "opening"
    local called, result = pcall(self._transport.bind, self._transport, host, port)
    if not called or not Class.isInstance(result, Result)
        or (result.ok ~= true and result.ok ~= false)
        or (result.ok and (not Address.isAddress(result.value) or result.value.port == 0)) then
        self._state = "close_failed"
        return Result.failure("upstream_bind_uncertain")
    end
    if not result.ok then
        self._state = self._transport._state == "new" and "new" or "close_failed"
        return result
    end
    self._localAddress = result.value
    self._state = "bound"
    return result
end

--- Fences bind callbacks and treats unexpected provider-result faults as uncertain.
--- @param host string Local host or address.
--- @param port integer Local port; zero requests an ephemeral port.
--- @return SyncResult result Bound address, failure, or uncertain fenced bind.
function NetworkConditioner:bind(host, port)
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return Result.failure("conditioner_in_use")
    end
    self._binding = true
    local called, result = pcall(self._bind, self, host, port)
    self._binding = false
    if called then return result end
    if self._state == "opening" then
        self._state = "close_failed"
        return Result.failure("upstream_bind_uncertain")
    end
    self._state = "close_failed"
    return Result.failure("conditioner_operation_failed")
end

--- Admits one outbound datagram for later bounded update work.
--- @param datagram any Candidate immutable byte string.
--- @param address SyncAddress Destination endpoint.
--- @return SyncResult result Locally admitted byte count or explicit validation/backpressure failure.
function NetworkConditioner:_send(datagram, address)
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return Result.failure("conditioner_in_use")
    end
    if self._state == "closing" or self._state == "close_failed" then
        return Result.failure("conditioner_closing")
    end
    if self._interrupted then return Result.failure("conditioner_interrupted") end
    if self._disposed or self._state ~= "bound" then return Result.failure("transport_not_bound") end
    local valid, reason = Transport._validateDatagram(datagram, self._maximumDatagramBytes)
    if not valid then
        self:_count("sendFailures")
        return Result.failure(reason)
    end
    self._admitting = true
    local addressValid, normalized = pcall(NetworkConditioner._normalizePeer, address)
    if not addressValid or not normalized then
        self._admitting = false
        self:_count("sendFailures")
        return Result.failure("invalid_address")
    end
    address = normalized
    local now = self:_sampleTime()
    if now == nil then
        self._admitting = false
        self:_count("sendFailures")
        return Result.failure("clock_failed")
    end
    if self._interrupted then
        self._admitting = false
        return Result.failure("conditioner_interrupted")
    end
    if self._outboundPartition or self:_peerBlocked(address, "outbound") then
        self:_countPartitionDrop("outbound")
        self:_count("sentDatagrams")
        self._admitting = false
        return Result.success(#datagram)
    end
    if self:_dropOversized(datagram, "outbound") or self:_dropWindow(now, "outbound")
        or self:_dropScripted("outbound") then
        self:_count("sentDatagrams")
        self._admitting = false
        return Result.success(#datagram)
    end
    local partitionEpoch = self._outboundPartitionEpoch
    local peerEpoch = self:_peerEpoch(address, "outbound")
    local lost, copies, dueAt = self:_condition(now, "outbound")
    if lost then
        self:_count("sentDatagrams")
        self._admitting = false
        return Result.success(#datagram)
    end
    local admitted, enqueueReason = self:_enqueue(
        self._outbound, datagram, address, copies, dueAt, "outbound", partitionEpoch, peerEpoch)
    self._admitting = false
    if not admitted then
        self:_countOutcome("queueRejected")
        self:_count("sendFailures")
        return Result.failure(enqueueReason)
    end
    self:_count("sentDatagrams")
    return Result.success(#datagram)
end

--- Returns one due conditioned datagram without polling or advancing the clock.
--- @return string? datagram One opaque incoming datagram, absent when none is due.
--- @return SyncAddress? address Source endpoint when a datagram is returned.
--- @return string? reason Stable interruption, lifecycle, clock or cleanup failure.
function NetworkConditioner:_receive()
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return nil, nil, "conditioner_in_use"
    end
    if self._state == "closing" or self._state == "close_failed" then
        return nil, nil, "conditioner_closing"
    end
    if self._interrupted then return nil, nil, "conditioner_interrupted" end
    if self._disposed or self._state ~= "bound" then
        self:_count("receiveFailures")
        return nil, nil, "transport_not_bound"
    end
    if self._clock:getFault() then
        self:_count("receiveFailures")
        return nil, nil, "clock_failed"
    end
    if self._currentTime == false then return nil, nil, "clock_uninitialized" end
    local entry = self._inbound[1]
    if entry == nil then return nil, nil end
    if self:_partitionStale(entry, "inbound") then
        self._receiving = true
        if not self:_discardPartitionEntry(self._inbound, entry, "inbound") then
            self._receiving = false
            self:_count("receiveFailures")
            return nil, nil, "reservation_release_failed"
        end
        self._receiving = false
        return nil, nil, "partition_dropped"
    end
    if entry.dueAt > self._currentTime then return nil, nil end
    local rate = self._inboundRate
    local size = #entry.datagram
    if rate and size > rate.credit then
        self:_countOutcome("inboundBandwidthDeferrals")
        return nil, nil, "bandwidth_limited"
    end
    self._receiving = true
    if entry.copiesRemaining == 1 and not NetworkConditioner._release(entry.reservation) then
        self._receiving = false
        self:_count("receiveFailures")
        return nil, nil, "reservation_release_failed"
    end
    if entry.copiesRemaining == 1 then entry.reservation = nil end
    if self:_partitionStale(entry, "inbound") then
        if not self:_discardPartitionEntry(self._inbound, entry, "inbound") then
            self._receiving = false
            self:_count("receiveFailures")
            return nil, nil, "reservation_release_failed"
        end
        self._receiving = false
        return nil, nil, "partition_dropped"
    end
    local datagram, address = entry.datagram, entry.address
    if rate then rate.credit = rate.credit - size end
    entry.copiesRemaining = entry.copiesRemaining - 1
    if entry.copiesRemaining == 0 then
        self:_removeEntry(self._inbound, entry)
    end
    self._receiving = false
    self:_count("receivedDatagrams")
    return datagram, address
end

--- Runs one finite, fair batch of upstream receive/send work at a guarded time sample.
--- @return SyncResult result Bounded work summary or an explicit upstream/queue failure.
function NetworkConditioner:_update()
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return Result.failure("conditioner_in_use")
    end
    if self._state == "closing" or self._state == "close_failed" then
        return Result.failure("conditioner_closing")
    end
    if self._interrupted then return Result.failure("conditioner_interrupted") end
    if self._disposed or self._state ~= "bound" then return Result.failure("transport_not_bound") end
    self._updating = true
    local now = self:_sampleTime()
    if now == nil then
        self._updating = false
        return Result.failure("clock_failed")
    end
    NetworkConditioner._refillByteRate(self._outboundRate, now)
    NetworkConditioner._refillByteRate(self._inboundRate, now)
    local work, receiveStopped, bandwidthBlocked = 0, false, false
    while work < self._maximumWorkPerUpdate and not self._interrupted do
        local entry = self._outbound[1]
        local incomingEntry = self._inbound[1]
        local staleIncoming = incomingEntry and self:_partitionStale(incomingEntry, "inbound")
        local staleOutgoing = entry and self:_partitionStale(entry, "outbound")
        local sendDue = entry ~= nil and entry.dueAt <= now and not staleOutgoing
        local sendBlocked = sendDue and entry.copiesRemaining > 0 and self._outboundRate
            and #entry.datagram > self._outboundRate.credit
        if sendBlocked and not bandwidthBlocked then
            bandwidthBlocked = true
            self:_countOutcome("outboundBandwidthDeferrals")
        end
        if staleIncoming then
            work = work + 1
            if not self:_discardPartitionEntry(self._inbound, incomingEntry, "inbound") then
                self._updating = false
                return Result.failure("reservation_release_failed")
            end
        elseif staleOutgoing then
            work = work + 1
            if not self:_discardPartitionEntry(self._outbound, entry, "outbound") then
                self._updating = false
                return Result.failure("reservation_release_failed")
            end
        elseif sendDue and entry.copiesRemaining == 0 then
            work = work + 1
            if not NetworkConditioner._release(entry.reservation) then
                self._updating = false
                return Result.failure("reservation_release_failed")
            end
            entry.reservation = nil
            self:_removeEntry(self._outbound, entry)
        elseif sendDue and not sendBlocked and (self._preferSend or receiveStopped) then
            work = work + 1
            if NetworkConditioner._scriptDecision(self._sendErrorScript) then
                self:_count("sendFailures")
                self:_countOutcome("upstreamSendFailures")
                self:_countOutcome("scriptedSendErrors")
                self._updating = false
                return Result.failure("upstream_send_failed", "scripted_send_error")
            end
            local rate = self._outboundRate
            local size = #entry.datagram
            local injectUncertain = NetworkConditioner._scriptDecision(self._sendUncertainScript)
            if rate then rate.credit = rate.credit - size end
            local called, outcome, reason = pcall(
                NetworkConditioner._attemptSend, self._transport, entry)
            if not called or outcome == "uncertain" then
                self:_count("sendFailures")
                self:_countOutcome("upstreamSendFailures")
                self._state = "close_failed"
                self._updating = false
                return Result.failure("upstream_send_uncertain")
            end
            if outcome == "rejected" then
                if rate then rate.credit = rate.credit + size end
                self:_count("sendFailures")
                self:_countOutcome("upstreamSendFailures")
                self._updating = false
                return Result.failure("upstream_send_failed", reason)
            end
            if injectUncertain then
                self:_count("sendFailures")
                self:_countOutcome("upstreamSendFailures")
                self:_countOutcome("scriptedSendUncertain")
                self._state = "close_failed"
                self._updating = false
                return Result.failure("upstream_send_uncertain")
            end
            self:_countOutcome("outboundAttempts")
            self._preferSend = false
            entry.copiesRemaining = entry.copiesRemaining - 1
            if entry.copiesRemaining == 0 then
                if not NetworkConditioner._release(entry.reservation) then
                    self._updating = false
                    return Result.failure("reservation_release_failed")
                end
                entry.reservation = nil
                self:_removeEntry(self._outbound, entry)
            end
        elseif not receiveStopped then
            work = work + 1
            if NetworkConditioner._scriptDecision(self._receiveErrorScript) then
                self:_count("receiveFailures")
                self:_countOutcome("upstreamReceiveFailures")
                self:_countOutcome("scriptedReceiveErrors")
                self._updating = false
                return Result.failure("upstream_receive_failed", "scripted_receive_error")
            end
            local incomingEpoch = self._inboundPartitionEpoch
            local incomingPartitioned = self._inboundPartition
            local incomingDraining = self._inboundPartitionDrain
            local incomingPeerRevision = self._peerRevision
            local called, datagram, address, reason = pcall(self._transport.receive, self._transport)
            if not called then
                self:_count("receiveFailures")
                self:_countOutcome("upstreamReceiveFailures")
                self._updating = false
                return Result.failure("upstream_receive_failed")
            end
            if datagram == nil then
                if reason ~= nil then
                    self:_count("receiveFailures")
                    self:_countOutcome("upstreamReceiveFailures")
                    self._updating = false
                    return Result.failure("upstream_receive_failed", reason)
                end
                if not incomingPartitioned and not self._inboundPartition
                    and incomingEpoch == self._inboundPartitionEpoch then
                    self._inboundPartitionDrain = false
                end
                if incomingEpoch == self._inboundPartitionEpoch
                    and incomingPeerRevision == self._peerRevision then
                    self._peerEmptyRevision = incomingPeerRevision
                end
                receiveStopped = true
                self._preferSend = true
            elseif type(datagram) ~= "string" or #datagram > self._maximumDatagramBytes then
                self:_count("receiveFailures")
                self:_countOutcome("upstreamReceiveFailures")
                self._updating = false
                return Result.failure("upstream_invalid_datagram")
            else
                local addressValid, normalized = pcall(NetworkConditioner._normalizePeer, address)
                if not addressValid or not normalized then
                    self:_count("receiveFailures")
                    self:_countOutcome("upstreamReceiveFailures")
                    self._updating = false
                    return Result.failure("upstream_invalid_address")
                end
                address = normalized
                if incomingPartitioned or incomingDraining or self._inboundPartition
                    or self._inboundPartitionDrain
                    or incomingEpoch ~= self._inboundPartitionEpoch
                    or incomingPeerRevision ~= self._peerRevision
                    or self:_peerBlocked(address, "inbound") then
                    self:_countPartitionDrop("inbound")
                elseif not self:_dropOversized(datagram, "inbound")
                    and not self:_dropWindow(now, "inbound") and not self:_dropScripted("inbound") then
                    local incomingPeerEpoch = self:_peerEpoch(address, "inbound")
                    local lost, copies, dueAt = self:_condition(now, "inbound")
                    if not lost then
                        local admitted, enqueueReason = self:_enqueue(
                            self._inbound, datagram, address, copies, dueAt, "inbound", incomingEpoch,
                            incomingPeerEpoch)
                        if not admitted then
                            self:_countOutcome("queueRejected")
                            self:_count("droppedDatagrams")
                            self._updating = false
                            return Result.failure(enqueueReason, { direction = "inbound" })
                        end
                        self:_countOutcome("inboundAdmissions")
                    end
                end
                self._preferSend = true
            end
        elseif sendDue and not sendBlocked then
            self._preferSend = true
        else
            break
        end
        if self._interrupted then break end
    end
    local exhausted = work >= self._maximumWorkPerUpdate
    if exhausted then self:_countOutcome("workBudgetExhaustions") end
    self._updating = false
    return Result.success({
        work = work, workBudgetExhausted = exhausted, interrupted = self._interrupted,
        queuedDatagrams = self._queuedDatagrams, queuedBytes = self._queuedBytes,
        outboundBandwidthBlocked = bandwidthBlocked,
    })
end

--- Admits a datagram while fencing unexpected failures for explicit cleanup.
--- @param datagram any Candidate immutable byte string.
--- @param address SyncAddress Destination endpoint.
--- @return SyncResult result Admission or fenced operation failure.
function NetworkConditioner:send(datagram, address)
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return Result.failure("conditioner_in_use")
    end
    local called, result = pcall(self._send, self, datagram, address)
    if called then return result end
    self._admitting = false
    self._state = "close_failed"
    return Result.failure("conditioner_operation_failed")
end

--- Returns one scheduled inbound datagram while fencing unexpected cleanup faults.
--- @return string? datagram Due opaque bytes.
--- @return SyncAddress? address Source endpoint.
--- @return string? reason Stable receive or fenced operation failure.
function NetworkConditioner:receive()
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return nil, nil, "conditioner_in_use"
    end
    local called, datagram, address, reason = pcall(self._receive, self)
    if called then return datagram, address, reason end
    self._receiving = false
    self._state = "close_failed"
    return nil, nil, "conditioner_operation_failed"
end

--- Runs bounded work while preserving ownership after unexpected exceptions.
--- @return SyncResult result Work summary or fenced operation failure.
function NetworkConditioner:update()
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return Result.failure("conditioner_in_use")
    end
    local called, result = pcall(self._update, self)
    if called then return result end
    self._updating = false
    self._state = "close_failed"
    return Result.failure("conditioner_operation_failed")
end

--- Pauses admissions, polling and release work while retaining queued ownership.
--- @return SyncResult result Successful interruption or a stable lifecycle failure.
function NetworkConditioner:interrupt()
    if self._disposed or self._state == "closed" then return Result.failure("transport_closed") end
    if self._state == "closing" or self._state == "close_failed" then
        return Result.failure("conditioner_closing")
    end
    self._interrupted = true
    return Result.success()
end

--- Resumes a previously interrupted bound wrapper without changing queued deadlines.
--- @return SyncResult result Successful resume or a stable lifecycle failure.
function NetworkConditioner:resume()
    if self._disposed or self._state == "closed" then return Result.failure("transport_closed") end
    if self._state == "closing" or self._state == "close_failed" then
        return Result.failure("conditioner_closing")
    end
    self._interrupted = false
    return Result.success()
end

--- Clears one event heap, retaining any entry whose budget release fails for retry.
--- @param heap table<integer, table<string, any>> Event heap to retire.
--- @return boolean cleared Whether every reservation in the heap was released.
function NetworkConditioner:_clearHeap(heap)
    local outbound = heap == self._outbound
    while heap[1] ~= nil do
        local entry = heap[1]
        if not NetworkConditioner._release(entry.reservation) then return false end
        entry.reservation = nil
        if entry.copiesRemaining > 0 then
            for _ = 1, entry.copiesRemaining do self:_countOutcome("droppedOnClose") end
            entry.copiesRemaining = 0
        end
        self:_removeEntry(heap, entry)
        heap = outbound and self._outbound or self._inbound
    end
    return true
end

--- Clears a staged event that retained its charge after an insertion failure.
--- @return boolean cleared Whether the staged reservation was released.
function NetworkConditioner:_clearPending()
    local entry = self._pending
    if not entry then return true end
    if not NetworkConditioner._release(entry.reservation) then return false end
    entry.reservation = nil
    for _ = 1, entry.copiesRemaining do self:_countOutcome("droppedOnClose") end
    self._queuedDatagrams = self._queuedDatagrams - entry.chargeDatagrams
    self._queuedBytes = self._queuedBytes - entry.chargeBytes
    self._pending = false
    return true
end

--- Retires peer-policy reservations in insertion order, preserving failed owners for retry.
--- @return boolean cleared Whether every peer-policy reservation was released.
function NetworkConditioner:_clearPeerPolicies()
    local pending = self._pendingPolicy
    if pending then
        if not NetworkConditioner._release(pending.reservation) then return false end
        pending.reservation = nil
        if self._peerPolicies[pending.address.key] == pending then
            self._peerPolicies[pending.address.key] = nil
        end
        if self._peerOrder[pending.slot] == pending then self._peerOrder[pending.slot] = false end
        if pending.registered then
            self._peerPolicyLive = self._peerPolicyLive - 1
            pending.registered = false
        end
        self._pendingPolicy = false
    end
    while self._peerCloseIndex <= self._peerPolicyCount do
        local policy = self._peerOrder[self._peerCloseIndex]
        if policy then
            if not NetworkConditioner._release(policy.reservation) then return false end
            policy.reservation = nil
            self._peerPolicies[policy.address.key] = nil
            self._peerOrder[self._peerCloseIndex] = false
            self._peerPolicyLive = self._peerPolicyLive - 1
            policy.registered = false
        end
        self._peerCloseIndex = self._peerCloseIndex + 1
    end
    return true
end

--- Performs cleanup, retaining failed queue/clock/transport owners for another call.
--- @return SyncResult result Successful idempotent retirement or retryable cleanup failure.
function NetworkConditioner:_close()
    if self._closeInProgress then return Result.failure("reentrant_close") end
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return Result.failure("conditioner_in_use")
    end
    if self._disposed then return Result.success() end
    self._closeInProgress = true
    self._interrupted = true
    self._state = "closing"
    if not self:_clearPending()
        or not self:_clearHeap(self._outbound) or not self:_clearHeap(self._inbound) then
        self._closeInProgress = false
        self._state = "close_failed"
        return Result.failure("queue_cleanup_failed")
    end
    if not self:_clearPeerPolicies() then
        self._closeInProgress = false
        self._state = "close_failed"
        return Result.failure("peer_policy_cleanup_failed")
    end
    if self._clock then
        local called = pcall(self._clock.dispose, self._clock)
        if not called then
            self._closeInProgress = false
            self._state = "close_failed"
            return Result.failure("clock_cleanup_failed")
        end
        self._clock = nil
    end
    if self._transport then
        if self._ownsTransport then
            local called, result = pcall(self._transport.close, self._transport)
            if not called or result == nil or not result.ok then
                self._closeInProgress = false
                self._state = "close_failed"
                return Result.failure("upstream_close_failed", called and result and result.error or nil)
            end
        end
        self._transport = nil
    end
    local loggerResult = self:_retireLogger()
    if not loggerResult.ok then
        self._closeInProgress = false
        self._state = "close_failed"
        return loggerResult
    end
    self._budget = nil
    self._outboundLossScript, self._inboundLossScript = false, false
    self._outboundLossWindows, self._inboundLossWindows = false, false
    self._outboundDelayWindows, self._inboundDelayWindows = false, false
    self._outboundDuplicateScript, self._inboundDuplicateScript = false, false
    self._outboundReorderScript, self._inboundReorderScript = false, false
    self._outboundDelayScript, self._inboundDelayScript = false, false
    self._sendErrorScript, self._receiveErrorScript = false, false
    self._sendUncertainScript = false
    self._localAddress = nil
    self._state = "closed"
    self._disposed = true
    self._closeInProgress = false
    return Result.success()
end

--- Closes owned resources and fences unexpected cleanup errors for explicit retry.
--- @return SyncResult result Successful retirement or retryable cleanup failure.
function NetworkConditioner:close()
    if self._closeInProgress then return Result.failure("reentrant_close") end
    if self._updating or self._admitting or self._receiving or self._binding or self._policyAdmitting then
        return Result.failure("conditioner_in_use")
    end
    local called, result = pcall(self._close, self)
    if called then return result end
    self._closeInProgress = false
    self._state = "close_failed"
    return Result.failure("conditioner_cleanup_failed")
end

--- Copies common and conditioner-specific scalar counters and live queue charges.
--- @return table<string, integer|boolean> metrics Independent bounded snapshot.
function NetworkConditioner:getMetrics()
    local copy = self:getBaseMetrics()
    for name, value in next, self._conditionMetrics do copy[name] = value end
    copy.queuedDatagrams = self._queuedDatagrams
    copy.queuedBytes = self._queuedBytes
    copy.interrupted = self._interrupted
    copy.outboundPartition = self._outboundPartition
    copy.inboundPartition = self._inboundPartition
    copy.inboundPartitionDraining = self._inboundPartitionDrain
    copy.peerPolicies = self._peerPolicyLive
    copy.peerPolicyPending = self._pendingPolicy ~= false
    return copy
end

--- Copies base Transport counters without dispatching recursively through this override.
--- @return table<string, integer> metrics Independent common counter snapshot.
function NetworkConditioner:getBaseMetrics()
    local copy = {}
    for name, value in next, self._metrics do copy[name] = value end
    return copy
end

return NetworkConditioner
