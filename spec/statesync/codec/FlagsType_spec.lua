--- Qualifies copied named numeric flags, high bits, compound admission and actual bounded dispatch.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared numeric-flag cases on one actual selected byte backend.
    --- @return nil
    describe("FlagsType " .. backend, function()
        local budget, compiler, reader, writer, codecs

        --- Compiles and tracks one immutable mixed flag plan.
        --- @param fields table Ordered qualified field declarations.
        --- @return SyncCompiledCodec codec Tracked independent plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Admits bounded byte and plan owners without native representation loading.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            compiler = Compiler:new({ budget = budget })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend })
            codecs = {}
        end)

        --- Retires every transferred plan and storage admission.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            reader:dispose()
            writer:dispose()
            assert.is_true(compiler:dispose().ok)
            assert.is_true(budget:dispose().ok)
        end)

        --- Semantic names/order must survive caller mutation and determine the descriptor.
        --- @return nil
        it("copies UTF-8 names and emits an independent flag-descriptor golden", function()
            local names = { "a", "\226\130\172", "z" }
            local flags = T.flags(names)
            names[1], names[2] = "changed", nil
            local signature = "\1\16\3\1a\3\226\130\172\1z"
            assert.equals(signature, flags:getSignature())
            assert.equals(signature, T.flags({ "a", "\226\130\172", "z" }):getSignature())
            assert.is_not.equal(signature, T.flags({ "z", "\226\130\172", "a" }):getSignature())
            assert.equals(3, flags:getNameCount())
            assert.equals("\226\130\172", flags:getName(2))
            assert.equals(1, flags:getMask("a"))
            assert.equals(2, flags:getMask("\226\130\172"))
            assert.equals(4, flags:getMask("z"))
            --- Attempts to mutate the captured value rather than the original array.
            --- @return nil
            assert.has_error(function() flags._count = 0 end, "flags_type_is_immutable")
            --- Unknown names are declaration/lookup errors, not an implicit empty flag.
            --- @return nil
            assert.has_error(function() flags:getMask("changed") end, "unknown_flag_name")
        end)

        --- Flags must pack with other semantic fields, then honor a following byte barrier.
        --- @return nil
        it("packs named flags with booleans, enums and aligned values", function()
            local flags = T.flags({ "a", "b", "c" })
            local codec = compile({
                { "before", T.bool }, { "mask", flags },
                { "choice", T.enum({ "a", "b", "c" }) }, { "after", T.bool },
                { "number", T.uint16 },
            })
            local mask = flags:getMask("a") + flags:getMask("c")
            assert.is_true(codec:write(writer, true, mask, "c", false, 513))
            assert.equals("\43\1\2", writer:finish())
            assert.is_true(reader:reset("\43\1\2"))
            local before, decoded, choice, after, number = codec:readExact(reader)
            assert.is_true(before)
            assert.equals(mask, decoded)
            assert.equals("c", choice)
            assert.is_false(after)
            assert.equals(513, number)
            assert.is_true(reader:ok())
            assert.is_true(reader:reset("\43\1\2"))
            assert.is_true(codec:skipExact(reader))
        end)

        --- Strict named-boolean maps encode to the legacy numeric-mask wire representation.
        --- @return nil
        it("accepts bounded named maps while preserving numeric-mask decode compatibility", function()
            local flags = T.flags({ "a", "b", "c" })
            local named = { a = true, b = false }
            assert.is_true(flags:validate(named))
            assert.equals(3, flags:measure(named))
            assert.is_true(flags:write(writer, named))
            assert.equals("\1", writer:finish())
            assert.is_true(reader:reset("\1"))
            assert.equals(1, flags:read(reader))
            assert.is_true(reader:finish().ok)

            local codec = compile({ { "prefix", T.uint8 }, { "mask", flags } })
            assert.is_true(codec:validate(9, { a = true, c = true }))
            assert.is_true(writer:reset())
            assert.is_true(codec:write(writer, 9, { a = true, c = true }))
            assert.equals("\9\5", writer:finish())
            assert.is_true(reader:reset("\9\5"))
            local prefix, decoded = codec:readExact(reader)
            assert.equals(9, prefix)
            assert.equals(5, decoded)
            assert.is_true(reader:reset("\9\5"))
            assert.is_true(codec:skipExact(reader))

            local wideNames = {}
            for index = 1, 48 do wideNames[index] = "f" .. index end
            local wide = T.flags(wideNames)
            assert.is_true(writer:reset())
            assert.is_true(wide:write(writer, { f48 = true }))
            assert.equals("\0\0\0\0\0\128", writer:finish())
        end)

        --- Unknown names, nonboolean values and non-plain maps fail before output progress.
        --- @return nil
        it("rejects malformed named maps atomically", function()
            local flags = T.flags({ "a", "b", "c" })
            local invalid = {
                { unknown = true }, { a = 1 }, { [1] = true },
                setmetatable({ a = true }, {}),
            }
            for _, value in ipairs(invalid) do
                local valid, reason = flags:validate(value)
                assert.is_false(valid)
                assert.is_truthy(reason)
                assert.is_nil(flags:measure(value))
                assert.is_false(flags:write(writer, value))
                assert.equals(0, writer:getLength())
                assert.is_true(writer:reset())
            end

            local codec = compile({ { "prefix", T.uint8 }, { "mask", flags } })
            assert.is_false(codec:validate(9, { a = true, unknown = true }))
            assert.is_false(codec:write(writer, 9, { a = true, unknown = true }))
            assert.equals(0, writer:getLength())

            assert.is_true(writer:reset())
            assert.is_true(writer:writeBool(true))
            local length = writer:getLength()
            assert.is_false(flags:write(writer, { a = "true" }))
            assert.equals(1, writer:getBitOffset())
            assert.equals(length, writer:getLength())
        end)

        --- A prior byte write can reenter through allocation/finalization and mutate the source map.
        --- @return nil
        it("snapshots named maps before earlier compiled fields can mutate them", function()
            local flags = T.flags({ "a", "b", "c" })
            local codec = compile({ { "prefix", T.uint8 }, { "mask", flags } })
            local named = { a = true, c = true }
            local writeUnsigned = writer.writeUnsigned
            --- Writes the prefix first, then deterministically models a finalizer mutating the map.
            --- @param target SyncByteWriter Bounded writer receiving the prefix.
            --- @param value integer Prefix value.
            --- @param width integer Prefix width in bytes.
            --- @return boolean accepted Whether the prefix write succeeded.
            --- @return string? reason Writer failure, if any.
            local function mutateAfterPrefix(target, value, width)
                local accepted, reason = writeUnsigned(target, value, width)
                named.unknown = true
                return accepted, reason
            end
            writer.writeUnsigned = mutateAfterPrefix
            local accepted = codec:write(writer, 9, named)
            writer.writeUnsigned = nil
            assert.is_true(accepted)
            assert.equals("\9\5", writer:finish())
        end)

        --- Recursive snapshots cover mutable maps inside structs, arrays and optionals.
        --- @return nil
        it("snapshots nested flag maps before preceding output can mutate them", function()
            local flags = T.named("PermissionSet", T.flags({ "a", "b", "c" }))
            local group = T.struct({ { "values", T.array(T.optional(flags), 1) } })
            local codec = compile({ { "prefix", T.uint8 }, { "group", group } })
            local named = { a = true, c = true }
            local value = { values = { n = 1, [1] = named } }
            local writeUnsigned = writer.writeUnsigned
            --- Writes the prefix first, then deterministically models a finalizer mutating the nested map.
            --- @param target SyncByteWriter Bounded writer receiving the prefix.
            --- @param prefix integer Prefix value.
            --- @param width integer Prefix width in bytes.
            --- @return boolean accepted Whether the prefix write succeeded.
            --- @return string? reason Writer failure, if any.
            local function mutateNestedAfterPrefix(target, prefix, width)
                local accepted, reason = writeUnsigned(target, prefix, width)
                named.unknown = true
                return accepted, reason
            end
            writer.writeUnsigned = mutateNestedAfterPrefix
            local accepted = codec:write(writer, 9, value)
            writer.writeUnsigned = nil
            assert.is_true(accepted)
            assert.equals("\9\1\11", writer:finish())
        end)

        --- Signed 32-bit bit libraries must not narrow flags above their integer range.
        --- @return nil
        it("encodes every supported width and all 48 exact numeric flag bits", function()
            local names = {}
            for width = 1, 48 do
                names[width] = "f" .. width
                local flags = T.flags(names)
                local maximum = 2 ^ width - 1
                local expected = string.rep("\255", math.floor(width / 8))
                if width % 8 ~= 0 then expected = expected .. string.char(2 ^ (width % 8) - 1) end
                assert.equals(2 ^ (width - 1), flags:getMask("f" .. width))
                assert.is_true(writer:reset())
                assert.is_true(flags:write(writer, maximum))
                assert.equals(expected, writer:finish())
                assert.is_true(reader:reset(expected))
                assert.equals(maximum, flags:read(reader))
                assert.is_true(reader:finish().ok)
                assert.is_true(reader:reset(expected))
                assert.is_true(flags:skip(reader))
                assert.is_true(reader:finish().ok)
                assert.is_false(flags:validate(2 ^ width))
            end
        end)

        --- Invalid complete masks must not leak even an earlier compiled prefix.
        --- @return nil
        it("rejects malformed or out-of-domain masks before output progress", function()
            local flags = T.flags({ "a", "b", "c" })
            local codec = compile({ { "prefix", T.uint8 }, { "mask", flags } })
            for _, value in ipairs({ -1, 8, 0.5, math.huge, 0 / 0, "1", false, setmetatable({}, {}) }) do
                assert.is_true(writer:reset())
                assert.is_false(codec:write(writer, 9, value))
                assert.equals(0, writer:getLength())
            end
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBool(true))
            assert.is_false(flags:write(writer, 8))
            assert.equals(1, writer:getBitOffset())
            assert.equals(1, writer:getLength())
        end)

        --- A full flag field cannot flush a pending bit when its packed extent cannot fit.
        --- @return nil
        it("preserves pending bits and backing storage on complete capacity failure", function()
            local flags = T.flags({ "a", "b", "c", "d", "e", "f", "g", "h" })
            assert.is_true(writer:writeBytes(string.rep("\85", 127)))
            assert.is_true(writer:writeBool(true))
            local before = writer._backend:finish(128)
            assert.is_false(flags:write(writer, 255))
            assert.equals("writer_capacity", writer:getError())
            assert.equals(before, writer._backend:finish(128))
            assert.equals(1, writer:getBitOffset())
        end)

        --- Partial input must not consume any part of the mask, even after an earlier bit.
        --- @return nil
        it("preflights truncated reads and skips before committing cursor or cache", function()
            local names = {}
            for index = 1, 16 do names[index] = "f" .. index end
            local flags = T.flags(names)
            for _, skip in ipairs({ false, true }) do
                assert.is_true(reader:reset("\255"))
                assert.is_true(reader:readBool())
                local position, offset = reader:getPosition(), reader:getBitOffset()
                if skip then assert.is_nil(flags:skip(reader)) else assert.is_nil(flags:read(reader)) end
                assert.equals("truncated_input", reader:getError())
                assert.equals(position, reader:getPosition())
                assert.equals(offset, reader:getBitOffset())
            end
        end)

        --- The shared name validator still rejects sparse, ambiguous and unbounded declarations.
        --- @return nil
        it("rejects invalid names and a forty-ninth flag", function()
            for _, names in ipairs({
                false, {}, { "a", "a" }, { [1] = "a", [3] = "b" },
                setmetatable({ "a" }, {}), { "\255" }, { string.rep("x", 65) },
            }) do
                --- An invalid name declaration must not produce a partially usable type.
                --- @return nil
                assert.has_error(function() T.flags(names) end)
            end
            local names = {}
            for index = 1, 49 do names[index] = "f" .. index end
            --- The numeric mask ceiling is independent of the larger enum-name capacity.
            --- @return nil
            assert.has_error(function() T.flags(names) end, "flag_name_limit")
        end)

        --- Nil, the empty mask and all flags set are separate nullable values.
        --- @return nil
        it("composes nullable flags and suppresses tuples on noncanonical padding", function()
            local flags = T.flags({ "a", "b", "c" })
            local codec = compile({ { "mask", T.optional(flags) } })
            for _, case in ipairs({ { bytes = "\0" }, { value = 0, bytes = "\1" }, { value = 7, bytes = "\15" } }) do
                assert.is_true(writer:reset())
                assert.is_true(codec:write(writer, case.value))
                assert.equals(case.bytes, writer:finish())
                assert.is_true(reader:reset(case.bytes))
                assert.equals(1, select("#", codec:readExact(reader)))
                assert.is_true(reader:reset(case.bytes))
                assert.equals(case.value, codec:readExact(reader))
                assert.is_true(reader:ok())
            end
            assert.is_true(reader:reset("\31"))
            assert.equals(0, select("#", codec:readExact(reader)))
            assert.equals("nonzero_padding", reader:getError())
        end)

        --- The acceptance interval exercises real compiled mask methods and no decoded table stand-in.
        --- @return nil
        it("keeps 10000 warmed compiled 48-bit flag write/read/skip cycles below 4 KiB", function()
            local names = {}
            for index = 1, 48 do names[index] = "f" .. index end
            local codec = compile({
                { "before", T.bool }, { "mask", T.flags(names) },
                { "optional", T.optional(T.flags({ "a", "b", "c" })) }, { "number", T.uint16 },
            })
            local maximum, bytes = 281474976710655, string.rep("\255", 6) .. "\23\1\2"
            assert.is_true(codec:write(writer, true, maximum, 5, 513))
            assert.equals(bytes, writer:finish())
            --- Reuses actual bounded owners for complete positional writes, reads and validating skips.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not codec:write(writer, true, maximum, 5, 513)
                        or writer:getLength() ~= 9 or not reader:reset(bytes) then error("flag_write_mismatch") end
                    local before, mask, optional, number = codec:readExact(reader)
                    if before ~= true or mask ~= maximum or optional ~= 5 or number ~= 513 or not reader:ok()
                        or not reader:reset(bytes) or not codec:skipExact(reader) then error("flag_read_mismatch") end
                end
            end
            local ok, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(ok)
            assert.is_true(growth <= 4, ("compiled flag dispatch grew %.3f KiB; limit 4 KiB"):format(growth))
        end)
    end)
end
