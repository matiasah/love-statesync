--- Checks copied positional definitions, independent descriptor bytes and exact bit-aware sizing.

local Format = require("statesync.codec.Format")
local Class = require("statesync.core.Class")
local PrimitiveType = require("statesync.codec.PrimitiveType")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Qualifies primitive-only immutable format definitions without a generated-code compiler.
--- @return nil
describe("Format", function()
    --- Metadata snapshots must not follow later game edits to declaration tables.
    --- @return nil
    it("copies ordered fields and separates diagnostic names from wire signatures", function()
        local fields = { { "active", T.bool }, { "count", T.uint16 } }
        local format = Format:new(fields)
        fields[1][1], fields[1][2], fields[2] = "changed", T.int32, nil
        assert.equals(3, format:measureValues(false, 513))
        local name, wireType = format:getField(1)
        assert.equals("active", name)
        assert.equals(T.bool, wireType)
        local golden = "\1\2\10\0\1\1\0\0\0\0\0\0\0\0\10\0\1\2\2\0\0\0\0\0\0\0"
        assert.equals(golden, format:getSignature())
        assert.equals(golden, Format:new({ { "renamed", T.bool }, { "other", T.uint16 } }):getSignature())
        assert.is_not.equal(golden, Format:new({ { "count", T.uint16 }, { "active", T.bool } }):getSignature())
        --- Ordinary API mutation cannot alter captured definitions.
        --- @return nil
        assert.has_error(function() format._count = 9 end, "format_is_immutable")
        --- The copied type lookup cannot be modified through a private lookup alias either.
        --- @return nil
        assert.has_error(function() format._types[1] = T.int32 end, "format_is_immutable")
    end)

    --- A zero-byte byte-aligned field is still a barrier between packed fields.
    --- @return nil
    it("accounts for packed fields, zero-byte barriers and final byte padding", function()
        local packed = Format:new({ { "a", T.bool }, { "b", T.bool }, { "c", T.bool } })
        local barrier = Format:new({ { "a", T.bool }, { "empty", T.bytes(0) }, { "b", T.bool } })
        assert.equals(1, packed:measureValues(true, false, true))
        assert.equals(2, barrier:measureValues(true, "", false))
        local minimum, maximum = barrier:getSizeBounds()
        assert.equals(2, minimum)
        assert.equals(2, maximum)
        local fields, values = {}, {}
        for index = 1, 64 do fields[index], values[index] = { "b" .. index, T.bool }, false end
        local full = Format:new(fields)
        minimum, maximum = full:getSizeBounds()
        assert.equals(8, minimum)
        assert.equals(8, maximum)
        assert.equals(8, full:measureValues(unpack(values)))
    end)

    --- Exact size depends on UTF-8 bytes and varint magnitude, not codepoints or capacity.
    --- @return nil
    it("measures actual content with distinct minimum and maximum bounds", function()
        local format = Format:new({
            { "number", T.varuint }, { "text", T.string(1, 3) }, { "binary", T.blob(2, 4) },
        })
        local minimum, maximum = format:getSizeBounds()
        assert.equals(4, minimum)
        assert.equals(15, maximum)
        assert.equals(4, format:measureValues(0, "", ""))
        assert.equals(15, format:measureValues(4294967295, "\226\130\172", "\0\255ab"))
        assert.equals(5, T.varint:measure(-2147483648) / 8)
        assert.equals(1, T.varint:measure(0) / 8)
    end)

    --- False, missing values, explicit nil and zero-byte formats must remain distinguishable.
    --- @return nil
    it("reports exact invalid positions and arity without allocating argument arrays", function()
        local format = Format:new({ { "flag", T.bool }, { "count", T.uint8 } })
        local bytes, field, reason = format:measureValues(false, 256)
        assert.is_nil(bytes)
        assert.equals(2, field)
        assert.equals("invalid_unsigned_integer", reason)
        bytes, field, reason = format:measureValues(false)
        assert.is_nil(bytes)
        assert.equals(0, field)
        assert.equals("invalid_value_count", reason)
        bytes, field, reason = format:measureValues(false, nil)
        assert.is_nil(bytes)
        assert.equals(2, field)
        assert.equals("invalid_unsigned_integer", reason)
        local empty = Format:new({})
        assert.equals(0, empty:measureValues())
        bytes, field, reason = empty:measureValues(nil)
        assert.is_nil(bytes)
        assert.equals(0, field)
        assert.equals("invalid_value_count", reason)
    end)

    --- Invalid tables cannot silently lose fields through Lua's ambiguous length operator.
    --- @return nil
    it("rejects sparse, duplicate, malformed and oversized declarations", function()
        local oversized = {}
        for index = 1, 65 do oversized[index] = { "f" .. index, T.bool } end
        for _, fields in ipairs({
            { [1] = { "a", T.bool }, [3] = { "b", T.bool } },
            { { "a", T.bool }, { "a", T.uint8 } },
            { { "", T.bool } }, { { "a.b", T.bool } }, { { "a", {} } },
            { { "a", T.bool, "extra" } }, { named = { "a", T.bool } }, oversized,
            { { "a", setmetatable({}, Class.define("SyncUnqualifiedPrimitive", PrimitiveType)) } },
        }) do
            --- Attempts a declaration that cannot identify one bounded ordered layout.
            --- @return nil
            assert.has_error(function() Format:new(fields) end)
        end
    end)

    --- The actual value-measuring dispatch must meet the existing nonallocating heap guard.
    --- @return nil
    it("keeps 10000 mixed format measurements below 4 KiB Lua heap", function()
        local format = Format:new({
            { "flag", T.bool }, { "number", T.uint16 }, { "delta", T.varint },
            { "binary", T.blob16 }, { "text", T.string8 },
        })
        --- Repeats actual frozen-plan and primitive-measure dispatch.
        --- @param count integer Fixed complete-value-list iterations.
        --- @return nil
        local function measure(count)
            for _ = 1, count do
                if format:measureValues(false, 513, -1, "\255\0", "a") ~= 10 then
                    error("format_measurement_failed")
                end
            end
        end
        local completed, growth = AllocationProbe.measure(measure, 10000)
        assert.is_true(completed)
        assert.is_true(growth <= 4, ("format measurement grew %.3f KiB; limit 4 KiB"):format(growth))
    end)
end)
