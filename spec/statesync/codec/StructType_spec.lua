--- Qualifies semantic named maps, bounded recursive composition and actual compiled struct dispatch.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local CompiledCodec = require("statesync.codec.CompiledCodec")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Registers cold semantic-name and recursive admission cases.
--- @return nil
describe("StructType declarations", function()
    --- Unlike positional labels, property names select values and must participate in compatibility.
    --- @return nil
    it("copies ordered semantic names into independent descriptor goldens", function()
        local fields = { { "x", T.bool } }
        local record = T.struct(fields)
        local expected = "\1\21\1\1x\10\0" .. "\1\1\0\0\0\0\0\0\0\0"
        assert.equals(expected, record:getSignature())
        fields[1][1] = "changed"
        fields[1][2] = T.uint32
        assert.equals(expected, record:getSignature())
        assert.is_not.equal(expected, T.struct({ { "y", T.bool } }):getSignature())
        assert.equals(Format:new({ { "first", record } }):getSignature(),
            Format:new({ { "second", record } }):getSignature())
        assert.is_not.equal(T.struct({ { "a", T.bool }, { "b", T.bool } }):getSignature(),
            T.struct({ { "b", T.bool }, { "a", T.bool } }):getSignature())
        --- Ordinary assignment cannot replace captured semantic metadata.
        --- @return nil
        assert.has_error(function() record._signature = "" end, "struct_type_is_immutable")
    end)

    --- Container overhead counts even if every child is zero width or absent.
    --- @return nil
    it("bounds map fields depth and whole-format expansion including its own container", function()
        local depth = T.bool
        for _ = 1, 16 do depth = T.struct({ { "value", depth } }) end
        assert.equals(16, depth:getNestingDepth())
        --- A seventeenth structural layer is never implicit.
        --- @return nil
        assert.has_error(function() T.struct({ { "value", depth } }) end, "codec_type_depth_limit")
        local full = T.struct({ { "value", T.array(T.uintBits(0), 65534) } })
        assert.equals(65536, full:getMaximumDecodedItems())
        --- Array containers cannot hide one excess expanded item.
        --- @return nil
        assert.has_error(function() T.array(full, 1) end, "codec_decoded_item_limit")
        --- Struct containers have a cost beyond the inner positional fields.
        --- @return nil
        assert.has_error(function() T.struct({ { "value", T.array(T.uintBits(0), 65535) } }) end,
            "codec_decoded_item_limit")
        --- Managed declaration order uses the existing exact field-shape validator.
        --- @return nil
        assert.has_error(function() T.struct({ { "same", T.bool }, { "same", T.uint8 } }) end,
            "duplicate_format_field")
        --- No unspecified map iteration chooses wire order.
        --- @return nil
        assert.has_error(function() T.struct({ field = T.bool }) end, "invalid_format_field_index")
    end)

    --- Semantic names consume descriptor space beyond the reused positional qualification format.
    --- @return nil
    it("checks complete named metadata at the exact 65535-byte ceiling", function()
        local names = {}
        for index = 1, 1008 do names[index] = ("%04d"):format(index) .. string.rep("x", 60) end
        local child = T.enum(names)
        assert.equals(65535, #T.struct({ { "entry", child } }):getSignature())
        local nested = T.struct({ { "x", child } })
        --- Another named header must not truncate an oversized nested descriptor.
        --- @return nil
        assert.has_error(function() T.struct({ { "x", nested } }) end, "struct_signature_limit")
    end)
end)

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared named wire behavior on one real storage implementation.
    --- @return nil
    describe("StructType " .. backend, function()
        local budget, reader, writer, compiler, codecs

        --- Compiles and tracks an independent admitted mixed plan.
        --- @param fields table Exact ordered field tuples.
        --- @return SyncCompiledCodec codec Transferred admitted plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Creates bounded default numeric-mode owners.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, backend = backend, capacity = 128 })
            compiler = Compiler:new({ budget = budget })
            codecs = {}
        end)

        --- Retires all transferred plans and owned storage.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            assert.is_true(compiler:dispose().ok)
            reader:dispose()
            writer:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end)

        --- A flag-free immutable plan does not recursively reclassify fields on every write.
        --- @return nil
        it("avoids repeated flag scans for a compiled flag-free nested format", function()
            local record = T.struct({ { "value", T.optional(T.array(T.bool, 2)) } })
            local codec = compile({ { "record", record } })
            local original = CompiledCodec._containsFlags
            --- Fails if the cold classification is repeated during output.
            --- @param _self SyncCompiledCodec Stateless receiver, ignored.
            --- @param _wireType SyncWireType Declaration, ignored.
            --- @return boolean contains Never returns.
            CompiledCodec._containsFlags = function(_self, _wireType) error("unexpected_flag_scan") end
            local called, accepted = pcall(codec.write, codec, writer, { value = { true, false } })
            CompiledCodec._containsFlags = original
            assert.is_true(called)
            assert.is_true(accepted)
            local bytes = writer:finish()
            assert.is_true(reader:reset(bytes))
            local decoded = codec:readExact(reader)
            assert.same({ value = { n = 2, true, false } }, decoded)
        end)

        --- Named false and absent values stay distinct under packed/quantized/aligned fields.
        --- @return nil
        it("matches complete mixed named and outer positional goldens", function()
            local record = T.struct({
                { "flag", T.bool }, { "x", T.fixed(-1, 1, 0.5) },
                { "maybe", T.optional(T.bool) }, { "count", T.uint16 },
            })
            local codec = compile({ { "before", T.bool }, { "record", record }, { "after", T.bool } })
            assert.is_true(codec:write(writer, true, { flag = false, x = 0.25, maybe = false, count = 513 }, true))
            assert.equals("\1\22\1\2\1", writer:finish())
            assert.is_true(reader:reset("\1\22\1\2\1"))
            local before, value, after = codec:readExact(reader)
            assert.is_true(reader:ok())
            assert.is_true(before)
            assert.same({ flag = false, x = 0.5, maybe = false, count = 513 }, value)
            assert.is_true(after)
            assert.is_true(reader:reset("\1\22\1\2\1") and codec:skipExact(reader))
        end)

        --- Empty maps still declare a leading barrier but never add artificial value bytes.
        --- @return nil
        it("handles zero-byte empty structs and preserves their alignment contract", function()
            local empty = T.struct({})
            assert.is_true(empty:write(writer, {}))
            assert.equals("", writer:finish())
            assert.is_true(reader:reset(""))
            assert.same({}, empty:read(reader))
            assert.is_true(reader:finish().ok)
            assert.is_true(writer:reset() and writer:writeBool(true) and empty:write(writer, {}))
            assert.equals(0, writer:getBitOffset())
            assert.is_true(writer:writeBool(true))
            assert.equals("\1\1", writer:finish())
            assert.is_true(reader:reset("\1\1") and reader:readBool())
            assert.same({}, empty:read(reader))
            assert.is_true(reader:readBool())
            assert.is_true(reader:finish().ok)
            assert.is_true(reader:reset("\3") and reader:readBool())
            assert.is_nil(empty:read(reader))
            assert.equals("nonzero_padding", reader:getError())
        end)

        --- Array count metadata and a game's n property occupy different structural scopes.
        --- @return nil
        it("composes struct arrays without terminal padding and permits a declared n property", function()
            local record = T.struct({ { "flag", T.bool } })
            local codec = compile({ { "values", T.array(record, 2) }, { "tail", T.bool } })
            assert.is_true(codec:write(writer, { { flag = false }, { flag = true } }, true))
            assert.equals("\2\0\3", writer:finish())
            assert.is_true(reader:reset("\2\0\3"))
            local values, tail = codec:readExact(reader)
            assert.is_true(reader:ok())
            assert.same({ n = 2, { flag = false }, { flag = true } }, values)
            assert.is_true(tail)
            local namedCount = T.struct({ { "n", T.uint8 } })
            assert.is_true(writer:reset() and namedCount:write(writer, { n = 5 }))
            assert.equals("\5", writer:finish())
        end)

        --- Nullable maps include their child's leading barrier from each presence offset.
        --- @return nil
        it("distinguishes nil empty and false-valued maps at all eight starting offsets", function()
            local optional = T.optional(T.struct({ { "flag", T.optional(T.bool) } }))
            for offset = 0, 7 do
                for _, case in ipairs({ {}, { value = {} }, { value = { flag = false } } }) do
                    assert.is_true(writer:reset() and writer:writeBits(0, offset))
                    local bits = assert(optional:measure(case.value, offset))
                    assert.is_true(optional:write(writer, case.value))
                    local bytes = writer:finish()
                    assert.equals(math.ceil((offset + bits) / 8), #bytes)
                    assert.is_true(reader:reset(bytes))
                    assert.equals(0, reader:readBits(offset))
                    assert.same(case.value, optional:read(reader))
                    assert.is_true(reader:finish().ok)
                end
            end
        end)

        --- Complete map failure must not publish earlier key values or cursor progress.
        --- @return nil
        it("rolls back every child truncation and suppresses late-invalid entire tuples", function()
            local record = T.struct({ { "id", T.uint8 }, { "name", T.string8 }, { "flag", T.bool } })
            local bytes = "\9\1a\1"
            for length = 0, #bytes - 1 do
                for _, skip in ipairs({ false, true }) do
                    assert.is_true(reader:reset("\1" .. bytes .. "\0", 1, 1 + length))
                    assert.is_true(reader:readBool())
                    local position, offset = reader:getPosition(), reader:getBitOffset()
                    if skip then assert.is_nil(record:skip(reader)) else assert.is_nil(record:read(reader)) end
                    assert.is_false(reader:ok())
                    assert.equals(position, reader:getPosition())
                    assert.equals(offset, reader:getBitOffset())
                end
            end
            local codec = compile({ { "before", T.uint8 }, { "value", record } })
            assert.is_true(reader:reset("\7\9\1\255\1"))
            assert.equals(0, select("#", codec:readExact(reader)))
            assert.is_false(reader:ok())
        end)

        --- Raw field access must never invoke user conversions/getters.
        --- @return nil
        it("rejects malformed or late-invalid maps before any output or pending-bit flush", function()
            local record = T.struct({ { "flag", T.bool }, { "number", T.uint16 } })
            local codec = compile({ { "before", T.uint8 }, { "value", record } })
            for _, value in ipairs({
                false, "map", {}, { flag = true }, { flag = false, number = 65536 },
                { flag = true, number = 2, extra = false }, { [1] = true },
                setmetatable({}, { __index = error, __pairs = error, __tostring = error }),
            }) do
                assert.is_true(writer:reset() and writer:writeBool(true))
                local before = writer._backend:finish(128)
                assert.is_false(record:write(writer, value))
                assert.equals(1, writer:getBitOffset())
                assert.equals(before, writer._backend:finish(128))
                assert.is_true(writer:reset())
                assert.is_false(codec:write(writer, 9, value))
                assert.equals(0, writer:getLength())
            end
            assert.is_true(writer:reset() and writer:writeBytes(string.rep("\85", 127)) and writer:writeBool(true))
            local before = writer._backend:finish(128)
            assert.is_false(record:write(writer, { flag = false, number = 513 }))
            assert.equals("writer_capacity", writer:getError())
            assert.equals(1, writer:getBitOffset())
            assert.equals(before, writer._backend:finish(128))
        end)

        --- The maximum named shape exercises the real write/read loops, not only a declaration count.
        --- @return nil
        it("roundtrips all 64 named boolean fields with independent packed bytes", function()
            local fields, value = {}, {}
            for index = 1, 64 do
                local name = "field" .. index
                fields[index], value[name] = { name, T.bool }, index % 2 == 1
            end
            local record = T.struct(fields)
            assert.is_true(record:write(writer, value))
            assert.equals(string.rep("\85", 8), writer:finish())
            assert.is_true(reader:reset(string.rep("\85", 8)))
            assert.same(value, record:read(reader))
            assert.is_true(reader:finish().ok)
        end)

        --- Nullable native fields retain representation requirements before contents or parent counts.
        --- @return nil
        it("fences recursive modes and decodes actual native map snapshots with cdata owners", function()
            local native = T.struct({ { "value", T.optional(T.nativeUint64()) } })
            assert.is_false(native:write(writer, {}))
            assert.equals(0, writer:getLength())
            assert.is_true(reader:reset("\0"))
            assert.is_nil(native:read(reader))
            assert.equals("invalid_value", reader:getError())
            --- Empty parents cannot waive nested numeric/native incompatibility.
            --- @return nil
            assert.has_error(function()
                Format:new({ { "numeric", T.uint64 }, { "native", T.array(native, 0) } })
            end, "mixed_integer64_requirements")
            reader:dispose()
            writer:dispose()
            reader = Reader:new({ budget = budget, maximumBytes = 128, integer64 = "cdata" })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend, integer64 = "cdata" })
            local ffi = require("ffi")
            local value = ffi.new("uint64_t", 4294967295) * ffi.new("uint64_t", 4294967296)
                + ffi.new("uint64_t", 4294967295)
            local bytes = "\1" .. string.rep("\255", 8)
            assert.is_true(native:write(writer, { value = value }))
            assert.equals(bytes, writer:finish())
            assert.is_true(reader:reset(bytes))
            local decoded = native:read(reader)
            assert.is_true(reader:finish().ok)
            assert.is_true(ffi.istype("uint64_t", decoded.value) and decoded.value == value)
            assert.is_true(reader:reset(bytes) and native:skip(reader))
            assert.is_true(reader:finish().ok)
            assert.is_true(decoded.value == value)
        end)

        --- Ordinary measured dispatch excludes deliberately allocated decoded maps.
        --- @return nil
        it("keeps 10000 real compiled recursive struct write skip cycles below 4 KiB", function()
            local child = T.struct({ { "flag", T.bool }, { "x", T.fixed(-1, 1, 0.5) } })
            local record = T.struct({ { "list", T.array(T.bool, 3) }, { "inner", T.optional(child) } })
            local codec = compile({ { "value", record }, { "tail", T.bool }, { "number", T.uint16 } })
            local value = { list = { true, false, true }, inner = { flag = true, x = 0.25 } }
            local bytes = "\3\13\23\1\2"
            assert.is_true(codec:write(writer, value, true, 513))
            assert.equals(bytes, writer:finish())
            assert.is_true(reader:reset(bytes))
            local decoded, tail, number = codec:readExact(reader)
            assert.is_true(reader:ok() and tail and number == 513)
            assert.same({ list = { n = 3, true, false, true }, inner = { flag = true, x = 0.5 } }, decoded)
            --- Reuses real mixed owners and validates every nested count/presence/barrier.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not codec:write(writer, value, true, 513)
                        or writer:getLength() ~= 5 or not reader:reset(bytes)
                        or not codec:skipExact(reader) then error("struct_compiled_cycle_failed") end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4, ("compiled structs grew %.3f KiB; limit 4 KiB"):format(growth))
            print(("%s struct compiled path: 10000 recursive write/skip cycles; %.3f KiB Lua heap; limit 4 KiB")
                :format(backend, growth))
        end)
    end)
end
