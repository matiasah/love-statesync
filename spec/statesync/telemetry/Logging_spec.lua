--- Qualifies transactional library-wide logging selection without claiming byte formatting or output.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")
local NoopLogger = require("statesync.core.NoopLogger")
local Limits = require("statesync.core.Limits")
local Formatter = require("statesync.telemetry.logging.LogFormatter")
local Logging = require("statesync.telemetry.logging.Logging")

--- @class SyncProfileTestFormatter:SyncLogFormatter
--- @field descriptor table|false|string Borrowed valid or deliberately invalid descriptor.
--- @field mode "configure"|"freeze"|"nil"|"opaque"|nil Controlled declaration fault/reentrancy mode.
--- @field calls integer Number of metadata observations.
--- @field private _done SyncResult Shared successful complete-format outcome.
--- @field private _failed SyncResult Shared bounded-writer failure.
local TestFormatter = Class.define("SyncProfileTestFormatter", Formatter)
TestFormatter._done = Result.success()
TestFormatter._failed = Result.failure("format_failed")

--- Creates a real class-owned extension with inspectable metadata behavior.
--- @param descriptor table|false|string|nil Representation declaration; defaults to a custom line profile.
--- @param mode "configure"|"freeze"|"nil"|"opaque"|nil Controlled fault/reentrancy mode; defaults to none.
--- @return SyncProfileTestFormatter formatter Fixture provider.
function TestFormatter:new(descriptor, mode)
    if descriptor == nil then
        descriptor = {
            name = "game.lines", version = 1, contentType = "text/plain; charset=utf-8", framing = "line",
        }
    end
    return setmetatable({ descriptor = descriptor, mode = mode, calls = 0 }, self)
end

--- Returns metadata or exercises a declaration boundary without output or conversions.
--- @return table|false|string descriptor Borrowed valid or deliberately invalid metadata.
function TestFormatter:describe()
    self.calls = self.calls + 1
    if self.mode == "configure" then Logging:configure({ format = "jsonl" }) end
    if self.mode == "freeze" then Logging:_freeze() end
    if self.mode == "nil" then error(nil) end
    if self.mode == "opaque" then error(self.descriptor) end
    return self.descriptor
end

--- Writes a complete fixture line through the supplied bounded byte builder.
--- @param record table Fixture record containing an already-safe message string.
--- @param writer SyncByteWriter Caller-owned output builder.
--- @return SyncResult result Explicit complete-write or failure outcome.
function TestFormatter:format(record, writer)
    if not writer:writeBytes(record.message .. "\n") then return self._failed end
    return self._done
end

--- @class SyncInvalidProfileFormatter:SyncProfileTestFormatter
--- @field describe boolean Deliberately invalid class override.
local InvalidFormatter = Class.define("SyncInvalidProfileFormatter", TestFormatter)
InvalidFormatter.describe = false

--- Checks a named rejection without converting opaque errors or allocating callback closures.
--- @param expected string Required stable error substring.
--- @param operation function Operation under test.
--- @param ... any Exact arguments for the selected operation.
--- @return nil
local function rejects(expected, operation, ...)
    local ok, reason = pcall(operation, ...)
    assert.is_false(ok)
    assert.is_truthy(type(reason) == "string" and reason:find(expected, 1, true))
end

--- Attempts ordinary public mutation through the real snapshot metatable.
--- @param target table Snapshot under test.
--- @param key string Attempted field name.
--- @param value any Attempted replacement value.
--- @return nil
local function assign(target, key, value)
    target[key] = value
end

--- Registers isolated configuration cases without adding a production reset/unfreeze API.
--- @return nil
describe("Logging profile", function()
    local previous

    --- Preserves the library-copy profile while preparing an unfrozen fixture.
    --- @return nil
    before_each(function()
        previous = Logging._current
        Logging._current = Logging._capture({})
    end)

    --- Restores only fixture-owned private state, including after assertion failures.
    --- @return nil
    after_each(function()
        assert.is_false(Logging._configuring)
        Logging._current = previous
    end)

    --- Reading/default initialization must not imply a sink, provider or freeze.
    --- @return nil
    it("defaults to immutable text metadata and does not freeze on inspection", function()
        local info = Logging:formatInfo()
        assert.equals(info, Logging:formatInfo())
        assert.equals("text", info.name)
        assert.equals(1, info.version)
        assert.is_false(info.explicit)
        assert.is_false(info.frozen)
        rejects("logging_profile_is_immutable", assign, info, "name", "jsonl")
        rejects("logging_profile_is_immutable", assign, info, "extra", true)
        assert.equals("jsonl", Logging:configure({ format = "jsonl" }).name)
        assert.equals("text", info.name)
    end)

    --- Every pre-freeze selection replaces the whole profile without mutating earlier snapshots.
    --- @return nil
    it("distinguishes explicit text from the default and supports named pre-freeze selection", function()
        for _, name in ipairs({ "text", "jsonl", "logfmt" }) do
            local info = Logging:configure({ format = name })
            assert.equals(name, info.name)
            assert.is_true(info.explicit)
            assert.equals("line", info.framing)
        end
        local info = Logging:configure({})
        assert.equals("text", info.name)
        assert.is_false(info.explicit)
    end)

    --- Frozen snapshots are stable and cannot be bypassed with an equivalent selection.
    --- @return nil
    it("locks the default irreversibly without mutating an earlier snapshot", function()
        local old = Logging:formatInfo()
        local info, provider = Logging:_freeze()
        assert.is_true(info.frozen)
        assert.is_false(old.frozen)
        assert.is_nil(provider)
        assert.equals(info, Logging:_freeze())
        rejects("logging_configuration_locked", Logging.configure, Logging, {})
        rejects("logging_configuration_locked", Logging.configure, Logging, { format = "text" })
        assert.equals(info, Logging:formatInfo())
    end)

    --- Extension metadata is captured once, while the actual formatter remains borrowed.
    --- @return nil
    it("copies custom metadata and preserves the exact provider when freezing", function()
        local formatter = TestFormatter:new()
        assert.equals(formatter, Formatter.validate(formatter))
        local info = Logging:configure({ format = formatter })
        formatter.descriptor.name, formatter.descriptor.version = "changed", 2
        assert.equals("game.lines", info.name)
        assert.equals(1, info.version)
        local frozen, provider = Logging:_freeze()
        assert.equals(formatter, provider)
        assert.equals("game.lines", frozen.name)
        assert.equals(1, formatter.calls)
        assert.is_true(frozen.explicit)
    end)

    --- No structural stand-in, factory function or malformed option may publish partial state.
    --- @return nil
    it("rejects malformed configuration and non-class formatter substitutions transactionally", function()
        local original = Logging:configure({ format = "logfmt" })
        for _, options in ipairs({
            false, "text", { "text" }, { formatter = "text" }, { format = "unknown" },
            { format = false }, { format = { describe = TestFormatter.describe, format = TestFormatter.format } },
            { format = InvalidFormatter:new() }, setmetatable({}, {}),
        }) do
            assert.is_false(pcall(Logging.configure, Logging, options))
            assert.equals(original, Logging:formatInfo())
        end
        assert.is_false(pcall(Logging.configure, Logging))
        rejects("logging_is_library_configuration", Logging.new, Logging)
    end)

    --- Descriptor domains are finite and never coerced through user metamethods.
    --- @return nil
    it("rejects unsafe descriptor names versions media labels framing and containers", function()
        local original = Logging:formatInfo()
        local invalid = {
            { "name", "" }, { "name", "text" }, { "name", "bad name" },
            { "name", string.rep("a", Limits.bootstrap():get("logNameBytes") + 1) },
            { "version", 0 }, { "version", 0.5 }, { "version", 65536 },
            { "version", math.huge }, { "version", 0 / 0 },
            { "contentType", "" }, { "contentType", "text/plain\r\ninjected" },
            { "contentType", string.rep("a", 129) }, { "framing", "unknown" }, { "extra", true },
        }
        for _, item in ipairs(invalid) do
            local formatter = TestFormatter:new()
            formatter.descriptor[item[1]] = item[2]
            assert.is_false(pcall(Logging.configure, Logging, { format = formatter }))
            assert.equals(original, Logging:formatInfo())
        end
        for _, descriptor in ipairs({ false, "wrong", setmetatable({}, {}) }) do
            assert.is_false(pcall(Logging.configure, Logging, { format = TestFormatter:new(descriptor) }))
            assert.equals(original, Logging:formatInfo())
        end
    end)

    --- Maximum admitted metadata is copied without retaining arbitrary descriptor fields.
    --- @return nil
    it("admits finite descriptor boundaries and record-buffer framing", function()
        local formatter = TestFormatter:new({
            name = string.rep("a", Limits.bootstrap():get("logNameBytes")), version = 65535,
            contentType = string.rep("a", 128), framing = "record",
        })
        local info = Logging:configure({ format = formatter })
        assert.equals(65535, info.version)
        assert.equals("record", info.framing)
        assert.is_true(info.explicit)
    end)

    --- Opaque and nil exceptions must clear admission guards and preserve the previous selection.
    --- @return nil
    it("preserves configuration and recovers its guard after opaque or nil provider faults", function()
        local original = Logging:configure({ format = "jsonl" })
        for _, mode in ipairs({ "opaque", "nil" }) do
            assert.is_false(pcall(Logging.configure, Logging, { format = TestFormatter:new(nil, mode) }))
            assert.equals(original, Logging:formatInfo())
            assert.is_false(Logging._configuring)
        end
        assert.equals("logfmt", Logging:configure({ format = "logfmt" }).name)
    end)

    --- Provider callbacks cannot replace or lock the profile while its declaration is captured.
    --- @return nil
    it("rejects recursive configuration and freeze before publishing any provider metadata", function()
        local original = Logging:formatInfo()
        for _, mode in ipairs({ "configure", "freeze" }) do
            local ok, reason = pcall(Logging.configure, Logging, { format = TestFormatter:new(nil, mode) })
            assert.is_false(ok)
            assert.is_truthy(reason:find("logging_configuration_in_use", 1, true))
            assert.equals(original, Logging:formatInfo())
        end
        assert.equals("jsonl", Logging:configure({ format = "jsonl" }).name)
    end)

    --- Bootstrap logger construction is not the future Telemetry construction boundary.
    --- @return nil
    it("keeps no-output component handles independent of profile selection", function()
        local logger = NoopLogger:new({ component = "ProfileProbe" })
        logger:dispose()
        assert.is_false(Logging:formatInfo().frozen)
        assert.equals("jsonl", Logging:configure({ format = "jsonl" }).name)
        rejects("invalid_logging_receiver", Logging.configure, {}, {})
    end)
end)
