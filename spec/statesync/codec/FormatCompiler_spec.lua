--- Qualifies real compiled message plans, exact tuple publication and bounded resource lifetimes.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local Result = require("statesync.core.Result")
local Format = require("statesync.codec.Format")
local FormatCodec = require("statesync.codec.FormatCodec")
local Compiler = require("statesync.codec.FormatCompiler")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local AllocationProbe = require("spec.support.AllocationProbe")

local maximumCachedPlans = Limits.bootstrap():get("formatPlanCacheEntries")

--- @class SyncCodecCleanupLogger:SyncNoopLogger
--- @field failDispose boolean Whether to raise an opaque cleanup exception.
--- @field target SyncCompiledCodec|SyncFormatCompiler|nil Borrowed reentrant-retirement target.
--- @field nested SyncResult? Nested retirement rejection.
local CleanupLogger = Class.define("SyncCodecCleanupLogger", NoopLogger)

--- Wraps one actually owned no-output handle with a controlled retirement fault.
--- @return SyncCodecCleanupLogger logger Independently owned fixture.
function CleanupLogger:new()
    local logger = setmetatable(NoopLogger:new({ component = "CodecCleanup" }), self)
    logger.failDispose = true
    return logger
end

--- Exercises cleanup reentrancy, opaque exceptions and eventual real retirement.
--- @return nil
function CleanupLogger:dispose()
    if self.target then
        local target = self.target
        self.target = nil
        self.nested = target:dispose()
    end
    if self.failDispose then error(nil) end
    NoopLogger.dispose(self)
end

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared message and resource cases for one actual output backend.
    --- @return nil
    describe("FormatCompiler " .. backend, function()
        local budget, compiler, compilers, codecs, readers, writers, diagnostics

        --- Compiles and tracks a real admitted primitive plan.
        --- @param fields table Ordered name/type pairs.
        --- @return SyncCompiledCodec codec Tracked independent plan.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Creates and tracks one bounded input with an explicitly chosen representation.
        --- @param mode string? Integer64 representation; defaults to number.
        --- @return SyncByteReader reader Fresh uninitialized input owner.
        local function reader(mode)
            local value = Reader:new({ budget = budget, maximumBytes = 128, integer64 = mode })
            readers[#readers + 1] = value
            return value
        end

        --- Creates and tracks one selected concrete output buffer.
        --- @param capacity integer? Output capacity; defaults to 128.
        --- @param mode string? Integer64 representation; defaults to number.
        --- @return SyncByteWriter writer Empty output owner.
        local function writer(capacity, mode)
            local value = Writer:new({ budget = budget, capacity = capacity or 128, backend = backend, integer64 = mode })
            writers[#writers + 1] = value
            return value
        end

        --- Provides separate finite accounting for compilation, owners and field steps.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            compiler = Compiler:new({ budget = budget })
            compilers, codecs, readers, writers, diagnostics = { compiler }, {}, {}, {}, {}
        end)

        --- Encoding/decoding multiple instances preserves their terminal and header bit barriers.
        --- @return nil
        it("aligns complete instances and decodes only their caller-provided exact slices", function()
            local codec = compile({ { "value", T.bool } })
            local input, output = reader(), writer()
            assert.is_true(output:writeBool(true))
            assert.is_true(codec:write(output, false))
            assert.is_true(codec:write(output, true))
            assert.equals("\1\0\1", output:finish())
            assert.is_true(input:reset("\1\0\1"))
            assert.is_true(input:readBool())
            assert.is_false(codec:read(input))
            assert.is_true(input:ok())
            assert.is_true(codec:read(input))
            assert.is_true(input:finish().ok)
            assert.is_true(input:reset("\1\0\1"))
            assert.is_true(input:readBool())
            assert.is_true(codec:skip(input))
            assert.is_true(codec:skip(input))
            assert.is_true(input:finish().ok)
            assert.is_true(input:reset("\1\0\1"))
            assert.is_true(input:readBool())
            assert.equals(0, select("#", codec:readExact(input)))
            assert.equals("trailing_input", input:getError())
            assert.is_true(input:reset("\3\0"))
            assert.is_true(input:readBool())
            assert.equals(0, select("#", codec:readExact(input)))
            assert.equals("nonzero_padding", input:getError())
        end)

        --- Parent compiler retirement must not invalidate already transferred codec handles.
        --- @return nil
        after_each(function()
            for _, value in ipairs(compilers) do assert.is_true(value:dispose().ok) end
            for _, value in ipairs(codecs) do assert.is_true(value:dispose().ok) end
            for _, value in ipairs(readers) do value:dispose() end
            for _, value in ipairs(writers) do value:dispose() end
            for index = #diagnostics, 1, -1 do diagnostics[index]:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Independently specified bytes include an internal packed run and terminal padding.
        --- @return nil
        it("writes exact bytes and returns the complete typed tuple without a result table", function()
            local codec = compile({
                { "flag", T.bool }, { "count", T.uint16 }, { "delta", T.varint },
                { "fraction", T.float32 }, { "double", T.float64 },
                { "text", T.string8 }, { "binary", T.blob16 }, { "id", T.bytes(2) }, { "last", T.bool },
            })
            assert.equals(codec, FormatCodec.validateRole(codec))
            local input, output = reader(), writer()
            assert.is_true(codec:write(output, false, 513, -1, 1.5, -1.5, "a", "\255\0", "\1\2", true))
            local bytes = "\0\1\2\1\0\0\192\63\0\0\0\0\0\0\248\191\1a\2\0\255\0\1\2\1"
            assert.equals(bytes, output:finish())
            assert.is_true(input:reset(bytes))
            local flag, count, delta, fraction, double, text, binary, id, last = codec:read(input)
            assert.is_false(flag)
            assert.equals(513, count)
            assert.equals(-1, delta)
            assert.equals(1.5, fraction)
            assert.equals(-1.5, double)
            assert.equals("a", text)
            assert.equals("\255\0", binary)
            assert.equals("\1\2", id)
            assert.is_true(last)
            assert.is_true(input:finish().ok)
            assert.is_true(input:reset(bytes))
            assert.equals(9, select("#", codec:read(input)))
            assert.is_true(input:reset(bytes))
            assert.is_true(codec:skip(input))
        end)

        --- A late malformed field, padding or trailing byte cannot leak an earlier valid value.
        --- @return nil
        it("withholds every value on all truncations, malformed suffixes and trailing data", function()
            local codec = compile({ { "prefix", T.uint8 }, { "text", T.string8 }, { "flag", T.bool } })
            local input = reader()
            local bytes = "\7\3abc\1"
            for length = 0, #bytes - 1 do
                assert.is_true(input:reset(bytes, 1, length))
                assert.equals(0, select("#", codec:read(input)))
                local reason = input:getError()
                assert.is_not_nil(reason)
                assert.is_true(input:reset(bytes, 1, length))
                assert.is_false(codec:skipExact(input))
                assert.equals(reason, input:getError())
            end
            for _, case in ipairs({
                { "\7\3abc\129", "nonzero_padding" },
                { "\7\3abc\1x", "trailing_input" },
                { "\7\1\255\1", "invalid_utf8" },
            }) do
                assert.is_true(input:reset(case[1]))
                assert.equals(0, select("#", codec:readExact(input)))
                assert.equals(case[2], input:getError())
                assert.is_true(input:reset(case[1]))
                assert.is_false(codec:skipExact(input))
                assert.equals(case[2], input:getError())
            end
        end)

        --- Whole-instance capacity includes existing bytes/bits and is checked before any field.
        --- @return nil
        it("preflights all values and capacity before changing pending bits or backing bytes", function()
            local codec = compile({ { "a", T.uint16 }, { "b", T.uint16 } })
            local output = writer(4)
            assert.is_true(output:writeBytes("old!"))
            assert.is_true(output:reset())
            assert.is_true(output:writeBool(true))
            local accepted, reason = codec:write(output, 1, 65536)
            assert.is_false(accepted)
            assert.equals("invalid_unsigned_integer", reason)
            assert.equals("invalid_value", output:getError())
            assert.equals(1, output._pendingBits)
            assert.equals("old!", output._backend:finish(4))
            assert.is_true(output:reset())
            assert.is_true(output:writeBool(true))
            accepted, reason = codec:write(output, 1, 2)
            assert.is_false(accepted)
            assert.equals("writer_capacity", reason)
            assert.equals("writer_capacity", output:getError())
            assert.equals(1, output._pendingBits)
            assert.equals(1, output:getLength())
            assert.equals("old!", output._backend:finish(4))
            assert.is_nil(output:finish())
        end)

        --- Empty formats remain zero bytes, but cannot reopen owners or accept extra values.
        --- @return nil
        it("distinguishes empty-message success, empty failures and finalized output", function()
            local codec = compile({})
            local input, output = reader(), writer()
            assert.is_true(codec:validate())
            local valid, index, reason = codec:validate(nil)
            assert.is_false(valid)
            assert.equals(0, index)
            assert.equals("invalid_value_count", reason)
            assert.is_true(codec:write(output))
            assert.equals("", output:finish())
            local accepted
            accepted, reason = codec:write(output)
            assert.is_false(accepted)
            assert.equals("writer_finished", reason)
            assert.is_true(input:reset(""))
            assert.equals(0, select("#", codec:read(input)))
            assert.is_true(input:ok())
            assert.is_true(input:reset("x"))
            assert.equals(0, select("#", codec:readExact(input)))
            assert.equals("trailing_input", input:getError())
            codec:dispose()
            assert.is_true(input:reset(""))
            assert.equals(0, select("#", codec:read(input)))
            assert.equals("invalid_value", input:getError())
            valid, index, reason = codec:validate()
            assert.is_false(valid)
            assert.equals(0, index)
            assert.equals("codec_closed", reason)
        end)

        --- The configured 64-field ceiling must work as an actual positional return list.
        --- @return nil
        it("handles all 64 packed positional fields without losing false values", function()
            local fields, values = {}, {}
            for index = 1, 64 do fields[index], values[index] = { "f" .. index, T.bool }, index % 2 == 0 end
            local codec, input, output = compile(fields), reader(), writer()
            assert.is_true(codec:write(output, unpack(values)))
            local bytes = string.rep("\170", 8)
            assert.equals(bytes, output:finish())
            assert.is_true(input:reset(bytes))
            assert.equals(64, select("#", codec:read(input)))
            assert.is_true(input:reset(bytes))
            assert.same(values, { codec:read(input) })
        end)

        --- Representation constraints are preflighted across the whole plan, not at field two.
        --- @return nil
        it("rejects numeric64/native mismatch before processing earlier valid fields", function()
            local codec = compile({ { "prefix", T.uint8 }, { "integer", T.uint64 } })
            local input, output = reader("cdata"), writer(16, "cdata")
            assert.is_true(codec:validate(7, 0))
            assert.is_true(input:reset("\7\0\0\0\0\0\0\0\0"))
            assert.equals(0, select("#", codec:read(input)))
            assert.equals(1, input:getPosition())
            assert.equals("invalid_value", input:getError())
            assert.is_true(input:reset("\7\0\0\0\0\0\0\0\0"))
            assert.is_false(codec:skip(input))
            assert.equals(1, input:getPosition())
            local accepted, reason = codec:write(output, 7, 0)
            assert.is_false(accepted)
            assert.equals("codec_integer64_mode", reason)
            assert.equals(0, output:getLength())
        end)

        --- Worst-case metadata is not a storage grant; impossible minima refuse compilation.
        --- @return nil
        it("separates intrinsic bounds from current encoded-message capacity", function()
            local text = compile({ { "text", T.string16 } })
            assert.is_true(text:validate(string.rep("a", 65535)))
            local codec = compile({ { "binary", T.blob32 } })
            local valid, index, reason = codec:validate(string.rep("a", 262144))
            assert.is_false(valid)
            assert.equals(0, index)
            assert.equals("codec_message_limit", reason)
            local before = budget:getActiveReservations()
            local impossible = compiler:compile(Format:new({ { "bytes", T.bytes(262144) }, { "end", T.uint8 } }))
            assert.is_false(impossible.ok)
            assert.equals("codec_format_too_large", impossible.error)
            assert.equals(before, budget:getActiveReservations())
        end)

        --- Signature-identical plans share immutable steps but retain independent caller owners.
        --- @return nil
        it("reuses signature plans with independent ownership and explicit admission exhaustion", function()
            local first = compile({ { "a", T.bool } })
            local second = compile({ { "renamed", T.bool } })
            assert.is_not.equal(first, second)
            assert.equals(first:getSignature(), second:getSignature())
            assert.equals(first._first, second._first)
            assert.is_not.equal(first.logger, second.logger)
            assert.is_not.equal(first.logger, compiler.logger)
            local cachedItems = 0
            for index = 1, maximumCachedPlans do
                local entry = compiler._cacheEntries[index]
                if entry then cachedItems = cachedItems + entry.fieldCount + 1 end
            end
            local lock = budget:reserve({
                items = 1024 - budget:getUsage("items") + cachedItems - 2,
            }).value
            local handles = NoopLogger._liveHandles
            local failed = compiler:compile(Format:new({ { "a", T.bool }, { "b", T.bool } }))
            assert.is_false(failed.ok)
            assert.equals("codec_capacity_unavailable", failed.error)
            assert.equals(handles, NoopLogger._liveHandles)
            lock:release()
            assert.is_true(compiler:dispose().ok)
            assert.is_true(first:validate(false))
            local input, output = reader(), writer()
            assert.is_true(first:write(output, false))
            assert.is_true(input:reset(output:finish()))
            assert.is_false(first:read(input))
            assert.is_false(compiler:compile(Format:new({})).ok)
        end)

        --- A cached empty format is distinguished from a cache miss despite its nil plan head.
        --- @return nil
        it("reuses empty-format cache entries without field steps", function()
            local first = compile({})
            local cacheCount = compiler._cacheCount
            local second = compile({})
            assert.is_not.equal(first, second)
            assert.equals(cacheCount, compiler._cacheCount)
            assert.is_nil(first._first)
            assert.is_nil(second._first)
            assert.is_true(compiler:dispose().ok)
            assert.is_true(first:validate())
            assert.is_true(second:validate())
        end)

        --- Cache size is finite and cache retirement leaves transferred plans live.
        --- @return nil
        it("bounds cached signatures and releases cache accounting independently", function()
            local first = compile({ { "width", T.uintBits(1) } })
            for width = 2, maximumCachedPlans + 1 do
                compile({ { "width", T.uintBits(width) } })
            end
            assert.equals(maximumCachedPlans, compiler._cacheCount)
            assert.equals(0, budget:getUsage("bytes"))
            assert.equals(67, budget:getUsage("items"))
            assert.is_true(compiler:dispose().ok)
            assert.equals(34, budget:getUsage("items"))
            assert.equals(0, budget:getUsage("bytes"))

            local output = writer()
            assert.is_true(first:write(output, 1))
            assert.equals("\1", output:finish())
        end)

        --- A cache-operation exception fences and retains an already constructed codec.
        --- @return nil
        it("retains a compiled codec when cache handoff throws", function()
            local original = Compiler._cachePlan
            --- Forces the optional cache handoff to fail after codec construction.
            --- @param _compiler SyncFormatCompiler Compiler owner, ignored.
            --- @param _format SyncFormat Candidate format, ignored.
            --- @param _first SyncCodecField? Built plan head, ignored.
            --- @return nil
            local function failCache(_compiler, _format, _first)
                error("injected_cache_failure")
            end
            Compiler._cachePlan = failCache
            local result = compiler:compile(Format:new({ { "value", T.bool } }))
            Compiler._cachePlan = original

            assert.is_false(result.ok)
            assert.equals("codec_cache_failed", result.error)
            assert.is_true(Class.isInstance(compiler._pendingCodec, FormatCodec))
            assert.equals(2, budget:getActiveReservations())
            assert.equals("compiler_closed", compiler:compile(Format:new({})).error)
            local pending = compiler._pendingCodec
            assert.is_true(compiler:dispose().ok)
            assert.is_nil(pending._reservation)
            assert.equals(0, budget:getActiveReservations())
        end)

        --- A refused cache release is surfaced and fences future compilation for retry.
        --- @return nil
        it("fences cache eviction when its reservation release is refused", function()
            compile({ { "cached", T.bool } })
            local entry
            for index = 1, maximumCachedPlans do
                if compiler._cacheEntries[index] then entry = compiler._cacheEntries[index]; break end
            end
            assert.is_not_nil(entry)
            local lock = budget:reserve({
                items = 1024 - budget:getUsage("items") - 1,
            }).value
            local active = budget:getActiveReservations()
            local original = Budget._release
            local refusedId = entry.reservation._id
            --- Refuses only the selected cache reservation and delegates all other releases.
            --- @param target SyncBudget Accounting scope.
            --- @param id integer Reservation identity.
            --- @return SyncResult result Explicit refusal or original release outcome.
            local function refuseCacheRelease(target, id)
                if target == budget and id == refusedId then return Result.failure("invalid_reservation") end
                return original(target, id)
            end
            Budget._release = refuseCacheRelease
            local callOk, result = pcall(compiler.compile, compiler,
                Format:new({ { "a", T.bool }, { "b", T.bool } }))
            Budget._release = original
            assert.is_true(callOk)
            assert.is_false(result.ok)
            assert.equals("codec_cache_failed", result.error)
            assert.equals(active, budget:getActiveReservations())
            assert.is_true(entry.reservation:isActive())
            assert.equals("compiler_closed", compiler:compile(Format:new({})).error)
            assert.is_true(lock:release().ok)
            assert.is_true(compiler:dispose().ok)
            assert.is_false(entry.reservation:isActive())
        end)

        --- A real finite scope ceiling exercises failure after admission, before handle publication.
        --- @return nil
        it("rolls back plan slots and compiler slots when diagnostic scopes cannot fit", function()
            local parent = NoopLogger:new({ component = string.rep("A", 64) })
            diagnostics[#diagnostics + 1] = parent
            for _, width in ipairs({ 64, 64, 45 }) do
                parent = parent:child(string.rep("A", width))
                diagnostics[#diagnostics + 1] = parent
            end
            local nested = Compiler:new({ budget = budget, logger = parent })
            compilers[#compilers + 1] = nested
            local handles, reservations = NoopLogger._liveHandles, budget:getActiveReservations()
            local result = nested:compile(Format:new({ { "a", T.bool } }))
            assert.is_false(result.ok)
            assert.equals("codec_initialization_failed", result.error)
            assert.equals(reservations, budget:getActiveReservations())
            assert.equals(handles, NoopLogger._liveHandles)
            --- Attempts a compiler child scope that cannot fit, retaining no compiler slot.
            --- @return nil
            assert.has_error(function() Compiler:new({ budget = budget, logger = nested.logger }) end,
                "compiler_initialization_failed")
            assert.equals(reservations, budget:getActiveReservations())
            assert.equals(handles, NoopLogger._liveHandles)
        end)

        --- Retryable failures must retain accounting, close operations and reject cleanup recursion.
        --- @return nil
        it("quarantines cleanup faults without releasing live plan or compiler accounting", function()
            local codec = compile({ { "a", T.bool }, { "b", T.uint16 } })
            for _, owner in ipairs({ codec, compiler }) do
                owner.logger:dispose()
                local logger = CleanupLogger:new()
                diagnostics[#diagnostics + 1] = logger
                owner.logger, logger.target = logger, owner
                local before = budget:getUsage("items")
                local result = owner:dispose()
                logger.failDispose = false
                assert.is_false(result.ok)
                assert.equals(owner == codec and "codec_dispose_failed" or "compiler_dispose_failed", result.error)
                assert.equals(owner == codec and "codec_in_use" or "compiler_in_use", logger.nested.error)
                assert.equals(before, budget:getUsage("items"))
                if owner == codec then
                    local valid, _, reason = codec:validate(false, 1)
                    assert.is_false(valid)
                    assert.equals("codec_closed", reason)
                else
                    assert.equals("compiler_closed", compiler:compile(Format:new({})).error)
                end
                assert.is_true(owner:dispose().ok)
                assert.equals(before - (owner == codec and 3 or 4), budget:getUsage("items"))
            end
        end)

        --- Measures actual compiled positional read/write/skip, not a standalone-helper proxy.
        --- @return nil
        it("keeps 10000 complete compiled dispatch cycles below 4 KiB Lua heap", function()
            local codec = compile({
                { "a", T.bool }, { "b", T.uint16 }, { "c", T.varint }, { "d", T.float64 },
                { "e", T.uint64 }, { "f", T.int64 }, { "g", T.bool },
            })
            local input, output = reader(), writer()
            local bytes = "\0\1\2\1\0\0\0\0\0\0\248\63"
                .. "\0\0\0\0\0\0\32\0\0\0\0\0\0\0\224\255\1"
            --- Reuses one numeric message and checks exact positional values every iteration.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not output:reset() or not codec:write(output, false, 513, -1, 1.5,
                        9007199254740992, -9007199254740992, true) or output:getLength() ~= #bytes then
                        error("compiled_write_failed")
                    end
                    if not input:reset(bytes) then error("compiled_reset_failed") end
                    local a, b, c, d, e, f, g = codec:read(input)
                    if a ~= false or b ~= 513 or c ~= -1 or d ~= 1.5 or e ~= 9007199254740992
                        or f ~= -9007199254740992 or g ~= true then error("compiled_read_failed") end
                    if not input:reset(bytes) or not codec:skip(input) then error("compiled_skip_failed") end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4, ("compiled dispatch grew %.3f KiB; limit 4 KiB"):format(growth))
        end)
    end)
end
