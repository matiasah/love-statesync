--- Qualifies immutable primitive descriptors and actual typed dispatch on both storage backends.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local WireType = require("statesync.codec.WireType")
local PrimitiveType = require("statesync.codec.PrimitiveType")
local T = require("statesync.codec.WireTypes")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local AllocationProbe = require("spec.support.AllocationProbe")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared type/value/ownership cases for one actual byte-store implementation.
    --- @return nil
    describe("Primitive types " .. backend, function()
        local budget, readers, writers

        --- Creates and tracks one bounded reader with an explicit optional value representation.
        --- @param integer64 string? Host representation; defaults to number.
        --- @return SyncByteReader reader Uninitialized bounded owner.
        local function reader(integer64)
            local value = Reader:new({ budget = budget, maximumBytes = 128, integer64 = integer64 })
            readers[#readers + 1] = value
            return value
        end

        --- Creates and tracks one concrete-backed writer.
        --- @param integer64 string? Host representation; defaults to number.
        --- @return SyncByteWriter writer Empty bounded owner.
        local function writer(integer64)
            local value = Writer:new({ budget = budget, capacity = 128, backend = backend, integer64 = integer64 })
            writers[#writers + 1] = value
            return value
        end

        --- Supplies finite independent primitive owners and native mismatch workspaces.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            readers, writers = {}, {}
        end)

        --- Retires only fixture-owned objects and verifies all admissions were reclaimed.
        --- @return nil
        after_each(function()
            for _, value in ipairs(readers) do value:dispose() end
            for _, value in ipairs(writers) do value:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Checks independent golden bytes rather than only mutually agreeing encoders/decoders.
        --- @return nil
        it("validates, writes, reads and skips all declared primitive families", function()
            local input, output = reader(), writer()
            for _, case in ipairs({
                { T.bool, false, "\0" }, { T.bool, true, "\1" },
                { T.uint8, 255, "\255" }, { T.int8, -128, "\128" },
                { T.uint16, 513, "\1\2" }, { T.int16, -2, "\254\255" },
                { T.uint32, 67305985, "\1\2\3\4" }, { T.int32, -3, "\253\255\255\255" },
                { T.uint64, 9007199254740992, "\0\0\0\0\0\0\32\0" },
                { T.int64, -9007199254740992, "\0\0\0\0\0\0\224\255" },
                { T.varuint, 300, "\172\2" }, { T.varint, -1, "\1" },
                { T.float32, 1.5, "\0\0\192\63" }, { T.float64, -1.5, "\0\0\0\0\0\0\248\191" },
                { T.string8, "\226\130\172", "\3\226\130\172" },
                { T.string16, "a\0", "\2\0a\0" }, { T.string32, "", "\0\0\0\0" },
                { T.blob16, "\255\0", "\2\0\255\0" }, { T.blob32, "\192\128", "\2\0\0\0\192\128" },
                { T.bytes(2), "\0\255", "\0\255" }, { T.bytes(0), "", "" },
            }) do
                local wireType, value, bytes = case[1], case[2], case[3]
                assert.is_true(wireType:validate(value))
                assert.is_true(output:reset())
                assert.is_true(wireType:write(output, value))
                assert.equals(bytes, output:finish())
                assert.is_true(input:reset(bytes))
                assert.equals(value, wireType:read(input))
                assert.is_true(input:finish().ok)
                assert.is_true(input:reset(bytes))
                assert.is_true(wireType:skip(input))
                assert.is_true(input:finish().ok)
            end
        end)

        --- Returned type metadata remains data-only, independent and immutable.
        --- @return nil
        it("copies declarations and emits canonical bounded descriptor goldens", function()
            local options = { kind = "string", width = 1, maximum = 3 }
            local value = PrimitiveType:new(options)
            options.maximum = 8
            assert.equals("\1\8\1\0\0\0\3\0\0\0", value:getSignature())
            assert.equals(value:getSignature(), T.string(1, 3):getSignature())
            assert.is_not.equal(value:getSignature(), T.string(1, 4):getSignature())
            assert.is_true(Class.isInstance(value, WireType))
            assert.equals(value, WireType.validateRole(value))
            local minimum, maximum = value:getBitBounds()
            assert.equals(8, minimum)
            assert.equals(32, maximum)
            --- Attempts to mutate copied private metadata through the value API.
            --- @return nil
            assert.has_error(function() value._maximum = 8 end, "primitive_type_is_immutable")
            assert.is_false(value:validate("abcd"))
            --- Rejects a role base without concrete class-owned field methods.
            --- @return nil
            assert.has_error(function() WireType.validateRole(setmetatable({}, WireType)) end, "missing_role_override")
        end)

        --- Hostile value domains do not become successful typed fields or repaired text.
        --- @return nil
        it("refuses invalid values and preserves exact fixed-byte lengths", function()
            local output = writer()
            for _, case in ipairs({
                { T.bool, 1 }, { T.uint8, 256 }, { T.uint32, -1 }, { T.int8, -129 },
                { T.int16, 32768 }, { T.int32, 2147483648 }, { T.uint64, 9007199254740994 },
                { T.int64, -9007199254740994 }, { T.varuint, 4294967296 },
                { T.varint, -2147483649 }, { T.float32, 3.4028235677973366e38 },
                { T.float64, math.huge }, { T.float32, 0 / 0 }, { T.string8, "\255" },
                { T.bytes(2), "x" }, { T.blob(1, 2), "abc" },
            }) do
                assert.is_false(case[1]:validate(case[2]))
                assert.is_true(output:reset())
                assert.is_false(case[1]:write(output, case[2]))
                assert.is_nil(output:finish())
                assert.equals(0, output:getLength())
            end
        end)

        --- Skip cannot bypass canonical numeric/text validation or the numeric 64-bit domain.
        --- @return nil
        it("keeps typed read and skip rejection equivalent", function()
            local input = reader()
            for _, case in ipairs({
                { T.varuint, "\128\0", "noncanonical_varuint" },
                { T.float32, "\0\0\128\127", "non_finite_float" },
                { T.float64, "\0\0\0\0\0\0\0\128", "negative_zero" },
                { T.string8, "\1\255", "invalid_utf8" },
                { T.blob(1, 2), "\3abc", "blob_too_long" },
                { T.bytes(2), "x", "truncated_input" },
                { T.uint64, "\1\0\0\0\0\0\32\0", "integer_out_of_range" },
            }) do
                assert.is_true(input:reset(case[2]))
                assert.is_nil(case[1]:read(input))
                assert.equals(case[3], input:finish().error)
                assert.equals(1, input:getPosition())
                assert.is_true(input:reset(case[2]))
                assert.is_nil(case[1]:skip(input))
                assert.equals(case[3], input:finish().error)
                assert.equals(1, input:getPosition())
            end
        end)

        --- Numeric type declarations must never silently widen to full-native scalar values.
        --- @return nil
        it("rejects numeric64/native owner mismatches before cursor or output progress", function()
            local input, output = reader("cdata"), writer("cdata")
            for _, wireType in ipairs({ T.int64, T.uint64 }) do
                assert.is_true(input:reset("\0\0\0\0\0\0\0\0"))
                assert.is_nil(wireType:read(input))
                assert.equals("invalid_value", input:finish().error)
                assert.equals(1, input:getPosition())
                assert.is_true(input:reset("\0\0\0\0\0\0\0\0"))
                assert.is_nil(wireType:skip(input))
                assert.equals("invalid_value", input:finish().error)
                assert.equals(1, input:getPosition())
                assert.is_true(output:reset())
                assert.is_false(wireType:write(output, 0))
                assert.equals("invalid_value", output:getError())
                assert.equals(0, output:getLength())
            end
            input:dispose()
            output:dispose()
            assert.equals("cdata", input:getInteger64Mode())
            assert.equals("cdata", output:getInteger64Mode())
        end)

        --- Invalid factories cannot manufacture unbounded or ambiguous primitive descriptors.
        --- @return nil
        it("rejects malformed type declarations instead of inferring unsupported layouts", function()
            for _, options in ipairs({
                { kind = "unknown" }, { kind = "unsigned", width = 3 },
                { kind = "string", width = 3 }, { kind = "string", width = 1, maximum = 256 },
                { kind = "blob", width = 4, maximum = 262145 }, { kind = "bytes", width = -1 },
                { kind = "float32", width = 8 }, { kind = "bool", maximum = 1 },
            }) do
                --- Attempts a malformed finite declaration.
                --- @return nil
                assert.has_error(function() PrimitiveType:new(options) end)
            end
        end)

        --- Includes actual immutable-value/role dispatch without allocating decoded byte strings.
        --- @return nil
        it("keeps 10000 complete typed write and validating-skip cycles below 4 KiB Lua heap", function()
            local input, output = reader(), writer()
            local types = { T.bool, T.uint16, T.varint, T.float64, T.uint64, T.int64, T.blob16, T.string8 }
            local values = { false, 513, -1, 1.5, 9007199254740992, -9007199254740992, "\255\0", "a" }
            local bytes = "\0\1\2\1\0\0\0\0\0\0\248\63"
                .. "\0\0\0\0\0\0\32\0\0\0\0\0\0\0\224\255\2\0\255\0\1a"
            --- Reuses one complete typed message, including both exact numeric64 methods.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not output:reset() or not input:reset(bytes) then error("typed_reset_failed") end
                    for index = 1, #types do
                        if not types[index]:write(output, values[index]) or types[index]:skip(input) ~= true then
                            error("typed_dispatch_failed")
                        end
                    end
                    if output:getLength() ~= #bytes or not input:finish().ok then error("typed_length_mismatch") end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4, ("typed dispatch grew %.3f KiB; limit 4 KiB"):format(growth))
        end)
    end)
end
