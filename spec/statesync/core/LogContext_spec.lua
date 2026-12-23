--- Qualifies immutable scalar context capture, inheritance, privacy and bootstrap name-only reuse.

local Class = require("statesync.core.Class")
local Context = require("statesync.core.LogContext")
local NoopLogger = require("statesync.core.NoopLogger")

--- @alias SyncTestLogKeys table<string, boolean>
--- @alias SyncTestLogCapture fun(values: table?, keys: SyncTestLogKeys?, bytes: integer?): SyncTestLogKeys, integer

--- @class SyncLogContextSpy
--- @field private _conversions integer Number of forbidden conversions.
--- @field private _source table? Fixture-owned source map subject to injected mutation.
--- @field private _capture SyncTestLogCapture? Original name-admission method.
local Spy = Class.define("SyncLogContextSpy")
Spy._conversions = 0

--- Detects unsafe conversion of caller-owned diagnostic objects.
--- @param _self SyncLogContextSpy Rejected object, ignored.
--- @return string text Deliberately unsafe representation.
function Spy.__tostring(_self)
    Spy._conversions = Spy._conversions + 1
    return "unsafe object"
end

--- Injects source mutation after admission to model allocation-time finalizer reentry.
--- @param values table? Values being admitted; defaults to none.
--- @param inherited table<string, boolean>? Original parent names; defaults to none.
--- @param inheritedBytes integer? Original parent accounting; defaults to zero.
--- @return table<string, boolean> keys Original admitted names.
--- @return integer bytes Original accounting.
function Spy.capture(values, inherited, inheritedBytes)
    local keys, bytes = Spy._capture(values, inherited, inheritedBytes)
    if values == Spy._source then values.safe = {} end
    return keys, bytes
end

--- Attempts ordinary public mutation through the actual immutable boundary.
--- @param context SyncLogContext Snapshot under test.
--- @param key string Attempted field name.
--- @param value any Replacement value.
--- @return nil
local function assign(context, key, value)
    context[key] = value
end

--- Asserts explicit constructor rejection without converting rejected input.
--- @param options any Constructor declaration under test.
--- @param expected string Stable required reason.
--- @return nil
local function rejects(options, expected)
    local ok, reason = pcall(Context.new, Context, options)
    assert.is_false(ok)
    assert.is_truthy(reason:find(expected, 1, true))
end

--- Returns a flattened child with only a weak fixture reference to its original parent.
--- @return SyncLogContext child Independent captured context.
--- @return table<integer, SyncLogContext> weak Weak-value parent witness.
local function detachParent()
    local parent = Context:new({ values = { count = 0 } })
    local weak = setmetatable({ parent }, { __mode = "v" })
    return parent:with({ ok = false }), weak
end

--- Registers focused copy, bounded privacy, inheritance and bootstrap compatibility cases.
--- @return nil
describe("LogContext", function()
    --- Owned snapshots must not publish a nested object substituted after the first admission pass.
    --- @return nil
    it("revalidates captured scalars across an injected validation-to-copy mutation", function()
        Spy._source, Spy._capture = { safe = false }, Context._captureNames
        Context._captureNames = Spy.capture
        local ok, reason = pcall(Context.new, Context, { values = Spy._source })
        Context._captureNames = Spy._capture
        Spy._source, Spy._capture = nil, nil
        assert.is_false(ok)
        assert.is_truthy(reason:find("invalid_log_context", 1, true))
    end)

    --- Caller mutation and exported maps must not alter captured typed values.
    --- @return nil
    it("copies immutable typed values and exposes deterministic independent snapshots", function()
        local values = { z = false, a = "", count = 0 }
        local context = Context:new({ values = values })
        values.z, values.a, values.count = true, "changed", 1
        assert.equals(3, context:getCount())
        assert.equals(23, context:getScalarBytes())
        local name, value = context:get(1)
        assert.equals("a", name)
        assert.equals("", value)
        assert.equals("count", context:get(2))
        name, value = context:get(3)
        assert.equals("z", name)
        assert.is_false(value)
        local copy = context:toTable()
        assert.same({ z = false, a = "", count = 0 }, copy)
        copy.z = true
        assert.is_false(context:toTable().z)
        local ok, reason = pcall(assign, context, "_bytes", 0)
        assert.is_false(ok)
        assert.is_truthy(reason:find("log_context_is_immutable", 1, true))
    end)

    --- An inherited name cannot be overwritten even with the same scalar value.
    --- @return nil
    it("flattens child context without changing parents or allowing collisions", function()
        local parent = Context:new({ values = { count = 0 } })
        local child = parent:with({ ok = false })
        assert.same({ count = 0 }, parent:toTable())
        assert.same({ count = 0, ok = false }, child:toTable())
        assert.equals(23, child:getScalarBytes())
        rejects({ parent = parent, values = { count = 0 } }, "log_context_collision")
        rejects({ parent = {} }, "invalid_log_context_parent")
        local empty = Context:new({})
        assert.equals(0, empty:getCount())
        assert.equals(0, empty:getScalarBytes())
        assert.same({}, empty:with({}):toTable())
    end)

    --- Churn must not retain chains of otherwise dead parent context objects.
    --- @return nil
    it("retains copied scalars rather than parent context objects", function()
        local child, weak = detachParent()
        collectgarbage("collect")
        assert.is_nil(weak[1])
        assert.same({ count = 0, ok = false }, child:toTable())
    end)

    --- Invalid maps, nested values, secret-like names and nonfinite numbers reject before capture.
    --- @return nil
    it("rejects malformed or unsafe context without object conversion", function()
        local object = setmetatable({}, Spy)
        for _, values in ipairs({ false, 1, "wrong", object, setmetatable({}, {}) }) do
            rejects({ values = values }, "invalid_log_declaration")
        end
        for _, value in ipairs({ {}, object, Spy.__tostring, math.huge, -math.huge, 0 / 0 }) do
            rejects({ values = { safe = value } }, "invalid_log_context")
        end
        for _, name in ipairs({ "payload", "AUTHORIZATION_HEADER", "schema_version", "traceId", "Account_ID" }) do
            rejects({ values = { [name] = "excluded" } }, "unsafe_log_field")
        end
        rejects({ values = { [object] = true } }, "invalid_log_name")
        rejects({ values = { [1] = true } }, "invalid_log_name")
        rejects({ format = "jsonl" }, "invalid_log_context_option")
        assert.equals(0, Spy._conversions)
    end)

    --- Field quotas apply across inheritance instead of resetting for every child.
    --- @return nil
    it("admits sixteen total fields and rejects a seventeenth inherited field", function()
        local values = {}
        for index = 1, 15 do values["f" .. index] = index end
        local parent = Context:new({ values = values })
        local full = parent:with({ final = false })
        assert.equals(16, full:getCount())
        rejects({ parent = full, values = { overflow = 1 } }, "log_context_capacity")
        values.f16, values.f17 = 16, 17
        rejects({ values = values }, "log_context_capacity")
        assert.equals(15, parent:getCount())
    end)

    --- Exact scalar accounting includes names and remains bounded across inherited snapshots.
    --- @return nil
    it("enforces exact aggregate and per-string byte ceilings with valid UTF8", function()
        local values = {
            a = string.rep("x", 1024), b = string.rep("x", 1024), c = string.rep("x", 1024),
        }
        local parent = Context:new({ values = values })
        assert.equals(4096, parent:with({ d = string.rep("x", 1020) }):getScalarBytes())
        rejects({ parent = parent, values = { d = string.rep("x", 1021) } }, "log_context_capacity")
        rejects({ values = { a = string.rep("x", 1025) } }, "invalid_log_context")
        rejects({ values = { a = "\255" } }, "invalid_log_context")
        assert.equals(5, Context:new({ values = { a = "\240\159\152\128" } }):getScalarBytes())
        assert.equals("\0\n", Context:new({ values = { a = "\0\n" } }):toTable().a)
    end)

    --- Sharing admission logic must not make no-output handles retain unused scalar values.
    --- @return nil
    it("preserves bootstrap name-only retention and scoped accounting", function()
        local baseline = NoopLogger._liveHandles
        local logger = NoopLogger:new({ component = "Test", context = { z = false, a = "", count = 0 } })
        local child = logger:withContext({ zone = 1 })
        local keys, bytes = child._contextKeys, child._contextBytes
        logger:dispose()
        local scope = child:getScope()
        child:dispose()
        assert.equals("Test", scope)
        assert.same({ z = true, a = true, count = true, zone = true }, keys)
        assert.equals(35, bytes)
        assert.equals(baseline, NoopLogger._liveHandles)
    end)
end)
