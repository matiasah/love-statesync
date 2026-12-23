--- Qualifies real JSON Lines bytes, independent parsing, finite decimal rendering and bounded writer failure.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Records = require("spec.support.LogRecords")
local Formatter = require("statesync.telemetry.logging.JsonLinesLogFormatter")
local Encoding = require("statesync.telemetry.logging.LogEncoding")
local Logging = require("statesync.telemetry.logging.Logging")
local ByteWriter = require("statesync.codec.ByteWriter")
local ByteBuilder = require("statesync.core.ByteBuilder")
local json = require("dkjson")

--- @class SyncJsonDecimalFixture
--- @field private _format (fun(pattern: string, value: number): string)? Original trusted number formatter.
--- @field private _environment table? Original numeric-method environment, restored after fault injection.
--- @field private _calls integer Number of actual injected stdio calls.
local Decimal = Class.define("SyncJsonDecimalFixture")
Decimal._calls = 0

--- Adds exponent padding as emitted by some C runtimes.
--- @param sign string Original exponent sign.
--- @param digits string Original exponent digits.
--- @return string exponent Deliberately padded exponent.
function Decimal.pad(sign, digits)
    return "e" .. sign .. "00" .. digits
end

--- Injects comma decimals and padded exponents at the trusted stdio boundary.
--- @param pattern string Original numeric format.
--- @param value number Finite supplied scalar.
--- @return string encoded Locale-style numeric representation.
function Decimal.format(pattern, value)
    Decimal._calls = Decimal._calls + 1
    local encoded = Decimal._format(pattern, value)
    encoded = encoded:gsub("%.", ",")
    return (encoded:gsub("e([+-])([0-9]+)$", Decimal.pad))
end

--- Captures fresh scalar records with inferred fixture field declarations.
--- @param values table? Scalar values; defaults to a=false/z=0.
--- @param context table? Scalar context; defaults to a="x"/z=false.
--- @param message string? Static message; defaults to Observed.
--- @param metadata table? Additional valid metadata; defaults to none.
--- @return SyncLogRecord record Independent canonical record.
local make = Records.make

--- Parses one complete independent reference object and verifies framing and canonical content.
--- @param encoded string Actual complete formatted bytes.
--- @param record SyncLogRecord Expected source value.
--- @return table decoded Parsed independent canonical object.
local function parses(encoded, record)
    local decoded, position, reason = json.decode(encoded, 1, nil, nil, nil)
    assert.is_nil(reason)
    assert.matches("^%s*$", encoded:sub(position))
    assert.same(record:toTable(), decoded)
    local _, lines = encoded:gsub("\n", "")
    assert.equals(1, lines)
    assert.equals("\n", encoded:sub(-1))
    return decoded
end

--- Attempts ordinary instance configuration at the real immutable boundary.
--- @param target table Provider under test.
--- @param key string Attempted instance key.
--- @param value any Replacement value.
--- @return nil
local function assign(target, key, value)
    target[key] = value
end

for _, kind in ipairs({ "pure", "ffi" }) do
    --- Registers actual output and failure cases for each qualified storage backend.
    --- @return nil
    describe("JsonLinesLogFormatter " .. kind, function()
        local budget, writers, formatter
        local golden = '{"schemaVersion":1,"streamId":"s1","sequence":0,"level":"info","component":"Game",'
            .. '"name":"game.event","message":"Observed","monotonicSeconds":0,'
            .. '"context":{"a":"x","z":false},"fields":{"a":false,"z":0}}\n'

        --- Creates and tracks an actual selected-backend output owner.
        --- @param capacity integer? Output capacity; defaults to 4096.
        --- @return SyncByteWriter writer Empty reusable builder.
        local function create(capacity)
            local writer = ByteWriter:new({ budget = budget, capacity = capacity or 4096, backend = kind })
            writers[#writers + 1] = writer
            return writer
        end

        --- Admits bounded output buffers without enabling any destination or clock.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ bytes = 131072, items = 131072 }) })
            writers, formatter = {}, Formatter:new()
        end)

        --- Releases only fixture-owned buffers and accounting, including after assertion failures.
        --- @return nil
        after_each(function()
            if Decimal._environment then
                setfenv(Encoding._decimal, Decimal._environment)
                Decimal._format, Decimal._environment = nil, nil
            end
            Decimal._calls = 0
            for _, writer in ipairs(writers) do writer:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Fixed metadata and sorted nested maps must agree with independent exact bytes and parsing.
        --- @return nil
        it("writes exact ordered canonical bytes and one final LF", function()
            local writer, record = create(), make()
            assert.is_true(formatter:format(record, writer).ok)
            assert.equals(golden, writer:finish())
            parses(golden, record)
        end)

        --- Control/newline injection and valid Unicode must round-trip without producing a second line.
        --- @return nil
        it("escapes every control quote and backslash while preserving UTF8 and correlation types", function()
            local controls = {}
            for byte = 0, 31 do controls[#controls + 1] = string.char(byte) end
            local text = table.concat(controls) .. '"\\' .. "\240\159\152\128"
            local record = make({ note = text }, { note = text }, text, {
                timestampUnixNano = "18446744073709551615", traceId = string.rep("1", 32),
                spanId = string.rep("a", 16), traceFlags = 0,
            })
            local writer = create()
            assert.is_true(formatter:format(record, writer).ok)
            local encoded = writer:finish()
            local decoded = parses(encoded, record)
            assert.is_nil(encoded:find("\0", 1, true))
            assert.equals("string", type(decoded.timestampUnixNano))
            assert.equals("number", type(decoded.traceFlags))
        end)

        --- Binary64 values require round-trip precision, including adjacent values and extreme exponents.
        --- @return nil
        it("round-trips finite scalar numbers without string coercion or precision loss", function()
            local writer = create()
            for _, value in ipairs({ 0, -0.5, 0.1, 0.10000000000000002, 9007199254740991,
                1e308, 4.9406564584124654e-324, 1e-10 }) do
                assert.is_true(writer:reset())
                local record = make({ v = value }, {})
                assert.is_true(formatter:format(record, writer).ok)
                assert.equals(value, parses(writer:finish(), record).fields.v)
            end
        end)

        --- Injected stdio variants test normalization deterministically without changing host locale.
        --- @return nil
        it("normalizes comma decimals and padded exponents before publishing JSON numbers", function()
            local writer, record = create(), make({ a = 1.5, b = 1e200 }, {})
            Decimal._format, Decimal._environment = string.format, getfenv(Encoding._decimal)
            setfenv(Encoding._decimal, setmetatable({ string = { format = Decimal.format } }, {
                __index = Decimal._environment,
            }))
            local ok, result = pcall(Formatter.format, formatter, record, writer)
            setfenv(Encoding._decimal, Decimal._environment)
            Decimal._format, Decimal._environment = nil, nil
            assert.is_true(ok)
            assert.is_true(result.ok)
            assert.is_true(Decimal._calls >= 2)
            local encoded = writer:finish()
            assert.is_truthy(encoded:find('"a":1.5', 1, true))
            assert.is_truthy(encoded:find('"b":9.9999999999999997e+199', 1, true)
                or encoded:find('"b":1e+200', 1, true))
            parses(encoded, record)
        end)

        --- Formatting appends complete frames without resetting or finalizing a caller's batch.
        --- @return nil
        it("appends independently framed records into one reusable byte batch", function()
            local writer, record = create(), make()
            assert.is_true(formatter:format(record, writer).ok)
            assert.is_true(formatter:format(record, writer).ok)
            assert.equals(golden .. golden, writer:finish())
        end)

        --- Overflow must not expose a successful partial JSON object, including final-LF overflow.
        --- @return nil
        it("honors exact encoded capacity and poisons incomplete output until reset", function()
            local record = make()
            local exact, short = create(#golden), create(#golden - 1)
            assert.is_true(formatter:format(record, exact).ok)
            assert.equals(golden, exact:finish())
            local result = formatter:format(record, short)
            assert.is_false(result.ok)
            assert.equals("writer_capacity", result.error)
            assert.is_nil(short:finish())
            assert.is_true(short:reset())
            local smaller = make({}, {})
            assert.is_true(formatter:format(smaller, short).ok)
            parses(short:finish(), smaller)
        end)

        --- No constructor side effect, invalid object or packed-bit state can silently change representation.
        --- @return nil
        it("preserves library configuration and rejects invalid output or lifetime state explicitly", function()
            local profile = Logging:formatInfo()
            local provider = Formatter:new()
            assert.equals(profile, Logging:formatInfo())
            assert.same({ name = "jsonl", version = 1, contentType = "application/x-ndjson", framing = "line" },
                provider:describe())
            local descriptor = provider:describe()
            descriptor.contentType = "changed"
            assert.equals("application/x-ndjson", provider:describe().contentType)
            local ok = pcall(Formatter.new, Formatter, { format = "text" })
            assert.is_false(ok)
            ok = pcall(assign, provider, "format", assign)
            assert.is_false(ok)
            local writer, record = create(), make()
            assert.equals("invalid_log_record", provider:format({}, writer).error)
            assert.equals(0, writer:getLength())
            assert.equals("invalid_log_writer", provider:format(record, {}).error)
            assert.equals("invalid_log_writer", provider:format(record, setmetatable({}, ByteBuilder)).error)
            writer.writeBytes = assign
            assert.equals("invalid_log_writer", provider:format(record, writer).error)
            writer.writeBytes = nil
            assert.is_true(writer:writeBool(true))
            assert.equals("log_writer_unaligned", provider:format(record, writer).error)
            assert.is_nil(writer:finish())
            assert.is_true(writer:reset())
            assert.is_true(provider:format(record, writer).ok)
            assert.is_string(writer:finish())
            assert.equals("writer_finished", provider:format(record, writer).error)
            writer:dispose()
            assert.equals("writer_closed", provider:format(record, writer).error)
        end)

        --- The maximum logical unit must fit one declared 64 KiB encoding buffer even with worst-case escaping.
        --- @return nil
        it("encodes an admitted 8192-byte all-control record within 64 KiB", function()
            local values = {}
            for index = 1, 8 do values["f" .. index] = string.rep("\0", index == 8 and 861 or 1024) end
            local record = make(values, { zone = 0 })
            assert.equals(8192, record:getScalarBytes())
            local writer = create(65536)
            assert.is_true(formatter:format(record, writer).ok)
            local encoded = writer:finish()
            assert.is_true(#encoded <= 65536)
            parses(encoded, record)
        end)
    end)
end
