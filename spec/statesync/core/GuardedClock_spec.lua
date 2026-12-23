--- Verifies fail-closed clock faults, passive inspection and borrowed-source lifetime.

local Class = require("statesync.core.Class")
local Clock = require("statesync.core.Clock")
local GuardedClock = require("statesync.core.GuardedClock")
local NoopLogger = require("statesync.core.NoopLogger")

--- @class SyncClockFaultLogger:SyncNoopLogger
--- @field remaining integer Injected retirement failures.
--- @field target SyncClock? Borrowed reentrancy fixture.
--- @field nestedOk boolean? Nested disposal outcome.
--- @field nestedReason string? Nested disposal error.
--- @diagnostic disable-next-line: assign-type-mismatch
local FaultLogger = Class.define("SyncClockFaultLogger", NoopLogger)

--- Attempts recursive cleanup and fails once before retiring normally.
--- @return nil
function FaultLogger:dispose()
    if self.target then
        local target = self.target
        self.target = nil
        self.nestedOk, self.nestedReason = pcall(target.dispose, target)
    end
    if self.remaining > 0 then
        self.remaining = self.remaining - 1
        error("injected_logger_fault")
    end
    NoopLogger.dispose(self)
end

--- @class SyncScriptedClock:SyncClock
--- @field private _value any Deliberately configurable provider observation.
--- @field private _reason string? Deliberately configurable provider failure.
--- @field private _throws boolean Whether the provider throws an opaque error.
--- @field private _reads integer Number of source observations.
local ScriptedClock = Class.define("SyncScriptedClock", Clock)

--- Constructs a controllable source without sampling it.
--- @param options table Initial value and optional parent logger.
--- @return SyncScriptedClock clock Fault-injecting source.
function ScriptedClock:new(options)
    local clock = Clock.new(self, { logger = options.logger })
    clock._value, clock._reason, clock._throws, clock._reads = options.value, nil, false, 0
    return clock
end

--- Returns or throws the explicitly scripted provider outcome.
--- @return any value Deliberately untrusted observation.
--- @return string? reason Configured failure, absent by default.
function ScriptedClock:now()
    if self._disposed then return nil, "clock_closed" end
    self._reads = self._reads + 1
    if self._throws then error(setmetatable({}, { __tostring = error })) end
    return self._value, self._reason
end

--- Registers guarded observation scenarios.
--- @return nil
describe("GuardedClock", function()
    local owned = {}

    --- Creates and tracks a source and its borrowing wrapper.
    --- @param value any Initial provider observation.
    --- @return SyncGuardedClock guarded Dedicated wrapper.
    --- @return SyncScriptedClock source Controlled provider.
    local function create(value)
        local source = ScriptedClock:new({ value = value })
        owned[#owned + 1] = source
        local guarded = GuardedClock:new({ source = source })
        owned[#owned + 1] = guarded
        return guarded, source
    end

    --- Retires wrappers before their independent providers.
    --- @return nil
    after_each(function()
        for index = #owned, 1, -1 do owned[index]:dispose() end
        owned = {}
    end)

    --- Checks zero/equal/forward observations and inspection that never samples.
    --- @return nil
    it("accepts nondecreasing time and keeps construction and getters passive", function()
        local guarded, source = create(0)
        assert.equals(0, source._reads)
        assert.is_nil(guarded:getLastObservation())
        assert.is_nil(guarded:getFault())
        assert.equals(0, source._reads)
        assert.equals(0, guarded:now())
        assert.equals(0, guarded:now())
        source._value = 1000000
        assert.equals(1000000, guarded:now())
        assert.equals(3, source._reads)
        assert.equals(1000000, guarded:getLastObservation())
        assert.equals(3, source._reads)
    end)

    --- Prevents a recovered-looking sample from silently restoring confidence.
    --- @return nil
    it("latches regressions without clamping or automatic recovery", function()
        local guarded, source = create(10)
        assert.equals(10, guarded:now())
        source._value = 9
        local value, reason = guarded:now()
        assert.is_nil(value)
        assert.equals("clock_regressed", reason)
        source._value = 20
        value, reason = guarded:now()
        assert.is_nil(value)
        assert.equals("clock_regressed", reason)
        assert.equals(2, source._reads)
        assert.equals(10, guarded:getLastObservation())
    end)

    --- Rejects malformed time rather than producing a plausible zero/default.
    --- @return nil
    it("rejects negative, nonfinite, over-range and nonnumeric observations", function()
        for _, observed in ipairs({ -1, math.huge, 0 / 0, 4294967297, "10", {} }) do
            local guarded = create(observed)
            local value, reason = guarded:now()
            assert.is_nil(value)
            assert.equals("invalid_clock_value", reason)
        end
    end)

    --- Sanitizes thrown and returned provider errors at the narrow source boundary.
    --- @return nil
    it("reports safe source failure codes without serializing caught objects", function()
        local guarded, source = create(10)
        source._throws = true
        local value, reason = guarded:now()
        assert.is_nil(value)
        assert.equals("clock_source_failed", reason)
        local other, failedSource = create(10)
        failedSource._reason = "provider_unavailable"
        value, reason = other:now()
        assert.is_nil(value)
        assert.equals("clock_source_failed", reason)
    end)

    --- Confirms disposal is local and a closed wrapper does not touch its provider.
    --- @return nil
    it("leaves its borrowed provider open after disposal", function()
        local guarded, source = create(10)
        guarded:dispose()
        local value, reason = guarded:now()
        assert.is_nil(value)
        assert.equals("clock_closed", reason)
        assert.equals(0, source._reads)
        assert.equals(10, source:now())
    end)

    --- A failed diagnostic retirement fences observation and keeps the owner retryable.
    --- @return nil
    it("preserves borrowed source ownership and rejects recursive disposal", function()
        local guarded, source = create(10)
        local logger = setmetatable(guarded.logger, FaultLogger)
        logger.remaining, logger.target = 1, guarded
        --- Attempts cleanup through the deliberately failing logger.
        --- @return nil
        assert.has_error(function() guarded:dispose() end, "clock_disposal_failed")
        assert.is_false(logger.nestedOk)
        assert.is_truthy(logger.nestedReason:find("clock_in_use", 1, true))
        local value, reason = guarded:now()
        assert.is_nil(value)
        assert.equals("clock_closed", reason)
        assert.equals(0, source._reads)
        --- Retiring clocks cannot be admitted as new borrowed sources.
        --- @return nil
        assert.has_error(function() Clock.validate(guarded) end, "invalid_clock_state")
        guarded:dispose()
        assert.equals(10, source:now())
    end)
end)
