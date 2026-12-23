--- Proves bounded immediate rate admission, guarded clock failure and counter ownership.

local Class = require("statesync.core.Class")
local Clock = require("statesync.core.Clock")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local TokenBucket = require("statesync.core.TokenBucket")
local NoopLogger = require("statesync.core.NoopLogger")
local AllocationProbe = require("spec.support.AllocationProbe")

--- @class SyncBucketTestClock:SyncClock
--- @field value any Deliberately configurable observation.
--- @field reads integer Actual source observation count.
--- @field mode string? Optional nil-error or reentrant-operation mode.
--- @field target SyncTokenBucket? Borrowed reentrancy target.
--- @field innerAccepted boolean? Nested admission outcome.
--- @field innerReason string? Nested admission rejection.
--- @field innerDisposal SyncResult? Nested retirement outcome.
local TestClock = Class.define("SyncBucketTestClock", Clock)

--- Initializes an unobserved, independently logged test source.
--- @return SyncBucketTestClock clock Controlled borrowed source.
function TestClock:new()
    local clock = Clock.new(self)
    clock.value, clock.reads = 0, 0
    return clock
end

--- Returns controlled time or exercises an explicit source fault/reentrant operation.
--- @return any observation Deliberately untrusted time.
--- @return string? reason Closed source failure.
function TestClock:now()
    if self._disposed then return nil, "clock_closed" end
    self.reads = self.reads + 1
    if self.mode == "nil_error" then error(nil) end
    if self.mode == "reenter" then
        self.innerAccepted, self.innerReason = self.target:tryConsume(1)
        self.innerDisposal = self.target:dispose()
    end
    return self.value
end

--- @class SyncBucketRetirementLogger:SyncNoopLogger
--- @field failDispose boolean Whether retirement raises an opaque exception.
local RetirementLogger = Class.define("SyncBucketRetirementLogger", NoopLogger)

--- Wraps a real admitted no-output handle with one controlled cleanup fault.
--- @return SyncBucketRetirementLogger logger Independently owned diagnostic fixture.
function RetirementLogger:new()
    local logger = setmetatable(NoopLogger:new({ component = "CleanupFault" }), self)
    logger.failDispose = true
    return logger
end

--- Fails explicitly or delegates actual handle retirement to the existing implementation.
--- @return nil
function RetirementLogger:dispose()
    if self.failDispose then error(nil) end
    NoopLogger.dispose(self)
end

--- Registers functional, clock and resource acceptance cases.
--- @return nil
describe("TokenBucket", function()
    local budget, buckets, sources, diagnostics

    --- Creates and tracks one bucket with an independently owned controlled source.
    --- @param capacity integer Burst tokens.
    --- @param rate integer Tokens per second.
    --- @return SyncTokenBucket bucket Tracked admission owner.
    --- @return SyncBucketTestClock source Tracked borrowed source.
    local function create(capacity, rate)
        local source = TestClock:new()
        sources[#sources + 1] = source
        local bucket = TokenBucket:new({ budget = budget, clock = source, capacity = capacity, rate = rate })
        buckets[#buckets + 1] = bucket
        return bucket, source
    end

    --- Provides finite cold capacity without sampling any clock.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 16 }) })
        buckets, sources, diagnostics = {}, {}, {}
    end)

    --- Retires buckets before their borrowed sources and rejects leaked admissions.
    --- @return nil
    after_each(function()
        for _, bucket in ipairs(buckets) do assert.is_true(bucket:dispose().ok) end
        for _, source in ipairs(sources) do source:dispose() end
        for index = #diagnostics, 1, -1 do diagnostics[index]:dispose() end
        assert.is_true(budget:dispose().ok)
    end)

    --- Preserves fractional credit through refusals and keeps passive reads passive.
    --- @return nil
    it("starts with one burst and preserves partial replenishment without partial consumption", function()
        local bucket, source = create(3, 2)
        local available, status = bucket:getAvailable()
        assert.is_nil(available)
        assert.equals("token_bucket_uninitialized", status)
        local admitted, failure = bucket:tryConsume(1)
        assert.is_false(admitted)
        assert.equals("token_bucket_uninitialized", failure)
        assert.equals(0, source.reads)
        source.value = 10
        assert.is_true(bucket:update())
        assert.equals(3, bucket:getAvailable())
        assert.is_true(bucket:tryConsume(3))
        assert.equals(0, bucket:getAvailable())
        source.value = 10.125
        assert.is_true(bucket:update())
        local accepted, reason, wait = bucket:tryConsume(1)
        assert.is_false(accepted)
        assert.equals("rate_limited", reason)
        assert.equals(0.375, wait)
        source.value = 10.25
        assert.is_true(bucket:update())
        accepted, reason, wait = bucket:tryConsume(1)
        assert.is_false(accepted)
        assert.equals("rate_limited", reason)
        assert.equals(0.25, wait)
        source.value = 10.5
        assert.equals(0, bucket:getAvailable())
        assert.equals(3, source.reads)
        assert.is_false(bucket:tryConsume(1))
        assert.equals(3, source.reads)
        assert.is_true(bucket:update())
        assert.is_true(bucket:tryConsume(1))
        assert.equals(0, bucket:getAvailable())
        accepted, reason, wait = bucket:tryConsume(1)
        assert.is_false(accepted)
        assert.equals("rate_limited", reason)
        assert.equals(0.5, wait)
    end)

    --- Malformed/permanently oversized costs cannot advance time or burn the remaining tail.
    --- @return nil
    it("rejects malformed and oversized costs before sampling or mutating credit", function()
        local bucket, source = create(3, 1)
        for _, cost in ipairs({ 0, -1, 0.5, 281474976710656, math.huge, 0 / 0, "1", false, {} }) do
            local accepted, reason, wait = bucket:tryConsume(cost)
            assert.is_false(accepted)
            assert.equals("invalid_token_cost", reason)
            assert.is_nil(wait)
        end
        local accepted, reason, wait = bucket:tryConsume(4)
        assert.is_false(accepted)
        assert.equals("token_cost_exceeds_capacity", reason)
        assert.is_nil(wait)
        assert.equals(0, source.reads)
        assert.is_true(bucket:update())
        assert.equals(3, bucket:getAvailable())
        assert.is_true(bucket:tryConsume(2))
        accepted, reason = bucket:tryConsume(2)
        assert.is_false(accepted)
        assert.equals("rate_limited", reason)
        assert.equals(1, bucket:getAvailable())
        assert.is_true(bucket:tryConsume(1))
    end)

    --- Huge elapsed intervals/rates saturate at the burst instead of accumulating debt or excess.
    --- @return nil
    it("caps long-idle credit at the exact 48-bit burst boundary", function()
        local maximum = 281474976710655
        local bucket, source = create(maximum, maximum)
        assert.is_true(bucket:update())
        assert.is_true(bucket:tryConsume(maximum))
        source.value = 4294967296
        assert.is_true(bucket:update())
        assert.is_true(bucket:tryConsume(maximum))
        assert.equals(0, bucket:getAvailable())
        local accepted, reason = bucket:tryConsume(1)
        assert.is_false(accepted)
        assert.equals("rate_limited", reason)
    end)

    --- A recovered-looking provider never silently reopens a faulted bucket generation.
    --- @return nil
    it("fails closed on regressing, malformed, throwing and retired sources", function()
        for _, value in ipairs({ 9, -1, math.huge, 0 / 0, 4294967297, "10", {} }) do
            local bucket, source = create(2, 1)
            source.value = 10
            assert.is_true(bucket:update())
            assert.is_true(bucket:tryConsume(1))
            source.value = value
            local updated, updateReason = bucket:update()
            assert.is_false(updated)
            assert.equals("clock_failed", updateReason)
            local accepted, reason, wait = bucket:tryConsume(1)
            assert.is_false(accepted)
            assert.equals("clock_failed", reason)
            assert.is_nil(wait)
            source.value = 20
            assert.is_false(bucket:update())
            assert.is_false(bucket:tryConsume(1))
            local available
            available, reason = bucket:getAvailable()
            assert.is_nil(available)
            assert.equals("clock_failed", reason)
            assert.equals(2, source.reads)
        end
        local bucket, source = create(1, 1)
        source.mode = "nil_error"
        assert.is_false(bucket:update())
        source.mode = nil
        assert.is_false(bucket:update())
        assert.is_false(bucket:tryConsume(1))
        assert.equals(1, source.reads)
        bucket, source = create(1, 1)
        source:dispose()
        assert.is_false(bucket:update())
        local accepted, reason = bucket:tryConsume(1)
        assert.is_false(accepted)
        assert.equals("clock_failed", reason)
    end)

    --- A clock callback cannot double-spend, recursively observe or close the active bucket.
    --- @return nil
    it("rejects reentrant admission and disposal during the borrowed clock observation", function()
        local bucket, source = create(2, 1)
        source.mode, source.target = "reenter", bucket
        assert.is_true(bucket:update())
        assert.is_true(bucket:tryConsume(1))
        assert.is_false(source.innerAccepted)
        assert.equals("token_bucket_in_use", source.innerReason)
        assert.is_false(source.innerDisposal.ok)
        assert.equals("token_bucket_in_use", source.innerDisposal.error)
        assert.equals(1, source.reads)
        assert.equals(1, bucket:getAvailable())
        assert.equals(1, budget:getUsage("items"))
    end)

    --- Closing one owner releases its slot/logger but neither refills nor retires its source.
    --- @return nil
    it("has dedicated diagnostics, idempotent retirement and explicit closed outcomes", function()
        local bucket, source = create(2, 1)
        local other = create(2, 1)
        assert.is_not.equal(bucket.logger, other.logger)
        assert.is_not.equal(bucket.logger, source.logger)
        assert.equals(2, budget:getUsage("items"))
        assert.is_true(bucket:dispose().ok)
        assert.is_true(bucket:dispose().ok)
        assert.equals(1, budget:getUsage("items"))
        assert.equals(0, source:now())
        local accepted, reason = bucket:tryConsume(1)
        assert.is_false(accepted)
        assert.equals("token_bucket_closed", reason)
        local updated
        updated, reason = bucket:update()
        assert.is_false(updated)
        assert.equals("token_bucket_closed", reason)
        local available
        available, reason = bucket:getAvailable()
        assert.is_nil(available)
        assert.equals("token_bucket_closed", reason)
    end)

    --- A partially retired owner cannot admit work or lose its still-live accounting obligation.
    --- @return nil
    it("quarantines cleanup failure and retains the slot until a successful disposal retry", function()
        local bucket, source = create(1, 1)
        bucket.logger:dispose()
        local logger = RetirementLogger:new()
        diagnostics[#diagnostics + 1] = logger
        bucket.logger = logger
        local outcome = bucket:dispose()
        logger.failDispose = false
        assert.is_false(outcome.ok)
        assert.equals("token_bucket_dispose_failed", outcome.error)
        assert.equals(1, budget:getUsage("items"))
        local accepted, reason = bucket:tryConsume(1)
        assert.is_false(accepted)
        assert.equals("token_bucket_closed", reason)
        assert.is_true(bucket:dispose().ok)
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, source:now())
    end)

    --- A later clock-handle failure must roll back the bucket handle and its admitted slot.
    --- @return nil
    it("rolls back after bucket logging succeeds but guarded-clock logging cannot fit", function()
        local parent = NoopLogger:new({ component = string.rep("A", 64) })
        diagnostics[#diagnostics + 1] = parent
        for _, width in ipairs({ 64, 64, 45 }) do
            parent = parent:child(string.rep("A", width))
            diagnostics[#diagnostics + 1] = parent
        end
        local source = TestClock:new()
        sources[#sources + 1] = source
        local handlesBefore = NoopLogger._liveHandles
        --- Derives a bucket scope that fits, followed by a clock scope that exceeds its ceiling.
        --- @return nil
        assert.has_error(function()
            TokenBucket:new({ budget = budget, clock = source, capacity = 1, rate = 1, logger = parent })
        end, "token_bucket_initialization_failed")
        assert.equals(0, budget:getActiveReservations())
        assert.equals(handlesBefore, NoopLogger._liveHandles)
        assert.equals(0, source.reads)
    end)

    --- Invalid declarations and exhausted slots cannot leave admitted work or sampled clocks.
    --- @return nil
    it("validates finite integer declarations and refuses counter-slot exhaustion", function()
        local source = TestClock:new()
        sources[#sources + 1] = source
        for _, value in ipairs({ 0, -1, 0.5, 281474976710656, math.huge, 0 / 0, "1", false, {} }) do
            --- Attempts a malformed frozen burst declaration.
            --- @return nil
            assert.has_error(function()
                TokenBucket:new({ budget = budget, clock = source, capacity = value, rate = 1 })
            end, "invalid_token_bucket_capacity")
            --- Attempts a malformed frozen refill-rate declaration.
            --- @return nil
            assert.has_error(function()
                TokenBucket:new({ budget = budget, clock = source, capacity = 1, rate = value })
            end, "invalid_token_bucket_rate")
            assert.equals(0, budget:getActiveReservations())
        end
        for _ = 1, 16 do create(1, 1) end
        --- Attempts admission beyond the finite item capacity.
        --- @return nil
        assert.has_error(function() create(1, 1) end, "token_bucket_capacity_unavailable")
        assert.equals(16, budget:getActiveReservations())
        assert.equals(0, source.reads)
    end)

    --- Measures the actual weighted/guarded dispatch rather than a stand-in arithmetic loop.
    --- @return nil
    it("keeps 10000 warmed guarded admissions below 4 KiB Lua heap", function()
        local bucket, source = create(3, 2)
        --- Advances the controlled source and admits a complete fixed-weight burst.
        --- @param count integer Fixed admission iterations.
        --- @return nil
        local function consume(count)
            for _ = 1, count do
                source.value = source.value + 1.5
                if not bucket:update() then error("token_update_mismatch") end
                if not bucket:tryConsume(3) then error("token_admission_mismatch") end
            end
        end
        local ok, growth = AllocationProbe.measure(consume, 10000)
        assert.is_true(ok)
        assert.is_true(growth <= 4, ("token bucket grew %.3f KiB; limit 4 KiB"):format(growth))
        assert.equals(40000, source.reads)
        assert.equals(0, bucket:getAvailable())
    end)
end)
