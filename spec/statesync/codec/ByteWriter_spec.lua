--- Checks exact scalar writer bytes and allocation boundaries on both real storage backends.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteReader = require("statesync.codec.ByteReader")
local ByteWriter = require("statesync.codec.ByteWriter")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local ProcessMemory = require("spec.support.ProcessMemory")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Builds one representative packed/scalar message without standalone field strings.
--- @param writer SyncByteWriter Selected concrete-backed writer.
--- @return boolean accepted Whether every whole field was written.
local function writeMessage(writer)
    return writer:reset() and writer:writeBool(true) and writer:writeBits(2, 2)
        and writer:writeUnsigned(16909060, 4) and writer:writeSigned(-1, 1)
        and writer:writeVaruint(300) and writer:writeVarint(-2147483648)
        and writer:writeFloat32(1.5) and writer:writeFloat64(1.5) and writer:writeBytes("\0x")
        and writer:writeUnsigned64(9007199254740992) and writer:writeSigned64(-9007199254740992)
end

for _, kind in ipairs({ "pure", "ffi" }) do
    --- Registers shared output and ownership cases for one actual selected backend.
    --- @return nil
    describe("ByteWriter " .. kind, function()
        local budget, writers, readers

        --- Creates and tracks one writer in the shared finite fixture scope.
        --- @param capacity integer? Output capacity; defaults to 64.
        --- @return SyncByteWriter writer Empty reusable builder.
        local function create(capacity)
            local writer = ByteWriter:new({ budget = budget, capacity = capacity or 64, backend = kind })
            writers[#writers + 1] = writer
            return writer
        end

        --- Reserves enough scope for two small buffers and one reader.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ bytes = 256, items = 256 }) })
            writers, readers = {}, {}
        end)

        --- Disposes only fixture-owned objects and verifies all accounting is reclaimable.
        --- @return nil
        after_each(function()
            for _, writer in ipairs(writers) do writer:dispose() end
            for _, reader in ipairs(readers) do reader:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- A semantic validator cannot publish rejected bytes or mask an earlier failure.
        --- @return nil
        it("rejects semantic values without flushing bits or exposing a successful finalization", function()
            local writer = create(4)
            assert.is_true(writer:writeBytes("old!"))
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBool(true))
            local accepted, reason = writer:reject()
            assert.is_false(accepted)
            assert.equals("invalid_value", reason)
            assert.equals(1, writer:getLength())
            assert.equals(1, writer._pendingBits)
            assert.equals("old!", writer._backend:finish(4))
            assert.is_false(writer:writeUnsigned(1, 1))
            assert.is_nil(writer:finish())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeUnsigned(-1, 1))
            accepted, reason = writer:reject()
            assert.is_false(accepted)
            assert.equals("invalid_unsigned_integer", reason)
            assert.is_true(writer:reset())
            assert.is_true(writer:writeUnsigned(7, 1))
            assert.equals("\7", writer:finish())
            accepted, reason = writer:reject()
            assert.is_false(accepted)
            assert.equals("writer_finished", reason)
            assert.is_nil(writer:finish())
            writer:dispose()
            accepted, reason = writer:reject()
            assert.is_false(accepted)
            assert.equals("writer_closed", reason)
        end)

        --- Raw fragment slices copy exact bytes without an intermediate substring.
        --- @return nil
        it("writes bounded byte slices with atomic validation and capacity checks", function()
            local writer = create(4)
            assert.is_true(writer:writeBool(true))
            assert.is_true(writer:writeBytesSlice("abcdef", 2, 3))
            assert.equals("\1bcd", writer:finish())
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBytesSlice("abc", 4, 0))
            assert.equals("", writer:finish())
            for _, slice in ipairs({ { 0, 1 }, { 1, -1 }, { 4, 1 }, { 1.5, 1 }, { 1, 0 / 0 } }) do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBool(true))
                assert.same({ false, "invalid_byte_slice" }, { writer:writeBytesSlice("abc", slice[1], slice[2]) })
                assert.equals(1, writer:getBitOffset())
            end
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBool(true))
            assert.same({ false, "writer_capacity" }, { writer:writeBytesSlice("abcd", 1, 4) })
            assert.equals(1, writer:getBitOffset())
        end)

        --- Capacity checks are nonreserving and cannot flush bits, reopen output or accept bad lengths.
        --- @return nil
        it("checks complete aligned extents without publishing pending bytes", function()
            local writer = create(4)
            assert.is_true(writer:writeBytes("old!"))
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBool(true))
            assert.is_true(writer:checkCapacity(3))
            assert.is_true(writer:checkCapacity(3))
            assert.equals(1, writer._pendingBits)
            assert.equals("old!", writer._backend:finish(4))
            local accepted, reason = writer:checkCapacity(4)
            assert.is_false(accepted)
            assert.equals("writer_capacity", reason)
            assert.equals(1, writer._pendingBits)
            for _, length in ipairs({ -1, 0.5, math.huge, 0 / 0, "1" }) do
                assert.is_true(writer:reset())
                accepted, reason = writer:checkCapacity(length)
                assert.is_false(accepted)
                assert.equals("invalid_byte_length", reason)
                assert.equals(0, writer:getLength())
            end
            assert.is_true(writer:reset())
            assert.equals("", writer:finish())
            accepted, reason = writer:checkCapacity(0)
            assert.is_false(accepted)
            assert.equals("writer_finished", reason)
            writer:dispose()
            accepted, reason = writer:checkCapacity(0)
            assert.is_false(accepted)
            assert.equals("writer_closed", reason)
        end)

        --- Packed admission does not round a partial byte as though it were already aligned.
        --- @return nil
        it("checks packed extents without flushing bits or accepting malformed counts", function()
            local writer = create(1)
            assert.is_true(writer:writeBool(true))
            assert.is_true(writer:checkBitCapacity(7))
            assert.is_true(writer:checkBitCapacity(7))
            local accepted, reason = writer:checkBitCapacity(8)
            assert.is_false(accepted)
            assert.equals("writer_capacity", reason)
            assert.equals(1, writer:getBitOffset())
            for _, count in ipairs({ -1, 0.5, math.huge, 0 / 0, "1" }) do
                assert.is_true(writer:reset())
                accepted, reason = writer:checkBitCapacity(count)
                assert.is_false(accepted)
                assert.equals("invalid_bit_width", reason)
                assert.equals(0, writer:getLength())
            end
            assert.is_true(writer:reset())
            assert.equals("", writer:finish())
            accepted, reason = writer:checkBitCapacity(0)
            assert.is_false(accepted)
            assert.equals("writer_finished", reason)
            writer:dispose()
            accepted, reason = writer:checkBitCapacity(0)
            assert.is_false(accepted)
            assert.equals("writer_closed", reason)
        end)

        --- Compares asymmetric independent golden bytes as well as a real reader round trip.
        --- @return nil
        it("writes exact packed/scalar golden bytes and freezes one immutable snapshot", function()
            local writer = create()
            assert.is_true(writeMessage(writer))
            local expected = "\5\4\3\2\1\255\172\2\255\255\255\255\15"
                .. "\0\0\192\63\0\0\0\0\0\0\248\63\0x"
                .. "\0\0\0\0\0\0\32\0\0\0\0\0\0\0\224\255"
            assert.equals(#expected, writer:getLength())
            local bytes = writer:finish()
            assert.equals(expected, bytes)
            assert.equals(bytes, writer:finish())
            assert.is_true(writer:ok())
            local reader = ByteReader:new({ budget = budget, maximumBytes = 64 })
            readers[#readers + 1] = reader
            assert.is_true(reader:reset(bytes))
            assert.is_true(reader:readBool())
            assert.equals(2, reader:readBits(2))
            assert.equals(16909060, reader:readUnsigned(4))
            assert.equals(-1, reader:readSigned(1))
            assert.equals(300, reader:readVaruint())
            assert.equals(-2147483648, reader:readVarint())
            assert.equals(1.5, reader:readFloat32())
            assert.equals(1.5, reader:readFloat64())
            assert.equals("\0x", reader:readBytes(2))
            assert.equals(9007199254740992, reader:readUnsigned64())
            assert.equals(-9007199254740992, reader:readSigned64())
            assert.is_true(reader:finish().ok)
            assert.is_true(writer:reset())
            assert.is_true(writer:writeUnsigned(42, 1))
            assert.equals("\42", writer:finish())
            assert.equals(expected, bytes)
        end)

        --- Exercises full-width fields, false values, zero-width constants and padding.
        --- @return nil
        it("packs across bytes and writes exact 48-bit integer boundaries", function()
            local writer = create()
            assert.is_true(writer:writeBits(0, 0))
            assert.is_true(writer:writeBool(false))
            assert.is_true(writer:writeBits(140737488355327, 47))
            assert.equals("\254\255\255\255\255\255", writer:finish())
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBits(1108152157446, 48))
            assert.equals("\6\5\4\3\2\1", writer:finish())
            assert.is_true(writer:reset())
            assert.is_true(writer:writeUnsigned(281474976710655, 6))
            assert.is_true(writer:writeSigned(-140737488355328, 6))
            assert.equals("\255\255\255\255\255\255\0\0\0\0\0\128", writer:finish())
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBool(true))
            assert.equals("\1", writer:finish())
        end)

        --- Refuses a complete field before flushing existing pending bits into capacity.
        --- @return nil
        it("latches overflow without partial field writes and requires reset after finish", function()
            local writer = create(1)
            assert.is_true(writer:writeBits(127, 7))
            local accepted, reason = writer:writeUnsigned(1, 1)
            assert.is_false(accepted)
            assert.equals("writer_capacity", reason)
            assert.equals(1, writer:getLength())
            assert.equals(7, writer._pendingBits)
            local bytes, finishReason = writer:finish()
            assert.is_nil(bytes)
            assert.equals(reason, finishReason)
            assert.is_false(writer:writeBool(false))
            assert.equals(reason, writer:getError())
            assert.is_true(writer:reset())
            assert.is_true(writer:writeUnsigned(7, 1))
            assert.equals("\7", writer:finish())
            assert.is_false(writer:writeUnsigned(8, 1))
            assert.equals("writer_finished", writer:getError())
            assert.is_nil(writer:finish())
            assert.is_true(writer:reset())
            assert.equals("", writer:finish())
        end)

        --- Rejects bad Lua values rather than wrapping, coercing or emitting partial output.
        --- @return nil
        it("rejects malformed, overflowing and nonfinite fields explicitly", function()
            local writer = create()
            for _, value in ipairs({ -1, 256, 1.5, math.huge, 0 / 0, "1", false, {} }) do
                assert.is_true(writer:reset())
                assert.is_false(writer:writeUnsigned(value, 1))
                assert.equals("invalid_unsigned_integer", writer:getError())
                assert.is_nil(writer:finish())
            end
            assert.is_true(writer:reset())
            assert.is_false(writer:writeSigned(128, 1))
            assert.equals("invalid_signed_integer", writer:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeVaruint(4294967296))
            assert.equals("invalid_varuint", writer:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeVarint(-2147483649))
            assert.equals("invalid_varint", writer:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeFloat64(math.huge))
            assert.equals("invalid_float", writer:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeFloat32(math.ldexp(1, 128)))
            assert.equals("float32_overflow", writer:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeBool(1))
            assert.equals("invalid_boolean", writer:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeBits(8, 3))
            assert.equals("invalid_bits", writer:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeBits(0, 49))
            assert.equals("invalid_bit_width", writer:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeBytes({}))
            assert.equals("invalid_bytes", writer:getError())
        end)

        --- Preserves the one-string boundary instead of hiding field string construction.
        --- @return nil
        it("keeps 10000 warmed complete scalar builds below 4 KiB Lua heap before finalization", function()
            local writer = create()
            --- Exercises the real writer/reset/bit/scalar path without final output creation.
            --- @param count integer Fixed number of complete builds.
            --- @return nil
            local function build(count)
                for _ = 1, count do
                    if not writeMessage(writer) or writer:getLength() ~= 43 then error("writer_scalar_mismatch") end
                end
            end
            local ok, growth, residentDelta, peakDelta = AllocationProbe.measure(build, 10000, true)
            assert.is_true(ok)
            assert.is_true(growth <= 4, ("warmed scalar writer grew %.3f KiB; limit 4 KiB"):format(growth))
            assert.is_true(residentDelta <= 8388608, "writer RSS grew above 8 MiB")
            assert.is_true(peakDelta <= 8388608, "writer process high-water grew above 8 MiB")
            assert.equals(43, #writer:finish())
            print(("%s writer probe: 10000 complete builds; %.3f KiB Lua heap; RSS %.3f KiB; high-water %.3f KiB")
                :format(kind, growth, residentDelta / 1024, peakDelta / 1024))
        end)

        --- Measures permitted unique output strings separately, not as zero allocation.
        --- @return nil
        it("bounds finalization of 10000 distinct 64-byte datagrams separately from scalar work", function()
            local writer = create()
            local padding = string.rep("\0", 60)
            --- Builds unique messages whose only intended variable-size allocation is output.
            --- @param count integer Fixed number of distinct finalized messages.
            --- @return nil
            local function finalize(count)
                for index = 1, count do
                    if not writer:reset() or not writer:writeUnsigned(index, 4) or not writer:writeBytes(padding) then
                        error("writer_finalization_build_failed")
                    end
                    local bytes = writer:finish()
                    if not bytes or #bytes ~= 64 or UnsignedLE.decode(bytes, 1, 4) ~= index then
                        error("writer_finalization_bytes_mismatch")
                    end
                end
            end
            assert.is_true(pcall(finalize, 1000))
            ProcessMemory.sample()
            collectgarbage("collect")
            local residentBefore, peakBefore = ProcessMemory.sample()
            collectgarbage("stop")
            local before = collectgarbage("count")
            local ok = pcall(finalize, 10000)
            local growth = collectgarbage("count") - before
            collectgarbage("restart")
            local residentAfter, peakAfter = ProcessMemory.sample()
            assert.is_true(ok)
            assert.is_true(growth * 1024 <= 2444288, "finalization exceeded 10000*(64+128)+512 KiB Lua heap")
            assert.is_true(residentAfter - residentBefore <= 8388608, "finalization RSS grew above 8 MiB")
            assert.is_true(peakAfter - peakBefore <= 8388608, "finalization reported high-water grew above 8 MiB")
            print(("%s finalize probe: 10000 distinct 64-byte messages; %.3f KiB Lua heap; "
                .. "RSS %.3f KiB; high-water %.3f KiB"):format(
                    kind, growth, (residentAfter - residentBefore) / 1024, (peakAfter - peakBefore) / 1024))
        end)

        --- Separates retained lifecycle accounting from message resets and final output.
        --- @return nil
        it("rejects failed construction and releases owned storage only on disposal", function()
            --- Attempts construction beyond the finite shared scope.
            --- @return nil
            local function exhausted()
                create(257)
            end
            assert.has_error(exhausted)
            assert.equals(0, budget:getActiveReservations())
            local writer = create()
            assert.equals(64, budget:getUsage("bytes"))
            assert.is_true(writer:reset())
            assert.equals(64, budget:getUsage("bytes"))
            assert.equals("budget_in_use", budget:dispose().error)
            writer:dispose()
            writer:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.is_false(writer:reset())
            assert.is_false(writer:writeUnsigned(1, 1))
            local bytes, reason = writer:finish()
            assert.is_nil(bytes)
            assert.equals("writer_closed", reason)
        end)
    end)
end
