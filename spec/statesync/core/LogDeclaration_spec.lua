--- Qualifies immutable log metadata and bounded non-coercing scalar measurement/capture.

local Class = require("statesync.core.Class")
local Declaration = require("statesync.core.LogDeclaration")
local Utf8 = require("statesync.core.Utf8")
local AllocationProbe = require("spec.support.AllocationProbe")

--- @class SyncLogValueSpy
--- @field private _conversions integer Number of forbidden object conversions.
--- @field private _source table? Fixture-owned source map subject to injected mutation.
--- @field private _measure (fun(self: SyncLogDeclaration, values: any): integer?, string?)? Original measurement method.
--- @field private _lower (fun(value: string): string)? Original trusted locale-sensitive lowercase method.
--- @field private _descriptor table? Caller-owned header metadata under boundary mutation.
--- @field private _field table? Caller-owned field metadata under boundary mutation.
--- @field private _validate (fun(value: any, maximum: integer): boolean)? Original UTF-8 validation.
--- @field private _type (fun(value: any): string)? Original primitive type inspection.
--- @field private _mutations integer Number of injected metadata changes.
local Spy = Class.define("SyncLogValueSpy")
Spy._conversions = 0
Spy._mutations = 0

--- Changes already-observed caller headers at the trusted string-validation boundary.
--- @param value any Captured message being validated.
--- @param maximum integer Maximum admitted message bytes.
--- @return boolean valid Original validation result before caller-map mutation.
function Spy.validateHeader(value, maximum)
    local valid = Spy._validate(value, maximum)
    if Spy._mutations == 0 then
        Spy._descriptor.level, Spy._descriptor.message = "not_a_level", string.rep("x", 1025)
        Spy._mutations = 1
    end
    return valid
end

--- Changes previously checked scalar metadata during the final string-limit check.
--- @param value any Primitive currently inspected.
--- @return string kind Original primitive kind, without changing the observation.
function Spy.inspectField(value)
    local kind = Spy._type(value)
    if value == 8 then
        Spy._field.type = "table"
        Spy._mutations = Spy._mutations + 1
    end
    return kind
end

--- Detects accidental conversion of caller-owned diagnostic objects.
--- @param _self SyncLogValueSpy Object under test, ignored.
--- @return string text Deliberately unsafe representation.
function Spy.__tostring(_self)
    Spy._conversions = Spy._conversions + 1
    return "unsafe object"
end

--- Injects source mutation after validation to model an allocation-time finalizer boundary.
--- @param declaration SyncLogDeclaration Definition under test.
--- @param values any Current validation input.
--- @return integer? bytes Original measurement.
--- @return string? reason Original validation failure.
function Spy.measure(declaration, values)
    local bytes, reason = Spy._measure(declaration, values)
    if values == Spy._source then values.ok = {} end
    return bytes, reason
end

--- Models a non-ASCII locale case mapping without changing the host's locale.
--- @param value string Name being case folded.
--- @return string lower Locale-style lowercase representation.
function Spy.lower(value)
    return Spy._lower((value:gsub("I", "\253")))
end

--- Creates a static site with independent default scalar metadata.
--- @param fields table? Field declarations; defaults to boolean, number and optional string.
--- @return SyncLogDeclaration declaration Immutable definition.
local function declare(fields)
    return Declaration:new({
        name = "game.capture", level = "info", message = "Safe observation",
        fields = fields or {
            ok = { type = "boolean" }, count = { type = "number" },
            note = { type = "string", maxBytes = 8, optional = true },
        },
    })
end

--- Attempts ordinary public mutation through the real immutable metatable.
--- @param target table Declaration under test.
--- @param key string Attempted field name.
--- @param value any Replacement value.
--- @return nil
local function assign(target, key, value)
    target[key] = value
end

--- Checks that both runtime operations reject without raising or returning partial capture.
--- @param declaration SyncLogDeclaration Definition under test.
--- @param values any Deliberately invalid runtime values.
--- @param expected string Required stable reason.
--- @return nil
local function rejects(declaration, values, expected)
    local measured, bytes, reason = pcall(Declaration.measureValues, declaration, values)
    assert.is_true(measured)
    assert.is_nil(bytes)
    assert.equals(expected, reason)
    local captured, copy, size, captureReason = pcall(Declaration.captureValues, declaration, values)
    assert.is_true(captured)
    assert.is_nil(copy)
    assert.is_nil(size)
    assert.equals(expected, captureReason)
end

--- Registers focused definition/privacy/value cases and the actual nonallocating measurement fixture.
--- @return nil
describe("LogDeclaration", function()
    --- Publishing must use validated local headers, not reread a mutated source descriptor.
    --- @return nil
    it("keeps validated headers when the source changes during constructor validation", function()
        local descriptor = { name = "game.safe", level = "info", message = "Observed", fields = {} }
        Spy._descriptor, Spy._validate, Spy._mutations = descriptor, Utf8.validate, 0
        Utf8.validate = Spy.validateHeader
        local ok, declaration = pcall(Declaration.new, Declaration, descriptor)
        Utf8.validate = Spy._validate
        Spy._descriptor, Spy._validate = nil, nil
        assert.is_true(ok)
        assert.equals(1, Spy._mutations)
        assert.equals("info", declaration.level)
        assert.equals("Observed", declaration.message)
    end)

    --- A field validated as a string cannot become another kind while the constructor copies it.
    --- @return nil
    it("copies the exact scalar field metadata that was validated", function()
        local field = { type = "string", optional = true, maxBytes = 8 }
        local descriptor = { name = "game.safe", level = "info", message = "Observed", fields = { note = field } }
        local environment = getfenv(Declaration.new)
        Spy._field, Spy._type, Spy._mutations = field, type, 0
        setfenv(Declaration.new, setmetatable({ type = Spy.inspectField }, { __index = environment }))
        local ok, declaration = pcall(Declaration.new, Declaration, descriptor)
        setfenv(Declaration.new, environment)
        Spy._field, Spy._type = nil, nil
        assert.is_true(ok)
        assert.equals(1, Spy._mutations)
        local name, kind, optional, maximum = declaration:getField(1)
        assert.equals("note", name)
        assert.equals("string", kind)
        assert.is_true(optional)
        assert.equals(8, maximum)
        assert.equals(8, declaration:measureValues({ note = "safe" }))
    end)

    --- Host locale case conversion cannot weaken fixed ASCII privacy exclusions.
    --- @return nil
    it("keeps ASCII hard exclusions independent of locale-sensitive lowercase behavior", function()
        local descriptor = {
            name = "game.safe", level = "info", message = "Observed",
            fields = { IP = { type = "string", maxBytes = 16 } },
        }
        local metadata = getmetatable("")
        local original = metadata.__index
        Spy._lower = original.lower
        metadata.__index = setmetatable({ lower = Spy.lower }, { __index = original })
        local ok, reason = pcall(Declaration.new, Declaration, descriptor)
        metadata.__index, Spy._lower = original, nil
        assert.is_false(ok)
        assert.is_truthy(reason:find("unsafe_log_field", 1, true))
    end)

    --- Capturing must validate its owned copy rather than trust a prior caller-map observation.
    --- @return nil
    it("rejects a value changed to an object at the validation-to-copy boundary", function()
        local declaration = declare()
        Spy._source, Spy._measure = { ok = false, count = 0 }, Declaration.measureValues
        Declaration.measureValues = Spy.measure
        local ok, copy, bytes, reason = pcall(Declaration.captureValues, declaration, Spy._source)
        Declaration.measureValues = Spy._measure
        Spy._source, Spy._measure = nil, nil
        assert.is_true(ok)
        assert.is_nil(copy)
        assert.is_nil(bytes)
        assert.equals("invalid_log_value", reason)
    end)

    --- Input mutation must not affect metadata subsequently used for capture.
    --- @return nil
    it("copies immutable headers and field metadata in deterministic name order", function()
        local descriptor = {
            name = "game.capture", level = "info", message = "Safe observation",
            fields = { z = { type = "number" }, a = { type = "string", maxBytes = 2, optional = true } },
        }
        local declaration = Declaration:new(descriptor)
        descriptor.name, descriptor.level, descriptor.message = "changed", "error", "changed"
        descriptor.fields.a.maxBytes, descriptor.fields.z.type = 0, "boolean"
        assert.equals("game.capture", declaration.name)
        assert.equals("info", declaration.level)
        assert.equals("Safe observation", declaration.message)
        assert.equals(2, declaration:getFieldCount())
        local name, kind, optional, maximum = declaration:getField(1)
        assert.equals("a", name)
        assert.equals("string", kind)
        assert.is_true(optional)
        assert.equals(2, maximum)
        assert.equals("z", declaration:getField(2))
        assert.equals(12, declaration:measureValues({ a = "ok", z = 2 }))
        local ok, reason = pcall(assign, declaration, "message", "changed")
        assert.is_false(ok)
        assert.is_truthy(reason:find("log_declaration_is_immutable", 1, true))
    end)

    --- Declaration identity includes all static semantics but not input map traversal order.
    --- @return nil
    it("matches complete copied declarations rather than field object identity", function()
        local first = declare({ a = { type = "number" }, b = { type = "boolean", optional = true } })
        local second = declare({ b = { type = "boolean", optional = true }, a = { type = "number" } })
        assert.is_true(first:matches(second))
        assert.is_false(first:matches(declare({ a = { type = "number" }, b = { type = "boolean" } })))
        assert.is_false(first:matches(declare({ a = { type = "boolean" }, b = { type = "boolean", optional = true } })))
        assert.is_false(first:matches({}))
        local descriptor = { name = "different", level = "info", message = "Safe observation", fields = {} }
        assert.is_false(declare({}):matches(Declaration:new(descriptor)))
    end)

    --- False, zero and empty strings must remain present rather than being treated as absence.
    --- @return nil
    it("measures exact logical scalar bytes and captures an independent value map", function()
        local declaration = declare()
        local values = { ok = false, count = 0, note = "" }
        assert.equals(27, declaration:measureValues(values))
        local copy, bytes, reason = declaration:captureValues(values)
        assert.is_nil(reason)
        assert.equals(27, bytes)
        assert.is_not.equal(values, copy)
        values.ok, values.count, values.note = true, 1, "changed"
        assert.is_false(copy.ok)
        assert.equals(0, copy.count)
        assert.equals("", copy.note)
        copy.count = 2
        assert.equals(1, values.count)
        assert.equals(23, declaration:measureValues({ ok = false, count = 0 }))
    end)

    --- Empty/all-optional values are valid while required nil is a specific rejection.
    --- @return nil
    it("supports empty optional captures and zero-byte strings without weakening required fields", function()
        local empty = declare({})
        local copy, bytes = empty:captureValues(nil)
        assert.same({}, copy)
        assert.equals(0, bytes)
        local optional = declare({ note = { type = "string", maxBytes = 0, optional = true } })
        assert.equals(0, optional:measureValues(nil))
        assert.equals(4, optional:measureValues({ note = "" }))
        rejects(optional, { note = "x" }, "invalid_log_value")
        rejects(declare(), nil, "missing_log_field")
        rejects(declare(), { ok = false }, "missing_log_field")
    end)

    --- Malformed containers and unknown keys must not invoke application metamethods.
    --- @return nil
    it("rejects metatables nonmaps and unknown keys without conversion", function()
        local declaration = declare()
        local object = setmetatable({}, Spy)
        for _, values in ipairs({ false, 1, "wrong", object, setmetatable({ ok = false, count = 0 }, {}) }) do
            rejects(declaration, values, "invalid_log_values")
        end
        rejects(declaration, { ok = false, count = 0, payload = object }, "unknown_log_field")
        rejects(declaration, { [object] = true }, "unknown_log_field")
        rejects(declaration, { [1] = true }, "unknown_log_field")
        assert.equals(0, Spy._conversions)
    end)

    --- Only actual declared scalar types and finite numeric values may enter copied records.
    --- @return nil
    it("rejects coercion and all nonfinite numeric variants", function()
        local declaration = declare()
        for _, value in ipairs({ "1", false, {}, Spy.__tostring, math.huge, -math.huge, 0 / 0 }) do
            rejects(declaration, { ok = false, count = value }, "invalid_log_value")
        end
        rejects(declaration, { ok = 0, count = 0 }, "invalid_log_value")
        rejects(declaration, { ok = false, count = 0, note = setmetatable({}, Spy) }, "invalid_log_value")
        assert.equals(23, declaration:measureValues({ ok = false, count = 1e308 }))
        assert.equals(0, Spy._conversions)
    end)

    --- Strings retain valid controls for later escaping but never malformed UTF-8 or excess bytes.
    --- @return nil
    it("validates string bytes before returning a captured value", function()
        local declaration = declare({ text = { type = "string", maxBytes = 4 } })
        assert.equals(8, declaration:measureValues({ text = "\240\159\152\128" }))
        local captured = declaration:captureValues({ text = "\0\n" })
        assert.equals("\0\n", captured.text)
        for _, value in ipairs({ "\255", "\226", "\192\128", "12345" }) do
            rejects(declaration, { text = value }, "invalid_log_value")
        end
    end)

    --- Shared name policy must reject secret-like fields and reserved canonical metadata.
    --- @return nil
    it("rejects hard-excluded and reserved field names at declaration time", function()
        for _, name in ipairs({ "payload", "AUTHORIZATION_HEADER", "schema_version", "traceId", "Account_ID" }) do
            local descriptor = {
                name = "game.safe", level = "info", message = "Safe", fields = { [name] = { type = "string", maxBytes = 8 } },
            }
            local ok, reason = pcall(Declaration.new, Declaration, descriptor)
            assert.is_false(ok)
            assert.is_truthy(reason:find("unsafe_log_field", 1, true))
        end
    end)

    --- Maximum finite fields/strings expose a logical bound rather than claiming deep heap admission.
    --- @return nil
    it("accepts sixteen maximum strings and rejects a seventeenth field", function()
        local fields, values = {}, {}
        for index = 1, 16 do
            fields["f" .. index] = { type = "string", maxBytes = 1024 }
            values["f" .. index] = string.rep("x", 1024)
        end
        local declaration = declare(fields)
        assert.equals(16423, declaration:measureValues(values))
        local captured, bytes = declaration:captureValues(values)
        assert.equals(16423, bytes)
        assert.equals(values.f16, captured.f16)
        fields.extra = { type = "boolean" }
        assert.is_false(pcall(declare, fields))
    end)

    --- Capturing intentionally allocates; this fixture measures only the actual validation operation.
    --- @return nil
    it("keeps 10000 complete scalar measurements under the ordinary 4 KiB guard", function()
        local declaration = declare()
        local values = { ok = false, count = 0, note = "" }
        --- Reuses one captured declaration and input map through every measured iteration.
        --- @param count integer Fixed complete validation iterations.
        --- @return nil
        local function cycle(count)
            for _ = 1, count do
                if declaration:measureValues(values) ~= 27 then error("log_measurement_failed") end
            end
        end
        local completed, growth = AllocationProbe.measure(cycle, 10000)
        assert.is_true(completed)
        assert.is_true(growth <= 4, ("log measurement grew %.3f KiB; limit 4 KiB"):format(growth))
    end)
end)
