--- Retains one bounded fragmented message until complete output is admitted and transferred.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncFragmentReceiverOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field totalBytes integer Complete parent byte length, from 1 through 262144.
--- @field fragmentBytes integer Positive maximum bytes in each fixed-offset fragment.
--- @field maximumFragments integer Maximum negotiated fragment count, through 1024.
--- @field now number Initial finite monotonic clock observation.
--- @field deadline number Absolute assembly deadline later than now.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncFragmentReceiver
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _budget SyncBudget Borrowed payload and output accounting scope.
--- @field private _reservation SyncReservation? Owned fixed metadata reservation.
--- @field private _outputReservation SyncReservation? Owned complete-output reservation until transfer.
--- @field private _replacementReservation SyncReservation? Temporary reservation for a prefixed output.
--- @field private _replacement string? Prepared prefixed output until ownership transfers.
--- @field private _prefixed boolean Whether staged output already includes a frame header.
--- @field private _totalBytes integer Exact parent byte length.
--- @field private _registry SyncFragmentRegistry? Registry that owns this receiver.
--- @field private _parentBlock integer? Registry-assigned fragment block ID.
--- @field private _parentId integer? Registry-assigned parent message ID.
--- @field private _parentMode "reliable"|"ordered"|nil Registry-assigned parent delivery mode.
--- @field private _fragmentBytes integer Maximum bytes per fixed-offset fragment.
--- @field private _count integer Exact expected fragment count.
--- @field private _deadline number Absolute incomplete-block deadline.
--- @field private _time number Last observed nondecreasing clock value.
--- @field private _parts table<integer, string|false>? Committed immutable fragment bytes.
--- @field private _leases table<integer, SyncReservation|false>? Committed fragment reservations.
--- @field private _pendingParts table<integer, string|false>? Packet-staged fragment bytes.
--- @field private _pendingLeases table<integer, SyncReservation|false>? Packet-staged reservations.
--- @field private _pendingSlots integer[]? Staged fragment slots in admission order.
--- @field private _assembly table<integer, string|false>? Temporary ordered fragment references.
--- @field private _admitted integer Number of committed distinct fragments.
--- @field private _pendingCount integer Number of new fragments in the current packet.
--- @field private _bytes integer Total staged and committed fragment bytes.
--- @field private _output string? Complete parent bytes until transferred or aborted.
--- @field private _staging boolean Whether a packet transaction is open.
--- @field private _rejected boolean Whether the transaction requires rollback.
--- @field private _aborting boolean Whether rollback requires retry.
--- @field private _complete boolean Whether all fragments and output have been committed.
--- @field private _cleaning boolean Whether transferred-output preparation requires cleanup retry.
--- @field private _taken boolean Whether completed output ownership was transferred.
--- @field private _failed boolean Whether terminal failure fenced the block.
--- @field private _closed boolean Whether final retirement has begun.
--- @field private _busy boolean Whether admission, assembly or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local FragmentReceiver = Class.define("SyncFragmentReceiver")

--- Checks a finite whole number in an inclusive range.
--- @param value any Candidate value.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether it is a bounded integer.
function FragmentReceiver._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Checks a finite nonnegative clock observation.
--- @param value any Candidate timestamp.
--- @return boolean valid Whether it is within the bootstrap clock range.
function FragmentReceiver._clock(value)
    return type(value) == "number" and value >= 0 and value <= Limits.bootstrap():get("clockSeconds")
end

--- Initializes fixed fragment slots and derives the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function FragmentReceiver:_initialize(parent)
    for slot = 1, self._count do
        self._parts[slot], self._leases[slot] = false, false
        self._pendingParts[slot], self._pendingLeases[slot] = false, false
        self._pendingSlots[slot], self._assembly[slot] = 0, false
    end
    self.logger = LoggerFactory.derive(parent, "FragmentReceiver")
end

--- Creates a bounded block with fixed geometry and no retained payload bytes.
--- Failed constructor rollback throws the fenced owner if cleanup also fails.
--- @param options SyncFragmentReceiverOptions Borrowed budget and validated block bounds.
--- @return SyncFragmentReceiver receiver Open empty fragmented-message receiver.
function FragmentReceiver:new(options)
    assert(self == FragmentReceiver, "invalid_fragment_receiver_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_fragment_receiver_options")
    for key in next, options do
        assert(key == "budget" or key == "totalBytes" or key == "fragmentBytes" or key == "maximumFragments"
            or key == "now" or key == "deadline" or key == "logger", "invalid_fragment_receiver_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_fragment_receiver_budget")
    local dimensions = options.budget:getLimits()
    assert(dimensions:has("items") and dimensions:has("bytes"), "fragment_receiver_budget_requires_items_and_bytes")
    assert(FragmentReceiver._integer(options.totalBytes, 1, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_fragment_total_bytes")
    assert(FragmentReceiver._integer(options.fragmentBytes, 1, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_fragment_bytes")
    assert(FragmentReceiver._integer(options.maximumFragments, 1, 1024), "invalid_fragment_limit")
    assert(FragmentReceiver._clock(options.now) and FragmentReceiver._clock(options.deadline)
        and options.deadline > options.now, "invalid_fragment_deadline")
    local count = math.ceil(options.totalBytes / options.fragmentBytes)
    assert(count <= options.maximumFragments, "fragment_limit")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = options.budget, _totalBytes = options.totalBytes, _fragmentBytes = options.fragmentBytes,
        _count = count, _deadline = options.deadline, _time = options.now,
        _parts = {}, _leases = {}, _pendingParts = {}, _pendingLeases = {}, _pendingSlots = {}, _assembly = {},
        _admitted = 0, _pendingCount = 0, _bytes = 0, _staging = false, _rejected = false, _aborting = false,
        _complete = false, _prefixed = false, _cleaning = false, _taken = false, _failed = false,
        _closed = false, _busy = false,
    }, FragmentReceiver)
    local admitted = Budget.reserve(options.budget, { items = 1 + 6 * count })
    assert(admitted.ok, "fragment_receiver_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(FragmentReceiver._initialize, owner, parent) then
        local retired, disposed = pcall(FragmentReceiver.fail, owner)
        if retired and disposed then retired, disposed = pcall(FragmentReceiver.dispose, owner) end
        if not retired or not disposed then error(owner, 0) end
        error("fragment_receiver_initialization_failed", 2)
    end
    return owner
end

--- Checks an incomplete block's absolute deadline without releasing retained fragments.
--- @param now any Finite nondecreasing clock observation.
--- @return boolean healthy Whether the block is complete or still within its deadline.
--- @return string? reason Invalid time, delivery timeout, in-use or closed.
function FragmentReceiver:checkTimeout(now)
    if self._closed or self._failed then return false, "fragment_receiver_closed" end
    if self._busy then return false, "fragment_receiver_in_use" end
    if not FragmentReceiver._clock(now) or now < self._time then return false, "invalid_fragment_time" end
    self._time = now
    if not self._complete and now >= self._deadline then self._failed = true; return false, "delivery_timeout" end
    return true
end

--- Opens a packet transaction without publishing staged fragments.
--- @return boolean opened Whether staging began.
--- @return string? reason Closed, busy, consumed or already-staging refusal.
function FragmentReceiver:beginPacket()
    if self._closed or self._failed or self._taken then return false, "fragment_receiver_closed" end
    if self._busy or self._staging or self._cleaning then return false, "fragment_receiver_in_use" end
    self._staging, self._rejected = true, false
    return true
end

--- Fences the current packet after any fragment admission failure.
--- @param reason string Stable admission refusal.
--- @return boolean accepted Always false.
--- @return string reason Original admission refusal.
function FragmentReceiver:_reject(reason)
    self._rejected = true
    return false, reason
end

--- Stages one validated fragment, reserving only the bytes actually received.
--- @param index any Zero-based fragment index.
--- @param payload any Complete immutable bytes for the selected fixed-offset fragment.
--- @return boolean accepted Whether the fragment was staged or already retained.
--- @return string status new, duplicate, or a stable validation/capacity refusal.
function FragmentReceiver:stage(index, payload)
    if self._closed or self._failed or self._taken then return false, "fragment_receiver_closed" end
    if self._busy or self._aborting then return false, "fragment_receiver_in_use" end
    if not self._staging then return false, "fragment_packet_not_started" end
    if self._rejected then return false, "fragment_packet_rejected" end
    if not FragmentReceiver._integer(index, 0, self._count - 1) then return self:_reject("invalid_fragment_index") end
    local offset = index * self._fragmentBytes
    local length = math.min(self._fragmentBytes, self._totalBytes - offset)
    if type(payload) ~= "string" or #payload ~= length then return self:_reject("invalid_fragment_payload") end
    local slot = index + 1
    local existing = self._parts[slot] or self._pendingParts[slot]
    if existing then
        if existing ~= payload then return self:_reject("conflicting_fragment") end
        return true, "duplicate"
    end
    if self._complete then return self:_reject("fragment_receiver_invariant") end
    self._busy = true
    local called, admitted = pcall(Budget.reserve, self._budget, { items = 1, bytes = #payload })
    self._busy = false
    if not called then self._rejected = true; error(admitted, 0) end
    if not admitted.ok then return self:_reject("fragment_payload_capacity") end
    self._pendingParts[slot], self._pendingLeases[slot] = payload, admitted.value
    self._pendingCount = self._pendingCount + 1
    self._pendingSlots[self._pendingCount] = slot
    self._bytes = self._bytes + #payload
    return true, "new"
end

--- Reserves and assembles complete output before admitting a final-fragment packet.
--- The caller must separately pre-admit a complete-message queue slot.
--- @return boolean ready Whether complete output is reserved and assembled.
--- @return string? reason Incomplete, rejected, unavailable capacity or assembly failure.
function FragmentReceiver:prepareCompletion()
    if self._closed or self._failed or self._taken then return false, "fragment_receiver_closed" end
    if self._busy or self._aborting then return false, "fragment_receiver_in_use" end
    if not self._staging then return false, "fragment_packet_not_started" end
    if self._rejected then return false, "fragment_packet_rejected" end
    if self._complete or self._output then return true end
    if self._admitted + self._pendingCount ~= self._count then return false, "fragment_block_incomplete" end
    self._busy = true
    local called, admitted = pcall(Budget.reserve, self._budget, { items = 1, bytes = self._totalBytes })
    if not called then self._busy = false; error(admitted, 0) end
    if not admitted.ok then self._busy = false; return false, "fragment_output_capacity" end
    self._outputReservation = admitted.value
    for slot = 1, self._count do self._assembly[slot] = self._parts[slot] or self._pendingParts[slot] end
    local assembled, output = pcall(table.concat, self._assembly)
    for slot = 1, self._count do self._assembly[slot] = false end
    self._busy = false
    if not assembled or #output ~= self._totalBytes then
        self._rejected = true
        return false, "fragment_assembly_failed"
    end
    self._output = output
    return true
end

--- Borrows assembled output during the pending packet for complete-message validation.
--- @return string? payload Immutable assembled bytes, valid until commit or abort.
--- @return string? reason Closed, busy, rejected, missing transaction or unprepared output.
function FragmentReceiver:peekCompletion()
    if self._closed or self._failed or self._taken then return nil, "fragment_receiver_closed" end
    if self._busy or self._aborting then return nil, "fragment_receiver_in_use" end
    if not self._staging then return nil, "fragment_packet_not_started" end
    if self._rejected then return nil, "fragment_packet_rejected" end
    if not self._output then return nil, "fragment_output_not_ready" end
    return self._output
end

--- Concatenates a validated prefix and body without retaining caller-owned state.
--- @param prefix string Encoded complete-message header.
--- @param body string Assembled encoded body.
--- @return string output Complete framed message.
function FragmentReceiver._prefix(prefix, body)
    return prefix .. body
end

--- Prepends a validated frame header while the final packet is still staged.
--- Both old and replacement output reservations remain owned on a cleanup failure.
--- @param prefix any Nonempty immutable encoded frame header.
--- @return boolean prepared Whether the complete framed output is retained.
--- @return string? reason Invalid, unavailable capacity, busy or retryable cleanup refusal.
function FragmentReceiver:prefixCompletion(prefix)
    if self._closed or self._failed or self._taken then return false, "fragment_receiver_closed" end
    if self._busy or self._aborting then return false, "fragment_receiver_in_use" end
    if not self._staging then return false, "fragment_packet_not_started" end
    if self._rejected then return false, "fragment_packet_rejected" end
    if not self._output or self._replacementReservation or self._prefixed then
        return false, "fragment_output_not_ready"
    end
    if type(prefix) ~= "string" or #prefix == 0
        or #prefix + #self._output > Limits.bootstrap():get("codecBufferBytes") then
        self._rejected = true
        return false, "invalid_fragment_prefix"
    end
    self._busy = true
    local called, admitted = pcall(Budget.reserve, self._budget, { items = 1, bytes = #prefix + #self._output })
    if not called then self._busy = false; self._rejected = true; error(admitted, 0) end
    if not admitted.ok then self._busy = false; self._rejected = true; return false, "fragment_output_capacity" end
    self._replacementReservation = admitted.value
    local assembled, output = pcall(FragmentReceiver._prefix, prefix, self._output)
    if not assembled then self._busy = false; self._rejected = true; return false, "fragment_assembly_failed" end
    self._replacement = output
    if not FragmentReceiver._release(self._outputReservation) then
        self._busy = false
        self._rejected = true
        return false, "fragment_cleanup_failed"
    end
    self._output, self._outputReservation = self._replacement, self._replacementReservation
    self._replacement, self._replacementReservation, self._prefixed, self._busy = nil, nil, true, false
    return true
end

--- Publishes staged fragments only after any complete output is reserved and assembled.
--- @return boolean committed Whether all staged fragments became retained.
--- @return string? reason Closed, busy, rejected, incomplete output or missing transaction.
function FragmentReceiver:commitPacket()
    if self._closed or self._failed or self._taken then return false, "fragment_receiver_closed" end
    if self._busy or self._aborting then return false, "fragment_receiver_in_use" end
    if not self._staging then return false, "fragment_packet_not_started" end
    if self._rejected then return false, "fragment_packet_rejected" end
    if self._admitted + self._pendingCount == self._count and not self._output then
        return false, "fragment_output_not_ready"
    end
    for index = 1, self._pendingCount do
        local slot = self._pendingSlots[index]
        self._parts[slot], self._leases[slot] = self._pendingParts[slot], self._pendingLeases[slot]
        self._pendingParts[slot], self._pendingLeases[slot], self._pendingSlots[index] = false, false, 0
    end
    self._admitted = self._admitted + self._pendingCount
    self._pendingCount, self._staging = 0, false
    if self._admitted == self._count then self._complete = true end
    return true
end

--- Releases one reservation while preserving failed ownership for explicit retry.
--- @param lease SyncReservation Reservation still owned by this receiver.
--- @return boolean released Whether the reservation was successfully retired.
function FragmentReceiver._release(lease)
    local called, result = pcall(lease.release, lease)
    return called and type(result) == "table" and result.ok == true
end

--- Releases staged output and fragments without touching previously acknowledged pieces.
--- @return boolean released Whether all staged resources were retired.
function FragmentReceiver:_rollback()
    self._aborting = true
    if self._replacementReservation then
        self._replacement = nil
        if not FragmentReceiver._release(self._replacementReservation) then return false end
        self._replacementReservation = nil
    end
    if self._outputReservation and not self._complete then
        self._output = nil
        if not FragmentReceiver._release(self._outputReservation) then return false end
        self._outputReservation = nil
    end
    while self._pendingCount > 0 do
        local position = self._pendingCount
        local slot = self._pendingSlots[position]
        if not FragmentReceiver._release(self._pendingLeases[slot]) then return false end
        self._bytes = self._bytes - #self._pendingParts[slot]
        self._pendingParts[slot], self._pendingLeases[slot], self._pendingSlots[position] = false, false, 0
        self._pendingCount = position - 1
    end
    self._aborting, self._staging, self._rejected, self._prefixed = false, false, false, false
    return true
end

--- Aborts a packet without discarding previously acknowledged fragments.
--- @return boolean aborted Whether all staged resources were released.
--- @return string? reason Missing transaction, busy, closed or retryable rollback failure.
function FragmentReceiver:abortPacket()
    if self._closed or self._failed or self._taken then return false, "fragment_receiver_closed" end
    if self._busy then return false, "fragment_receiver_in_use" end
    if not self._staging then return false, "fragment_packet_not_started" end
    self._busy = true
    local released = self:_rollback()
    self._busy = false
    if not released then return false, "fragment_rollback_failed" end
    return true
end

--- Transfers completed output and its reservation after retiring redundant fragment storage.
--- @return string? payload Complete immutable parent bytes, absent on refusal.
--- @return SyncReservation? reservation Transferred output lease, which the consumer must release.
--- @return string? reason Incomplete, busy, closed or retryable fragment cleanup failure.
function FragmentReceiver:take()
    if self._closed or self._failed or self._taken then return nil, nil, "fragment_receiver_closed" end
    if self._busy or self._staging then return nil, nil, "fragment_receiver_in_use" end
    if not self._complete then return nil, nil, "fragment_block_incomplete" end
    self._busy, self._cleaning = true, true
    for slot = 1, self._count do
        if self._leases[slot] then
            if not FragmentReceiver._release(self._leases[slot]) then
                self._busy = false
                return nil, nil, "fragment_cleanup_failed"
            end
            self._bytes = self._bytes - #self._parts[slot]
            self._parts[slot], self._leases[slot] = false, false
        end
    end
    local payload, lease = self._output, self._outputReservation
    self._output, self._outputReservation, self._taken, self._cleaning, self._busy = nil, nil, true, false, false
    return payload, lease
end

--- Reads fragment progress without advancing time or consuming output.
--- @return integer? admitted Committed distinct fragments, absent after failure.
--- @return integer|string count Expected fragment count or closed reason.
--- @return integer? bytes Staged plus committed retained fragment bytes.
--- @return integer? staged Newly staged fragment count.
--- @return boolean? complete Whether assembled output is committed.
function FragmentReceiver:getStatus()
    if self._closed or self._failed or self._taken then return nil, "fragment_receiver_closed" end
    return self._admitted, self._count, self._bytes, self._pendingCount, self._complete
end

--- Fences the receiver after terminal connection failure and releases owned resources.
--- @return boolean released Whether all retained fragments and output were retired.
--- @return string? reason Busy or retryable cleanup failure.
function FragmentReceiver:fail()
    if self._closed then return false, "fragment_receiver_closed" end
    if self._busy then return false, "fragment_receiver_in_use" end
    self._failed, self._busy = true, true
    if not self:_rollback() then self._busy = false; return false, "fragment_cleanup_failed" end
    if self._outputReservation then
        self._output = nil
        if not FragmentReceiver._release(self._outputReservation) then
            self._busy = false
            return false, "fragment_cleanup_failed"
        end
        self._outputReservation = nil
    end
    for slot = 1, self._count do
        if self._leases and self._leases[slot] then
            if not FragmentReceiver._release(self._leases[slot]) then
                self._busy = false
                return false, "fragment_cleanup_failed"
            end
            self._bytes = self._bytes - #self._parts[slot]
            self._parts[slot], self._leases[slot] = false, false
        end
    end
    self._busy = false
    return true
end

--- Refuses to discard live fragments or output, then retires fixed metadata and diagnostics.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function FragmentReceiver:dispose()
    if self._busy then return false, "fragment_receiver_in_use" end
    if not self._reservation then return true end
    if self._staging or self._pendingCount ~= 0 or self._bytes ~= 0 or self._outputReservation
        or self._replacementReservation then
        return false, "fragment_receiver_in_use"
    end
    self._closed, self._busy = true, true
    local retired = pcall(FragmentReceiver._retire, self)
    self._busy = false
    if not retired then return false, "fragment_receiver_disposal_failed" end
    return true
end

--- Releases only owned fixed metadata and diagnostics after fragment obligations retire.
--- @return nil
function FragmentReceiver:_retire()
    self._parts, self._leases, self._pendingParts, self._pendingLeases = nil, nil, nil, nil
    self._pendingSlots, self._assembly = nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "fragment_receiver_reservation_release_failed")
        self._reservation = nil
    end
    self._registry, self._parentBlock, self._parentId, self._parentMode = nil, nil, nil, nil
end

return FragmentReceiver
