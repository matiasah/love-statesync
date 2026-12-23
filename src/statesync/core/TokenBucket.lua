--- Admits finite weighted work immediately under a guarded monotonic token budget.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local maximum = Limits.bootstrap():get("tokenBucketUnits")

--- @class SyncTokenBucketOptions
--- @field budget SyncBudget Parent containing an items dimension.
--- @field clock SyncClock Borrowed qualified nonblocking monotonic source.
--- @field capacity integer Positive finite burst tokens, at most 2^48-1.
--- @field rate integer Positive finite tokens per second, at most 2^48-1.
--- @field logger SyncLogger? Parent diagnostic handle; defaults to the budget logger.

--- @class SyncTokenBucket
--- @field protected logger SyncLogger? Dedicated diagnostic handle, absent before initialization/after retirement.
--- @field private _clock SyncGuardedClock? Owned wrapper; its underlying source is borrowed.
--- @field private _reservation SyncReservation? Fixed counter-slot admission.
--- @field private _capacity integer Frozen maximum burst.
--- @field private _rate integer Frozen tokens per second.
--- @field private _tokens number Cached tokens, including fractional replenishment.
--- @field private _last number|false Previous valid observation or false before first admission.
--- @field private _inUse boolean Whether observation or retirement is in progress.
--- @field private _disposed boolean Whether admission has permanently closed.
--- @field private _done SyncResult Shared successful retirement result.
--- @field private _busy SyncResult Shared reentrant retirement rejection.
--- @field private _retireFailed SyncResult Shared retryable cleanup failure.
local TokenBucket = Class.define("SyncTokenBucket")
TokenBucket._done = Result.success()
TokenBucket._busy = Result.failure("token_bucket_in_use")
TokenBucket._retireFailed = Result.failure("token_bucket_dispose_failed")

--- Initializes dedicated diagnostic and clock ownership after counter-slot admission.
--- @param parent SyncLogger Validated parent diagnostic handle.
--- @param source SyncClock Borrowed validated clock.
--- @return nil
function TokenBucket:_initialize(parent, source)
    self.logger = LoggerFactory.derive(parent, "TokenBucket")
    self._clock = GuardedClock:new({ source = source, logger = self.logger })
end

--- Constructs a finite burst; failed rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncTokenBucketOptions Frozen capacity/rate, budget, source and optional logger.
--- @return SyncTokenBucket bucket Independently owned immediate admission gate.
function TokenBucket:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_token_bucket_options")
    for key in next, options do
        assert(key == "budget" or key == "clock" or key == "capacity" or key == "rate"
            or key == "logger", "invalid_token_bucket_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_token_bucket_budget")
    local capacity, rate = options.capacity, options.rate
    assert(type(capacity) == "number" and capacity >= 1 and capacity <= maximum
        and capacity % 1 == 0, "invalid_token_bucket_capacity")
    assert(type(rate) == "number" and rate >= 1 and rate <= maximum
        and rate % 1 == 0, "invalid_token_bucket_rate")
    local source = Clock.validate(options.clock)
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local bucket = setmetatable({
        _capacity = capacity, _rate = rate, _tokens = capacity, _last = false,
        _inUse = false, _disposed = false,
    }, self)
    assert(Class.isInstance(bucket, TokenBucket), "invalid_token_bucket_class")
    local admission = options.budget:reserve({ items = 1 })
    assert(admission.ok, "token_bucket_capacity_unavailable")
    bucket._reservation = admission.value
    local initialized = pcall(TokenBucket._initialize, bucket, parent, source)
    if not initialized then
        bucket._disposed = true
        if not pcall(TokenBucket._retire, bucket) then error(bucket, 0) end
        error("token_bucket_initialization_failed", 2)
    end
    return bucket
end

--- Replenishes cached credit from an already validated nondecreasing observation.
--- @param now number Trusted seconds in the guarded source domain.
--- @return nil
function TokenBucket:_refill(now)
    if self._last then
        local elapsed = now - self._last
        local missing = self._capacity - self._tokens
        if elapsed >= missing / self._rate then
            self._tokens = self._capacity
        else
            self._tokens = math.min(self._capacity, self._tokens + elapsed * self._rate)
        end
    end
    self._last = now
end

--- Observes time once from the owning update and replenishes cached credit.
--- @return boolean updated Whether a trusted observation was applied.
--- @return string? reason Stable closed/reentrant/clock failure code.
function TokenBucket:update()
    if self._disposed then return false, "token_bucket_closed" end
    if self._inUse then return false, "token_bucket_in_use" end
    local clock = assert(self._clock, "token_bucket_clock_missing")
    self._inUse = true
    local now = clock:now()
    self._inUse = false
    if now == nil then return false, "clock_failed" end
    self:_refill(now)
    return true
end

--- Burns the entire integer cost from cached credit without sampling time or waiting.
--- @param cost any Positive exact integer tokens, at most 2^48-1; no default.
--- @return boolean accepted Whether the complete cost was consumed.
--- @return string? reason Stable refusal code, absent on success.
--- @return number? retryAfterSeconds Advisory duration only for rate_limited, not a reservation.
function TokenBucket:tryConsume(cost)
    if self._disposed then return false, "token_bucket_closed" end
    if self._inUse then return false, "token_bucket_in_use" end
    local clock = assert(self._clock, "token_bucket_clock_missing")
    if clock:getFault() then return false, "clock_failed" end
    if type(cost) ~= "number" or cost < 1 or cost > maximum or cost % 1 ~= 0 then
        return false, "invalid_token_cost"
    end
    if cost > self._capacity then return false, "token_cost_exceeds_capacity" end
    if self._last == false then return false, "token_bucket_uninitialized" end
    if cost > self._tokens then return false, "rate_limited", (cost - self._tokens) / self._rate end
    self._tokens = self._tokens - cost
    return true
end

--- Reads cached whole-token availability without sampling time or promising admission.
--- @return integer? available Cached whole tokens, absent after closure or an observed clock fault.
--- @return string? reason Stable closed/clock failure code.
function TokenBucket:getAvailable()
    if self._disposed then return nil, "token_bucket_closed" end
    if self._clock:getFault() then return nil, "clock_failed" end
    if self._last == false then return nil, "token_bucket_uninitialized" end
    return math.floor(self._tokens)
end

--- Retires owned resources in retryable order without closing the borrowed clock source.
--- @return nil
function TokenBucket:_retire()
    if self._clock then self._clock:dispose(); self._clock = nil end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "token_bucket_reservation_release_failed")
        self._reservation = nil
    end
end

--- Closes admission and releases ownership; a cleanup failure retains accounting for retry.
--- @return SyncResult result Shared success, in-use rejection, or explicit cleanup failure.
function TokenBucket:dispose()
    if self._inUse then return TokenBucket._busy end
    if self._reservation == nil then return TokenBucket._done end
    self._disposed, self._inUse = true, true
    local retired = pcall(TokenBucket._retire, self)
    self._inUse = false
    if not retired then return TokenBucket._retireFailed end
    return TokenBucket._done
end

return TokenBucket
