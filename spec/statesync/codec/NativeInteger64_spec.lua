--- Exercises explicit full-range native integer ownership and both real byte-storage choices.

local ffi = require("ffi")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteReader = require("statesync.codec.ByteReader")
local ByteWriter = require("statesync.codec.ByteWriter")
local NativeInteger64 = require("statesync.codec.backend.NativeInteger64")
local UnsignedLE = require("statesync.codec.UnsignedLE")
local ProcessMemory = require("spec.support.ProcessMemory")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Constructs an independent native scalar reference from explicit little-endian words.
--- @param low integer Unsigned low word.
--- @param high integer Unsigned high word.
--- @param signed boolean Whether to return a signed scalar.
--- @return ffi.cdata* value Native scalar snapshot, not its temporary union.
local function nativeValue(low, high, signed)
    local union = ffi.new("union { int64_t signedValue; uint64_t unsignedValue; unsigned char bytes[8]; }")
    local bytes = UnsignedLE.encode(low, 4) .. UnsignedLE.encode(high, 4)
    ffi.copy(union.bytes, ffi.abi("le") and bytes or bytes:reverse(), 8)
    if signed then return union.signedValue end
    return union.unsignedValue
end

for _, kind in ipairs({ "pure", "ffi" }) do
    --- Registers native-representation tests independently of selected byte storage.
    --- @return nil
    describe("Native integer64 " .. kind, function()
        local budget, owners, reservations

        --- Creates and tracks one frozen full-range reader.
        --- @return SyncByteReader reader Uninitialized native-mode reader.
        local function createReader()
            local reader = ByteReader:new({ budget = budget, maximumBytes = 64, integer64 = "cdata" })
            owners[#owners + 1] = reader
            return reader
        end

        --- Creates and tracks one frozen full-range writer.
        --- @return SyncByteWriter writer Empty native-mode writer.
        local function createWriter()
            local writer = ByteWriter:new({ budget = budget, capacity = 64, backend = kind, integer64 = "cdata" })
            owners[#owners + 1] = writer
            return writer
        end

        --- Admits explicit decoded scalar retention separately from reusable workspaces.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ bytes = 262144, items = 65536 }) })
            owners, reservations = {}, {}
        end)

        --- Retires all test-owned objects before their borrowed parent.
        --- @return nil
        after_each(function()
            for _, owner in ipairs(owners) do owner:dispose() end
            for _, reservation in ipairs(reservations) do reservation:release() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Confirms full extrema, exact scalar types and independence from reused scratch.
        --- @return nil
        it("round trips full unsigned/signed extrema without Lua-number reconstruction", function()
            local reader, writer = createReader(), createWriter()
            local maximum = nativeValue(4294967295, 4294967295, false)
            local minimum = nativeValue(0, 2147483648, true)
            local signedMaximum = nativeValue(4294967295, 2147483647, true)
            assert.is_true(writer:writeBool(true))
            assert.is_true(writer:writeUnsigned64(maximum))
            assert.is_true(writer:writeSigned64(minimum))
            assert.is_true(writer:writeSigned64(signedMaximum))
            assert.is_true(writer:writeUnsigned64(nativeValue(1, 2097152, false)))
            local expected = "\1" .. string.rep("\255", 8) .. "\0\0\0\0\0\0\0\128"
                .. "\255\255\255\255\255\255\255\127\1\0\0\0\0\0\32\0"
            assert.equals(expected, writer:finish())
            assert.is_true(reader:reset(expected))
            assert.is_true(reader:readBool())
            local first = reader:readUnsigned64()
            assert.is_true(ffi.istype("uint64_t", first))
            assert.is_true(first == maximum)
            local second = reader:readSigned64()
            assert.is_true(ffi.istype("int64_t", second))
            assert.is_true(second == minimum)
            assert.is_true(reader:readSigned64() == signedMaximum)
            assert.is_true(reader:readUnsigned64() == nativeValue(1, 2097152, false))
            assert.is_true(reader:finish().ok)
            assert.is_true(reader:reset(expected))
            assert.is_true(reader:readBool())
            assert.is_true(reader:skipUnsigned64())
            assert.is_true(reader:skipSigned64())
            assert.is_true(reader:skipSigned64())
            assert.is_true(reader:skipUnsigned64())
            assert.is_true(reader:finish().ok)
            reader:dispose()
            writer:dispose()
            assert.is_true(first == maximum)
            assert.is_true(second == minimum)
            assert.equals(0, budget:getUsage("bytes"))
        end)

        --- Validating native skips must not allocate the explicitly allocating read values.
        --- @return nil
        it("keeps 10000 complete native validating-skip cycles below 4 KiB Lua heap", function()
            local reader = createReader()
            local bytes = string.rep("\255", 8) .. "\0\0\0\0\0\0\0\128"
            --- Validates exact full-domain fields without returning any cdata.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function skip(count)
                for _ = 1, count do
                    if not reader:reset(bytes) or not reader:skipUnsigned64() or not reader:skipSigned64()
                        or not reader:finish().ok then error("native_integer_skip_mismatch") end
                end
            end
            local ok, growth = AllocationProbe.measure(skip, 10000)
            assert.is_true(ok)
            assert.is_true(growth <= 4, ("native validating skip grew %.3f KiB; limit 4 KiB"):format(growth))
            print(("%s native64 skip: 10000 cycles; %.3f KiB Lua heap; limit 4 KiB"):format(kind, growth))
            assert.is_true(reader:reset(bytes, 1, 7))
            assert.is_nil(reader:skipUnsigned64())
            assert.equals("truncated_input", reader:getError())
            assert.equals(1, reader:getPosition())
        end)

        --- Rejects implicit double conversions, wrong signedness and pointer/array impostors.
        --- @return nil
        it("requires the declared exact scalar type and preserves complete-field boundaries", function()
            local writer, reader = createWriter(), createReader()
            for _, value in ipairs({ 1, "1", false, {}, ffi.new("uint32_t", 1), ffi.new("uint64_t[1]") }) do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBool(true))
                assert.is_false(writer:writeUnsigned64(value))
                assert.equals("invalid_integer64", writer:getError())
                assert.equals(1, writer._pendingBits)
                assert.is_nil(writer:finish())
            end
            assert.is_true(writer:reset())
            assert.is_false(writer:writeUnsigned64(nativeValue(1, 0, true)))
            assert.is_true(writer:reset())
            assert.is_false(writer:writeSigned64(nativeValue(1, 0, false)))
            assert.is_true(reader:reset(string.rep("\255", 8), 1, 7))
            assert.is_nil(reader:readUnsigned64())
            assert.equals("truncated_input", reader:getError())
            assert.equals(1, reader:getPosition())
            writer:dispose()
            reader:dispose()
            assert.is_false(writer:writeUnsigned64(nativeValue(0, 0, false)))
            assert.equals("writer_closed", writer:getError())
            assert.is_nil(reader:readSigned64())
            assert.equals("reader_closed", reader:finish().error)
        end)

        --- Checks native construction rollback without silently changing representation/backend.
        --- @return nil
        it("rolls back owners when the additional native workspace cannot be admitted", function()
            local small = Budget:new({ limits = Limits:new({ bytes = 64, items = 64 }) })
            --- Attempts a reader whose extra native workspace exceeds its finite parent.
            --- @return nil
            assert.has_error(function()
                ByteReader:new({ budget = small, maximumBytes = 64, integer64 = "cdata" })
            end, "reader_initialization_failed")
            assert.equals(0, small:getUsage("bytes"))
            assert.equals(0, small:getActiveReservations())
            --- Attempts a writer whose byte storage leaves no room for its native workspace.
            --- @return nil
            assert.has_error(function()
                ByteWriter:new({ budget = small, capacity = 64, backend = kind, integer64 = "cdata" })
            end, "writer_initialization_failed")
            assert.equals(0, small:getUsage("bytes"))
            assert.equals(0, small:getActiveReservations())
            assert.is_true(small:dispose().ok)
        end)

        --- Separates reusable native write storage from explicitly allocating decode values.
        --- @return nil
        it("keeps 10000 warmed native scalar builds below 4 KiB Lua heap", function()
            local writer = createWriter()
            local maximum, minimum = nativeValue(4294967295, 4294967295, false), nativeValue(0, 2147483648, true)
            --- Reuses caller-owned immutable cdata inputs without constructing output snapshots.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function build(count)
                for _ = 1, count do
                    if not writer:reset() or not writer:writeUnsigned64(maximum) or not writer:writeSigned64(minimum)
                        or writer:getLength() ~= 16 then error("native_integer_build_mismatch") end
                end
            end
            local ok, growth, residentDelta, peakDelta = AllocationProbe.measure(build, 10000, true)
            assert.is_true(ok)
            assert.is_true(growth <= 4, ("native writer grew %.3f KiB; limit 4 KiB"):format(growth))
            assert.is_true(residentDelta <= 8388608, "native writer RSS grew above 8 MiB")
            assert.is_true(peakDelta <= 8388608, "native writer high-water grew above 8 MiB")
            print(("%s native64 writer: 10000 builds; %.3f KiB Lua heap; RSS %.3f KiB; high-water %.3f KiB")
                :format(kind, growth, residentDelta / 1024, peakDelta / 1024))
        end)

        --- Retains real returned scalar snapshots so decoder allocation is not hidden.
        --- @return nil
        it("bounds explicitly allocating native decode snapshots separately", function()
            local reader = createReader()
            local admission = budget:reserve({ items = 20002, bytes = 160016 })
            assert.is_true(admission.ok)
            reservations[#reservations + 1] = admission.value
            local outputs = {}
            for index = 1, 20000 do outputs[index] = false end
            local bytes = string.rep("\255", 8) .. "\0\0\0\0\0\0\0\128"
            --- Retains both exact typed scalar snapshots from every complete decode.
            --- @param count integer Fixed two-field message count.
            --- @return nil
            local function decode(count)
                for index = 1, count do
                    if not reader:reset(bytes) then error("native_integer_reset_mismatch") end
                    outputs[index * 2 - 1], outputs[index * 2] = reader:readUnsigned64(), reader:readSigned64()
                    if not reader:finish().ok then error("native_integer_decode_mismatch") end
                end
            end
            for _ = 1, 3 do assert.is_true(pcall(decode, 10000)) end
            for index = 1, 20000 do outputs[index] = false end
            ProcessMemory.sample()
            collectgarbage("collect")
            local residentBefore, peakBefore = ProcessMemory.sample()
            collectgarbage("stop")
            local before = collectgarbage("count")
            local ok = pcall(decode, 10000)
            local growth = (collectgarbage("count") - before) * 1024
            collectgarbage("restart")
            local residentAfter, peakAfter = ProcessMemory.sample()
            assert.is_true(ok)
            assert.is_true(growth <= 1542144, "native decoded scalar snapshots exceeded fixed 1542144-byte heap ceiling")
            assert.is_true(residentAfter - residentBefore <= 8388608, "native decode RSS grew above 8 MiB")
            assert.is_true(peakAfter - peakBefore <= 8388608, "native decode high-water grew above 8 MiB")
            local maximum, minimum = nativeValue(4294967295, 4294967295, false), nativeValue(0, 2147483648, true)
            for index = 1, 10000 do
                assert.is_true(ffi.istype("uint64_t", outputs[index * 2 - 1]))
                assert.is_true(ffi.istype("int64_t", outputs[index * 2]))
                assert.is_true(outputs[index * 2 - 1] == maximum)
                assert.is_true(outputs[index * 2] == minimum)
                outputs[index * 2 - 1], outputs[index * 2] = false, false
            end
            admission.value:release()
            print(("%s native64 decode: 20000 retained scalars; %.3f KiB Lua heap; RSS %.3f KiB; high-water %.3f KiB")
                :format(kind, growth / 1024, (residentAfter - residentBefore) / 1024, (peakAfter - peakBefore) / 1024))
        end)
    end)
end

--- Registers direct workspace validation and retirement without an enclosing byte owner.
--- @return nil
describe("Native integer64 workspace", function()
    --- Does not leak mutable storage or let disposal silently become numeric fallback.
    --- @return nil
    it("validates words/modes and closes explicitly while scalar snapshots survive", function()
        local budget = Budget:new({ limits = Limits:new({ bytes = 8, items = 1 }) })
        local owner = NativeInteger64:new({ budget = budget })
        local saved = owner:join(4294967295, 4294967295)
        local value, reason = owner:join(-1, 0)
        assert.is_nil(value)
        assert.equals("invalid_integer_word", reason)
        value, reason = owner:join(0, 0, 1)
        assert.is_nil(value)
        assert.equals("invalid_integer_mode", reason)
        local low, high
        low, high, reason = owner:split(saved, 1)
        assert.is_nil(low)
        assert.is_nil(high)
        assert.equals("invalid_integer_mode", reason)
        assert.equals(8, budget:getUsage("bytes"))
        owner:dispose()
        owner:dispose()
        value, reason = owner:join(0, 0)
        assert.is_nil(value)
        assert.equals("integer64_closed", reason)
        low, high, reason = owner:split(saved)
        assert.is_nil(low)
        assert.is_nil(high)
        assert.equals("integer64_closed", reason)
        assert.is_true(saved == nativeValue(4294967295, 4294967295, false))
        assert.is_true(budget:dispose().ok)
    end)
end)
