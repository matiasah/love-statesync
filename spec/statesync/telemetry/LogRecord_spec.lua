--- Qualifies immutable canonical diagnostic snapshots, exact logical bounds and safe observation metadata.

local Class = require("statesync.core.Class")
local Declaration = require("statesync.core.LogDeclaration")
local Context = require("statesync.core.LogContext")
local Record = require("statesync.telemetry.logging.LogRecord")

--- @class SyncLogRecordSpy
--- @field private _conversions integer Number of forbidden object conversions.
local Spy = Class.define("SyncLogRecordSpy")
Spy._conversions = 0

--- Detects conversion of rejected caller-owned values.
--- @param _self SyncLogRecordSpy Rejected value, ignored.
--- @return string text Deliberately unsafe representation.
function Spy.__tostring(_self)
    Spy._conversions = Spy._conversions + 1
    return "unsafe object"
end

--- Creates fresh independent constructor inputs with a required false value and absent optional field.
--- @return table options Complete valid local record declarations.
local function options()
    return {
        streamId = "s1", sequence = 0, component = "Game", monotonicSeconds = 0,
        declaration = Declaration:new({
            name = "game.event", level = "info", message = "Observed",
            fields = { active = { type = "boolean" }, note = { type = "string", optional = true, maxBytes = 8 } },
        }),
        context = Context:new({ values = { zone = 0 } }), values = { active = false },
    }
end

--- Requires explicit constructor rejection without a success-shaped partial value.
--- @param input any Constructor options under test.
--- @param expected string Required stable reason.
--- @return nil
local function rejects(input, expected)
    local ok, reason = pcall(Record.new, Record, input)
    assert.is_false(ok)
    assert.is_truthy(reason:find(expected, 1, true))
end

--- Attempts ordinary mutation of an immutable record or field map.
--- @param target table Snapshot under test.
--- @param key string Attempted key.
--- @param value any Replacement value.
--- @return nil
local function assign(target, key, value)
    target[key] = value
end

--- Returns a record with only weak fixture references to its original declaration/options.
--- @return SyncLogRecord record Captured independent canonical value.
--- @return table weak Weak-value source witnesses.
local function detachSources()
    local input = options()
    local weak = setmetatable({ input, input.declaration, input.values }, { __mode = "v" })
    return Record:new(input), weak
end

--- Registers focused shape, copy, metadata, trace, exact-size and ownership cases.
--- @return nil
describe("LogRecord", function()
    --- Canonical metadata and false values must agree with an independent complete golden map.
    --- @return nil
    it("captures the canonical scalar shape without inventing UTC or trace metadata", function()
        local input = options()
        local record = Record:new(input)
        input.component, input.sequence, input.values.active = "Changed", 1, true
        assert.same({
            schemaVersion = 1, streamId = "s1", sequence = 0, component = "Game",
            level = "info", name = "game.event", message = "Observed", monotonicSeconds = 0,
            context = { zone = 0 }, fields = { active = false },
        }, record:toTable())
        assert.equals(161, record:getScalarBytes())
        assert.equals(1, record:getFieldCount())
        local name, value = record:getField(1)
        assert.equals("active", name)
        assert.is_false(value)
    end)

    --- Neither a public map assignment nor editing an exported map may change a queued value.
    --- @return nil
    it("keeps nested fields immutable and exports independent context and field maps", function()
        local input = options()
        input.values.note = ""
        local record = Record:new(input)
        local ok = pcall(assign, record, "sequence", 99)
        assert.is_false(ok)
        ok = pcall(assign, record.fields, "active", true)
        assert.is_false(ok)
        local copy = record:toTable()
        copy.fields.active, copy.fields.note, copy.context.zone = true, "changed", 1
        assert.is_false(record.fields.active)
        assert.equals("", record.fields.note)
        assert.equals(0, record.context:toTable().zone)
        assert.equals(2, record:getFieldCount())
        local name, value = record:getField(2)
        assert.equals("note", name)
        assert.equals("", value)
    end)

    --- Canonical values cannot retain source owners through their transient options or site definition.
    --- @return nil
    it("releases source maps and declarations while retaining only captured canonical values", function()
        local record, weak = detachSources()
        collectgarbage("collect")
        assert.is_nil(weak[1])
        assert.is_nil(weak[2])
        assert.is_nil(weak[3])
        assert.is_false(record.fields.active)
        assert.equals("game.event", record.name)
    end)

    --- Observation bounds are local and exact; this class does not issue identifiers or sample a clock.
    --- @return nil
    it("rejects malformed options and unsafe sequence or monotonic observations", function()
        rejects(setmetatable({}, {}), "invalid_log_declaration")
        local input = options()
        input.format = "jsonl"
        rejects(input, "invalid_log_record_option")
        input = options()
        input.declaration = {}
        rejects(input, "invalid_log_record_declaration")
        for _, value in ipairs({ -1, 0.5, 281474976710656, math.huge, 0 / 0, "0" }) do
            input = options()
            input.sequence = value
            rejects(input, "invalid_log_sequence")
        end
        input = options()
        input.sequence = 281474976710655
        input.monotonicSeconds = 0.25
        assert.equals(0.25, Record:new(input).monotonicSeconds)
        input.monotonicSeconds = 4294967296
        assert.equals(281474976710655, Record:new(input).sequence)
        for _, value in ipairs({ -1, 4294967297, math.huge, 0 / 0, false }) do
            input = options()
            input.monotonicSeconds = value
            rejects(input, "invalid_log_observation")
        end
    end)

    --- Paths must preserve the scoped logger contract rather than admit arbitrary text or empty segments.
    --- @return nil
    it("bounds generation identities and validates every component segment", function()
        for _, value in ipairs({ "", false, "unsafe value", string.rep("a", 65), "x\n" }) do
            local input = options()
            input.streamId = value
            rejects(input, "invalid_log_stream")
        end
        for _, value in ipairs({ "", ".Game", "Game.", "Game..Part", "Game.1", "Game/bad", string.rep("a", 65) }) do
            local input = options()
            input.component = value
            rejects(input, "invalid_log_component")
        end
        local input = options()
        input.component = "_Game.Part_2"
        input.streamId = "1234-5678_generation.1"
        assert.equals(input.component, Record:new(input).component)
        input.streamId = string.rep("a", 64)
        input.component = string.rep("a", 64) .. "." .. string.rep("b", 64)
            .. "." .. string.rep("c", 64) .. "." .. string.rep("d", 61)
        assert.equals(256, #Record:new(input).component)
        input.component = input.component .. "d"
        rejects(input, "invalid_log_component")
    end)

    --- Decimal timestamps never pass through an inexact floating-point conversion.
    --- @return nil
    it("preserves exact unsigned nanoseconds and rejects overflow or noncanonical decimal forms", function()
        for _, value in ipairs({ "0", "1", "9999999999999999999", "18446744073709551615" }) do
            local input = options()
            input.timestampUnixNano = value
            assert.equals(value, Record:new(input):toTable().timestampUnixNano)
        end
        for _, value in ipairs({ false, 1, "", "00", "01", "-1", "1.0", " 1", "18446744073709551616",
            string.rep("9", 21), "\255" }) do
            local input = options()
            input.timestampUnixNano = value
            rejects(input, "invalid_log_timestamp")
        end
    end)

    --- Correlation is optional but must remain canonical, nonzero and internally coherent.
    --- @return nil
    it("validates trace and span identities with exact optional byte flags", function()
        local input = options()
        input.traceId, input.spanId, input.traceFlags = string.rep("1", 32), string.rep("a", 16), 0
        local record = Record:new(input)
        assert.equals(input.traceId, record.traceId)
        assert.equals(input.spanId, record.spanId)
        assert.equals(0, record.traceFlags)
        assert.equals(240, record:getScalarBytes())
        input.timestampUnixNano = "18446744073709551615"
        assert.equals(277, Record:new(input):getScalarBytes())
        input.traceFlags = 255
        assert.equals(255, Record:new(input).traceFlags)
        for _, value in ipairs({ "", string.rep("0", 32), string.rep("A", 32), string.rep("1", 31), false }) do
            input = options()
            input.traceId = value
            rejects(input, "invalid_log_trace")
        end
        input = options()
        input.spanId = string.rep("a", 16)
        rejects(input, "invalid_log_trace")
        input = options()
        input.traceFlags = 0
        rejects(input, "invalid_log_trace")
        for _, value in ipairs({ -1, 256, 0.5, false, 0 / 0 }) do
            input = options()
            input.traceId, input.traceFlags = string.rep("1", 32), value
            rejects(input, "invalid_log_trace")
        end
        input = options()
        input.traceId, input.spanId = string.rep("1", 32), string.rep("0", 16)
        rejects(input, "invalid_log_trace")
    end)

    --- Complete accounting includes fixed metadata and context, not only dynamic field strings.
    --- @return nil
    it("admits exactly 8192 logical canonical bytes and rejects byte 8193 before publication", function()
        local fields, values = {}, {}
        for index = 1, 8 do
            fields["f" .. index] = { type = "string", maxBytes = 1024 }
            values["f" .. index] = string.rep("x", index == 8 and 861 or 1024)
        end
        local input = options()
        input.declaration = Declaration:new({ name = "game.event", level = "info", message = "Observed", fields = fields })
        input.values = values
        assert.equals(8192, Record:new(input):getScalarBytes())
        values.f8 = string.rep("x", 862)
        rejects(input, "log_record_capacity")
    end)

    --- Caller-provided objects and maps must not become canonical record fields or context.
    --- @return nil
    it("rejects unknown missing malformed or object values without conversion", function()
        local object = setmetatable({}, Spy)
        local input = options()
        input.context = { zone = 0 }
        rejects(input, "invalid_log_record_context")
        input = options()
        input.values = nil
        rejects(input, "missing_log_field")
        input.values = { active = false, unknown = true }
        rejects(input, "unknown_log_field")
        input.values = { active = object }
        rejects(input, "invalid_log_value")
        input.values = { active = false, note = "\255" }
        rejects(input, "invalid_log_value")
        input.values = setmetatable({ active = false }, {})
        rejects(input, "invalid_log_values")
        assert.equals(0, Spy._conversions)
        input = options()
        input.context = nil
        assert.equals(0, Record:new(input).context:getCount())
    end)
end)
