--- Exercises slice-enforced sticky decoding, packed padding and reusable reader ownership.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteReader = require("statesync.codec.ByteReader")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Registers bounded decoder scenarios without constructing a network/schema runtime.
--- @return nil
describe("ByteReader", function()
    local budget, readers

    --- Creates and tracks one reader with a finite whole-input retention bound.
    --- @param maximum integer? Retained input bytes; defaults to 256.
    --- @return SyncByteReader reader Uninitialized reader.
    local function create(maximum)
        local reader = ByteReader:new({ budget = budget, maximumBytes = maximum or 256 })
        readers[#readers + 1] = reader
        return reader
    end

    --- Establishes independent input-reference and owner-slot quotas.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ bytes = 512, items = 8 }) })
        readers = {}
    end)

    --- Releases only fixture-owned readers and their parent scope.
    --- @return nil
    after_each(function()
        for _, reader in ipairs(readers) do reader:dispose() end
        assert.is_true(budget:dispose().ok)
    end)

    --- Semantic validators may stop a message but cannot clear a prior failure or move its cursor.
    --- @return nil
    it("latches finite semantic rejection without rewinding, consuming or reopening the reader", function()
        local reader = create()
        assert.is_nil(reader:reject())
        assert.equals("reader_uninitialized", reader:finish().error)
        assert.is_true(reader:reset("\1\255"))
        assert.is_true(reader:readBool())
        assert.is_nil(reader:reject())
        assert.equals("invalid_value", reader:finish().error)
        assert.equals(1, reader:getPosition())
        assert.equals(1, reader:getBitOffset())
        assert.is_nil(reader:readUnsigned(1))
        assert.is_true(reader:reset("\1"))
        assert.equals(1, reader:readUnsigned(1))
        assert.is_nil(reader:reject())
        assert.equals(2, reader:getPosition())
        assert.equals("invalid_value", reader:finish().error)
        assert.is_true(reader:reset(""))
        assert.is_nil(reader:readUnsigned(1))
        reader:reject()
        assert.equals("truncated_input", reader:finish().error)
        assert.is_true(reader:reset(""))
        assert.is_true(reader:finish().ok)
        reader:dispose()
        reader:reject()
        assert.equals("reader_closed", reader:finish().error)
    end)

    --- Decodes byte-aligned scalars from a prefix/suffix-delimited immutable slice.
    --- @return nil
    it("reads exact unsigned, signed, variable and IEEE scalars inside one slice", function()
        local reader = create()
        local bytes = "\4\3\2\1\255\172\2\1\0\0\192\63\0\0\0\0\0\0\248\63"
        assert.is_true(reader:reset("x" .. bytes .. "y", 2, #bytes))
        assert.equals(16909060, reader:readUnsigned(4))
        assert.equals(-1, reader:readSigned(1))
        assert.equals(300, reader:readVaruint())
        assert.equals(-1, reader:readVarint())
        assert.equals(1.5, reader:readFloat32())
        assert.equals(1.5, reader:readFloat64())
        assert.is_true(reader:finish().ok)
        assert.equals(#bytes + 2, reader:getPosition())
        assert.equals(0, reader:getBitOffset())
        assert.is_true(reader:ok())
        assert.is_nil(reader:getError())
        assert.is_true(reader:reset("\0\0\0\0\0\128"))
        assert.equals(-140737488355328, reader:readSigned(6))
        assert.is_true(reader:finish().ok)
    end)

    --- Handles false booleans and bit groups spanning several bytes without tables.
    --- @return nil
    it("reads least-significant-first bits and accepts only zero alignment padding", function()
        local reader = create()
        assert.is_true(reader:reset("\5\42"))
        assert.is_true(reader:readBool())
        assert.equals(1, reader:getPosition())
        assert.equals(1, reader:getBitOffset())
        assert.equals(2, reader:readBits(2))
        assert.equals(42, reader:readUnsigned(1))
        assert.is_true(reader:finish().ok)
        assert.is_true(reader:reset("\254\255\255\255\255\255"))
        assert.is_false(reader:readBool())
        assert.equals(140737488355327, reader:readBits(47))
        assert.is_true(reader:finish().ok)
        assert.is_true(reader:reset(""))
        assert.equals(0, reader:readBits(0))
        assert.is_true(reader:finish().ok)
    end)

    --- Proves a terminator/continuation in the following message cannot rescue this slice.
    --- @return nil
    it("does not decode beyond an enclosing slice even when the complete string has more bytes", function()
        local reader = create()
        assert.is_true(reader:reset("\128\1", 1, 1))
        assert.is_nil(reader:readVaruint())
        assert.equals("truncated_input", reader:getError())
        assert.equals(1, reader:getPosition())
        assert.is_true(reader:reset("\0\0\192\63\0\0\0\0", 1, 3))
        assert.is_nil(reader:readFloat32())
        assert.equals("truncated_input", reader:getError())
        assert.equals(1, reader:getPosition())
        assert.is_true(reader:reset("\255\255", 1, 1))
        assert.is_nil(reader:readBits(9))
        assert.equals(1, reader:getPosition())
        assert.equals(0, reader:getBitOffset())
    end)

    --- Preserves the first failure until a new input is explicitly validated.
    --- @return nil
    it("latches padding, negative-zero, varint and trailing-input faults without partial field progress", function()
        local reader = create()
        assert.is_true(reader:reset("\129\42"))
        assert.is_true(reader:readBool())
        assert.is_nil(reader:readUnsigned(1))
        assert.equals("nonzero_padding", reader:getError())
        assert.equals(1, reader:getPosition())
        assert.is_nil(reader:readFloat64())
        assert.equals("nonzero_padding", reader:getError())
        assert.is_true(reader:reset("\0\0\0\128"))
        assert.is_nil(reader:readFloat32())
        assert.equals("negative_zero", reader:getError())
        assert.equals(1, reader:getPosition())
        assert.is_true(reader:reset("\128\0"))
        assert.is_nil(reader:readVaruint())
        assert.equals("noncanonical_varuint", reader:getError())
        assert.is_true(reader:reset("\1\2"))
        assert.equals(1, reader:readUnsigned(1))
        local finished = reader:finish()
        assert.is_false(finished.ok)
        assert.equals("trailing_input", finished.error)
        assert.equals(2, reader:getPosition())
        assert.is_nil(reader:readUnsigned(1))
        assert.is_true(reader:reset("\1"))
        assert.equals(1, reader:readUnsigned(1))
        assert.is_true(reader:finish().ok)
    end)

    --- Reserves the retained whole input, not a cheap view into an oversized string.
    --- @return nil
    it("rejects malformed or oversized resets and drops old input ownership", function()
        local reader = create(4)
        assert.is_false(reader:ok())
        assert.equals("reader_uninitialized", reader:getError())
        assert.is_true(reader:reset("abcd", 2, 2))
        assert.equals("bc", reader:readBytes(2))
        assert.is_true(reader:finish().ok)
        local accepted, reason = reader:reset("abcde", 1, 1)
        assert.is_false(accepted)
        assert.equals("reader_input_limit", reason)
        assert.is_nil(reader:readUnsigned(1))
        assert.equals("", reader._input)
        for _, offset in ipairs({ 0, 6, 1.5, math.huge, 0 / 0, "1", false, {} }) do
            assert.is_false(reader:reset("abcd", offset))
            assert.equals("invalid_offset", reader:getError())
        end
        for _, length in ipairs({ -1, 5, 1.5, math.huge, 0 / 0, "1", false, {} }) do
            assert.is_false(reader:reset("abcd", 1, length))
            assert.equals("invalid_byte_length", reader:getError())
        end
        assert.is_false(reader:reset({}))
        assert.equals("invalid_bytes", reader:getError())
    end)

    --- Makes malformed decode requests explicit rather than throwing/converting arguments.
    --- @return nil
    it("fails malformed field widths and byte counts with sticky named errors", function()
        local reader = create()
        for _, invalid in ipairs({ -1, 49, 0.5, math.huge, 0 / 0, "1", false, {} }) do
            assert.is_true(reader:reset("\0"))
            assert.is_nil(reader:readBits(invalid))
            assert.equals("invalid_bit_width", reader:getError())
        end
        assert.is_true(reader:reset("\0"))
        assert.is_nil(reader:readUnsigned(7))
        assert.equals("invalid_width", reader:getError())
        assert.is_true(reader:reset("\0"))
        assert.is_nil(reader:readBytes(-1))
        assert.equals("invalid_byte_length", reader:getError())
    end)

    --- Raw fields have no text policy, but their alignment and complete boundaries still apply.
    --- @return nil
    it("skips raw slices without copying or consuming partial fields", function()
        local reader = create()
        assert.is_true(reader:reset("\1\255\0\42"))
        assert.is_true(reader:readBool())
        assert.is_true(reader:skipBytes(2))
        assert.equals(42, reader:readUnsigned(1))
        assert.is_true(reader:skipBytes(0))
        assert.is_true(reader:finish().ok)
        assert.is_true(reader:reset("\1\255\0", 1, 2))
        assert.is_true(reader:readBool())
        assert.is_nil(reader:skipBytes(2))
        assert.equals("truncated_input", reader:getError())
        assert.equals(1, reader:getPosition())
        assert.equals(1, reader:getBitOffset())
        assert.is_true(reader:reset(""))
        assert.is_nil(reader:skipBytes(-1))
        assert.equals("invalid_byte_length", reader:getError())
        reader:dispose()
        assert.is_nil(reader:skipBytes(0))
        assert.equals("reader_closed", reader:finish().error)
    end)

    --- Exercises hostile byte slices across every scalar path without hiding exceptions.
    --- @return nil
    it("keeps 512 deterministic malformed slice decodes inside their boundaries without raising", function()
        local reader = create()
        --- Dispatches one supported scalar read for a controlled fuzz fixture.
        --- @param kind integer Selected scalar path.
        --- @param bits integer Supported bit count.
        --- @return nil
        local function decode(kind, bits)
            if kind == 0 then reader:readUnsigned(6)
            elseif kind == 1 then reader:readSigned(4)
            elseif kind == 2 then reader:readVaruint()
            elseif kind == 3 then reader:readFloat32()
            elseif kind == 4 then reader:readFloat64()
            else reader:readBits(bits) end
            reader:finish()
        end
        local seed = 5381
        for index = 1, 512 do
            seed = (1664525 * seed + 1013904223) % 4294967296
            local low = UnsignedLE.encode(seed, 4)
            seed = (1664525 * seed + 1013904223) % 4294967296
            local input = "x" .. low .. UnsignedLE.encode(seed, 4) .. "y"
            local length = seed % 9
            assert.is_true(reader:reset(input, 2, length))
            assert.is_true(pcall(decode, index % 6, seed % 49))
            assert.is_true(reader:getPosition() >= 2 and reader:getPosition() <= length + 2)
        end
    end)

    --- Proves explicit retirement releases input capacity and cannot be undone by reset.
    --- @return nil
    it("releases capacity once and rejects reuse after disposal", function()
        local reader = create()
        assert.equals(256, budget:getUsage("bytes"))
        assert.equals("budget_in_use", budget:dispose().error)
        assert.is_true(reader:reset("retained"))
        reader:dispose()
        reader:dispose()
        assert.equals(0, budget:getUsage("bytes"))
        assert.equals(0, budget:getActiveReservations())
        assert.equals("", reader._input)
        local accepted, reason = reader:reset("new")
        assert.is_false(accepted)
        assert.equals("reader_closed", reason)
        assert.is_nil(reader:readUnsigned(1))
        assert.is_false(reader:ok())
        assert.equals("reader_closed", reader:getError())
    end)

    --- Includes the reusable owner/reset/dispatch path, not just standalone helpers.
    --- @return nil
    it("keeps 10000 warmed scalar reader cycles below 4 KiB of Lua-heap growth", function()
        local reader = create(64)
        local bytes = "\5\4\3\2\1\172\2\0\0\192\63\0\0\0\0\0\0\248\63"
            .. "\0\0\0\0\0\0\32\0\0\0\0\0\0\0\224\255"
        --- Repeats one exact packed/scalar slice without byte strings or field tables.
        --- @param count integer Fixed number of complete-message cycles.
        --- @return nil
        local function decode(count)
            for _ = 1, count do
                if not reader:reset(bytes) or reader:readBool() ~= true or reader:readBits(2) ~= 2
                    or reader:readUnsigned(4) ~= 16909060 or reader:readVaruint() ~= 300
                    or reader:readFloat32() ~= 1.5 or reader:readFloat64() ~= 1.5
                    or reader:readUnsigned64() ~= 9007199254740992 or reader:readSigned64() ~= -9007199254740992
                    or not reader:finish().ok then
                    error("reader_scalar_mismatch")
                end
            end
        end
        local ok, growth = AllocationProbe.measure(decode, 10000)
        assert.is_true(ok)
        assert.is_true(growth <= 4, ("warmed scalar reader grew %.3f KiB; limit 4 KiB"):format(growth))
        print(("Reader scalar probe: 10000 cycles; %.3f KiB Lua-heap growth; limit 4 KiB"):format(growth))
    end)
end)
