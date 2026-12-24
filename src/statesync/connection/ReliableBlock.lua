--- Retains one reliable parent payload until every fragment is acknowledged or delivery fails.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncReliableBlockOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field payload string Complete immutable parent message bytes.
--- @field fragmentBytes integer Positive maximum payload bytes per fragment.
--- @field maximumFragments integer Maximum negotiated fragment count, through 1024.
--- @field maximumRetries integer Maximum retransmissions across the parent, through 256.
--- @field now number Initial finite monotonic clock observation.
--- @field deadline number Absolute delivery deadline later than now.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncReliableBlock
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned metadata and complete payload reservation.
--- @field private _payload string? Immutable parent payload until retirement.
--- @field private _fragmentBytes integer Maximum bytes per fragment.
--- @field private _count integer Total fragment count.
--- @field private _maximumRetries integer Maximum retransmissions across all fragments.
--- @field private _deadline number Absolute parent delivery deadline.
--- @field private _attempts integer[]? Accepted transport attempts per fragment.
--- @field private _due number[]? Earliest next retry times per fragment.
--- @field private _acked boolean[]? Fragment acknowledgement flags.
--- @field private _remaining integer Number of unacknowledged fragments.
--- @field private _retries integer Accepted retransmissions across the parent.
--- @field private _time number Last observed nondecreasing clock value.
--- @field private _pending integer? Zero-based index of one prepared send attempt.
--- @field private _pendingDue number? Captured retry deadline for the pending attempt.
--- @field private _sendOwner SyncReliableSender? Sender owning this block's message identity.
--- @field private _wireType integer? Connection-selected parent message type.
--- @field private _wireMode "reliable"|"ordered"|nil Connection-selected parent delivery mode.
--- @field private _wireStream integer? Connection-selected ordered stream.
--- @field private _wireBlock integer? Connection-selected non-reused block ID.
--- @field private _failed boolean Whether terminal failure fenced the block.
--- @field private _closed boolean Whether retirement has begun.
--- @field private _busy boolean Whether retirement is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local ReliableBlock = Class.define("SyncReliableBlock")

--- Checks a finite whole number in an inclusive range.
--- @param value any Candidate value.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether it is a bounded integer.
function ReliableBlock._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Checks a finite nonnegative clock observation.
--- @param value any Candidate timestamp.
--- @return boolean valid Whether it is within the bootstrap clock range.
function ReliableBlock._clock(value)
    return type(value) == "number" and value >= 0 and value <= Limits.bootstrap():get("clockSeconds")
end

--- Initializes fixed fragment state and derives the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function ReliableBlock:_initialize(parent)
    for index = 1, self._count do
        self._attempts[index], self._due[index], self._acked[index] = 0, 0, false
    end
    self.logger = LoggerFactory.derive(parent, "ReliableBlock")
end

--- Creates one bounded block with a pre-admitted parent payload and fragment metadata.
--- Failed constructor rollback throws the fenced owner if cleanup also fails.
--- @param options SyncReliableBlockOptions Borrowed budget, bytes and finite delivery bounds.
--- @return SyncReliableBlock block Open block with no sent fragments.
function ReliableBlock:new(options)
    assert(self == ReliableBlock, "invalid_reliable_block_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_reliable_block_options")
    for key in next, options do
        assert(key == "budget" or key == "payload" or key == "fragmentBytes" or key == "maximumFragments"
            or key == "maximumRetries" or key == "now" or key == "deadline" or key == "logger",
            "invalid_reliable_block_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed, "invalid_reliable_block_budget")
    local dimensions = options.budget:getLimits()
    assert(dimensions:has("items") and dimensions:has("bytes"), "reliable_block_budget_requires_items_and_bytes")
    assert(type(options.payload) == "string" and #options.payload > 0
        and #options.payload <= Limits.bootstrap():get("codecBufferBytes"), "invalid_reliable_block_payload")
    assert(ReliableBlock._integer(options.fragmentBytes, 1, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_reliable_fragment_bytes")
    assert(ReliableBlock._integer(options.maximumFragments, 1, 1024), "invalid_reliable_fragment_limit")
    assert(ReliableBlock._integer(options.maximumRetries, 0, Limits.bootstrap():get("orderedStreamWindow")),
        "invalid_reliable_block_retries")
    assert(ReliableBlock._clock(options.now) and ReliableBlock._clock(options.deadline)
        and options.deadline > options.now, "invalid_reliable_block_deadline")
    local count = math.ceil(#options.payload / options.fragmentBytes)
    assert(count <= options.maximumFragments, "reliable_fragment_limit")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _payload = options.payload, _fragmentBytes = options.fragmentBytes, _count = count,
        _maximumRetries = options.maximumRetries, _deadline = options.deadline, _time = options.now,
        _attempts = {}, _due = {}, _acked = {}, _remaining = count, _retries = 0,
        _failed = false, _closed = false, _busy = false,
    }, ReliableBlock)
    local admitted = Budget.reserve(options.budget, { items = 1 + 3 * count, bytes = #options.payload })
    assert(admitted.ok, "reliable_block_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(ReliableBlock._initialize, owner, parent) then
        local retired, disposed = pcall(ReliableBlock.fail, owner)
        if retired and disposed then retired, disposed = pcall(ReliableBlock.dispose, owner) end
        if not retired or not disposed then error(owner, 0) end
        error("reliable_block_initialization_failed", 2)
    end
    return owner
end

--- Observes time and fences the entire block if delivery or retry limits are exhausted.
--- @param now any Finite nondecreasing clock observation.
--- @return boolean healthy Whether all retained fragments remain eligible.
--- @return string? reason Invalid time, delivery timeout, in-use or closed.
function ReliableBlock:checkTimeout(now)
    if self._closed or self._failed then return false, "reliable_block_closed" end
    if self._busy or self._pending ~= nil then return false, "reliable_block_in_use" end
    if not ReliableBlock._clock(now) or now < self._time then return false, "invalid_reliable_time" end
    self._time = now
    if self._remaining == 0 then return true end
    if now >= self._deadline then self._failed = true; return false, "delivery_timeout" end
    if self._retries >= self._maximumRetries then
        for index = 1, self._count do
            if not self._acked[index] and self._attempts[index] > 0 and now >= self._due[index] then
                self._failed = true
                return false, "delivery_timeout"
            end
        end
    end
    return true
end

--- Reserves one due fragment attempt and borrows its exact slice of the parent payload.
--- The caller must separately reserve its packet-to-fragment association before sending.
--- @param index any Zero-based fragment index.
--- @param now any Finite nondecreasing send observation.
--- @param timeout any Positive finite retransmission delay.
--- @return string? payload Borrowed complete parent payload, absent on refusal.
--- @return integer|string offset One-based fragment byte offset or stable refusal reason.
--- @return integer? length Fragment byte count.
function ReliableBlock:prepare(index, now, timeout)
    local healthy, reason = self:checkTimeout(now)
    if not healthy then return nil, reason end
    if not ReliableBlock._integer(index, 0, self._count - 1) then return nil, "invalid_fragment_index" end
    if not ReliableBlock._clock(timeout) or timeout <= 0
        or timeout > Limits.bootstrap():get("clockSeconds") - now or now + timeout <= now then
        return nil, "invalid_reliable_timeout"
    end
    local slot = index + 1
    if self._acked[slot] then return nil, "fragment_already_acked" end
    if self._attempts[slot] > 0 and now < self._due[slot] then return nil, "reliable_retry_not_due" end
    self._pending, self._pendingDue = index, now + timeout
    local offset = index * self._fragmentBytes + 1
    return self._payload, offset, math.min(self._fragmentBytes, #self._payload - offset + 1)
end

--- Records a complete transport-accepted datagram containing the pending fragment.
--- @param index any Index returned by the matching prepare call.
--- @return boolean committed Whether the send attempt was committed.
--- @return string? reason Closed, busy or stale attempt.
function ReliableBlock:commit(index)
    if self._closed or self._failed then return false, "reliable_block_closed" end
    if self._busy then return false, "reliable_block_in_use" end
    if self._pending == nil or self._pending ~= index then return false, "stale_fragment_attempt" end
    local slot = index + 1
    if self._attempts[slot] > 0 then self._retries = self._retries + 1 end
    self._attempts[slot], self._due[slot] = self._attempts[slot] + 1, self._pendingDue
    self._pending, self._pendingDue = nil, nil
    return true
end

--- Cancels a locally rejected attempt without consuming a retry or releasing the parent.
--- @param index any Index returned by the matching prepare call.
--- @return boolean canceled Whether the pending attempt was canceled.
--- @return string? reason Closed, busy or stale attempt.
function ReliableBlock:cancel(index)
    if self._closed or self._failed then return false, "reliable_block_closed" end
    if self._busy then return false, "reliable_block_in_use" end
    if self._pending == nil or self._pending ~= index then return false, "stale_fragment_attempt" end
    self._pending, self._pendingDue = nil, nil
    return true
end

--- Records an acknowledged packet's fragment without releasing an incomplete parent.
--- @param index any Zero-based fragment index.
--- @return boolean acknowledged Whether the fragment was accepted or already acknowledged.
--- @return string? status complete, duplicate, or a stable refusal reason.
function ReliableBlock:acknowledge(index)
    if self._closed or self._failed then return false, "reliable_block_closed" end
    if self._busy or self._pending ~= nil then return false, "reliable_block_in_use" end
    if not ReliableBlock._integer(index, 0, self._count - 1) then return false, "invalid_fragment_index" end
    local slot = index + 1
    if self._acked[slot] then return true, "duplicate" end
    if self._attempts[slot] == 0 then return false, "reliable_fragment_unsent" end
    self._acked[slot], self._remaining = true, self._remaining - 1
    if self._remaining == 0 then return true, "complete" end
    return true
end

--- Inspects fragment completion without advancing time or relinquishing ownership.
--- @return integer? remaining Unacknowledged fragments, absent after failure.
--- @return integer|string count Total fragment count or closed reason.
--- @return integer? retries Accepted retransmissions across the parent.
function ReliableBlock:getStatus()
    if self._closed or self._failed then return nil, "reliable_block_closed" end
    return self._remaining, self._count, self._retries
end

--- Inspects accepted attempts for one fragment without consuming a parent retry.
--- @param index any Zero-based fragment index.
--- @return integer? attempts Accepted attempts, absent on refusal.
--- @return string? reason Invalid fragment index or closed block.
function ReliableBlock:getAttempts(index)
    if self._closed or self._failed then return nil, "reliable_block_closed" end
    if not ReliableBlock._integer(index, 0, self._count - 1) then return nil, "invalid_fragment_index" end
    return self._attempts[index + 1]
end

--- Fences the block after terminal connection failure without claiming successful delivery.
--- @return boolean failed Whether the block was fenced.
--- @return string? reason Closed or busy refusal.
function ReliableBlock:fail()
    if self._closed then return false, "reliable_block_closed" end
    if self._busy or self._sendOwner then return false, "reliable_block_in_use" end
    self._failed, self._pending, self._pendingDue = true, nil, nil
    return true
end

--- Refuses to discard an incomplete live parent, then releases its storage and accounting.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function ReliableBlock:dispose()
    if self._busy or self._sendOwner then return false, "reliable_block_in_use" end
    if not self._reservation then return true end
    if self._pending ~= nil or (not self._failed and self._remaining ~= 0) then
        return false, "reliable_block_in_use"
    end
    self._closed, self._busy = true, true
    local retired = pcall(ReliableBlock._retire, self)
    self._busy = false
    if not retired then return false, "reliable_block_disposal_failed" end
    return true
end

--- Fences a block owned by its matching message-ID sender.
--- @param owner SyncReliableSender Exclusive owning sender.
--- @return boolean failed Whether the block was fenced.
--- @return string? reason Ownership, closed or busy refusal.
function ReliableBlock:_failForSender(owner)
    if self._sendOwner ~= owner then return false, "reliable_block_not_owned" end
    if self._closed then return false, "reliable_block_closed" end
    if self._busy then return false, "reliable_block_in_use" end
    self._failed, self._pending, self._pendingDue = true, nil, nil
    return true
end

--- Retires a block without losing its sender's ownership if cleanup fails.
--- @param owner SyncReliableSender Exclusive owning sender.
--- @return boolean disposed Whether retirement succeeded.
--- @return string? reason Ownership or retryable retirement refusal.
function ReliableBlock:_disposeForSender(owner)
    if self._sendOwner ~= owner then return false, "reliable_block_not_owned" end
    self._sendOwner = nil
    local called, disposed, reason = pcall(ReliableBlock.dispose, self)
    if not called or not disposed then
        self._sendOwner = owner
        if not called then return false, "reliable_block_disposal_failed" end
        return false, reason
    end
    return true
end

--- Releases owned parent bytes, fragment metadata, diagnostics and accounting.
--- @return nil
function ReliableBlock:_retire()
    self._payload, self._attempts, self._due, self._acked = nil, nil, nil, nil
    self._wireType, self._wireMode, self._wireStream, self._wireBlock = nil, nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "reliable_block_reservation_release_failed")
        self._reservation = nil
    end
end

return ReliableBlock
