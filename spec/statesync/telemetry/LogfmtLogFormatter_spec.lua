--- Qualifies the actual typed logfmt.v1 bytes with independent JSON-value parsing and bounded framing.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Writer = require("statesync.codec.ByteWriter")
local Formatter = require("statesync.telemetry.logging.LogfmtLogFormatter")
local Logging = require("statesync.telemetry.logging.Logging")
local Records = require("spec.support.LogRecords")
local json = require("dkjson")

--- Parses the declared token grammar using an independent parser for every scalar representation.
--- @param encoded string Complete line.
--- @param record SyncLogRecord Expected canonical input.
--- @return table<string, string|number|boolean> values Independently parsed flattened values.
local function parses(encoded, record)
    local values, position = {}, 1
    while position < #encoded do
        local first, last, key = encoded:find("([A-Za-z_][A-Za-z0-9_.]*)=", position)
        assert.equals(position, first)
        assert.is_nil(values[key])
        local value, following, reason = json.decode(encoded, last + 1, nil, nil, nil)
        assert.is_nil(reason)
        assert.is_not_nil(value)
        values[key], position = value, following
        if position < #encoded then
            assert.equals(" ", encoded:sub(position, position))
            position = position + 1
        end
    end
    assert.equals(#encoded, position)
    assert.equals("\n", encoded:sub(position))
    local expected = record:toTable()
    for key, value in pairs(expected.context) do expected["context." .. key] = value end
    for key, value in pairs(expected.fields) do expected["fields." .. key] = value end
    expected.context, expected.fields = nil, nil
    assert.same(expected, values)
    return values
end

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers byte/profile cases for one actual storage implementation.
    --- @return nil
    describe("LogfmtLogFormatter " .. backend, function()
        local budget, writers, formatter
        local golden = 'schemaVersion=1 streamId="s1" sequence=0 level="info" component="Game"'
            .. ' name="game.event" message="Observed" monotonicSeconds=0'
            .. ' context.a="x" context.z=false fields.a=false fields.z=0\n'

        --- Creates and tracks reserved output.
        --- @param capacity integer? Output capacity; defaults to 4096.
        --- @return SyncByteWriter writer Empty reusable builder.
        local function create(capacity)
            local writer = Writer:new({ budget = budget, capacity = capacity or 4096, backend = backend })
            writers[#writers + 1] = writer
            return writer
        end

        --- Creates finite fixture resources without selecting a destination or profile.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ bytes = 131072, items = 131072 }) })
            writers, formatter = {}, Formatter:new()
        end)

        --- Releases every reserved buffer even after failed output or assertions.
        --- @return nil
        after_each(function()
            for _, writer in ipairs(writers) do writer:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Independent exact bytes qualify stable metadata ordering and namespaced sorted scalars.
        --- @return nil
        it("writes exact ordered typed tokens without changing library selection", function()
            local profile, writer, record = Logging:formatInfo(), create(), Records.make()
            assert.is_true(formatter:format(record, writer).ok)
            assert.equals(golden, writer:finish())
            parses(golden, record)
            assert.equals(profile, Logging:formatInfo())
            assert.same({ name = "logfmt", version = 1, contentType = "text/plain; charset=utf-8", framing = "line" },
                formatter:describe())
            assert.is_false(pcall(Formatter.new, Formatter, {}))
        end)

        --- String tokens cannot inject records and full UTC/correlation values keep their scalar types.
        --- @return nil
        it("round-trips controls Unicode extreme numbers and exact optional time and trace values", function()
            local controls = {}
            for byte = 0, 31 do controls[#controls + 1] = string.char(byte) end
            local text = table.concat(controls) .. '"\\' .. "\240\159\152\128"
            local record = Records.make({
                note = text, tiny = 4.9406564584124654e-324, large = 1e308, adjacent = 0.10000000000000002,
            }, { note = text }, text, {
                timestampUnixNano = "18446744073709551615", traceId = string.rep("1", 32),
                spanId = string.rep("a", 16), traceFlags = 0,
            })
            local writer = create()
            assert.is_true(formatter:format(record, writer).ok)
            local encoded = writer:finish()
            parses(encoded, record)
            assert.is_nil(encoded:sub(1, -2):find("[%z\1-\31]"))
        end)

        --- Framing overflow cannot finalize a prefix or reset someone else's successful batch.
        --- @return nil
        it("honors exact capacity and poisons partial output until explicit reset", function()
            local exact, short, batch = create(#golden), create(#golden - 1), create(2 * #golden)
            local record = Records.make()
            assert.is_true(formatter:format(record, exact).ok)
            assert.equals(golden, exact:finish())
            assert.equals("writer_capacity", formatter:format(record, short).error)
            assert.is_nil(short:finish())
            assert.is_true(short:reset())
            local smaller = Records.make({}, {})
            assert.is_true(formatter:format(smaller, short).ok)
            parses(short:finish(), smaller)
            assert.is_true(formatter:format(record, batch).ok)
            assert.is_true(formatter:format(record, batch).ok)
            assert.equals(golden .. golden, batch:finish())
        end)

        --- Escaping overhead must remain bounded for the largest admitted logical record.
        --- @return nil
        it("encodes and parses a worst-control 8192-byte record in 64 KiB", function()
            local values = {}
            for index = 1, 8 do values["f" .. index] = string.rep("\0", index == 8 and 861 or 1024) end
            local record, writer = Records.make(values, { zone = 0 }), create(65536)
            assert.equals(8192, record:getScalarBytes())
            assert.is_true(formatter:format(record, writer).ok)
            local encoded = writer:finish()
            assert.is_true(#encoded <= 65536)
            parses(encoded, record)
        end)
    end)
end
