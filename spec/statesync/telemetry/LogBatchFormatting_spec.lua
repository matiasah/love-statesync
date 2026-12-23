--- Exercises library-wide batch formatting without creating or delivering to a sink.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local ByteBuilder = require("statesync.core.ByteBuilder")
local Writer = require("statesync.codec.ByteWriter")
local Formatter = require("statesync.telemetry.logging.LogFormatter")
local Logging = require("statesync.telemetry.logging.Logging")
local Batch = require("statesync.telemetry.logging.LogRecordBatch")
local Records = require("spec.support.LogRecords")

--- @class SpecBatchFormatter:SyncLogFormatter
--- @field mode string Selected fixture behavior.
--- @field framing "line"|"record" Fixture framing declaration.
--- @field nested SyncResult? Nested formatting result observed during reentrancy.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestFormatter = Class.define("SpecBatchFormatter", Formatter)

--- Creates a custom library-level fixture provider.
--- @param mode string Selected successful or failing behavior.
--- @param framing "line"|"record"? Declared framing; defaults to line.
--- @return SpecBatchFormatter formatter Controlled provider.
function TestFormatter:new(mode, framing)
    return setmetatable({ mode = mode, framing = framing or "line" }, self)
end

--- Describes the static fixture representation.
--- @return SyncLogFormatterDescriptor descriptor Custom profile metadata.
function TestFormatter:describe()
    return { name = "test.batch", version = 1, contentType = "text/plain", framing = self.framing }
end

--- Exercises success, partial failure, malformed results and reentrant calls.
--- @param record SyncLogRecord Canonical record.
--- @param writer SyncByteBuilder Borrowed output.
--- @return SyncResult? result Provider outcome, absent for malformed-result injection.
function TestFormatter:format(record, writer)
    if self.mode == "throw" then
        writer:writeBytes("partial")
        error("private_fixture_error")
    end
    if self.mode == "malformed" then
        writer:writeBytes("partial")
        return nil
    end
    if self.mode == "poison" then
        writer:reject()
        return Result.success()
    end
    if self.mode == "reenter" then
        self.nested = Logging:formatBatch(Batch:new({ record }), writer)
    end
    if not writer:writeBytes(record.message) then return Result.failure("writer_capacity") end
    if self.framing == "line" and not writer:writeBytes("\n") then return Result.failure("writer_capacity") end
    return Result.success()
end

--- @class SpecFaultBatchBuilder:SyncByteBuilder
--- @field mode "configure"|"reject" Controlled callback fault.
--- @diagnostic disable-next-line: assign-type-mismatch
local FaultBuilder = Class.define("SpecFaultBatchBuilder", ByteBuilder)

--- Creates a nonconforming builder for explicit failure tests.
--- @param mode "configure"|"reject" Controlled callback fault.
--- @return SpecFaultBatchBuilder builder Test-only builder.
function FaultBuilder:new(mode) return setmetatable({ mode = mode }, self) end

--- Either attempts reentrant reconfiguration or reports available capacity.
--- @param _length integer Checked extent, ignored.
--- @return boolean available Whether the fake capacity check completes.
function FaultBuilder:checkCapacity(_length)
    if self.mode == "configure" then Logging:configure({ format = "jsonl" }) end
    return true
end

--- Reports aligned output.
--- @param _self SpecFaultBatchBuilder Fixture receiver, ignored.
--- @return integer offset Always zero.
function FaultBuilder.getBitOffset(_self) return 0 end

--- Accepts fixture bytes without storing them.
--- @param _self SpecFaultBatchBuilder Fixture receiver, ignored.
--- @param _bytes string Bytes ignored by this fake.
--- @return boolean accepted Always true.
function FaultBuilder.writeBytes(_self, _bytes) return true end

--- Deliberately violates the sticky-rejection contract.
--- @param _self SpecFaultBatchBuilder Fixture receiver, ignored.
--- @return false rejected Never returned.
--- @return string reason Never returned.
function FaultBuilder.reject(_self) error("fixture_rejection_failed") end

--- Reports no sticky error.
--- @param _self SpecFaultBatchBuilder Fixture receiver, ignored.
--- @return string? reason Always absent.
function FaultBuilder.getError(_self) return nil end

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared whole-batch tests for a real storage backend.
    --- @return nil
    describe("library batch formatting " .. backend, function()
        local budget, writers, previous

        --- Creates bounded output owned by this test.
        --- @param capacity integer? Buffer capacity; defaults to 4096.
        --- @return SyncByteWriter writer Tracked empty writer.
        local function create(capacity)
            local writer = Writer:new({ budget = budget, capacity = capacity or 4096, backend = backend })
            writers[#writers + 1] = writer
            return writer
        end

        --- Creates ordered immutable canonical records.
        --- @return SyncLogRecordBatch batch Two-record fixture.
        local function makeBatch()
            return Batch:new({
                Records.make({}, {}, "first", { sequence = 1 }),
                Records.make({}, {}, "second", { sequence = 2 }),
            })
        end

        --- Isolates the library-copy profile and owns finite test storage.
        --- @return nil
        before_each(function()
            previous = Logging._current
            Logging._current = Logging._capture({})
            budget = Budget:new({ limits = Limits:new({ bytes = 16384, items = 16384 }) })
            writers = {}
        end)

        --- Restores only fixture state and retires all buffers.
        --- @return nil
        after_each(function()
            assert.is_false(Logging._formatting)
            Logging._current = previous
            for _, writer in ipairs(writers) do writer:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- The default is fixed globally and preserves complete record ordering.
        --- @return nil
        it("formats the complete batch with the default text profile and freezes it", function()
            local writer = create()
            local result = Logging:formatBatch(makeBatch(), writer)
            assert.is_true(result.ok)
            assert.equals("text", result.value.name)
            assert.is_true(result.value.frozen)
            assert.equals("mono+0.000s INFO Game game.event - first\n"
                .. "mono+0.000s INFO Game game.event - second\n", writer:finish())
            assert.has_error(function() Logging:configure({ format = "jsonl" }) end, "logging_configuration_locked")
        end)

        --- Explicit built-in profiles use the same formatter as their individual record APIs.
        --- @return nil
        it("uses the chosen JSONL or logfmt formatter for every record", function()
            for _, name in ipairs({ "jsonl", "logfmt" }) do
                Logging._current = Logging._capture({ format = name })
                local actual, expected, batch = create(), create(), makeBatch()
                local module = name == "jsonl" and "JsonLinesLogFormatter" or "LogfmtLogFormatter"
                local formatter = require("statesync.telemetry.logging." .. module):new()
                for index = 1, batch:getCount() do
                    assert.is_true(formatter:format(batch:getRecord(index), expected).ok)
                end
                local result = Logging:formatBatch(batch, actual)
                assert.is_true(result.ok)
                assert.equals(name, result.value.name)
                assert.equals(expected:finish(), actual:finish())
            end
        end)

        --- An incomplete second record must make all partial bytes unavailable until reset.
        --- @return nil
        it("poisons incomplete output and preserves the failed record index", function()
            local writer = create(50)
            local result = Logging:formatBatch(makeBatch(), writer)
            assert.equals("log_batch_format_failed", result.error)
            assert.equals(2, result.value.index)
            assert.equals("writer_capacity", result.value.reason)
            assert.is_nil(writer:finish())
            assert.is_true(writer:reset())
            assert.is_true(Logging:formatBatch(Batch:new({ Records.make({}, {}, "ok") }), writer).ok)
            assert.is_string(writer:finish())
        end)

        --- Exceptions and malformed provider results cannot publish a partial batch.
        --- @return nil
        it("fences failed custom formatters and clears the reentrancy guard", function()
            for _, mode in ipairs({ "throw", "malformed", "poison" }) do
                Logging._current = Logging._capture({ format = TestFormatter:new(mode) })
                local writer = create()
                local result = Logging:formatBatch(makeBatch(), writer)
                assert.equals("log_batch_format_failed", result.error)
                assert.equals(1, result.value.index)
                local reason = mode == "throw" and "formatter_exception"
                    or (mode == "malformed" and "invalid_formatter_result" or "invalid_value")
                assert.equals(reason, result.value.reason)
                assert.is_nil(writer:finish())
                assert.is_false(Logging._formatting)
            end
        end)

        --- Invalid identities, unavailable output and pending bits fail before profile freeze.
        --- @return nil
        it("preflights the batch and writer without freezing or overwriting them", function()
            local writer, batch = create(), makeBatch()
            assert.equals("invalid_log_record_batch", Logging:formatBatch({}, writer).error)
            local forged = setmetatable({}, { __metatable = Batch })
            assert.equals("invalid_log_record_batch", Logging:formatBatch(forged, writer).error)
            assert.equals("invalid_log_writer", Logging:formatBatch(batch, {}).error)
            assert.is_true(writer:writeBool(true))
            assert.equals("log_writer_unaligned", Logging:formatBatch(batch, writer).error)
            assert.equals(1, writer:getBitOffset())
            assert.is_false(Logging:formatInfo().frozen)
            assert.is_true(writer:reset())
            assert.is_not_nil(writer:finish())
            assert.equals("log_writer_unavailable", Logging:formatBatch(batch, writer).error)
            assert.is_false(Logging:formatInfo().frozen)
        end)

        --- A record-framed profile cannot concatenate multiple records without boundaries.
        --- @return nil
        it("rejects record-framed concatenation before freezing or mutating output", function()
            local provider = TestFormatter:new("ok", "record")
            Logging:configure({ format = provider })
            local writer = create()
            assert.equals("log_batch_framing_unsupported", Logging:formatBatch(makeBatch(), writer).error)
            assert.is_false(Logging:formatInfo().frozen)
            assert.equals(0, writer:getLength())
            assert.is_true(Logging:formatBatch(Batch:new({ Records.make({}, {}, "one") }), writer).ok)
            assert.equals("one", writer:finish())
        end)

        --- Reentrant calls fail without damaging the outer provider's valid output.
        --- @return nil
        it("rejects recursive formatting while permitting the outer batch", function()
            local provider, writer = TestFormatter:new("reenter"), create()
            Logging:configure({ format = provider })
            assert.is_true(Logging:formatBatch(makeBatch(), writer).ok)
            assert.equals("logging_format_in_use", provider.nested.error)
            assert.equals("first\nsecond\n", writer:finish())
        end)

        --- A builder callback cannot reconfigure the profile or hide a failed rejection.
        --- @return nil
        it("fences reentrant builder callbacks and surfaces rejection faults", function()
            local result = Logging:formatBatch(makeBatch(), FaultBuilder:new("configure"))
            assert.equals("log_writer_unavailable", result.error)
            assert.equals("text", Logging:formatInfo().name)
            assert.is_false(Logging:formatInfo().frozen)
            assert.is_false(Logging._formatting)
            Logging:configure({ format = TestFormatter:new("throw") })
            result = Logging:formatBatch(makeBatch(), FaultBuilder:new("reject"))
            assert.equals("log_batch_writer_rejection_failed", result.error)
            assert.is_false(Logging._formatting)
        end)
    end)
end
