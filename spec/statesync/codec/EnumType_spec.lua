--- Qualifies immutable enums, semantically bounded bit reads and canonical packed profile vectors.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared enum/packed dispatch against one actual storage implementation.
    --- @return nil
    describe("Enum and packed unsigned " .. backend, function()
        local budget, compiler, reader, writer, codecs

        --- Compiles and tracks one immutable mixed-domain format.
        --- @param fields table Ordered field declarations.
        --- @return SyncCompiledCodec codec Tracked bounded plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Provides independent finite owners without any implicit representation fallback.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            compiler = Compiler:new({ budget = budget })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend })
            codecs = {}
        end)

        --- Verifies every plan, byte owner and diagnostic owner releases its admissions.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            reader:dispose()
            writer:dispose()
            assert.is_true(compiler:dispose().ok)
            assert.is_true(budget:dispose().ok)
        end)

        --- Semantic names/order must be in the descriptor and never follow caller mutations.
        --- @return nil
        it("copies UTF-8 enums and emits independent canonical descriptor goldens", function()
            local names = { "a", "\226\130\172" }
            local enum = T.enum(names)
            names[1], names[2] = "changed", nil
            local signature = "\1\14\2\0\1a\3\226\130\172"
            assert.equals(signature, enum:getSignature())
            assert.equals(signature, T.enum({ "a", "\226\130\172" }):getSignature())
            assert.is_not.equal(signature, T.enum({ "\226\130\172", "a" }):getSignature())
            assert.is_true(enum:write(writer, "a"))
            assert.equals("\0", writer:finish())
            assert.is_false(enum:validate("changed"))
            --- Attempts to mutate copied enum metadata through an owned lookup alias.
            --- @return nil
            assert.has_error(function() enum._values[1] = "changed" end, "enum_type_is_immutable")
        end)

        --- Enums and raw bit fields share bytes while respecting one final padding barrier.
        --- @return nil
        it("packs booleans, enum codes and unsigned bits into exact mixed bytes", function()
            local codec = compile({
                { "before", T.bool }, { "value", T.enum({ "a", "b", "c" }) },
                { "after", T.bool }, { "number", T.uintBits(5) },
            })
            local minimum, maximum = codec:getSizeBounds()
            assert.equals(2, minimum)
            assert.equals(2, maximum)
            assert.is_true(codec:write(writer, true, "c", false, 17))
            assert.equals("\21\1", writer:finish())
            assert.is_true(reader:reset("\21\1"))
            local before, value, after, number = codec:readExact(reader)
            assert.is_true(before)
            assert.equals("c", value)
            assert.is_false(after)
            assert.equals(17, number)
            assert.is_true(reader:reset("\21\1"))
            assert.is_true(codec:skipExact(reader))
        end)

        --- A spare code cannot advance bit state even when earlier fields have consumed a bit.
        --- @return nil
        it("rejects spare enum codes before committing cursor, cache or bit progress", function()
            local enum = T.enum({ "a", "b", "c" })
            assert.is_true(reader:reset("\7"))
            assert.is_true(reader:readBool())
            assert.is_nil(enum:read(reader))
            assert.equals("invalid_value", reader:getError())
            assert.equals(1, reader:getPosition())
            assert.equals(1, reader:getBitOffset())
            assert.is_true(reader:reset("\7"))
            assert.is_true(reader:readBool())
            assert.is_nil(enum:skip(reader))
            assert.equals(1, reader:getBitOffset())
            assert.is_true(writer:writeBool(true))
            assert.is_false(enum:write(writer, "unknown"))
            assert.equals("invalid_value", writer:getError())
            assert.equals(1, writer._pendingBits)
            local codec = compile({ { "prefix", T.bool }, { "enum", enum } })
            assert.is_true(reader:reset("\7"))
            assert.equals(0, select("#", codec:readExact(reader)))
            assert.equals(1, reader:getBitOffset())
        end)

        --- Singletons consume no bits and the declared 4096-value ceiling is truly usable.
        --- @return nil
        it("supports zero-bit singleton values and full-size twelve-bit enums", function()
            local single = compile({ { "only", T.enum({ "constant" }) }, { "zero", T.uintBits(0) } })
            assert.is_true(single:write(writer, "constant", 0))
            assert.equals("", writer:finish())
            assert.is_true(reader:reset(""))
            local value, zero = single:readExact(reader)
            assert.equals("constant", value)
            assert.equals(0, zero)
            local names = {}
            for index = 1, 4096 do names[index] = "n" .. index end
            local enum = T.enum(names)
            assert.equals(12, enum:measure("n4096"))
            assert.is_true(writer:reset())
            assert.is_true(enum:write(writer, "n4096"))
            assert.equals("\255\15", writer:finish())
            assert.is_true(reader:reset("\255\15"))
            assert.equals("n4096", enum:read(reader))
            assert.is_true(reader:finish().ok)
        end)

        --- Every bit width has exact integer endpoints and canonical high padding.
        --- @return nil
        it("round trips all packed unsigned widths from zero through 48", function()
            for width = 0, 48 do
                local wireType, maximum = T.uintBits(width), 2 ^ width - 1
                local remainder = width % 8
                local expected = string.rep("\255", math.floor(width / 8))
                if remainder > 0 then expected = expected .. string.char(2 ^ remainder - 1) end
                assert.is_true(writer:reset())
                assert.is_true(wireType:write(writer, maximum))
                assert.equals(expected, writer:finish())
                assert.is_true(reader:reset(expected))
                assert.equals(maximum, wireType:read(reader))
                assert.is_true(reader:finish().ok)
                assert.is_false(wireType:validate(maximum + 1))
            end
            assert.equals("\1\13\12\0\0\0\0\0\0\0", T.uintBits(12):getSignature())
        end)

        --- These are the delivery-field vectors already specified in PacketLayer.md.
        --- @return nil
        it("matches the five-bit and twelve-bit stream profile goldens", function()
            for _, case in ipairs({ { 5, "\131\70\2" }, { 12, "\3\64\35\1" } }) do
                local codec = compile({ { "stream", T.uintBits(case[1]) }, { "sequence", T.uintBits(16) } })
                assert.is_true(writer:reset())
                assert.is_true(codec:write(writer, 3, 4660))
                assert.equals(case[2], writer:finish())
                assert.is_true(reader:reset(case[2]))
                local stream, sequence = codec:readExact(reader)
                assert.equals(3, stream)
                assert.equals(4660, sequence)
                assert.is_true(reader:reset(case[2]))
                assert.is_true(codec:skipExact(reader))
            end
        end)

        --- Capped reads reject invalid declarations and out-of-domain multibyte values atomically.
        --- @return nil
        it("validates bit ceilings before access and preserves cached partial bytes", function()
            assert.is_true(reader:reset("\255\255\255"))
            assert.is_true(reader:readBool())
            assert.is_nil(reader:readBits(16, 300))
            assert.equals("invalid_value", reader:getError())
            assert.equals(1, reader:getPosition())
            assert.equals(1, reader:getBitOffset())
            for _, maximum in ipairs({ -1, 4, 0.5, math.huge, 0 / 0, "1" }) do
                assert.is_true(reader:reset("\3"))
                assert.is_nil(reader:readBits(2, maximum))
                assert.equals("invalid_bit_limit", reader:getError())
                assert.equals(1, reader:getPosition())
                assert.equals(0, reader:getBitOffset())
            end
        end)

        --- Malformed metadata cannot become an unbounded or ambiguous frozen mapping.
        --- @return nil
        it("rejects malformed, duplicate, oversized and excessive enum metadata", function()
            local tooMany, tooLarge = {}, {}
            for index = 1, 4097 do tooMany[index] = "n" .. index end
            for index = 1, 1024 do tooLarge[index] = ("%04d"):format(index) .. string.rep("x", 60) end
            for _, names in ipairs({
                {}, { "a", "a" }, { "" }, { "\255" }, { string.rep("a", 65) },
                { [1] = "a", [3] = "c" }, { named = "a" }, tooMany, tooLarge,
            }) do
                --- Attempts a declaration without one bounded canonical name/code mapping.
                --- @return nil
                assert.has_error(function() T.enum(names) end)
            end
        end)

        --- Actual compiler dispatch includes semantic code checks and full-width integer bits.
        --- @return nil
        it("keeps 10000 mixed enum/packed compiled cycles below 4 KiB Lua heap", function()
            local codec = compile({
                { "prefix", T.uintBits(5) }, { "state", T.enum({ "idle", "busy", "done" }) },
                { "counter", T.uintBits(48) }, { "flag", T.bool },
            })
            local bytes = "\177" .. string.rep("\255", 5) .. "\127"
            --- Exercises complete write, exact positional decode and validating skip repeatedly.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not codec:write(writer, 17, "busy", 281474976710655, false)
                        or writer:getLength() ~= 7 or not reader:reset(bytes) then error("enum_write_failed") end
                    local prefix, state, counter, flag = codec:readExact(reader)
                    if prefix ~= 17 or state ~= "busy" or counter ~= 281474976710655 or flag ~= false then
                        error("enum_read_failed")
                    end
                    if not reader:reset(bytes) or not codec:skipExact(reader) then error("enum_skip_failed") end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4, ("enum/packed dispatch grew %.3f KiB; limit 4 KiB"):format(growth))
        end)
    end)
end
