--- Qualifies real 256-KiB storage/message boundaries, binary overhead and bounded retained snapshots.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local ProcessMemory = require("spec.support.ProcessMemory")
local capacity = 262144

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared large-profile cases on one actual selected byte backend.
    --- @return nil
    describe("Large codec profile " .. backend, function()
        local budget, compiler, readers, writers, codecs

        --- Creates and tracks one full-size reader/writer pair with independent input/output admission.
        --- @return SyncByteReader reader Uninitialized bounded input owner.
        --- @return SyncByteWriter writer Empty full-size output owner.
        local function owners()
            local reader = Reader:new({ budget = budget, maximumBytes = capacity })
            local writer = Writer:new({ budget = budget, capacity = capacity, backend = backend })
            readers[#readers + 1], writers[#writers + 1] = reader, writer
            return reader, writer
        end

        --- Compiles and tracks a large immutable format without granting additional payload storage.
        --- @param fields table Ordered qualified field declarations.
        --- @return SyncCompiledCodec codec Tracked independent plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Admits one full-size byte pair and a finite number of cold plan fields.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = capacity + 32, bytes = capacity * 2 }) })
            compiler = Compiler:new({ budget = budget })
            readers, writers, codecs = {}, {}, {}
        end)

        --- Retires every fixture-owned admission, including manually retired snapshot owners.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            for _, reader in ipairs(readers) do reader:dispose() end
            for _, writer in ipairs(writers) do writer:dispose() end
            assert.is_true(compiler:dispose().ok)
            assert.is_true(budget:dispose().ok)
        end)

        --- A full raw message must fit exactly while the next byte is rejected without implicit growth.
        --- @return nil
        it("encodes and validates a complete 256-KiB raw instance with exact accounting", function()
            local reader, writer = owners()
            local codec = compile({ { "value", T.bytes(capacity) } })
            local payload = "\1" .. string.rep("\255\0", 131071) .. "\2"
            assert.equals(capacity, #payload)
            assert.is_true(codec:write(writer, payload))
            local bytes = writer:finish()
            assert.is_true(bytes == payload)
            assert.equals(capacity * 2, budget:getUsage("bytes"))
            assert.equals(capacity + 4, budget:getUsage("items"))
            assert.is_true(reader:reset(bytes))
            assert.is_true(codec:readExact(reader) == payload)
            assert.is_true(reader:ok())
            assert.is_true(reader:reset(bytes))
            assert.is_true(codec:skipExact(reader))
            local impossible = compiler:compile(Format:new({ { "value", T.bytes(capacity) }, { "extra", T.bool } }))
            assert.is_false(impossible.ok)
            assert.equals("codec_format_too_large", impossible.error)
            assert.equals(capacity + 4, budget:getUsage("items"))
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBytes(payload))
            assert.is_false(writer:writeBool(true))
            assert.equals("writer_capacity", writer:getError())
        end)

        --- The binary declaration maximum is separate from the complete message including its prefix.
        --- @return nil
        it("fits 262140 binary bytes plus the exact four-byte prefix and no more", function()
            local reader, writer = owners()
            local codec = compile({ { "value", T.blob32 } })
            local payload = string.rep("\255\0", 131070)
            assert.equals("\1\9\4\0\0\0\0\0\4\0", T.blob32:getSignature())
            assert.is_true(codec:write(writer, payload))
            local bytes = writer:finish()
            assert.equals(capacity, #bytes)
            assert.equals("\252\255\3\0", bytes:sub(1, 4))
            assert.is_true(bytes:sub(5) == payload)
            assert.is_true(reader:reset(bytes))
            assert.is_true(codec:readExact(reader) == payload)
            assert.is_true(reader:ok())
            assert.is_true(reader:reset(bytes))
            assert.is_true(codec:skipExact(reader))
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBool(true))
            local before = writer._backend:finish(1)
            assert.is_false(codec:write(writer, payload))
            assert.equals("writer_capacity", writer:getError())
            assert.equals(1, writer:getBitOffset())
            assert.equals(before, writer._backend:finish(1))
            assert.is_true(writer:reset())
            assert.is_false(codec:write(writer, payload .. "\0"))
            assert.equals(0, writer:getLength())
        end)

        --- Intrinsic binary maxima never bypass message, slice or construction ceilings.
        --- @return nil
        it("rejects oversized values, wire claims and owner declarations before progress", function()
            local reader, writer = owners()
            local codec = compile({ { "value", T.blob32 } })
            local payload = string.rep("\255", capacity)
            assert.is_true(T.blob32:validate(payload))
            assert.is_false(codec:validate(payload))
            assert.is_false(codec:write(writer, payload))
            assert.equals(0, writer:getLength())
            assert.is_true(reader:reset("\1\0\4\0"))
            assert.is_nil(reader:readBlob(4, capacity))
            assert.equals("blob_too_long", reader:getError())
            assert.equals(1, reader:getPosition())
            assert.is_true(reader:reset("\0\0\4\0"))
            assert.is_nil(reader:skipBlob(4, capacity))
            assert.equals("truncated_input", reader:getError())
            assert.equals(1, reader:getPosition())
            local reservations = budget:getActiveReservations()
            --- Rejects an over-ceiling input owner before it retains any new admission.
            --- @return nil
            assert.has_error(function() Reader:new({ budget = budget, maximumBytes = capacity + 1 }) end)
            --- Rejects an over-ceiling output owner before it retains any new admission.
            --- @return nil
            assert.has_error(function() Writer:new({ budget = budget, capacity = capacity + 1, backend = backend }) end)
            assert.equals(reservations, budget:getActiveReservations())
        end)

        --- Cold storage and intentionally retained distinct snapshots have a separate finite footprint gate.
        --- @return nil
        it("bounds two distinct maximum binary snapshots through owner retirement within 8 MiB", function()
            ProcessMemory.sample()
            collectgarbage("collect")
            local residentBefore, peakBefore = ProcessMemory.sample()
            local before = collectgarbage("count")
            collectgarbage("stop")
            --- Exercises real allocation/copy/dispatch while keeping collection disabled through retirement.
            --- @return nil
            local completed, reason = pcall(function()
                local reader, writer = owners()
                local codec = compile({ { "value", T.blob32 } })
                local snapshots, decoded = {}, {}
                for index = 1, 2 do
                    local payload = string.char(index) .. string.rep("\165", capacity - 5)
                    assert.is_true(writer:reset())
                    assert.is_true(codec:write(writer, payload))
                    snapshots[index] = writer:finish()
                    assert.is_true(reader:reset(snapshots[index]))
                    decoded[index] = codec:readExact(reader)
                    assert.is_true(reader:ok() and decoded[index] == payload)
                    assert.is_true(reader:reset(snapshots[index]))
                    assert.is_true(codec:skipExact(reader))
                end
                assert.is_true(snapshots[1] ~= snapshots[2])
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBytes("\9"))
                assert.equals("\9", writer:finish())
                assert.is_true(codec:dispose().ok)
                reader:dispose()
                writer:dispose()
                for index = 1, 2 do
                    assert.equals(capacity, #snapshots[index])
                    assert.equals(index, snapshots[index]:byte(5))
                    assert.equals(capacity - 4, #decoded[index])
                    assert.equals(index, decoded[index]:byte(1))
                end
                assert.equals(0, budget:getUsage("bytes"))
            end)
            local growth = collectgarbage("count") - before
            collectgarbage("restart")
            if not completed then error(reason, 0) end
            local residentAfter, peakAfter = ProcessMemory.sample()
            local resident, peak = residentAfter - residentBefore, peakAfter - peakBefore
            print(("%s 256-KiB cold profile/two snapshots: %.3f KiB Lua heap; RSS %.3f KiB; high-water %.3f KiB; limits 8 MiB")
                :format(backend, growth, resident / 1024, peak / 1024))
            assert.is_true(growth <= 8192, "large_profile_lua_heap_limit")
            assert.is_true(resident <= 8388608, "large_profile_resident_limit")
            assert.is_true(peak <= 8388608, "large_profile_high_water_limit")
        end)
    end)
end
