--- Qualifies bounded named compositions, canonical identity and allocation behavior.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local WireType = require("statesync.codec.WireType")
local AllocationProbe = require("spec.support.AllocationProbe")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared named-composition cases for one concrete byte backend.
    --- @return nil
    describe("Named wire types " .. backend, function()
        local budget, compiler, codecs, readers, writers

        --- Compiles and tracks one immutable named type.
        --- @param fields table Ordered name/type pairs.
        --- @return SyncCompiledCodec codec Tracked caller-owned codec.
        local function compile(fields)
            local result = compiler:compile(Format:new(fields))
            assert.is_true(result.ok)
            codecs[#codecs + 1] = result.value
            return result.value
        end

        --- Creates bounded fixture owners and retires all acquired resources.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 64, bytes = 64 }) })
            compiler = Compiler:new({ budget = budget })
            codecs, readers, writers = {}, {}, {}
        end)

        --- Disposes every caller-owned codec and I/O owner after each case.
        --- @return nil
        after_each(function()
            for _, codec in ipairs(codecs) do assert.is_true(codec:dispose().ok) end
            for _, reader in ipairs(readers) do reader:dispose() end
            for _, writer in ipairs(writers) do writer:dispose() end
            assert.is_true(compiler:dispose().ok)
            assert.is_true(budget:dispose().ok)
        end)

        --- Captures semantic names while preserving the child's wire behavior and bounds.
        --- @return nil
        it("retains child validation, bounds, alignment and exact encoding", function()
            local child = T.struct({ { "x", T.uint8 }, { "active", T.bool } })
            local named = T.named("Pose", child)
            assert.is_true(WireType.isQualified(named))
            assert.equals(child:getNestingDepth() + 1, named:getNestingDepth())
            assert.equals(child:getMaximumDecodedItems(), named:getMaximumDecodedItems())
            assert.equals(child:isByteAligned(), named:isByteAligned())
            local childMin, childMax = child:getBitBounds()
            local namedMin, namedMax = named:getBitBounds()
            assert.equals(childMin, namedMin)
            assert.equals(childMax, namedMax)
            assert.is_false(named:validate({ x = 256, active = true }))

            local codec = compile({ { "pose", named } })
            local writer = Writer:new({ budget = budget, capacity = 8, backend = backend })
            local reader = Reader:new({ budget = budget, maximumBytes = 8 })
            writers[#writers + 1], readers[#readers + 1] = writer, reader
            local value = { x = 9, active = true }
            assert.is_true(codec:write(writer, value))
            local bytes = writer:finish()
            assert.equals("\9\1", bytes)
            assert.is_true(reader:reset(bytes))
            local decoded = codec:readExact(reader)
            assert.same(value, decoded)
            assert.is_true(reader:reset(bytes))
            assert.is_true(codec:skipExact(reader))
        end)

        --- Names and child descriptors produce distinct immutable layout signatures.
        --- @return nil
        it("includes the semantic name and child signature in its identity", function()
            local child = T.uint16
            local named = T.named("EntityId", child)
            local otherName = T.named("ActorId", child)
            local otherChild = T.named("EntityId", T.uint32)
            assert.is_false(rawequal(named, child))
            assert.is_false(named:getSignature() == child:getSignature())
            assert.is_false(named:getSignature() == otherName:getSignature())
            assert.is_false(named:getSignature() == otherChild:getSignature())
        end)

        --- Rejects malformed names, unqualified children and compositions beyond the common depth limit.
        --- @return nil
        it("bounds and validates names and nested compositions", function()
            for _, name in ipairs({ "", "1bad", "contains space", string.rep("x", 65) }) do
                assert.has_error(function() T.named(name, T.bool) end, "invalid_named_type_name")
            end
            assert.has_error(function() T.named("Unknown", {}) end, "unqualified_named_type")

            local nested = T.bool
            for index = 1, Limits.bootstrap():get("codecTypeDepth") do
                nested = T.named("Layer" .. index, nested)
            end
            assert.equals(Limits.bootstrap():get("codecTypeDepth"), nested:getNestingDepth())
            assert.has_error(function() T.named("TooDeep", nested) end, "codec_type_depth_limit")
            local ok = pcall(function() nested._inner = T.uint8 end)
            assert.is_false(ok)
        end)

        --- A protected-metatable label must not make an unrelated value a qualified declaration.
        --- @return nil
        it("rejects forged builtin and named type identities before reading their fields", function()
            local declarations = {
                T.bool, T.enum({ "a", "b" }), T.flags({ "a" }), T.fixed(0, 1, 1),
                T.array(T.bool, 1), T.struct({ { "value", T.bool } }),
                T.optional(T.bool), T.named("Real", T.bool),
            }
            if jit then declarations[#declarations + 1] = T.nativeUint64() end
            for _, declaration in ipairs(declarations) do
                local reads = 0
                local fake = setmetatable({}, {
                    __metatable = getmetatable(declaration),
                    --- Records any attempted candidate field access.
                    --- @return nil
                    __index = function()
                        reads = reads + 1
                        error("unqualified_type_was_read")
                    end,
                })
                assert.is_false(WireType.isQualified(fake))
                assert.has_error(function() Format:new({ { "value", fake } }) end, "unqualified_format_type")
                assert.equals(0, reads)
            end
        end)

        --- Qualification must not keep an otherwise unreachable declaration alive.
        --- @return nil
        it("allows qualified declarations to be collected when no caller retains them", function()
            local witness = setmetatable({}, { __mode = "v" })
            do
                local temporary = T.named("Temporary", T.array(T.bool, 2))
                witness[1] = temporary
                assert.is_true(WireType.isQualified(temporary))
            end
            collectgarbage("collect")
            collectgarbage("collect")
            assert.is_nil(witness[1])
        end)

        --- Delegating aliases keep warmed compiled writes and validating skips allocation-bounded.
        --- @return nil
        it("keeps 10000 compiled alias write and skip cycles below 4 KiB Lua heap", function()
            local codec = compile({ { "value", T.named("Counter", T.uint16) } })
            local writer = Writer:new({ budget = budget, capacity = 2, backend = backend })
            local reader = Reader:new({ budget = budget, maximumBytes = 2 })
            writers[#writers + 1], readers[#readers + 1] = writer, reader
            local bytes = "\1\2"
            --- Reuses one fixed message while exercising real compiled alias dispatch.
            --- @param count integer Fixed complete-message iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not codec:write(writer, 513) then
                        error("named_compiled_write_failed")
                    end
                    if not reader:reset(bytes) or not codec:skip(reader) then
                        error("named_compiled_skip_failed")
                    end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4,
                ("named compiled dispatch grew %.3f KiB; limit 4 KiB"):format(growth))
            assert.equals(bytes, writer:finish())
        end)
    end)
end
