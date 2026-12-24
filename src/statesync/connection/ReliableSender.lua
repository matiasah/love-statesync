--- Retains one bounded reliable-message ID space until packet acknowledgement or terminal failure.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local ReliableBlock = require("statesync.connection.ReliableBlock")

--- @class SyncReliableSenderOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field capacity integer Maximum message horizon, from 1 through 256.
--- @field maximumBytes integer Maximum retained payload bytes, through 262144.
--- @field maximumSequence integer Greatest non-reused message ID.
--- @field maximumRetries integer Maximum retransmissions after the initial send.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncReliableSender
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _budget SyncBudget Borrowed payload accounting scope.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _capacity integer Fixed slot count and ID horizon.
--- @field private _maximumBytes integer Maximum total retained payload bytes.
--- @field private _maximumSequence integer Greatest allowed non-reused ID.
--- @field private _maximumRetries integer Maximum retransmissions after initial transmission.
--- @field private _ids integer[]? Slot IDs or -1 for empty slots.
--- @field private _payloads table<integer, string|SyncReliableBlock|false>? Immutable payloads or owned blocks.
--- @field private _leases table<integer, SyncReservation|false>? Owned payload reservations.
--- @field private _deadlines number[]? Absolute message-delivery deadlines.
--- @field private _attempts integer[]? Transport-accepted transmission counts.
--- @field private _due number[]? Earliest next retry times.
--- @field private _base integer Lowest retained ID or next unissued ID.
--- @field private _next integer Next unissued ID.
--- @field private _count integer Number of retained messages.
--- @field private _bytes integer Total retained payload bytes.
--- @field private _time number Last observed nondecreasing time.
--- @field private _pending integer? ID reserved for a pending local send.
--- @field private _pendingDue number? Retry time captured for the pending attempt.
--- @field private _finishing integer? Block ID awaiting retryable retirement.
--- @field private _failed boolean Whether terminal failure has fenced the sender.
--- @field private _closed boolean Whether final retirement has begun.
--- @field private _busy boolean Whether admission or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local ReliableSender = Class.define("SyncReliableSender")

--- Checks a finite whole number in an inclusive range.
--- @param value any Candidate value.
--- @param minimum number Inclusive lower bound.
--- @param maximum number Inclusive upper bound.
--- @return boolean valid Whether the value is a bounded integer.
function ReliableSender._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Checks a finite nonnegative clock observation.
--- @param value any Candidate timestamp.
--- @return boolean valid Whether it is within the bootstrap clock range.
function ReliableSender._clock(value)
    return type(value) == "number" and value >= 0 and value <= Limits.bootstrap():get("clockSeconds")
end

--- Initializes fixed slots and derives the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function ReliableSender:_initialize(parent)
    for slot = 1, self._capacity do
        self._ids[slot], self._payloads[slot], self._leases[slot] = -1, false, false
        self._deadlines[slot], self._attempts[slot], self._due[slot] = 0, 0, 0
    end
    self.logger = LoggerFactory.derive(parent, "ReliableSender")
end

--- Creates one reliable-unordered or one ordered-stream send window.
--- Failed constructor rollback throws the fenced owner if cleanup also fails.
--- @param options SyncReliableSenderOptions Borrowed budget and bounded limits.
--- @return SyncReliableSender sender Open sender with no admitted messages.
function ReliableSender:new(options)
    assert(self == ReliableSender, "invalid_reliable_sender_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_reliable_sender_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "maximumBytes" or key == "maximumSequence"
            or key == "maximumRetries" or key == "logger", "invalid_reliable_sender_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_reliable_sender_budget")
    local dimensions = options.budget:getLimits()
    assert(dimensions:has("items") and dimensions:has("bytes"), "reliable_sender_budget_requires_items_and_bytes")
    assert(ReliableSender._integer(options.capacity, 1, Limits.bootstrap():get("orderedStreamWindow")),
        "invalid_reliable_sender_capacity")
    assert(ReliableSender._integer(options.maximumBytes, 0, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_reliable_sender_bytes")
    assert(ReliableSender._integer(options.maximumSequence, 0, Limits.bootstrap():get("sequenceValue")),
        "invalid_reliable_sender_sequence")
    assert(ReliableSender._integer(options.maximumRetries, 0, Limits.bootstrap():get("orderedStreamWindow")),
        "invalid_reliable_sender_retries")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = options.budget, _capacity = options.capacity, _maximumBytes = options.maximumBytes,
        _maximumSequence = options.maximumSequence, _maximumRetries = options.maximumRetries,
        _ids = {}, _payloads = {}, _leases = {}, _deadlines = {}, _attempts = {}, _due = {},
        _base = 0, _next = 0, _count = 0, _bytes = 0, _time = 0,
        _failed = false, _closed = false, _busy = false,
    }, ReliableSender)
    local admitted = Budget.reserve(options.budget, { items = options.capacity * 6 + 1 })
    assert(admitted.ok, "reliable_sender_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(ReliableSender._initialize, owner, parent) then
        local retired, disposed = pcall(ReliableSender.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("reliable_sender_initialization_failed", 2)
    end
    return owner
end

--- Observes time and fences the entire sender if any retained delivery has timed out.
--- @param now any Finite nondecreasing clock observation.
--- @return boolean healthy Whether all retained deliveries remain eligible.
--- @return string? reason Invalid time, terminal delivery timeout, busy or closed.
function ReliableSender:checkTimeout(now)
    if self._closed or self._failed then return false, "reliable_sender_closed" end
    if self._busy or self._pending or self._finishing then return false, "reliable_sender_in_use" end
    if not ReliableSender._clock(now) or now < self._time then return false, "invalid_reliable_time" end
    self._time = now
    for slot = 1, self._capacity do
        if self._ids[slot] ~= -1 then
            if self._leases[slot] then
                if now >= self._deadlines[slot]
                    or (self._attempts[slot] > self._maximumRetries and now >= self._due[slot]) then
                    self._failed = true
                    return false, "delivery_timeout"
                end
            else
                local block = self._payloads[slot]
                if block._failed then self._failed = true; return false, "delivery_timeout" end
                self._busy = true
                local called, healthy, reason = pcall(ReliableBlock.checkTimeout, block, now)
                self._busy = false
                if not called then self._failed = true; return false, "reliable_block_check_failed" end
                if not healthy then
                    if reason == "delivery_timeout" then self._failed = true end
                    return false, reason
                end
            end
        end
    end
    return true
end

--- Takes ownership of a pristine block and assigns it the next shared reliable message ID.
--- @param block any Fresh block whose payload and fragment storage are already admitted.
--- @param now any Finite nondecreasing admission time.
--- @return integer? id Contiguous non-reused parent ID, absent on refusal.
--- @return string? reason Invalid, in-use, exhausted or capacity refusal.
function ReliableSender:enqueueBlock(block, now)
    local healthy, reason = self:checkTimeout(now)
    if not healthy then return nil, reason end
    if not Class.isInstance(block, ReliableBlock) or block._closed or block._failed or block._busy
        or block._sendOwner or block._pending ~= nil or block._remaining ~= block._count
        or block._time > now or block._maximumRetries > self._maximumRetries then
        return nil, "invalid_reliable_block"
    end
    for index = 1, block._count do
        if block._attempts[index] ~= 0 then return nil, "invalid_reliable_block" end
    end
    if self._next > self._maximumSequence then return nil, "profile_capacity" end
    if self._next - self._base >= self._capacity then return nil, "reliable_window_full" end
    local size = #block._payload
    if size > self._maximumBytes - self._bytes then return nil, "reliable_bytes_full" end
    local id = self._next
    local slot = id % self._capacity + 1
    if self._ids[slot] ~= -1 then return nil, "reliable_sender_invariant" end
    healthy, reason = ReliableBlock.checkTimeout(block, now)
    if not healthy then return nil, reason end
    self._ids[slot], self._payloads[slot], self._leases[slot] = id, block, false
    self._deadlines[slot], self._attempts[slot], self._due[slot] = block._deadline, 0, size
    self._next, self._count, self._bytes = id + 1, self._count + 1, self._bytes + size
    block._sendOwner = self
    return id
end

--- Admits immutable bytes and assigns the next ID only after payload capacity is reserved.
--- @param payload any Complete unfragmented message bytes.
--- @param now any Finite nondecreasing admission time.
--- @param deadline any Absolute finite delivery deadline strictly after admission.
--- @return integer? id Contiguous non-reused message ID, absent on refusal.
--- @return string? reason Invalid input, exhausted profile/window, timeout or capacity refusal.
function ReliableSender:enqueue(payload, now, deadline)
    local healthy, reason = self:checkTimeout(now)
    if not healthy then return nil, reason end
    if type(payload) ~= "string" or #payload > self._maximumBytes then return nil, "invalid_reliable_payload" end
    if not ReliableSender._clock(deadline) or deadline <= now then return nil, "invalid_reliable_deadline" end
    if self._next > self._maximumSequence then return nil, "profile_capacity" end
    if self._next - self._base >= self._capacity then return nil, "reliable_window_full" end
    if #payload > self._maximumBytes - self._bytes then return nil, "reliable_bytes_full" end
    local id = self._next
    local slot = id % self._capacity + 1
    if self._ids[slot] ~= -1 then return nil, "reliable_sender_invariant" end
    self._busy = true
    local called, admitted = pcall(Budget.reserve, self._budget, { items = 1, bytes = #payload })
    self._busy = false
    if not called then error(admitted, 0) end
    if not admitted.ok then return nil, "reliable_payload_capacity" end
    self._ids[slot], self._payloads[slot], self._leases[slot] = id, payload, admitted.value
    self._deadlines[slot], self._attempts[slot], self._due[slot] = deadline, 0, 0
    self._next, self._count, self._bytes = id + 1, self._count + 1, self._bytes + #payload
    return id
end

--- Reserves one due attempt before its containing datagram is submitted to the transport.
--- The caller must separately reserve the packet-to-message association before sending.
--- @param id any Previously admitted message ID.
--- @param now any Finite nondecreasing send observation.
--- @param timeout any Positive finite retransmission delay.
--- @return string? payload Borrowed immutable message bytes, absent on refusal.
--- @return string? reason Invalid input, not due, missing ID, timeout or closed.
function ReliableSender:prepare(id, now, timeout)
    local healthy, reason = self:checkTimeout(now)
    if not healthy then return nil, reason end
    if not ReliableSender._integer(id, 0, self._maximumSequence) then return nil, "invalid_reliable_sequence" end
    if not ReliableSender._clock(timeout) or timeout <= 0
        or timeout > Limits.bootstrap():get("clockSeconds") - now or now + timeout <= now then
        return nil, "invalid_reliable_timeout"
    end
    local slot = id % self._capacity + 1
    if self._ids[slot] ~= id then return nil, "reliable_message_not_retained" end
    if not self._leases[slot] then return nil, "reliable_message_is_fragmented" end
    if self._attempts[slot] > 0 and now < self._due[slot] then return nil, "reliable_retry_not_due" end
    self._pending, self._pendingDue = id, now + timeout
    return self._payloads[slot]
end

--- Records a complete transport-accepted datagram containing the pending message.
--- @param id any ID returned by the matching prepare call.
--- @return boolean committed Whether the send attempt was committed.
--- @return string? reason Closed or stale-attempt refusal.
function ReliableSender:commit(id)
    if self._closed or self._failed then return false, "reliable_sender_closed" end
    if self._busy then return false, "reliable_sender_in_use" end
    if self._pending == nil or self._pending ~= id then return false, "stale_reliable_attempt" end
    local slot = id % self._capacity + 1
    self._attempts[slot], self._due[slot] = self._attempts[slot] + 1, self._pendingDue
    self._pending, self._pendingDue = nil, nil
    return true
end

--- Cancels a locally rejected attempt without consuming a retry or releasing its payload.
--- @param id any ID returned by the matching prepare call.
--- @return boolean canceled Whether the pending attempt was canceled.
--- @return string? reason Closed or stale-attempt refusal.
function ReliableSender:cancel(id)
    if self._closed or self._failed then return false, "reliable_sender_closed" end
    if self._busy then return false, "reliable_sender_in_use" end
    if self._pending == nil or self._pending ~= id then return false, "stale_reliable_attempt" end
    self._pending, self._pendingDue = nil, nil
    return true
end

--- Releases one message after a verified acknowledgement of a packet that carried it.
--- @param id any Previously admitted message ID.
--- @return boolean acknowledged Whether the message was retired or already retired.
--- @return string? status duplicate or a stable refusal reason.
function ReliableSender:acknowledge(id)
    if self._closed or self._failed then return false, "reliable_sender_closed" end
    if self._busy or self._pending or self._finishing then return false, "reliable_sender_in_use" end
    if not ReliableSender._integer(id, 0, self._maximumSequence) or id >= self._next then
        return false, "invalid_reliable_sequence"
    end
    local slot = id % self._capacity + 1
    if self._ids[slot] ~= id then return true, "duplicate" end
    if not self._leases[slot] then return false, "reliable_message_is_fragmented" end
    if self._attempts[slot] == 0 then return false, "reliable_message_unsent" end
    self._busy = true
    local lease = self._leases[slot]
    local called, result = pcall(lease.release, lease)
    self._busy = false
    if not called or type(result) ~= "table" or not result.ok then return false, "reliable_release_failed" end
    self._bytes, self._count = self._bytes - #self._payloads[slot], self._count - 1
    self._ids[slot], self._payloads[slot], self._leases[slot] = -1, false, false
    self._deadlines[slot], self._attempts[slot], self._due[slot] = 0, 0, 0
    self:_advance()
    return true
end

--- Advances the sender horizon across retired message IDs.
--- @return nil
function ReliableSender:_advance()
    while self._base < self._next and self._ids[self._base % self._capacity + 1] ~= self._base do
        self._base = self._base + 1
    end
end

--- Retires an owned block only after every fragment has been acknowledged.
--- @param id any Previously assigned parent message ID.
--- @return boolean completed Whether the parent was retired or already retired.
--- @return string? reason Stable refusal or retryable block cleanup failure.
function ReliableSender:completeBlock(id)
    if self._closed or self._failed then return false, "reliable_sender_closed" end
    if self._busy or self._pending or (self._finishing and self._finishing ~= id) then
        return false, "reliable_sender_in_use"
    end
    if not ReliableSender._integer(id, 0, self._maximumSequence) or id >= self._next then
        return false, "invalid_reliable_sequence"
    end
    local slot = id % self._capacity + 1
    if self._ids[slot] ~= id then return true, "duplicate" end
    if self._leases[slot] then return false, "reliable_message_not_fragmented" end
    local block = self._payloads[slot]
    if not self._finishing and (block._remaining ~= 0 or block._pending ~= nil or block._failed) then
        return false, "reliable_block_incomplete"
    end
    self._busy, self._finishing = true, id
    local disposed, reason = ReliableBlock._disposeForSender(block, self)
    self._busy = false
    if not disposed then return false, reason end
    self._bytes, self._count = self._bytes - self._due[slot], self._count - 1
    self._ids[slot], self._payloads[slot], self._leases[slot] = -1, false, false
    self._deadlines[slot], self._attempts[slot], self._due[slot], self._finishing = 0, 0, 0, nil
    self:_advance()
    return true
end

--- Applies one authenticated packet's fragment acknowledgement to its owned parent.
--- @param id any Previously assigned parent message ID.
--- @param fragment any Zero-based fragment index.
--- @return boolean acknowledged Whether the fragment or completed parent was accepted.
--- @return string? status complete, duplicate or a stable refusal.
function ReliableSender:acknowledgeFragment(id, fragment)
    if self._closed or self._failed then return false, "reliable_sender_closed" end
    if self._busy or self._pending or (self._finishing and self._finishing ~= id) then
        return false, "reliable_sender_in_use"
    end
    if not ReliableSender._integer(id, 0, self._maximumSequence) or id >= self._next then
        return false, "invalid_reliable_sequence"
    end
    if not ReliableSender._integer(fragment, 0, 4294967295) then return false, "invalid_fragment_index" end
    local slot = id % self._capacity + 1
    if self._ids[slot] ~= id then return true, "duplicate" end
    if self._leases[slot] then return false, "reliable_message_not_fragmented" end
    local block = self._payloads[slot]
    if fragment >= block._count then return false, "invalid_fragment_index" end
    if self._finishing then
        local retired, reason = self:completeBlock(id)
        if not retired then return false, reason end
        return true, "complete"
    end
    local accepted, status = ReliableBlock.acknowledge(block, fragment)
    if not accepted then return false, status end
    if block._remaining ~= 0 then return true, status end
    local retired, reason = self:completeBlock(id)
    if not retired then return false, reason end
    return true, "complete"
end

--- Inspects retained occupancy and the current non-wrapping ID horizon.
--- @return integer? base Lowest retained ID, or nil after retirement begins.
--- @return integer|string nextId Next ID or closed reason.
--- @return integer? count Retained message count.
--- @return integer? bytes Retained payload bytes.
function ReliableSender:getStatus()
    if self._closed or self._failed then return nil, "reliable_sender_closed" end
    return self._base, self._next, self._count, self._bytes
end

--- Inspects accepted attempts for a retained message without consuming a retry.
--- @param id any Previously admitted message ID.
--- @return integer? attempts Accepted attempts, absent on refusal.
--- @return string? reason Invalid or unretained ID, or closed sender.
function ReliableSender:getAttempts(id)
    if self._closed or self._failed then return nil, "reliable_sender_closed" end
    if not ReliableSender._integer(id, 0, self._maximumSequence) then return nil, "invalid_reliable_sequence" end
    local slot = id % self._capacity + 1
    if self._ids[slot] ~= id then return nil, "reliable_message_not_retained" end
    if not self._leases[slot] then return nil, "reliable_message_is_fragmented" end
    return self._attempts[slot]
end

--- Fences the sender after terminal connection failure and releases retained payloads.
--- The caller owns and must fail its separately retained send handles with unknown outcome.
--- @return boolean released Whether all payloads were retired.
--- @return string? reason Busy, closed or retryable release failure.
function ReliableSender:fail()
    if self._closed then return false, "reliable_sender_closed" end
    if self._busy then return false, "reliable_sender_in_use" end
    self._failed, self._busy = true, true
    self._pending, self._pendingDue = nil, nil
    for slot = 1, self._capacity do
        if self._ids[slot] ~= -1 then
            local lease = self._leases[slot]
            if lease then
                local called, result = pcall(lease.release, lease)
                if not called or type(result) ~= "table" or not result.ok then
                    self._busy = false
                    return false, "reliable_cleanup_failed"
                end
                self._bytes = self._bytes - #self._payloads[slot]
            else
                local block = self._payloads[slot]
                if not block._closed then
                    local failed = ReliableBlock._failForSender(block, self)
                    if not failed then self._busy = false; return false, "reliable_cleanup_failed" end
                end
                local disposed = ReliableBlock._disposeForSender(block, self)
                if not disposed then self._busy = false; return false, "reliable_cleanup_failed" end
                self._bytes = self._bytes - self._due[slot]
            end
            self._count = self._count - 1
            self._ids[slot], self._payloads[slot], self._leases[slot] = -1, false, false
        end
    end
    self._busy, self._finishing = false, nil
    return true
end

--- Refuses to discard live messages, then retires fixed metadata and diagnostics.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function ReliableSender:dispose()
    if self._busy then return false, "reliable_sender_in_use" end
    if not self._reservation then return true end
    if self._pending or self._count ~= 0 then return false, "reliable_sender_in_use" end
    self._closed, self._busy = true, true
    local retired = pcall(ReliableSender._retire, self)
    self._busy = false
    if not retired then return false, "reliable_sender_disposal_failed" end
    return true
end

--- Releases only owned fixed metadata and accounting after all payload obligations retire.
--- @return nil
function ReliableSender:_retire()
    self._ids, self._payloads, self._leases = nil, nil, nil
    self._deadlines, self._attempts, self._due = nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "reliable_sender_reservation_release_failed")
        self._reservation = nil
    end
end

return ReliableSender
