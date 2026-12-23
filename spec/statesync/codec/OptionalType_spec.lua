--- Qualifies nullable tuples, bit-context size plans and complete compound-field rollback/admission.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared nullable composition cases on one actual selected byte backend.
    --- @return nil
    describe("OptionalType " .. backend, function()
        local budget, compiler, reader, writer, codecs, nativeReaders, nativeWriters

        --- Compiles and tracks one immutable mixed nullable plan.
        --- @param fields table Ordered qualified field declarations.
        --- @return SyncCompiledCodec codec Tracked independent plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Admits bounded owners and no implicit native representations.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            compiler = Compiler:new({ budget = budget })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend })
            codecs, nativeReaders, nativeWriters = {}, {}, {}
        end)

        --- Retires every fixture-owned admission, including explicitly selected native workspaces.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            for _, value in ipairs(nativeReaders) do value:dispose() end
            for _, value in ipairs(nativeWriters) do value:dispose() end
            reader:dispose()
            writer:dispose()
            assert.is_true(compiler:dispose().ok)
            assert.is_true(budget:dispose().ok)
        end)

        --- Explicit leading/middle/trailing nil must not collapse positional return lists.
        --- @return nil
        it("preserves nil and false positions through actual compiled multiple returns", function()
            local codec = compile({
                { "first", T.optional(T.bool) }, { "flag", T.bool },
                { "number", T.optional(T.uint8) }, { "last", T.optional(T.enum({ "a", "b" })) },
            })
            assert.is_true(codec:write(writer, nil, false, 7, nil))
            assert.equals("\4\7\0", writer:finish())
            assert.is_true(reader:reset("\4\7\0"))
            assert.equals(4, select("#", codec:readExact(reader)))
            assert.is_true(reader:reset("\4\7\0"))
            local first, flag, number, last = codec:readExact(reader)
            assert.is_nil(first)
            assert.is_false(flag)
            assert.equals(7, number)
            assert.is_nil(last)
            assert.is_true(reader:ok())
            local valid, index, reason = codec:validate(nil, false, 7)
            assert.is_false(valid)
            assert.equals(0, index)
            assert.equals("invalid_value_count", reason)
        end)

        --- Nil, false and true are three canonical states, not truthy/falsy aliases.
        --- @return nil
        it("distinguishes all optional boolean states and zero-width child presence", function()
            local codec = compile({ { "value", T.optional(T.bool) } })
            for _, case in ipairs({ { bytes = "\0" }, { value = false, bytes = "\1" }, { value = true, bytes = "\3" } }) do
                assert.is_true(writer:reset())
                assert.is_true(codec:write(writer, case.value))
                assert.equals(case.bytes, writer:finish())
                assert.is_true(reader:reset(case.bytes))
                assert.equals(1, select("#", codec:readExact(reader)))
                assert.is_true(reader:reset(case.bytes))
                assert.equals(case.value, codec:readExact(reader))
                assert.is_true(reader:ok())
            end
            local zero = T.optional(T.uintBits(0))
            assert.equals("\1\15\10\0" .. T.uintBits(0):getSignature(), zero:getSignature())
            assert.is_true(writer:reset())
            assert.is_true(zero:write(writer, 0))
            assert.equals("\1", writer:finish())
            assert.is_true(reader:reset("\1"))
            assert.equals(0, zero:read(reader))
            assert.is_true(reader:finish().ok)
        end)

        --- Empty present strings/raw fields are not absence, and aligned families retain their domains.
        --- @return nil
        it("preserves empty, binary and numeric child values with exact nullable goldens", function()
            for _, case in ipairs({
                { T.string8, "", "\1\0" }, { T.blob16, "\255\0", "\1\2\0\255\0" },
                { T.bytes(0), "", "\1" }, { T.varuint, 300, "\1\172\2" },
                { T.float32, 1.5, "\1\0\0\192\63" },
                { T.uint64, 9007199254740992, "\1\0\0\0\0\0\0\32\0" },
                { T.int64, -9007199254740992, "\1\0\0\0\0\0\0\224\255" },
            }) do
                local optional = T.optional(case[1])
                assert.is_true(writer:reset())
                assert.is_true(optional:write(writer, case[2]))
                assert.equals(case[3], writer:finish())
                assert.is_true(reader:reset(case[3]))
                assert.equals(case[2], optional:read(reader))
                assert.is_true(reader:finish().ok)
                assert.is_true(reader:reset(case[3]))
                assert.is_true(optional:skip(reader))
                assert.is_true(reader:finish().ok)
            end
        end)

        --- Every starting bit offset changes the internal barrier, not the logical payload.
        --- @return nil
        it("measures and encodes present aligned children correctly at every bit offset", function()
            local optional = T.optional(T.uint16)
            for offset = 0, 7 do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBits(0, offset))
                local bits = optional:measure(513, offset)
                assert.equals(24 - offset, bits)
                assert.is_true(optional:write(writer, 513))
                assert.equals(math.ceil((offset + bits) / 8), writer:getLength())
                local bytes = string.char(2 ^ offset) .. "\1\2"
                assert.equals(bytes, writer:finish())
                assert.is_true(reader:reset(bytes))
                assert.equals(0, reader:readBits(offset))
                assert.equals(513, optional:read(reader))
                assert.is_true(reader:finish().ok)
            end
            local format = Format:new({
                { "a", T.optional(T.uint8) }, { "b", T.optional(T.uint8) }, { "c", T.bool },
            })
            local minimum, maximum = format:getSizeBounds()
            assert.equals(1, minimum)
            assert.equals(5, maximum)
            assert.equals(1, format:measureValues(nil, nil, false))
            assert.equals(3, format:measureValues(nil, 7, true))
            assert.equals(5, format:measureValues(7, 8, true))
        end)

        --- All presence combinations and initial offsets must agree with real encoded storage length.
        --- @return nil
        it("matches exact physical size across every mixed presence mask and starting offset", function()
            for offset = 0, 7 do
                local fields = {
                    { "prefix", T.uintBits(offset) }, { "a", T.optional(T.uint8) },
                    { "b", T.optional(T.bool) }, { "c", T.optional(T.uintBits(7)) },
                    { "d", T.optional(T.enum({ "a", "b", "c" })) }, { "suffix", T.uintBits(3) },
                }
                local format, codec = Format:new(fields), compile(fields)
                local minimum, maximum = format:getSizeBounds()
                for mask = 0, 15 do
                    local a, b, c, d
                    if mask % 2 == 1 then a = 255 end
                    if math.floor(mask / 2) % 2 == 1 then b = false end
                    if math.floor(mask / 4) % 2 == 1 then c = 127 end
                    if math.floor(mask / 8) % 2 == 1 then d = "c" end
                    local bytes = format:measureValues(0, a, b, c, d, 7)
                    assert.is_true(writer:reset())
                    assert.is_true(codec:write(writer, 0, a, b, c, d, 7))
                    local encoded = writer:finish()
                    assert.equals(#encoded, bytes)
                    assert.is_true(bytes >= minimum and bytes <= maximum)
                    assert.is_true(reader:reset(encoded))
                    local prefix, ra, rb, rc, rd, suffix = codec:readExact(reader)
                    assert.is_true(reader:ok())
                    assert.equals(0, prefix)
                    assert.equals(a, ra)
                    assert.equals(b, rb)
                    assert.equals(c, rc)
                    assert.equals(d, rd)
                    assert.equals(7, suffix)
                end
            end
        end)

        --- A failed child must not leave the presence marker or its padding consumed.
        --- @return nil
        it("restores the entire optional cursor on truncated, malformed and spare-code children", function()
            for _, case in ipairs({
                { T.optional(T.string8), "\1\2x", "truncated_input", false },
                { T.optional(T.string8), "\1\1\255", "invalid_utf8", false },
                { T.optional(T.string8), "\7\0", "nonzero_padding", true },
                { T.optional(T.enum({ "a", "b", "c" })), "\15", "invalid_value", true },
            }) do
                for _, skip in ipairs({ false, true }) do
                    assert.is_true(reader:reset(case[2]))
                    local offset = 0
                    if case[4] then assert.is_true(reader:readBool()); offset = 1 end
                    if skip then assert.is_nil(case[1]:skip(reader)) else assert.is_nil(case[1]:read(reader)) end
                    assert.equals(case[3], reader:getError())
                    assert.equals(1, reader:getPosition())
                    assert.equals(offset, reader:getBitOffset())
                    assert.is_false(reader:finish().ok)
                end
            end
        end)

        --- Domain and whole packed-capacity rejection cannot modify a pending marker or backing.
        --- @return nil
        it("preflights the entire direct nullable write before mutation", function()
            local optional = T.optional(T.uint32)
            assert.is_true(writer:writeBytes(string.rep("x", 128)))
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBytes(string.rep("p", 126)))
            assert.is_true(writer:writeBool(true))
            local before = writer._backend:finish(128)
            local accepted, reason = optional:write(writer, 1)
            assert.is_false(accepted)
            assert.equals("writer_capacity", reason)
            assert.equals(1, writer:getBitOffset())
            assert.equals(before, writer._backend:finish(128))
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBool(true))
            accepted, reason = optional:write(writer, -1)
            assert.is_false(accepted)
            assert.equals("invalid_value", reason)
            assert.equals(1, writer:getBitOffset())
            assert.is_true(writer:reset())
            assert.equals("", writer:finish())
            assert.is_false(optional:write(writer, nil))
            assert.equals("writer_finished", writer:getError())
        end)

        --- Representation is a definition requirement, not conditional on this value being absent.
        --- @return nil
        it("freezes optional numeric64 requirements even for absent fields", function()
            local input = Reader:new({ budget = budget, maximumBytes = 16, integer64 = "cdata" })
            local output = Writer:new({ budget = budget, capacity = 16, backend = backend, integer64 = "cdata" })
            nativeReaders[#nativeReaders + 1], nativeWriters[#nativeWriters + 1] = input, output
            local optional = T.optional(T.uint64)
            assert.is_true(input:reset("\0"))
            assert.is_nil(optional:read(input))
            assert.equals("invalid_value", input:getError())
            assert.equals(0, input:getBitOffset())
            assert.is_false(optional:write(output, nil))
            assert.equals(0, output:getLength())
            local codec = compile({ { "prefix", T.bool }, { "value", optional } })
            assert.is_true(input:reset("\0"))
            assert.equals(0, select("#", codec:readExact(input)))
            assert.equals(0, input:getBitOffset())
        end)

        --- Explicit nil markers must not hide a later invalid value or trailing message bytes.
        --- @return nil
        it("suppresses the whole nullable tuple on late failures and preserves coalescing", function()
            local codec = compile({ { "a", T.optional(T.bool) }, { "b", T.optional(T.uint8) } })
            assert.is_true(reader:reset("\2"))
            assert.equals(0, select("#", codec:readExact(reader)))
            assert.equals("truncated_input", reader:getError())
            assert.is_true(reader:reset("\0\0"))
            assert.equals(0, select("#", codec:readExact(reader)))
            assert.equals("trailing_input", reader:getError())
            assert.is_true(reader:reset("\0\0"))
            assert.equals(2, select("#", codec:read(reader)))
            assert.equals(2, select("#", codec:read(reader)))
            assert.is_true(reader:finish().ok)
        end)

        --- Ambiguous nullable nesting and nonqualified mutable children cannot be declared.
        --- @return nil
        it("rejects redundant or unqualified optional children", function()
            --- Attempts a wire distinction that plain Lua nil cannot represent canonically.
            --- @return nil
            assert.has_error(function() T.optional(T.optional(T.bool)) end, "redundant_optional_type")
            --- Attempts to supply executable/mutable unqualified field behavior.
            --- @return nil
            assert.has_error(function() T.optional({}) end, "unqualified_optional_type")
            local optional = T.optional(T.bool)
            --- Attempts to replace the captured immutable domain through its value proxy.
            --- @return nil
            assert.has_error(function() optional._inner = T.uint32 end, "optional_type_is_immutable")
            local names = {}
            for index = 1, 1008 do names[index] = ("%04d"):format(index) .. string.rep("x", 60) end
            names[1009] = "last_one"
            local enum = T.enum(names)
            --- A valid child descriptor can leave insufficient space for its wrapping metadata.
            --- @return nil
            assert.has_error(function() T.optional(enum) end, "optional_signature_limit")
        end)

        --- Actual contextual measure, marker rollback machinery and nil varargs remain in the probe.
        --- @return nil
        it("keeps 10000 complete nullable compiled cycles below 4 KiB Lua heap", function()
            local codec = compile({
                { "a", T.optional(T.bool) }, { "b", T.bool }, { "c", T.optional(T.uint16) },
                { "d", T.optional(T.enum({ "idle", "busy", "done" })) }, { "e", T.optional(T.uintBits(48)) },
            })
            local bytes = "\4\1\2\3"
            --- Exercises leading/trailing nil, false, aligned payload and enum composition.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not codec:write(writer, nil, false, 513, "busy", nil)
                        or writer:getLength() ~= 4 or not reader:reset(bytes) then error("nullable_write_failed") end
                    local a, b, c, d, e = codec:readExact(reader)
                    if a ~= nil or b ~= false or c ~= 513 or d ~= "busy" or e ~= nil or not reader:ok() then
                        error("nullable_read_failed")
                    end
                    if not reader:reset(bytes) or not codec:skipExact(reader) then error("nullable_skip_failed") end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4, ("nullable dispatch grew %.3f KiB; limit 4 KiB"):format(growth))
        end)
    end)
end
