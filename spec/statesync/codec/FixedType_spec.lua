--- Qualifies binary64 quantization, exact grids, endpoint policy and real packed compiled dispatch.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Registers cold metadata admission independently of storage backends.
--- @return nil
describe("FixedType definitions", function()
    --- Range, step and clamp policy must determine an independent canonical descriptor.
    --- @return nil
    it("captures exact finite metadata and canonicalizes zero without hiding clamp policy", function()
        local fixed = T.fixed(-1, 1, 0.5)
        local signature = "\1\19\0" .. "\0\0\0\0\0\0\240\191"
            .. "\0\0\0\0\0\0\240\63" .. "\0\0\0\0\0\0\224\63"
        assert.equals(27, #signature)
        assert.equals(signature, fixed:getSignature())
        assert.equals(signature, T.fixed(-1, 1, 0.5):getSignature())
        assert.is_not.equal(signature, T.fixed(-1, 1, 0.5, { clamp = true }):getSignature())
        assert.is_false(fixed:isClamped())
        local minimum, maximum, step = fixed:getRange()
        assert.equals(-1, minimum)
        assert.equals(1, maximum)
        assert.equals(0.5, step)
        assert.equals(T.fixed(0, 0, 1):getSignature(), T.fixed(-1 / math.huge, 0, 1):getSignature())
        --- Ordinary assignment must not change immutable grid metadata.
        --- @return nil
        assert.has_error(function() fixed._step = 1 end, "fixed_type_is_immutable")
        assert.equals(17, T.fixed(0, 4096, 0.05):getBitBounds())
        assert.equals(17, T.fixed(0, 1024, 0.01):getBitBounds())
    end)

    --- Unsupported precision/endpoints fail at declaration, never through an arbitrary epsilon correction.
    --- @return nil
    it("rejects malformed, non-grid, overflowing and indistinguishable declarations", function()
        for _, invalid in ipairs({ math.huge, -math.huge, 0 / 0, false, "0", {} }) do
            --- Attempts a nonfinite or nonnumeric lower endpoint.
            --- @return nil
            assert.has_error(function() T.fixed(invalid, 1, 0.5) end, "invalid_fixed_range")
        end
        for _, step in ipairs({ 0, -1, math.huge, 0 / 0, false, "1", {} }) do
            --- Attempts a nonpositive/nonfinite/nonnumber increment.
            --- @return nil
            assert.has_error(function() T.fixed(0, 1, step) end, "invalid_fixed_step")
        end
        --- An inverted range cannot define a grid.
        --- @return nil
        assert.has_error(function() T.fixed(1, 0, 1) end, "invalid_fixed_range")
        --- Finite endpoints do not imply a finite normalization span.
        --- @return nil
        assert.has_error(function() T.fixed(-1e308, 1e308, 1e308) end, "invalid_fixed_range")
        --- A forty-ninth code bit is outside the qualified packed numeric domain.
        --- @return nil
        assert.has_error(function() T.fixed(0, 281474976710656, 1) end, "fixed_step_limit")
        --- Partial endpoint intervals must not silently shorten or grow the range.
        --- @return nil
        assert.has_error(function() T.fixed(0, 1, 0.3) end, "fixed_endpoint_not_on_grid")
        --- Decimal spelling does not imply exact binary64 endpoint reconstruction.
        --- @return nil
        assert.has_error(function() T.fixed(0, 0.3, 0.1) end, "fixed_endpoint_not_on_grid")
        --- Adjacent declared steps must not collapse at a large origin.
        --- @return nil
        assert.has_error(function() T.fixed(1e16, 1e16 + 8, 1) end, "fixed_precision_limit")
        for _, options in ipairs({ false, setmetatable({}, {}), { clamp = 1 }, { unknown = true } }) do
            --- Rejects malformed or unsupported declaration policy.
            --- @return nil
            assert.has_error(function() T.fixed(0, 1, 0.5, options) end)
        end
        assert.is_not_nil(T.fixed(0, 3 * 0.1, 0.1))
    end)
end)

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared wire/numeric cases on one actual selected byte backend.
    --- @return nil
    describe("FixedType " .. backend, function()
        local budget, reader, writer, compiler, codecs

        --- Compiles and tracks one immutable mixed quantized plan.
        --- @param fields table Ordered qualified field tuples.
        --- @return SyncCompiledCodec codec Independent admitted plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Admits bounded byte and plan owners without native integer representation.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend })
            compiler = Compiler:new({ budget = budget })
            codecs = {}
        end)

        --- Retires every transferred plan and all storage accounting.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            assert.is_true(compiler:dispose().ok)
            reader:dispose()
            writer:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end)

        --- Adding one half before floor would incorrectly round the immediately lower binary64 neighbor up.
        --- @return nil
        it("rounds normalized half ties upward without rounding the below-half neighbor", function()
            local fixed = T.fixed(0, 2, 1)
            for _, case in ipairs({
                { 0, 0 }, { 0.49999999999999994, 0 }, { 0.5, 1 },
                { 0.5000000000000001, 1 }, { 1.49, 1 }, { 1.5, 2 }, { 2, 2 },
            }) do
                assert.is_true(writer:reset())
                assert.is_true(fixed:write(writer, case[1]))
                assert.equals(string.char(case[2]), writer:finish())
                assert.is_true(reader:reset(string.char(case[2])))
                assert.equals(case[2], fixed:read(reader))
                assert.is_true(reader:finish().ok)
            end
            local signed = T.fixed(-1, 1, 0.5)
            for _, case in ipairs({ { -0.75, -0.5, 1 }, { -0.25, 0, 2 }, { 0.25, 0.5, 3 }, { 0.75, 1, 4 } }) do
                assert.is_true(writer:reset())
                assert.is_true(signed:write(writer, case[1]))
                assert.equals(string.char(case[3]), writer:finish())
                assert.is_true(reader:reset(string.char(case[3])))
                local value = signed:read(reader)
                assert.equals(case[2], value)
                if value == 0 then assert.equals(math.huge, 1 / value) end
                assert.is_true(reader:finish().ok)
            end
        end)

        --- Zero-width and full 48-bit grids retain distinct exact domains.
        --- @return nil
        it("supports singleton zero-bit values and every full-width code endpoint", function()
            local constant = T.fixed(5, 5, 0.1)
            assert.equals(0, constant:getBitBounds())
            assert.is_true(constant:write(writer, 5))
            assert.equals("", writer:finish())
            assert.is_true(reader:reset(""))
            assert.equals(5, constant:read(reader))
            assert.is_true(reader:finish().ok)
            local fixed = T.fixed(0, 281474976710655, 1)
            assert.equals(48, fixed:getBitBounds())
            for _, case in ipairs({
                { 0, "\0\0\0\0\0\0" }, { 1, "\1\0\0\0\0\0" },
                { 4294967295, "\255\255\255\255\0\0" }, { 4294967296, "\0\0\0\0\1\0" },
                { 281474976710654, "\254\255\255\255\255\255" },
                { 281474976710655, "\255\255\255\255\255\255" },
            }) do
                assert.is_true(writer:reset())
                assert.is_true(fixed:write(writer, case[1]))
                assert.equals(case[2], writer:finish())
                assert.is_true(reader:reset(case[2]))
                assert.equals(case[1], fixed:read(reader))
                assert.is_true(reader:finish().ok)
            end
        end)

        --- Exhaustive decimal grids catch reconstruction collisions and normalization/re-encoding drift.
        --- @return nil
        it("roundtrips every code in decimal and shifted grids without precision tolerances", function()
            for _, grid in ipairs({
                { 0, 4096, 0.05, 81920 }, { -819.2, 819.2, 0.05, 32768 },
                { 0, 3 * 0.1, 0.1, 3 },
            }) do
                local codec = compile({ { "value", T.fixed(grid[1], grid[2], grid[3]) } })
                local previous
                for code = 0, grid[4] do
                    local expected = grid[1] + code * grid[3]
                    if previous ~= nil and expected <= previous then error("fixed_grid_collision") end
                    if not writer:reset() or not codec:write(writer, expected) then error("fixed_grid_write") end
                    local bytes = writer:finish()
                    if not bytes or not reader:reset(bytes) then error("fixed_grid_snapshot") end
                    if codec:readExact(reader) ~= expected or not reader:ok() then error("fixed_grid_drift") end
                    previous = expected
                end
            end
        end)

        --- Clamping applies only to admitted finite inputs and before potentially overflowing normalization.
        --- @return nil
        it("requires explicit clamping and never accepts infinity even when clamping", function()
            local strict, clamped = T.fixed(-1, 1, 0.5), T.fixed(-1, 1, 0.5, { clamp = true })
            assert.is_false(strict:validate(-1.1))
            local valid, reason = strict:validate(1.1)
            assert.is_false(valid)
            assert.equals("fixed_out_of_range", reason)
            assert.is_true(clamped:isClamped())
            for _, case in ipairs({ { -1e308, -1, "\0" }, { 1e308, 1, "\4" } }) do
                assert.is_true(writer:reset())
                assert.is_true(clamped:write(writer, case[1]))
                assert.equals(case[3], writer:finish())
                assert.is_true(reader:reset(case[3]))
                assert.equals(case[2], clamped:read(reader))
                assert.is_true(reader:finish().ok)
            end
            for _, value in ipairs({ math.huge, -math.huge, 0 / 0 }) do
                valid, reason = clamped:validate(value)
                assert.is_false(valid)
                assert.equals("invalid_fixed_value", reason)
            end
        end)

        --- Invalid values cannot leak an earlier prefix through compiled complete-value preflight.
        --- @return nil
        it("rejects invalid write domains before any compiled output", function()
            local codec = compile({ { "prefix", T.uint8 }, { "coordinate", T.fixed(-1, 1, 0.5) } })
            for _, value in ipairs({ -2, 2, math.huge, 0 / 0, "0", false, {}, setmetatable({}, {
                __tostring = error, __lt = error, __le = error,
            }) }) do
                assert.is_true(writer:reset())
                assert.is_false(codec:write(writer, 9, value))
                assert.equals(0, writer:getLength())
            end
            assert.is_true(writer:reset())
            assert.is_false(codec:write(writer, 9, nil))
            assert.equals(0, writer:getLength())
        end)

        --- A spare code after a preceding bit must not change the reader's tentative scalar state.
        --- @return nil
        it("rejects spare codes in reads and skips before committing cursor or cache", function()
            local fixed = T.fixed(0, 1, 0.5)
            for _, skip in ipairs({ false, true }) do
                assert.is_true(reader:reset("\7"))
                assert.is_true(reader:readBool())
                local position, offset = reader:getPosition(), reader:getBitOffset()
                if skip then assert.is_nil(fixed:skip(reader)) else assert.is_nil(fixed:read(reader)) end
                assert.equals("invalid_value", reader:getError())
                assert.equals(position, reader:getPosition())
                assert.equals(offset, reader:getBitOffset())
            end
        end)

        --- Truncation and complete packed-capacity checks precede any field progress.
        --- @return nil
        it("preserves pending bits and bytes on complete input or output exhaustion", function()
            local fixed = T.fixed(0, 511, 1)
            for _, skip in ipairs({ false, true }) do
                assert.is_true(reader:reset("\255\255", 1, 1))
                assert.is_true(reader:readBool())
                local position, offset = reader:getPosition(), reader:getBitOffset()
                if skip then assert.is_nil(fixed:skip(reader)) else assert.is_nil(fixed:read(reader)) end
                assert.equals("truncated_input", reader:getError())
                assert.equals(position, reader:getPosition())
                assert.equals(offset, reader:getBitOffset())
            end
            assert.is_true(writer:writeBytes(string.rep("\85", 127)))
            assert.is_true(writer:writeBool(true))
            local before = writer._backend:finish(128)
            assert.is_false(fixed:write(writer, 511))
            assert.equals("writer_capacity", writer:getError())
            assert.equals(1, writer:getBitOffset())
            assert.equals(before, writer._backend:finish(128))
        end)

        --- Nullable packed zero is not absence, including a zero-bit child.
        --- @return nil
        it("composes nullable grids without confusing nil zero or noncanonical padding", function()
            local codec = compile({ { "value", T.optional(T.fixed(0, 0, 1)) } })
            for _, case in ipairs({ { bytes = "\0" }, { value = 0, bytes = "\1" } }) do
                assert.is_true(writer:reset())
                assert.is_true(codec:write(writer, case.value))
                assert.equals(case.bytes, writer:finish())
                assert.is_true(reader:reset(case.bytes))
                assert.equals(1, select("#", codec:readExact(reader)))
                assert.is_true(reader:reset(case.bytes))
                assert.equals(case.value, codec:readExact(reader))
                assert.is_true(reader:ok())
            end
            assert.is_true(reader:reset("\3"))
            assert.equals(0, select("#", codec:readExact(reader)))
            assert.equals("nonzero_padding", reader:getError())
        end)

        --- Quantized packed fields must compose with booleans, nullable values and byte barriers.
        --- @return nil
        it("packs independent mixed-field goldens and suppresses tuples after nullable corruption", function()
            local fixed = T.fixed(-1, 1, 0.5)
            local codec = compile({
                { "before", T.bool }, { "coordinate", fixed },
                { "maybe", T.optional(fixed) }, { "number", T.uint16 },
            })
            assert.is_true(codec:write(writer, true, 0.25, 0, 513))
            assert.equals("\87\1\2", writer:finish())
            assert.is_true(reader:reset("\87\1\2"))
            local before, coordinate, maybe, number = codec:readExact(reader)
            assert.is_true(before)
            assert.equals(0.5, coordinate)
            assert.equals(0, maybe)
            assert.equals(513, number)
            assert.is_true(reader:ok())
            assert.is_true(reader:reset("\247\1\2"))
            assert.equals(0, select("#", codec:readExact(reader)))
            assert.equals("invalid_value", reader:getError())
        end)

        --- Real compiled quantization is measured rather than a standalone arithmetic proxy.
        --- @return nil
        it("keeps 10000 warmed compiled quantized write read skip cycles below 4 KiB", function()
            local fixed = T.fixed(-1, 1, 0.5)
            local codec = compile({
                { "before", T.bool }, { "coordinate", fixed },
                { "maybe", T.optional(fixed) }, { "number", T.uint16 },
            })
            local bytes = "\87\1\2"
            --- Reuses actual owners and bound plans, preserving zero values in complete tuples.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not codec:write(writer, true, 0.25, 0, 513)
                        or writer:getLength() ~= 3 or not reader:reset(bytes) then error("fixed_write_failed") end
                    local before, coordinate, maybe, number = codec:readExact(reader)
                    if before ~= true or coordinate ~= 0.5 or maybe ~= 0 or number ~= 513 or not reader:ok()
                        or not reader:reset(bytes) or not codec:skipExact(reader) then error("fixed_read_failed") end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4, ("compiled quantization grew %.3f KiB; limit 4 KiB"):format(growth))
            print(("%s fixed compiled path: 10000 quantize/write/read/skip cycles; %.3f KiB Lua heap; limit 4 KiB")
                :format(backend, growth))
        end)
    end)
end
