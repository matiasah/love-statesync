--- Qualifies full-range native compiled fields, frozen modes, independent snapshots and bounded ownership.

local ffi = require("ffi")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")
local ProcessMemory = require("spec.support.ProcessMemory")
local unsignedMaximum = ffi.new("uint64_t", 4294967295) * ffi.new("uint64_t", 4294967296)
    + ffi.new("uint64_t", 4294967295)
local signedMinimum = ffi.cast("int64_t", ffi.new("uint64_t", 2147483648) * 4294967296)
local unsignedBytes, signedBytes = string.rep("\255", 8), string.rep("\0", 7) .. "\128"

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared explicit native binding cases on one actual selected byte backend.
    --- @return nil
    describe("Native compiled format " .. backend, function()
        local budget, compiler, readers, writers, codecs, reservations

        --- Creates and tracks one input owner in a frozen representation.
        --- @param mode "number"|"cdata"? Integer64 mode; defaults to cdata.
        --- @return SyncByteReader reader Uninitialized bounded input owner.
        local function reader(mode)
            local value = Reader:new({ budget = budget, maximumBytes = 128, integer64 = mode or "cdata" })
            readers[#readers + 1] = value
            return value
        end

        --- Creates and tracks one output owner in a frozen representation.
        --- @param mode "number"|"cdata"? Integer64 mode; defaults to cdata.
        --- @return SyncByteWriter writer Empty bounded output owner.
        local function writer(mode)
            local value = Writer:new({ budget = budget, capacity = 128, backend = backend, integer64 = mode or "cdata" })
            writers[#writers + 1] = value
            return value
        end

        --- Compiles and tracks one representation-qualified immutable plan.
        --- @param fields table Ordered qualified field declarations.
        --- @return SyncCompiledCodec codec Tracked independent plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Admits finite owners and their separate native workspaces.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 22000, bytes = 200000 }) })
            compiler = Compiler:new({ budget = budget })
            readers, writers, codecs, reservations = {}, {}, {}, {}
        end)

        --- Retires every plan, byte owner and native scratch admission.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            for _, value in ipairs(readers) do value:dispose() end
            for _, value in ipairs(writers) do value:dispose() end
            assert.is_true(compiler:dispose().ok)
            for _, reservation in ipairs(reservations) do reservation:release() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Numeric and native domains must never share a misleading layout identity.
        --- @return nil
        it("declares immutable full-range native domains with independent signature goldens", function()
            local unsigned, signed = T.nativeUint64(), T.nativeInt64()
            assert.equals("\1\17\8\0\0\0\0\0\0\0", unsigned:getSignature())
            assert.equals("\1\18\8\0\0\0\0\0\0\0", signed:getSignature())
            assert.is_not.equal(T.uint64:getSignature(), unsigned:getSignature())
            assert.is_not.equal(T.int64:getSignature(), signed:getSignature())
            assert.is_true(unsigned:validate(unsignedMaximum))
            assert.is_true(signed:validate(signedMinimum))
            assert.is_false(unsigned:validate(signedMinimum))
            assert.is_false(signed:validate(unsignedMaximum))
            for _, value in ipairs({ 0, "0", false, {}, ffi.new("uint64_t[1]"), ffi.new("double", 0) }) do
                assert.is_false(unsigned:validate(value))
                assert.is_false(signed:validate(value))
            end
            --- Attempts to change the captured signedness of a qualified immutable definition.
            --- @return nil
            assert.has_error(function() unsigned._signed = true end, "native_integer_type_is_immutable")
        end)

        --- Full-range scalars and an explicit trailing nil must survive complete positional dispatch.
        --- @return nil
        it("encodes full-range mixed tuples and preserves snapshots through scratch reuse and retirement", function()
            local input, output = reader(), writer()
            local codec = compile({
                { "flag", T.bool }, { "unsigned", T.nativeUint64() }, { "signed", T.nativeInt64() },
                { "optional", T.optional(T.nativeUint64()) },
            })
            local bytes = "\1" .. unsignedBytes .. signedBytes .. "\0"
            assert.is_true(codec:write(output, true, unsignedMaximum, signedMinimum, nil))
            assert.equals(bytes, output:finish())
            assert.is_true(input:reset(bytes))
            assert.equals(4, select("#", codec:readExact(input)))
            assert.is_true(input:reset(bytes))
            local flag, unsigned, signed, optional = codec:readExact(input)
            assert.is_true(input:ok() and flag and unsigned == unsignedMaximum and signed == signedMinimum)
            assert.is_true(ffi.istype("uint64_t", unsigned))
            assert.is_true(ffi.istype("int64_t", signed))
            assert.is_nil(optional)
            assert.is_true(input:reset(string.rep("\0", 18)))
            local zeroFlag, zeroUnsigned, zeroSigned = codec:readExact(input)
            assert.is_true(input:ok() and zeroFlag == false and zeroUnsigned == 0 and zeroSigned == 0)
            assert.is_true(codec:dispose().ok)
            input:dispose()
            output:dispose()
            assert.is_true(unsigned == unsignedMaximum and signed == signedMinimum)
        end)

        --- A native plan cannot consume or publish even its earlier nonnative fields on mode mismatch.
        --- @return nil
        it("rejects number-mode owners before any compiled prefix or bit cursor progresses", function()
            local input, output = reader("number"), writer("number")
            local native = T.nativeUint64()
            local codec = compile({ { "prefix", T.bool }, { "value", native } })
            local accepted, reason = codec:write(output, true, unsignedMaximum)
            assert.is_false(accepted)
            assert.equals("codec_integer64_mode", reason)
            assert.equals(0, output:getLength())
            assert.is_true(input:reset("\1" .. unsignedBytes))
            assert.equals(0, select("#", codec:readExact(input)))
            assert.equals(1, input:getPosition())
            assert.is_true(input:reset("\1" .. unsignedBytes))
            assert.is_false(codec:skipExact(input))
            assert.equals(1, input:getPosition())
            assert.is_true(output:reset() and output:writeBool(true))
            assert.is_false(native:write(output, unsignedMaximum))
            assert.equals(1, output:getBitOffset())
            assert.is_true(input:reset("\1" .. unsignedBytes))
            assert.is_true(input:readBool())
            assert.is_nil(native:read(input))
            assert.equals(1, input:getBitOffset())
        end)

        --- One frozen byte owner cannot satisfy incompatible scalar modes within the same instance.
        --- @return nil
        it("rejects mixed numeric/native requirements including absent optional children", function()
            for _, pair in ipairs({
                { T.uint64, T.nativeUint64() }, { T.nativeInt64(), T.int64 },
                { T.optional(T.uint64), T.optional(T.nativeInt64()) },
            }) do
                --- Rejects an impossible owner binding at immutable declaration time.
                --- @return nil
                assert.has_error(function()
                    Format:new({ { "first", pair[1] }, { "last", pair[2] } })
                end, "mixed_integer64_requirements")
            end
            local input, output = reader("number"), writer("number")
            local optional = T.optional(T.nativeUint64())
            assert.is_false(optional:write(output, nil))
            assert.equals(0, output:getLength())
            assert.is_true(input:reset("\0"))
            assert.is_nil(optional:read(input))
            assert.is_false(input:ok())
            assert.equals(1, input:getPosition())
        end)

        --- Native signedness/type validation belongs in whole-tuple preflight, not late partial writes.
        --- @return nil
        it("rejects wrong scalar domains before earlier fields mutate the output", function()
            local output = writer()
            local codec = compile({
                { "prefix", T.uint8 }, { "unsigned", T.nativeUint64() }, { "signed", T.nativeInt64() },
            })
            for _, value in ipairs({ 0, unsignedMaximum, ffi.new("int64_t[1]"), false }) do
                assert.is_true(output:reset())
                local accepted, reason = codec:write(output, 9, unsignedMaximum, value)
                assert.is_false(accepted)
                assert.equals("invalid_integer64", reason)
                assert.equals("invalid_value", output:getError())
                assert.equals(0, output:getLength())
            end
        end)

        --- Already materialized native prefixes remain unpublished after later malformed input.
        --- @return nil
        it("suppresses every truncated or badly padded native tuple without throwing", function()
            local input = reader()
            local codec = compile({
                { "flag", T.bool }, { "unsigned", T.nativeUint64() },
                { "optional", T.optional(T.nativeInt64()) },
            })
            local bytes = "\1" .. unsignedBytes .. "\1" .. signedBytes
            for length = 0, #bytes - 1 do
                assert.is_true(input:reset(bytes:sub(1, length)))
                assert.equals(0, select("#", codec:readExact(input)))
                assert.is_false(input:ok())
                assert.is_true(input:reset(bytes:sub(1, length)))
                assert.is_false(codec:skipExact(input))
            end
            assert.is_true(input:reset("\1" .. unsignedBytes .. "\3" .. signedBytes))
            assert.equals(0, select("#", codec:readExact(input)))
            assert.equals("nonzero_padding", input:getError())
            assert.equals(10, input:getPosition())
            assert.equals(0, input:getBitOffset())
        end)

        --- Native representation does not change self-delimiting/exact framing semantics.
        --- @return nil
        it("reads and skips coalesced native instances while exact reads withhold trailing tuples", function()
            local input = reader()
            local codec = compile({ { "unsigned", T.nativeUint64() }, { "signed", T.nativeInt64() } })
            local bytes = unsignedBytes .. signedBytes
            assert.is_true(input:reset(bytes .. bytes))
            local unsigned, signed = codec:read(input)
            assert.is_true(input:ok() and unsigned == unsignedMaximum and signed == signedMinimum)
            assert.equals(17, input:getPosition())
            assert.is_true(codec:skipExact(input))
            assert.is_true(input:reset(bytes .. bytes))
            assert.equals(0, select("#", codec:readExact(input)))
            assert.equals("trailing_input", input:getError())
        end)

        --- Native validation/writes/skips are ordinary reusable work; scalar materialization is separate.
        --- @return nil
        it("keeps 10000 warmed native compiled write/skip cycles below 4 KiB Lua heap", function()
            local input, output = reader(), writer()
            local codec = compile({
                { "flag", T.bool }, { "unsigned", T.nativeUint64() }, { "signed", T.nativeInt64() },
                { "optional", T.optional(T.nativeUint64()) },
            })
            local bytes = "\1" .. unsignedBytes .. signedBytes .. "\1" .. unsignedBytes
            assert.is_true(codec:write(output, true, unsignedMaximum, signedMinimum, unsignedMaximum))
            assert.equals(bytes, output:finish())
            --- Reuses native scratch and actual compiled field methods without allocating decoded scalars.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not output:reset() or not codec:write(output, true, unsignedMaximum, signedMinimum, unsignedMaximum)
                        or output:getLength() ~= 26 or not input:reset(bytes) or not codec:skipExact(input) then
                        error("native_compiled_dispatch_mismatch")
                    end
                end
            end
            local ok, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(ok)
            assert.is_true(growth <= 4, ("compiled native write/skip grew %.3f KiB; limit 4 KiB"):format(growth))
        end)

        --- Includes native scratch/plan construction and independently retained scalar values through retirement.
        --- @return nil
        it("bounds 20000 retained compiled native snapshots and owner retirement", function()
            ProcessMemory.sample()
            collectgarbage("collect")
            local residentBefore, peakBefore = ProcessMemory.sample()
            local before = collectgarbage("count")
            collectgarbage("stop")
            --- Keeps all decoded native values live while changing and retiring their former owners.
            --- @return nil
            local completed, reason = pcall(function()
                local admission = budget:reserve({ items = 20002, bytes = 160016 })
                assert.is_true(admission.ok)
                reservations[#reservations + 1] = admission.value
                local input, output = reader(), writer()
                local codec = compile({ { "unsigned", T.nativeUint64() }, { "signed", T.nativeInt64() } })
                assert.is_true(codec:write(output, unsignedMaximum, signedMinimum))
                local bytes = output:finish()
                local unsigned, signed = {}, {}
                for index = 1, 10000 do
                    if not input:reset(bytes) then error("native_snapshot_reset_failed") end
                    unsigned[index], signed[index] = codec:readExact(input)
                    if not input:ok() or unsigned[index] ~= unsignedMaximum or signed[index] ~= signedMinimum then
                        error("native_snapshot_mismatch")
                    end
                end
                assert.is_true(input:reset(string.rep("\0", 16)))
                local zeroUnsigned, zeroSigned = codec:readExact(input)
                assert.is_true(input:ok() and zeroUnsigned == 0 and zeroSigned == 0)
                assert.is_true(codec:dispose().ok)
                input:dispose()
                output:dispose()
                assert.is_true(unsigned[1] == unsignedMaximum and unsigned[10000] == unsignedMaximum)
                assert.is_true(signed[1] == signedMinimum and signed[10000] == signedMinimum)
                assert.equals(160016, budget:getUsage("bytes"))
            end)
            local growth = collectgarbage("count") - before
            collectgarbage("restart")
            if not completed then error(reason, 0) end
            local residentAfter, peakAfter = ProcessMemory.sample()
            local resident, peak = residentAfter - residentBefore, peakAfter - peakBefore
            print(("%s compiled native construction/20000 retained values/retirement: %.3f KiB Lua heap; RSS %.3f KiB; high-water %.3f KiB")
                :format(backend, growth, resident / 1024, peak / 1024))
            assert.is_true(growth * 1024 <= 1542144, "compiled_native_snapshot_heap_limit")
            assert.is_true(resident <= 8388608, "compiled_native_snapshot_resident_limit")
            assert.is_true(peak <= 8388608, "compiled_native_snapshot_high_water_limit")
        end)
    end)
end
