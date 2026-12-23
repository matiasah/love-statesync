--- Qualifies immutable extra-name exclusions at actual canonical capture boundaries without schema mutation.

local Class = require("statesync.core.Class")
local Declaration = require("statesync.core.LogDeclaration")
local Context = require("statesync.core.LogContext")
local Privacy = require("statesync.core.LogPrivacy")
local Record = require("statesync.telemetry.logging.LogRecord")

--- @class SyncPrivacyCallbackSpy
--- @field private _calls integer Forbidden structural-provider callback executions.
local Spy = Class.define("SyncPrivacyCallbackSpy")
Spy._calls = 0

--- Detects any execution of unsupported structural privacy callbacks.
--- @param _self any Unsupported provider, ignored.
--- @param _value any Input, ignored.
--- @return nil
function Spy.touch(_self, _value)
    Spy._calls = Spy._calls + 1
end

--- Creates fresh canonical inputs with one required false field.
--- @return table options Independent complete constructor options.
local function options()
    return {
        streamId = "s1", sequence = 0, component = "Game", monotonicSeconds = 0,
        declaration = Declaration:new({
            name = "game.event", level = "info", message = "Observed", fields = { ok = { type = "boolean" } },
        }),
        values = { ok = false },
    }
end

--- Requires a stable explicit error without converting rejected objects.
--- @param operation function Concrete constructor or compatibility method.
--- @param receiver table Constructor class or immutable policy.
--- @param input any Deliberately incompatible input.
--- @param expected string Expected bounded reason.
--- @return nil
local function rejects(operation, receiver, input, expected)
    local ok, reason = pcall(operation, receiver, input)
    assert.is_false(ok)
    assert.is_truthy(reason:find(expected, 1, true))
end

--- Attempts ordinary mutation through the real profile metatable.
--- @param profile SyncLogPrivacy Profile under test.
--- @return nil
local function mutate(profile)
    profile.extra = true
end

--- Registers focused compatibility, admission-order, constructor-bound and lifetime cases.
--- @return nil
describe("LogPrivacy", function()
    --- Input maps cannot later disable a copied rule or add a new restriction to old definitions.
    --- @return nil
    it("copies immutable normalized rules without retaining source maps", function()
        local fields = { playerKey = true }
        local privacy = Privacy:new({ fields = fields })
        fields.playerKey, fields.other = nil, true
        local declaration = Declaration:new({
            name = "game.event", level = "info", message = "Observed", fields = { PLAYER_KEY = { type = "number" } },
        })
        rejects(Privacy.checkDeclaration, privacy, declaration, "private_log_field")
        privacy:checkDeclaration(Declaration:new({
            name = "game.event", level = "info", message = "Observed", fields = { other = { type = "number" } },
        }))
        rejects(mutate, privacy, nil, "log_privacy_is_immutable")
    end)

    --- Compatibility is a declaration rule, not conditional removal of currently present values.
    --- @return nil
    it("rejects optional denied fields before inspecting dynamic values", function()
        local input = options()
        input.privacy = Privacy:new({ fields = { note = true } })
        input.declaration = Declaration:new({
            name = "game.event", level = "info", message = "Observed",
            fields = { note = { type = "string", optional = true, maxBytes = 8 } },
        })
        input.values = { unknown = {} }
        rejects(Record.new, Record, input, "private_log_field")
        input.values = nil
        rejects(Record.new, Record, input, "private_log_field")
    end)

    --- Child flattening cannot hide a restricted inherited name from record admission.
    --- @return nil
    it("checks complete inherited context before capturing values", function()
        local parent = Context:new({ values = { playerKey = "reviewed" } })
        local input = options()
        input.context = parent:with({ zone = 0 })
        input.privacy = Privacy:new({ fields = { player_key = true } })
        input.values = {}
        rejects(Record.new, Record, input, "private_log_context")
    end)

    --- Finite exact configuration cannot silently ignore unknown options, invalid flags or duplicate normalized rules.
    --- @return nil
    it("bounds and validates all rule declarations without hard-rule overrides", function()
        for _, input in ipairs({
            { fields = { note = false } }, { fields = { component = true } }, { fields = { Password = true } },
            { fields = { playerKey = true, player_key = true } }, { unknown = true },
            { fields = setmetatable({}, {}) },
        }) do
            assert.is_false(pcall(Privacy.new, Privacy, input))
        end
        local fields = {}
        for index = 1, 64 do fields["f" .. index] = true end
        assert.is_table(Privacy:new({ fields = fields }))
        fields.f65 = true
        rejects(Privacy.new, Privacy, { fields = fields }, "log_privacy_capacity")
    end)

    --- Per-instance callbacks are not a substitute for an immutable library policy.
    --- @return nil
    it("rejects structural providers without invoking their methods", function()
        local input = options()
        input.privacy = { checkDeclaration = Spy.touch, checkContext = Spy.touch }
        Spy._calls = 0
        rejects(Record.new, Record, input, "invalid_log_privacy")
        assert.equals(0, Spy._calls)
    end)

    --- Successful records neither change schema/types/accounting nor retain a policy or its creator.
    --- @return nil
    it("preserves default captures and releases borrowed policy references", function()
        local input = options()
        local ordinary = Record:new(input)
        input.privacy = Privacy:new({})
        local weak = setmetatable({ input.privacy }, { __mode = "v" })
        local checked = Record:new(input)
        input.privacy = nil
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_nil(weak[1])
        assert.same(ordinary:toTable(), checked:toTable())
        assert.equals(ordinary:getScalarBytes(), checked:getScalarBytes())
        assert.is_false(checked.fields.ok)
        assert.is_nil(checked.privacy)
    end)
end)
