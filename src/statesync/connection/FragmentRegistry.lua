--- Tracks bounded fragmented-parent identities and owns their reassembly lifetimes.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")

--- @class SyncFragmentDescription
--- @field block integer Non-reused connection-local block ID.
--- @field parentType integer Profiled parent message type.
--- @field mode "reliable"|"ordered" Parent delivery mode.
--- @field stream integer? Ordered stream ID, absent for reliable delivery.
--- @field id integer Parent message ID in the selected delivery space.
--- @field totalBytes integer Complete parent payload bytes.
--- @field fragmentBytes integer Fixed nominal fragment size.
--- @field fragmentCount integer Exact number of fragments.
--- @field now number Current compensated active time.
--- @field deadline number Initial absolute reassembly deadline.

--- @class SyncFragmentRegistryRecord
--- @field block integer? Retained block ID, absent for a free slot.
--- @field parentType integer? Parent message type.
--- @field mode "reliable"|"ordered"|nil Delivery mode.
--- @field stream integer? Ordered stream ID.
--- @field id integer? Parent message ID.
--- @field totalBytes integer? Complete parent length.
--- @field fragmentBytes integer? Fixed nominal fragment length.
--- @field fragmentCount integer? Exact fragment count.
--- @field receiver SyncFragmentReceiver? Owned live or cleanup-pending receiver.
--- @field done boolean Whether completed output was transferred and the receiver retired.

--- @class SyncFragmentRegistryOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope for all blocks.
--- @field capacity integer Maximum live and completed block identities, 1 through 256.
--- @field maximumBytes integer Maximum parent payload bytes, 1 through 262144.
--- @field maximumFragmentBytes integer Maximum nominal fragment size, 1 through 1200.
--- @field maximumFragments integer Maximum fragments per parent, 1 through 1024.
--- @field maximumBlockId integer Largest selected non-wrapping block ID.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncFragmentRegistry
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _budget SyncBudget Borrowed aggregate accounting scope.
--- @field private _reservation SyncReservation? Owned identity slot reservation.
--- @field private _records SyncFragmentRegistryRecord[]? Fixed retained identity slots.
--- @field private _capacity integer Maximum retained identities.
--- @field private _maximumBytes integer Maximum parent payload size.
--- @field private _maximumFragmentBytes integer Maximum nominal fragment size.
--- @field private _maximumFragments integer Maximum fragment count.
--- @field private _maximumBlockId integer Largest selected block ID.
--- @field private _floor integer Lowest block ID not explicitly retired.
--- @field private _count integer Number of live and completed retained identities.
--- @field private _cursor integer Next identity slot considered for timeout.
--- @field private _completionCursor integer Next identity slot considered for completed cleanup.
--- @field private _time number Last accepted nondecreasing active-time observation.
--- @field private _failed boolean Whether terminal cleanup has fenced admission.
--- @field private _closed boolean Whether final retirement has begun.
--- @field private _busy boolean Whether construction, retirement or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local FragmentRegistry = Class.define("SyncFragmentRegistry")

--- Initializes fixed slots and derives the dedicated diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function FragmentRegistry:_initialize(parent)
    for index = 1, self._capacity do self._records[index] = { done = false } end
    self.logger = LoggerFactory.derive(parent, "FragmentRegistry")
end

--- Creates a fixed-capacity registry without allocating any fragment payloads.
--- Constructor cleanup failure throws the fenced owner for an explicit retry.
--- @param options SyncFragmentRegistryOptions Borrowed budget and selected bounds.
--- @return SyncFragmentRegistry registry Open empty registry.
function FragmentRegistry:new(options)
    assert(self == FragmentRegistry, "invalid_fragment_registry_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_fragment_registry_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "maximumBytes"
            or key == "maximumFragmentBytes" or key == "maximumFragments" or key == "maximumBlockId"
            or key == "logger", "invalid_fragment_registry_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"), "invalid_fragment_registry_budget")
    assert(FragmentReceiver._integer(options.capacity, 1, 256), "invalid_fragment_registry_capacity")
    assert(FragmentReceiver._integer(options.maximumBytes, 1, Limits.bootstrap():get("codecBufferBytes")),
        "invalid_fragment_registry_bytes")
    assert(FragmentReceiver._integer(options.maximumFragmentBytes, 1, Limits.bootstrap():get("bootstrapDatagramBytes")),
        "invalid_fragment_registry_fragment_bytes")
    assert(FragmentReceiver._integer(options.maximumFragments, 1, 1024), "invalid_fragment_registry_fragments")
    assert(FragmentReceiver._integer(options.maximumBlockId, 0, Limits.bootstrap():get("sequenceValue")),
        "invalid_fragment_registry_block_id")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _budget = budget, _records = {}, _capacity = options.capacity, _maximumBytes = options.maximumBytes,
        _maximumFragmentBytes = options.maximumFragmentBytes, _maximumFragments = options.maximumFragments,
        _maximumBlockId = options.maximumBlockId, _floor = 0, _count = 0, _cursor = 1, _completionCursor = 1, _time = 0,
        _failed = false, _closed = false, _busy = false,
    }, FragmentRegistry)
    local admitted = Budget.reserve(budget, { items = 1 + 10 * options.capacity })
    assert(admitted.ok, "fragment_registry_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(FragmentRegistry._initialize, owner, parent) then
        if not pcall(FragmentRegistry.dispose, owner) then error(owner, 0) end
        error("fragment_registry_initialization_failed", 2)
    end
    return owner
end

--- Validates one complete description without retaining caller-owned tables.
--- @param description any Candidate immutable scalar description.
--- @return boolean valid Whether every field and geometry is bounded.
function FragmentRegistry:_valid(description)
    if type(description) ~= "table" or getmetatable(description) ~= nil then return false end
    for key in next, description do
        if key ~= "block" and key ~= "parentType" and key ~= "mode" and key ~= "stream" and key ~= "id"
            and key ~= "totalBytes" and key ~= "fragmentBytes" and key ~= "fragmentCount"
            and key ~= "now" and key ~= "deadline" then return false end
    end
    local maximum = Limits.bootstrap():get("sequenceValue")
    if not FragmentReceiver._integer(description.block, 0, self._maximumBlockId)
        or not FragmentReceiver._integer(description.parentType, 0, maximum)
        or not FragmentReceiver._integer(description.id, 0, maximum)
        or not FragmentReceiver._integer(description.totalBytes, 1, self._maximumBytes)
        or not FragmentReceiver._integer(description.fragmentBytes, 1, self._maximumFragmentBytes)
        or not FragmentReceiver._integer(description.fragmentCount, 1, self._maximumFragments)
        or not FragmentReceiver._clock(description.now) or not FragmentReceiver._clock(description.deadline)
        or description.deadline <= description.now then return false end
    if description.fragmentCount ~= math.ceil(description.totalBytes / description.fragmentBytes) then return false end
    if description.mode == "reliable" then return description.stream == nil end
    return description.mode == "ordered" and FragmentReceiver._integer(description.stream, 0, maximum)
end

--- Compares immutable identity and geometry while ignoring later time observations.
--- @param record SyncFragmentRegistryRecord Retained identity.
--- @param description SyncFragmentDescription Candidate identity.
--- @return boolean matches Whether every wire-significant field matches.
function FragmentRegistry._matches(record, description)
    return record.parentType == description.parentType and record.mode == description.mode
        and record.stream == description.stream and record.id == description.id
        and record.totalBytes == description.totalBytes and record.fragmentBytes == description.fragmentBytes
        and record.fragmentCount == description.fragmentCount
end

--- Clears one retired identity slot without touching any receiver.
--- @param record SyncFragmentRegistryRecord Retired identity slot.
--- @return nil
function FragmentRegistry._clear(record)
    record.block, record.parentType, record.mode, record.stream, record.id = nil, nil, nil, nil, nil
    record.totalBytes, record.fragmentBytes, record.fragmentCount, record.receiver, record.done =
        nil, nil, nil, nil, false
end

--- Finds a retained identity and a free slot without changing registry state.
--- @param description SyncFragmentDescription Validated candidate identity.
--- @return SyncFragmentRegistryRecord? record Matching identity, if retained.
--- @return SyncFragmentRegistryRecord? free Available slot, if one exists.
--- @return string? reason Conflicting block or parent identity.
function FragmentRegistry:_find(description)
    local free
    for index = 1, self._capacity do
        local record = self._records[index]
        if record.block == description.block then
            if not FragmentRegistry._matches(record, description) then return nil, nil, "conflicting_fragment_block" end
            return record, free
        elseif record.block ~= nil then
            if record.mode == description.mode and record.stream == description.stream and record.id == description.id then
                return nil, nil, "conflicting_fragment_parent"
            end
        elseif not free then
            free = record
        end
    end
    return nil, free
end

--- Inspects a validated identity without allocating a new block or advancing time.
--- @param description any Candidate wire identity and active-time deadline.
--- @return string status existing, completed, missing, pending retirement, or a stable refusal.
--- @return SyncFragmentReceiver? receiver Borrowed receiver for an existing live block.
function FragmentRegistry:inspect(description)
    if self._closed or self._failed then return "fragment_registry_closed" end
    if self._busy then return "fragment_registry_in_use" end
    if not self:_valid(description) then return "invalid_fragment_description" end
    if description.now < self._time then return "invalid_fragment_time" end
    if description.block < self._floor then return "fragment_block_stale" end
    local record, _, reason = self:_find(description)
    if reason then return reason end
    if not record then return "missing" end
    if record.done then return "completed" end
    if record.receiver._taken then return "fragment_parent_pending_retirement" end
    if record.receiver._failed or record.receiver._closed then return "fragment_receiver_closed" end
    return "existing", record.receiver
end

--- Resolves or creates one block after bounded identity and aggregate-budget admission.
--- A returned receiver is borrowed and must be serialized with this registry.
--- @param description any Validated wire identity and initial active-time deadline.
--- @return SyncFragmentReceiver? receiver Borrowed receiver, absent for a completed parent or refusal.
--- @return string status new, existing, completed or a stable refusal.
function FragmentRegistry:open(description)
    if self._closed or self._failed then return nil, "fragment_registry_closed" end
    if self._busy then return nil, "fragment_registry_in_use" end
    if not self:_valid(description) then return nil, "invalid_fragment_description" end
    if description.now < self._time then return nil, "invalid_fragment_time" end
    if description.block < self._floor then return nil, "fragment_block_stale" end
    local record, free, reason = self:_find(description)
    if reason then return nil, reason end
    if record then
        if record.done then return nil, "fragment_parent_completed" end
        if record.receiver._taken then return nil, "fragment_parent_pending_retirement" end
        if record.receiver._failed or record.receiver._closed then return nil, "fragment_receiver_closed" end
        self._time = description.now
        return record.receiver, "existing"
    end
    if not free then return nil, "fragment_registry_full" end
    self._busy = true
    local created, receiver = pcall(FragmentReceiver.new, FragmentReceiver, {
        budget = self._budget, totalBytes = description.totalBytes, fragmentBytes = description.fragmentBytes,
        maximumFragments = self._maximumFragments, now = description.now, deadline = description.deadline,
        logger = self.logger,
    })
    if not created then
        if Class.isInstance(receiver, FragmentReceiver) then
            free.receiver, free.block, self._count, self._failed = receiver, description.block, self._count + 1, true
        end
        self._busy = false
        return nil, "fragment_receiver_unavailable"
    end
    free.block, free.parentType, free.mode, free.stream, free.id = description.block, description.parentType,
        description.mode, description.stream, description.id
    free.totalBytes, free.fragmentBytes, free.fragmentCount = description.totalBytes, description.fragmentBytes,
        description.fragmentCount
    receiver._registry, receiver._parentBlock, receiver._parentId, receiver._parentMode =
        self, description.block, description.id, description.mode
    free.receiver, free.done = receiver, false
    self._count, self._time, self._busy = self._count + 1, description.now, false
    return receiver, "new"
end

--- Resolves the wire identity of a currently owned completion-queue receiver.
--- @param receiver any Borrowed fragment receiver returned by this registry.
--- @return integer? block Block ID, absent on refusal.
--- @return integer? parentType Original message type.
--- @return "reliable"|"ordered"|nil mode Parent delivery mode.
--- @return integer? stream Ordered stream, absent for reliable delivery.
--- @return integer? id Parent message ID.
--- @return string? reason Closed, busy, invalid or unknown receiver.
function FragmentRegistry:getIdentity(receiver)
    if self._closed or self._failed then return nil, nil, nil, nil, nil, "fragment_registry_closed" end
    if self._busy then return nil, nil, nil, nil, nil, "fragment_registry_in_use" end
    if not Class.isInstance(receiver, FragmentReceiver) then
        return nil, nil, nil, nil, nil, "invalid_fragment_receiver"
    end
    for index = 1, self._capacity do
        local record = self._records[index]
        if record.receiver == receiver and not record.done then
            return record.block, record.parentType, record.mode, record.stream, record.id
        end
    end
    return nil, nil, nil, nil, nil, "fragment_receiver_not_found"
end

--- Checks a bounded rotating set of blocks for delivery expiry.
--- @param now any Finite nondecreasing compensated active-time observation.
--- @param maximumWork any Maximum identity slots visited, 1 through registry capacity.
--- @return boolean healthy Whether all visited blocks remain valid.
--- @return integer|string visited Number of slots checked or stable refusal.
function FragmentRegistry:checkTimeouts(now, maximumWork)
    if self._closed or self._failed then return false, "fragment_registry_closed" end
    if self._busy then return false, "fragment_registry_in_use" end
    if not FragmentReceiver._clock(now) or now < self._time then return false, "invalid_fragment_time" end
    if not FragmentReceiver._integer(maximumWork, 1, self._capacity) then return false, "invalid_fragment_registry_work" end
    self._busy, self._time = true, now
    for _ = 1, maximumWork do
        local record = self._records[self._cursor]
        local receiver = record.receiver
        if receiver and not record.done and not receiver._taken then
            if receiver._closed then
                self._busy = false
                return false, "fragment_receiver_cleanup_pending"
            end
            if receiver._staging or receiver._busy or receiver._aborting then
                self._busy = false
                return false, "fragment_receiver_in_use"
            end
            local called, healthy, reason = pcall(FragmentReceiver.checkTimeout, receiver, now)
            if not called or not healthy then
                self._failed, self._busy = true, false
                return false, reason or "fragment_timeout_check_failed"
            end
        end
        self._cursor = self._cursor % self._capacity + 1
    end
    self._busy = false
    return true, maximumWork
end

--- Discards an unacknowledged block only when no fragment or transaction remains retained.
--- @param block any Selected retained block ID.
--- @return boolean discarded Whether the empty identity and receiver were retired.
--- @return string? reason Unknown, nonempty, busy or retryable cleanup refusal.
function FragmentRegistry:discardEmpty(block)
    if self._closed or self._failed then return false, "fragment_registry_closed" end
    if self._busy then return false, "fragment_registry_in_use" end
    if not FragmentReceiver._integer(block, 0, self._maximumBlockId) then return false, "invalid_fragment_block" end
    for index = 1, self._capacity do
        local record = self._records[index]
        if record.block == block then
            local receiver = record.receiver
            if record.done or not receiver or receiver._failed or receiver._busy
                or receiver._complete or receiver._taken or receiver._cleaning
                or receiver._staging or receiver._admitted ~= 0
                or receiver._pendingCount ~= 0 or receiver._bytes ~= 0 or receiver._outputReservation then
                return false, "fragment_block_in_use"
            end
            self._busy = true
            local called, disposed, reason = pcall(FragmentReceiver.dispose, receiver)
            self._busy = false
            if not called or not disposed then return false, reason or "fragment_receiver_cleanup_failed" end
            FragmentRegistry._clear(record)
            self._count = self._count - 1
            return true
        end
    end
    return false, "fragment_block_not_found"
end

--- Removes one identity only after its payload was transferred and its receiver retired.
--- The completed identity remains as a deduplication tombstone.
--- @param block any Selected retained block ID.
--- @return boolean completed Whether the receiver retired and the tombstone is retained.
--- @return string? reason Unknown, incomplete, busy or retryable cleanup refusal.
function FragmentRegistry:complete(block)
    if self._closed or self._failed then return false, "fragment_registry_closed" end
    if self._busy then return false, "fragment_registry_in_use" end
    if not FragmentReceiver._integer(block, 0, self._maximumBlockId) then return false, "invalid_fragment_block" end
    for index = 1, self._capacity do
        local record = self._records[index]
        if record.block == block then
            if record.done then return true end
            if not record.receiver._taken then return false, "fragment_parent_not_transferred" end
            self._busy = true
            local called, disposed, reason = pcall(FragmentReceiver.dispose, record.receiver)
            self._busy = false
            if not called or not disposed then return false, reason or "fragment_receiver_cleanup_failed" end
            record.receiver, record.done = nil, true
            return true
        end
    end
    return false, "fragment_block_not_found"
end

--- Retires transferred receivers in a bounded rotating scan, retaining identity tombstones.
--- Failed receiver cleanup leaves its slot selected for retry.
--- @param maximumWork any Maximum identity slots visited, 1 through registry capacity.
--- @return boolean progressed Whether the selected cleanup scan succeeded.
--- @return integer|string visited Number of slots checked or stable cleanup refusal.
function FragmentRegistry:completeTaken(maximumWork)
    if self._closed or self._failed then return false, "fragment_registry_closed" end
    if self._busy then return false, "fragment_registry_in_use" end
    if not FragmentReceiver._integer(maximumWork, 1, self._capacity) then return false, "invalid_fragment_registry_work" end
    self._busy = true
    for _ = 1, maximumWork do
        local record = self._records[self._completionCursor]
        if record.receiver and record.receiver._taken then
            local called, disposed, reason = pcall(FragmentReceiver.dispose, record.receiver)
            if not called or not disposed then
                self._busy = false
                return false, reason or "fragment_receiver_cleanup_failed"
            end
            record.receiver, record.done = nil, true
        end
        self._completionCursor = self._completionCursor % self._capacity + 1
    end
    self._busy = false
    return true, maximumWork
end

--- Retires completed tombstones below an externally established replay-safe block floor.
--- Refuses atomically if any selected block remains live.
--- @param floor any Monotonic lower bound through one past the configured maximum.
--- @return boolean retired Whether the complete requested range was retired.
--- @return string? reason Invalid floor, active block or lifecycle refusal.
function FragmentRegistry:retireBefore(floor)
    if self._closed or self._failed then return false, "fragment_registry_closed" end
    if self._busy then return false, "fragment_registry_in_use" end
    if not FragmentReceiver._integer(floor, self._floor, self._maximumBlockId + 1) then
        return false, "invalid_fragment_floor"
    end
    for index = 1, self._capacity do
        local record = self._records[index]
        if record.block ~= nil and record.block < floor and not record.done then
            return false, "fragment_block_in_use"
        end
    end
    for index = 1, self._capacity do
        local record = self._records[index]
        if record.block ~= nil and record.block < floor then
            FragmentRegistry._clear(record)
            self._count = self._count - 1
        end
    end
    self._floor = floor
    return true
end

--- Fences the registry and retires a bounded number of blocks after connection failure.
--- @param maximumWork any Maximum retained identities retired, 1 through 256.
--- @return boolean progressed Whether the cleanup step succeeded.
--- @return string status pending, done or retryable cleanup refusal.
function FragmentRegistry:fail(maximumWork)
    if self._closed then return false, "fragment_registry_closed" end
    if self._busy then return false, "fragment_registry_in_use" end
    if not FragmentReceiver._integer(maximumWork, 1, 256) then return false, "invalid_fragment_registry_work" end
    self._failed, self._busy = true, true
    local work = 0
    for index = 1, self._capacity do
        local record = self._records[index]
        if record.block ~= nil and work < maximumWork then
            if record.receiver then
                if not record.receiver._closed then
                    local called, failed, reason = pcall(FragmentReceiver.fail, record.receiver)
                    if not called or not failed then
                        self._busy = false
                        return false, reason or "fragment_cleanup_failed"
                    end
                end
                local retired, disposed, failure = pcall(FragmentReceiver.dispose, record.receiver)
                if not retired or not disposed then self._busy = false; return false, failure or "fragment_cleanup_failed" end
                record.receiver = nil
            end
            FragmentRegistry._clear(record)
            self._count, work = self._count - 1, work + 1
        end
    end
    self._busy = false
    return true, self._count == 0 and "done" or "pending"
end

--- Retires an empty registry without closing the borrowed budget.
--- @return nil
function FragmentRegistry:dispose()
    if self._busy or self._count ~= 0 then error("fragment_registry_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._busy = true, true
    local retired = pcall(FragmentRegistry._retire, self)
    self._busy = false
    if not retired then error("fragment_registry_disposal_failed", 2) end
end

--- Releases diagnostics and fixed identity accounting in retryable order.
--- @return nil
function FragmentRegistry:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "fragment_registry_reservation_release_failed")
        self._reservation = nil
    end
    self._records, self._budget = nil, nil
end

return FragmentRegistry
