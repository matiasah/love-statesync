--- Qualifies real human-readable bytes, independent UTC goldens, message safety and bounded framing.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Declaration = require("statesync.core.LogDeclaration")
local Writer = require("statesync.codec.ByteWriter")
local Formatter = require("statesync.telemetry.logging.TextLogFormatter")
local Logging = require("statesync.telemetry.logging.Logging")
local Records = require("spec.support.LogRecords")
local json = require("dkjson")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers output behavior against one actual reserved-storage implementation.
    --- @return nil
    describe("TextLogFormatter " .. backend, function()
        local budget, writers, formatter
        local golden = 'mono+0.000s INFO Game game.event - Observed'
            .. ' context.a="x" context.z=false fields.a=false fields.z=0\n'

        --- Creates and tracks an actual bounded output owner.
        --- @param capacity integer? Output capacity; defaults to 4096.
        --- @return SyncByteWriter writer Empty reusable storage.
        local function create(capacity)
            local writer = Writer:new({ budget = budget, capacity = capacity or 4096, backend = backend })
            writers[#writers + 1] = writer
            return writer
        end

        --- Creates independent admission and a stateless representation.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ bytes = 131072, items = 131072 }) })
            writers, formatter = {}, Formatter:new()
        end)

        --- Retires all fixture-owned storage without closing another test's state.
        --- @return nil
        after_each(function()
            for _, writer in ipairs(writers) do writer:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Exact bytes fix the uniform display and sorted typed tokens.
        --- @return nil
        it("writes the exact default line without selecting or freezing a profile", function()
            local profile, writer = Logging:formatInfo(), create()
            assert.is_true(formatter:format(Records.make(), writer).ok)
            assert.equals(golden, writer:finish())
            assert.equals(profile, Logging:formatInfo())
            assert.same({ name = "text", version = 1, contentType = "text/plain; charset=utf-8", framing = "line" },
                formatter:describe())
            assert.is_false(pcall(Formatter.new, Formatter, {}))
        end)

        --- No unavailable UTC may be invented from local seconds.
        --- @return nil
        it("renders explicit monotonic seconds with three rounded fractional digits", function()
            local writer = create()
            for _, case in ipairs({
                { 0, "mono+0.000s" }, { -1 / math.huge, "mono+0.000s" }, { 12.3454, "mono+12.345s" },
                { 12.3456, "mono+12.346s" }, { 4294967296, "mono+4294967296.000s" },
            }) do
                assert.is_true(writer:reset())
                local record = Records.make({}, {}, nil, { monotonicSeconds = case[1] })
                assert.is_true(formatter:format(record, writer).ok)
                assert.equals(case[2] .. " INFO Game game.event - Observed\n", writer:finish())
            end
        end)

        --- Independently computed Gregorian examples include leap centuries and the complete uint64 range.
        --- @return nil
        it("displays exact supplied UTC across leap and nonleap centuries without float nanoseconds", function()
            local writer = create()
            for _, case in ipairs({
                { "0", "1970-01-01T00:00:00.000Z" },
                { "999999999", "1970-01-01T00:00:00.999Z" },
                { "1000000000", "1970-01-01T00:00:01.000Z" },
                { "951782400123456789", "2000-02-29T00:00:00.123Z" },
                { "4107542400123456789", "2100-03-01T00:00:00.123Z" },
                { "13574563200123456789", "2400-02-29T00:00:00.123Z" },
                { "18446744073709551615", "2554-07-21T23:34:33.709Z" },
            }) do
                assert.is_true(writer:reset())
                local record = Records.make({}, {}, nil, { timestampUnixNano = case[1], monotonicSeconds = 12 })
                assert.is_true(formatter:format(record, writer).ok)
                assert.equals(case[2] .. " INFO Game game.event - Observed\n", writer:finish())
                assert.equals(case[1], record.timestampUnixNano)
            end
        end)

        --- The message is unquoted human text but must use the same safe escaping as typed strings.
        --- @return nil
        it("escapes all controls quotes and backslashes without losing Unicode or adding lines", function()
            local controls = {}
            for byte = 0, 31 do controls[#controls + 1] = string.char(byte) end
            local text = table.concat(controls) .. '"\\' .. "\240\159\152\128"
            local writer = create()
            local quoted = assert(json.encode(text))
            assert.is_true(formatter:format(Records.make({ note = text }, {}, text), writer).ok)
            local encoded = writer:finish()
            assert.equals("mono+0.000s INFO Game game.event - " .. quoted:sub(2, -2)
                .. " fields.note=" .. quoted .. "\n", encoded)
            assert.is_nil(encoded:sub(1, -2):find("[%z\1-\31]"))
        end)

        --- Fixed labels and explicit zero flags cannot depend on locale-sensitive uppercase or truthiness.
        --- @return nil
        it("uses ASCII severity and orders complete correlation before typed context", function()
            local writer = create()
            for _, level in ipairs({ { "debug", "DEBUG" }, { "info", "INFO" }, { "warn", "WARN" }, { "error", "ERROR" } }) do
                assert.is_true(writer:reset())
                local record = Records.make({}, { zone = false }, nil, {
                    declaration = Declaration:new({ name = "game.event", level = level[1], message = "Observed", fields = {} }),
                    traceId = string.rep("1", 32), spanId = string.rep("a", 16), traceFlags = 0,
                })
                assert.is_true(formatter:format(record, writer).ok)
                assert.equals("mono+0.000s " .. level[2] .. " Game game.event - Observed trace_id="
                    .. string.rep("1", 32) .. " span_id=" .. string.rep("a", 16)
                    .. " trace_flags=0 context.zone=false\n", writer:finish())
            end
        end)

        --- Final-LF overflow must poison partial output, while successful records may append in a batch.
        --- @return nil
        it("enforces exact framing capacity and reset after an incomplete line", function()
            local exact, short, batch = create(#golden), create(#golden - 1), create(2 * #golden)
            local record = Records.make()
            assert.is_true(formatter:format(record, exact).ok)
            assert.equals(golden, exact:finish())
            local failed = formatter:format(record, short)
            assert.equals("writer_capacity", failed.error)
            assert.is_nil(short:finish())
            assert.is_true(short:reset())
            assert.is_true(formatter:format(Records.make({}, {}), short).ok)
            assert.is_string(short:finish())
            assert.is_true(formatter:format(record, batch).ok)
            assert.is_true(formatter:format(record, batch).ok)
            assert.equals(golden .. golden, batch:finish())
        end)
    end)
end
