--- Checks exact numeric-mode limbs, signed wire boundaries and atomic eight-byte fields.

local Integer64 = require("statesync.codec.Integer64")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteReader = require("statesync.codec.ByteReader")
local ByteWriter = require("statesync.codec.ByteWriter")

--- Registers dependency-free word arithmetic and numeric-domain checks.
--- @return nil
describe("Integer64 numeric words", function()
    --- Checks independent asymmetric and carry-boundary word values in both directions.
    --- @return nil
    it("splits and joins exact unsigned and signed boundaries without inexact intermediates", function()
        for _, vector in ipairs({
            { 0, 0, 0, false },
            { 4294967295, 4294967295, 0, false },
            { 9007199254740991, 4294967295, 2097151, false },
            { 9007199254740992, 0, 2097152, false },
            { -1, 4294967295, 4294967295, true },
            { -4294967296, 0, 4294967295, true },
            { -4294967297, 4294967295, 4294967294, true },
            { -9007199254740992, 0, 4292870144, true },
        }) do
            local low, high, reason = Integer64.split(vector[1], vector[4])
            assert.equals(vector[2], low)
            assert.equals(vector[3], high)
            assert.is_nil(reason)
            assert.equals(vector[1], Integer64.join(low, high, vector[4]))
        end
        assert.equals(0, Integer64.join(0, 0))
        assert.equals(math.huge, 1 / Integer64.join(0, 0, true))
    end)

    --- Includes wire neighbors that would round to an allowed Lua value if joined first.
    --- @return nil
    it("rejects malformed words, modes and values beyond the contiguous numeric domain", function()
        for _, value in ipairs({ 1, 2, 4294967295 }) do
            local joined, reason = Integer64.join(value, 2097152)
            assert.is_nil(joined)
            assert.equals("integer_out_of_range", reason)
        end
        for _, value in ipairs({ -1, 4294967296, 0.5, math.huge, 0 / 0, "0", false, {} }) do
            local joined, reason = Integer64.join(value, 0)
            assert.is_nil(joined)
            assert.equals("invalid_integer_word", reason)
            joined, reason = Integer64.join(0, value)
            assert.is_nil(joined)
            assert.equals("invalid_integer_word", reason)
        end
        for _, value in ipairs({ -9007199254740994, 9007199254740994 }) do
            local low, high, reason = Integer64.split(value, true)
            assert.is_nil(low)
            assert.is_nil(high)
            assert.equals("integer_out_of_range", reason)
        end
        for _, value in ipairs({ 0.5, math.huge, 0 / 0, "0", false, {} }) do
            local low, high, reason = Integer64.split(value, true)
            assert.is_nil(low)
            assert.is_nil(high)
            assert.equals("invalid_integer64", reason)
        end
        local _, _, reason = Integer64.split(0, 1)
        assert.equals("invalid_integer_mode", reason)
        local joined
        joined, reason = Integer64.join(0, 0, 1)
        assert.is_nil(joined)
        assert.equals("invalid_integer_mode", reason)
    end)
end)

for _, kind in ipairs({ "pure", "ffi" }) do
    --- Registers shared integer wire cases for one actual output backend.
    --- @return nil
    describe("Numeric integer64 " .. kind, function()
        local budget, reader, writer

        --- Creates finite reusable owners for every independently checked field.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ bytes = 128, items = 128 }) })
            reader = ByteReader:new({ budget = budget, maximumBytes = 64 })
            writer = ByteWriter:new({ budget = budget, capacity = 64, backend = kind })
        end)

        --- Reclaims all fixture-owned capacity.
        --- @return nil
        after_each(function()
            reader:dispose()
            writer:dispose()
            assert.is_true(budget:dispose().ok)
        end)

        --- Checks exact endpoint bytes, alignment and ordinary two's-complement values.
        --- @return nil
        it("writes numeric-mode eight-byte goldens and reads exact extrema", function()
            assert.is_true(writer:writeBool(true))
            assert.is_true(writer:writeUnsigned64(9007199254740992))
            assert.is_true(writer:writeSigned64(-9007199254740992))
            assert.is_true(writer:writeSigned64(-1))
            assert.is_true(writer:writeSigned64(-4294967296))
            assert.is_true(writer:writeUnsigned64(281475044016641))
            local expected = "\1\0\0\0\0\0\0\32\0\0\0\0\0\0\0\224\255"
                .. "\255\255\255\255\255\255\255\255\0\0\0\0\255\255\255\255\1\2\3\4\0\0\1\0"
            assert.equals(expected, writer:finish())
            assert.is_true(reader:reset(expected))
            assert.is_true(reader:readBool())
            assert.equals(9007199254740992, reader:readUnsigned64())
            assert.equals(-9007199254740992, reader:readSigned64())
            assert.equals(-1, reader:readSigned64())
            assert.equals(-4294967296, reader:readSigned64())
            assert.equals(281475044016641, reader:readUnsigned64())
            assert.is_true(reader:finish().ok)
        end)

        --- Protects cursor/bit state and the following message from invalid integer bytes.
        --- @return nil
        it("rejects unsafe wire neighbors and truncation without committing a partial field", function()
            for _, method in ipairs({
                ByteReader.readUnsigned64, ByteReader.readSigned64, ByteReader.skipUnsigned64, ByteReader.skipSigned64,
            }) do
                assert.is_true(reader:reset("\0\0\0\0\0\0\32\0", 1, 7))
                assert.is_nil(method(reader))
                assert.equals("truncated_input", reader:getError())
                assert.equals(1, reader:getPosition())
                assert.is_true(reader:reset("\1\1\0\0\0\0\0\32\0"))
                assert.is_true(reader:readBool())
                assert.is_nil(method(reader))
                assert.equals("integer_out_of_range", reader:finish().error)
                assert.equals(1, reader:getPosition())
                assert.equals(1, reader:getBitOffset())
            end
            assert.is_true(reader:reset("\255\255\255\255\255\255\223\255"))
            assert.is_nil(reader:readSigned64())
            assert.equals("integer_out_of_range", reader:getError())
            assert.is_true(reader:reset("\255\255\255\255\255\255\223\255"))
            assert.is_nil(reader:skipSigned64())
            assert.equals("integer_out_of_range", reader:getError())
            assert.is_true(reader:reset("\0\0\0\0\0\0\0\128"))
            assert.is_nil(reader:readSigned64())
            assert.equals("integer_out_of_range", reader:getError())
            assert.is_true(reader:reset("\255\255\255\255\255\255\255\255"))
            assert.is_nil(reader:readUnsigned64())
            assert.equals("integer_out_of_range", reader:getError())
        end)

        --- Does not silently round/wrap or flush pending data on an invalid whole value.
        --- @return nil
        it("rejects invalid numbers and capacity before changing pending bits or backing storage", function()
            assert.is_true(writer:writeBytes(string.rep("x", 64)))
            for _, method in ipairs({ ByteWriter.writeUnsigned64, ByteWriter.writeSigned64 }) do
                for _, value in ipairs({ 9007199254740994, 0.5, math.huge, 0 / 0, "1", false, {} }) do
                    assert.is_true(writer:reset())
                    assert.is_true(writer:writeBool(true))
                    assert.is_false(method(writer, value))
                    assert.equals(1, writer._pendingBits)
                    assert.equals(string.rep("x", 64), writer._backend:finish(64))
                    assert.is_nil(writer:finish())
                end
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBytes(string.rep("x", 56)))
                assert.is_true(writer:writeBool(true))
                assert.is_false(method(writer, 0))
                assert.equals("writer_capacity", writer:getError())
                assert.equals(1, writer._pendingBits)
                assert.equals(57, writer:getLength())
            end
            assert.is_true(writer:reset())
            assert.is_false(writer:writeUnsigned64(-1))
            assert.equals("integer_out_of_range", writer:getError())
        end)
    end)
end
