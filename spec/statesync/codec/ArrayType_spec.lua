--- Qualifies bounded recursive array wire contracts, logical expansion and real compiled write/skip.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local PrimitiveType = require("statesync.codec.PrimitiveType")
local OptionalType = require("statesync.codec.OptionalType")
local WireType = require("statesync.codec.WireType")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Registers cold bounded declaration/shape contracts independent of byte storage.
--- @return nil
describe("ArrayType declarations", function()
    --- Recursive signatures include semantic maxima and child metadata, not runtime table layout.
    --- @return nil
    it("captures independent descriptors and rejects nonbuiltin substitutes and mutation", function()
        local array = T.array(T.bool, 3)
        local expected = "\1\20\3\0\0\0\10\0" .. "\1\1\0\0\0\0\0\0\0\0"
        assert.equals(expected, array:getSignature())
        assert.is_not.equal(expected, T.array(T.bool, 4):getSignature())
        assert.equals(4, array:getMaximumDecodedItems())
        assert.equals(1, array:getNestingDepth())
        assert.is_true(WireType.isQualified(array))
        --- Ordinary assignment cannot change the declared maximum.
        --- @return nil
        assert.has_error(function() array._maximum = 100 end, "array_type_is_immutable")
        for _, invalid in ipairs({ -1, 0.5, 65536, math.huge, 0 / 0, "1", false }) do
            --- Attempts malformed or over-ceiling count declarations.
            --- @return nil
            assert.has_error(function() T.array(T.bool, invalid) end, "invalid_array_maximum")
        end
        --- Count bounds are never implicit.
        --- @return nil
        assert.has_error(function() T.array(T.bool) end, "invalid_array_maximum")
        local impostor = Class.define("SyncPrimitiveType", PrimitiveType)
        --- Matching class names/inherited primitive methods do not qualify an extension.
        --- @return nil
        assert.has_error(function() T.array(setmetatable({}, impostor), 1) end, "unqualified_array_type")
    end)

    --- Zero-byte children must not permit exponential allocation amplification through small packets.
    --- @return nil
    it("bounds recursion and expanded decoded items across types and whole formats", function()
        local depth = T.bool
        for _ = 1, 16 do depth = T.array(depth, 0) end
        assert.equals(16, depth:getNestingDepth())
        --- Even unused children remain part of the bounded type graph.
        --- @return nil
        assert.has_error(function() T.array(depth, 0) end, "codec_type_depth_limit")
        --- Nullable wrapping consumes a composite layer too.
        --- @return nil
        assert.has_error(function() T.optional(depth) end, "codec_type_depth_limit")
        local child = T.array(T.uintBits(0), 255)
        assert.equals(65281, T.array(child, 255):getMaximumDecodedItems())
        --- A small encoded zero-width graph still has bounded maximum decoded expansion.
        --- @return nil
        assert.has_error(function() T.array(child, 256) end, "codec_decoded_item_limit")
        local full = T.array(T.uintBits(0), 65535)
        assert.equals(65536, Format:new({ { "value", full } }):getMaximumDecodedItems())
        --- Multiple fields share the instance-wide expansion ceiling.
        --- @return nil
        assert.has_error(function() Format:new({ { "value", full }, { "extra", T.bool } }) end,
            "codec_decoded_item_limit")
    end)

    --- Composition cannot bypass the child/enclosing signature ceilings.
    --- @return nil
    it("checks complete recursively length-delimited metadata at the exact boundary", function()
        local names = {}
        for index = 1, 1008 do names[index] = ("%04d"):format(index) .. string.rep("x", 60) end
        local child = T.enum(names)
        local array = T.array(child, 0)
        assert.equals(65532, #array:getSignature())
        assert.equals(65536, #Format:new({ { "value", array } }):getSignature())
        --- The next array header would exceed the finite type descriptor.
        --- @return nil
        assert.has_error(function() T.array(array, 0) end, "array_signature_limit")
    end)

    --- A simple per-element oracle verifies cycle-skipped sizing across alignment patterns.
    --- @return nil
    it("matches exact array bounds for aligned, packed and nullable elements", function()
        local children = {
            T.bool, T.uintBits(0), T.uintBits(3), T.uint16,
            T.optional(T.bool), T.optional(T.uint16), T.array(T.bool, 2),
            T.struct({ { "value", T.bool }, { "count", T.uint16 } }),
        }
        for _, child in ipairs(children) do
            local maxCount = math.floor(65535 / child:getMaximumDecodedItems())
            for _, count in ipairs({ 0, 1, 2, 7, 8, 9, 127, 128, 257, maxCount }) do
                if count <= maxCount then
                    local prefix = count < 128 and 8 or (count < 16384 and 16 or 24)
                    local expected = prefix
                    for _ = 1, count do
                        if child:isByteAligned() then expected = math.ceil(expected / 8) * 8 end
                        local _, amount = child:getBitBounds(expected % 8)
                        expected = expected + amount
                    end
                    local _, actual = T.array(child, count):getBitBounds()
                    assert.equals(expected, actual)
                end
            end
        end
    end)

    --- Maximum-count construction calls the child's sizing method only for bounded offset states.
    --- @return nil
    it("bounds constructor sizing work independently of the array maximum", function()
        local child = T.optional(T.uint16)
        local original, calls = OptionalType.getBitBounds, 0
        OptionalType.getBitBounds = function(self, offset)
            calls = calls + 1
            return original(self, offset)
        end
        local ok, array = pcall(T.array, child, 65535)
        OptionalType.getBitBounds = original
        assert.is_true(ok)
        assert.equals(65536, array:getMaximumDecodedItems())
        assert.is_true(calls <= 9, "array bound calculation exceeded the eight offset states")
    end)
end)

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared wire contracts on one real bounded output backend.
    --- @return nil
    describe("ArrayType " .. backend, function()
        local budget, reader, writer, compiler, codecs

        --- Compiles and tracks one independently admitted mixed plan.
        --- @param fields table Ordered qualified field tuples.
        --- @return SyncCompiledCodec codec Transferred admitted plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Creates bounded owners without a native integer workspace.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, backend = backend, capacity = 128 })
            compiler = Compiler:new({ budget = budget })
            codecs = {}
        end)

        --- Retires all transferred plans and releases every owner reservation.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            assert.is_true(compiler:dispose().ok)
            reader:dispose()
            writer:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end)

        --- Counts align first; element bits remain available for following packed fields.
        --- @return nil
        it("matches mixed packed/count/aligned independent wire goldens", function()
            local array = T.array(T.bool, 3)
            local codec = compile({
                { "prefix", T.bool }, { "values", array }, { "tail", T.bool }, { "number", T.uint16 },
            })
            assert.is_true(codec:write(writer, true, { true, false, true }, true, 513))
            assert.equals("\1\3\13\1\2", writer:finish())
            assert.is_true(reader:reset("\1\3\13\1\2"))
            local prefix, values, tail, number = codec:readExact(reader)
            assert.is_true(reader:ok())
            assert.is_true(prefix)
            assert.same({ true, false, true, n = 3 }, values)
            assert.is_true(tail)
            assert.equals(513, number)
            assert.is_true(reader:reset("\1\3\13\1\2") and codec:skipExact(reader))
        end)

        --- An explicit count preserves holes; uncounted tables must be dense.
        --- @return nil
        it("preserves nullable nil false true and the exact declared count", function()
            local array = T.array(T.optional(T.bool), 3)
            local value = { n = 3, [2] = false, [3] = true }
            assert.is_true(array:write(writer, value))
            assert.equals("\3\26", writer:finish())
            assert.is_true(reader:reset("\3\26"))
            assert.same(value, array:read(reader))
            assert.is_true(reader:finish().ok)
            assert.is_true(reader:reset("\3\26") and array:skip(reader))
            assert.is_true(reader:finish().ok)
            assert.is_false(array:validate({ [2] = true }))
            assert.is_false(T.array(T.bool, 3):validate({ n = 3, [2] = false }))
        end)

        --- Recursive count prefixes have their own barriers and remain self-delimiting.
        --- @return nil
        it("packs nested arrays and rejects noncanonical inter-array padding", function()
            local array = T.array(T.array(T.bool, 2), 2)
            local codec = compile({ { "values", array }, { "tail", T.bool } })
            assert.is_true(codec:write(writer, { { true, false }, { true } }, true))
            assert.equals("\2\2\1\1\3", writer:finish())
            assert.is_true(reader:reset("\2\2\1\1\3"))
            local values, tail = codec:readExact(reader)
            assert.is_true(reader:ok())
            assert.same({ n = 2, { true, false, n = 2 }, { true, n = 1 } }, values)
            assert.is_true(tail)
            assert.is_true(reader:reset("\2\2\5\1\3"))
            assert.equals(0, select("#", codec:readExact(reader)))
            assert.equals("nonzero_padding", reader:getError())
        end)

        --- Optional arrays must measure their count barrier from all eight presence offsets.
        --- @return nil
        it("composes nullable arrays at every bit offset including empty versus absent", function()
            local optional = T.optional(T.array(T.bool, 3))
            for offset = 0, 7 do
                for _, case in ipairs({ {}, { value = {} }, { value = { true, false, true } } }) do
                    assert.is_true(writer:reset())
                    assert.is_true(writer:writeBits(0, offset))
                    local bits = assert(optional:measure(case.value, offset))
                    assert.is_true(optional:write(writer, case.value))
                    local bytes = writer:finish()
                    assert.equals(math.ceil((offset + bits) / 8), #bytes)
                    assert.is_true(reader:reset(bytes))
                    assert.equals(0, reader:readBits(offset))
                    local value = optional:read(reader)
                    if case.value then
                        assert.equals(#case.value, value.n)
                        for index = 1, value.n do assert.equals(case.value[index], value[index]) end
                    else assert.is_nil(value) end
                    assert.is_true(reader:finish().ok)
                end
            end
        end)

        --- Complete failed reads/skips roll back even count progress and preceding alignment.
        --- @return nil
        it("rejects every truncated child slice and oversized count without cursor progress", function()
            local array = T.array(T.string8, 2)
            local bytes = "\2\1a\1b"
            for length = 0, #bytes - 1 do
                for _, skip in ipairs({ false, true }) do
                    assert.is_true(reader:reset("\1" .. bytes .. "\0", 1, 1 + length))
                    assert.is_true(reader:readBool())
                    local position, offset = reader:getPosition(), reader:getBitOffset()
                    if skip then assert.is_nil(array:skip(reader)) else assert.is_nil(array:read(reader)) end
                    assert.is_false(reader:ok())
                    assert.equals(position, reader:getPosition())
                    assert.equals(offset, reader:getBitOffset())
                end
            end
            for _, bytesWithCount in ipairs({ "\3", "\128\0" }) do
                assert.is_true(reader:reset(bytesWithCount))
                assert.is_nil(array:read(reader))
                assert.is_false(reader:ok())
                assert.equals(1, reader:getPosition())
                assert.equals(0, reader:getBitOffset())
            end
        end)

        --- Tables never get metamethod access, and failed complete writes cannot flush prior bits.
        --- @return nil
        it("validates shapes and every child before any scalar or compiled output", function()
            local array = T.array(T.bool, 3)
            local codec = compile({ { "before", T.uint8 }, { "values", array } })
            for _, value in ipairs({
                "array", false, { true, false, true, false }, { n = -1 }, { n = 0 / 0 },
                { n = 4 }, { n = false }, { n = 1, [2] = true }, { [0] = true },
                { [1.5] = true }, { extra = true }, { true, "false" }, { n = 1 },
                setmetatable({}, { __index = error, __pairs = error, __len = error }),
            }) do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBool(true))
                local before = writer._backend:finish(128)
                assert.is_false(array:write(writer, value))
                assert.equals(1, writer:getBitOffset())
                assert.equals(before, writer._backend:finish(128))
                assert.is_true(writer:reset())
                assert.is_false(codec:write(writer, 9, value))
                assert.equals(0, writer:getLength())
            end
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBytes(string.rep("\85", 126)))
            assert.is_true(writer:writeBool(true))
            local before = writer._backend:finish(128)
            assert.is_false(T.array(T.bool, 8):write(writer, { true, true, true, true, true, true, true, true }))
            assert.equals("writer_capacity", writer:getError())
            assert.equals(1, writer:getBitOffset())
            assert.equals(before, writer._backend:finish(128))
        end)

        --- Empty arrays retain construction-time native requirements rather than inferring modes from contents.
        --- @return nil
        it("keeps typed64 constraints through empty arrays and absent optional arrays", function()
            local array = T.array(T.nativeUint64(), 0)
            assert.is_false(array:write(writer, {}))
            assert.equals(0, writer:getLength())
            assert.is_true(reader:reset("\0"))
            assert.is_nil(array:read(reader))
            assert.equals("invalid_value", reader:getError())
            assert.equals(1, reader:getPosition())
            assert.is_true(writer:reset())
            assert.is_false(T.optional(array):write(writer, nil))
            assert.equals(0, writer:getLength())
            --- A frozen owner cannot satisfy incompatible recursive requirements.
            --- @return nil
            assert.has_error(function()
                Format:new({ { "numeric", T.array(T.uint64, 0) }, { "native", array } })
            end, "mixed_integer64_requirements")
        end)

        --- A real native array must return independent full-range scalars rather than numeric conversions.
        --- @return nil
        it("decodes and validates full-range native arrays with explicitly selected cdata owners", function()
            reader:dispose()
            writer:dispose()
            reader = Reader:new({ budget = budget, maximumBytes = 128, integer64 = "cdata" })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend, integer64 = "cdata" })
            local ffi = require("ffi")
            local maximum = ffi.new("uint64_t", 4294967295) * ffi.new("uint64_t", 4294967296)
                + ffi.new("uint64_t", 4294967295)
            local array = T.array(T.nativeUint64(), 2)
            local values = { ffi.new("uint64_t", 1), maximum }
            local bytes = "\2\1\0\0\0\0\0\0\0" .. string.rep("\255", 8)
            assert.is_true(array:write(writer, values))
            assert.equals(bytes, writer:finish())
            assert.is_true(reader:reset(bytes))
            local decoded = array:read(reader)
            assert.is_true(reader:finish().ok)
            assert.equals(2, decoded.n)
            assert.is_true(ffi.istype("uint64_t", decoded[1]))
            assert.is_true(ffi.istype("uint64_t", decoded[2]))
            assert.is_true(decoded[1] == values[1] and decoded[2] == maximum)
            assert.is_true(reader:reset(bytes) and array:skip(reader))
            assert.is_true(reader:finish().ok)
            assert.is_true(decoded[1] == values[1] and decoded[2] == maximum)
            assert.is_true(writer:reset())
            assert.is_false(array:write(writer, { ffi.new("int64_t", 1) }))
            assert.equals(0, writer:getLength())
            assert.is_true(writer:reset())
            assert.is_false(T.array(T.uint64, 0):write(writer, {}))
            assert.equals(0, writer:getLength())
        end)

        --- The full configured zero-width expansion is tested, not inferred from a maximum getter.
        --- @return nil
        it("roundtrips all 65535 zero-bit elements with the independent maximum count prefix", function()
            local array, values = T.array(T.uintBits(0), 65535), { n = 65535 }
            for index = 1, 65535 do values[index] = 0 end
            assert.is_true(array:write(writer, values))
            assert.equals("\255\255\3", writer:finish())
            assert.is_true(reader:reset("\255\255\3"))
            local decoded = array:read(reader)
            assert.equals(65535, decoded.n)
            for index = 1, decoded.n do
                if decoded[index] ~= 0 then error("missing_zero_width_array_value") end
            end
            assert.is_true(reader:finish().ok)
            assert.is_true(reader:reset("\255\255\3") and array:skip(reader))
            assert.is_true(reader:finish().ok)
        end)

        --- Read allocation is intentional; the ordinary write/validating-skip path creates no decoded table.
        --- @return nil
        it("keeps 10000 actual compiled recursive array write skip cycles below 4 KiB", function()
            local array = T.array(T.array(T.optional(T.bool), 3), 2)
            local codec = compile({ { "values", array }, { "tail", T.uint16 } })
            local values = { { n = 3, [2] = false, [3] = true }, { n = 2, [1] = true } }
            local bytes = "\2\3\26\2\3\1\2"
            assert.is_true(codec:write(writer, values, 513))
            assert.equals(bytes, writer:finish())
            --- Reuses actual owners/plans and validates recursive count, nullable and alignment state.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not codec:write(writer, values, 513)
                        or writer:getLength() ~= 7 or not reader:reset(bytes)
                        or not codec:skipExact(reader) then error("array_compiled_cycle_failed") end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4, ("compiled arrays grew %.3f KiB; limit 4 KiB"):format(growth))
            print(("%s array compiled path: 10000 recursive write/skip cycles; %.3f KiB Lua heap; limit 4 KiB")
                :format(backend, growth))
        end)
    end)
end
