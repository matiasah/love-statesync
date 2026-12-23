--- Proves bounded binary prefixes, exact storage accounting and read/skip parity.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteReader = require("statesync.codec.ByteReader")
local ByteWriter = require("statesync.codec.ByteWriter")
local AllocationProbe = require("spec.support.AllocationProbe")

for _, kind in ipairs({ "pure", "ffi" }) do
    --- Registers shared binary-field cases against one actual byte-storage implementation.
    --- @return nil
    describe("Blob fields " .. kind, function()
        local budget, readers, writers

        --- Creates and tracks one bounded input owner.
        --- @param maximum integer? Whole input bound; defaults to 128.
        --- @return SyncByteReader reader Uninitialized reader.
        local function createReader(maximum)
            local reader = ByteReader:new({ budget = budget, maximumBytes = maximum or 128 })
            readers[#readers + 1] = reader
            return reader
        end

        --- Creates and tracks one concrete-backed fixed writer.
        --- @param capacity integer? Fixed buffer bytes; defaults to 64.
        --- @return SyncByteWriter writer Empty writer.
        local function createWriter(capacity)
            local writer = ByteWriter:new({ budget = budget, capacity = capacity or 64, backend = kind })
            writers[#writers + 1] = writer
            return writer
        end

        --- Reserves finite capacity for the largest paired boundary fixture.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ bytes = 262144, items = 65537 }) })
            readers, writers = {}, {}
        end)

        --- Releases only fixture-owned resources and verifies accounting reclamation.
        --- @return nil
        after_each(function()
            for _, reader in ipairs(readers) do reader:dispose() end
            for _, writer in ipairs(writers) do writer:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Binary snapshots retain invalid UTF-8 rather than repairing or interpreting it.
        --- @return nil
        it("writes exact prefixes, preserves arbitrary bytes and distinguishes text", function()
            local writer, reader = createWriter(), createReader()
            assert.is_true(writer:writeBool(true))
            assert.is_true(writer:writeBlob("\255\0", 1, 2))
            assert.is_true(writer:writeBlob("", 2, 0))
            assert.is_true(writer:writeBlob("\192\128", 4, 2))
            local bytes = writer:finish()
            assert.equals("\1\2\255\0\0\0\2\0\0\0\192\128", bytes)
            assert.is_true(reader:reset(bytes))
            assert.is_true(reader:readBool())
            assert.equals("\255\0", reader:readBlob(1, 2))
            assert.is_true(reader:skipBlob(2, 0))
            assert.equals("\192\128", reader:readBlob(4, 2))
            assert.is_true(reader:finish().ok)
            assert.is_true(reader:reset("\0"))
            assert.equals("", reader:readBlob(1, 0))
            assert.is_true(reader:finish().ok)
            assert.is_true(reader:reset("\1\255"))
            assert.is_nil(reader:readString(1, 1))
            assert.equals("invalid_utf8", reader:finish().error)
            assert.is_true(reader:reset("\1\255"))
            assert.is_true(reader:skipBlob(1, 1))
            assert.is_true(reader:finish().ok)
        end)

        --- Invalid declarations remain sticky failures without coercion or silent defaults.
        --- @return nil
        it("rejects malformed prefix widths and bounds and stays closed after retirement", function()
            local writer, reader = createWriter(), createReader()
            for _, width in ipairs({ 0, 3, 5, 1.5, math.huge, 0 / 0, "1", false, {} }) do
                assert.is_true(reader:reset("\0"))
                assert.is_nil(reader:readBlob(width, 0))
                assert.equals("invalid_width", reader:finish().error)
                assert.is_true(writer:reset())
                assert.is_false(writer:writeBlob("", width, 0))
                assert.equals("invalid_width", writer:getError())
            end
            for _, maximum in ipairs({ -1, 256, 1.5, math.huge, 0 / 0, "1", false, {} }) do
                assert.is_true(reader:reset("\0"))
                assert.is_nil(reader:skipBlob(1, maximum))
                assert.equals("invalid_blob_limit", reader:finish().error)
                assert.is_true(writer:reset())
                assert.is_false(writer:writeBlob("", 1, maximum))
                assert.equals("invalid_blob_limit", writer:getError())
            end
            assert.is_true(reader:reset("\0\0\0\0"))
            assert.is_nil(reader:readBlob(4, 262145))
            assert.equals("invalid_blob_limit", reader:finish().error)
            assert.is_true(writer:reset())
            assert.is_false(writer:writeBlob("", 4, 262145))
            assert.equals("invalid_blob_limit", writer:getError())
            assert.is_true(reader:reset("\0"))
            assert.is_nil(reader:readBlob(1))
            assert.equals("invalid_blob_limit", reader:finish().error)
            reader:dispose()
            writer:dispose()
            assert.is_nil(reader:readBlob(1, 0))
            assert.is_nil(reader:skipBlob(1, 0))
            assert.equals("reader_closed", reader:finish().error)
            assert.is_false(writer:writeBlob("", 1, 0))
            assert.equals("writer_closed", writer:getError())
        end)

        --- Neither a skip nor neighboring input can bypass complete field/canonical admission.
        --- @return nil
        it("preserves byte and bit cursors on oversized, truncated and unaligned fields", function()
            local reader = createReader()
            for _, method in ipairs({ ByteReader.readBlob, ByteReader.skipBlob }) do
                for _, case in ipairs({
                    { "\2ab!", 2, 1, 8, "truncated_input" },
                    { "\9", 1, 1, 8, "blob_too_long" },
                    { "\0\0\1\0", 4, 4, 65535, "blob_too_long" },
                    { "\255\255\255\255", 4, 4, 65535, "blob_too_long" },
                    { "\1\0\0", 3, 4, 8, "truncated_input" },
                }) do
                    assert.is_true(reader:reset(case[1], 1, case[2]))
                    assert.is_nil(method(reader, case[3], case[4]))
                    assert.equals(case[5], reader:finish().error)
                    assert.equals(1, reader:getPosition())
                    assert.equals(0, reader:getBitOffset())
                end
                assert.is_true(reader:reset("\1\2a!"))
                assert.is_true(reader:readBool())
                assert.is_nil(method(reader, 1, 1))
                assert.equals("blob_too_long", reader:finish().error)
                assert.equals(1, reader:getPosition())
                assert.equals(1, reader:getBitOffset())
                assert.is_true(reader:reset("\129\0"))
                assert.is_true(reader:readBool())
                assert.is_nil(method(reader, 1, 0))
                assert.equals("nonzero_padding", reader:finish().error)
                assert.equals(1, reader:getBitOffset())
            end
        end)

        --- Whole-field preflight includes pending alignment and preserves backing storage.
        --- @return nil
        it("does not mutate output on type, payload-limit or prefix-plus-payload overflow", function()
            local writer = createWriter(4)
            for _, case in ipairs({
                { false, 8, "invalid_bytes" },
                { "abc", 2, "blob_too_long" },
                { "abc", 3, "writer_capacity" },
            }) do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBytes("old!"))
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBool(true))
                assert.is_false(writer:writeBlob(case[1], 1, case[2]))
                assert.equals(case[3], writer:getError())
                assert.equals(1, writer:getLength())
                assert.equals(1, writer._pendingBits)
                assert.equals("old!", writer._backend:finish(4))
                assert.is_nil(writer:finish())
            end
        end)

        --- A field declaration is not storage: encoded prefixes consume the same fixed block.
        --- @return nil
        it("measures exact full-buffer payload boundaries including two- and four-byte prefixes", function()
            local writer, reader = createWriter(65536), createReader(65536)
            for _, case in ipairs({ { 2, 65534, "\254\255" }, { 4, 65532, "\252\255\0\0" } }) do
                local width, length, prefix = case[1], case[2], case[3]
                local payload = string.rep("\255", length)
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBlob(payload, width, 65535))
                local bytes = writer:finish()
                assert.equals(65536, #bytes)
                assert.equals(prefix .. payload, bytes)
                assert.is_true(reader:reset(bytes))
                assert.equals(payload, reader:readBlob(width, 65535))
                assert.is_true(reader:finish().ok)
                assert.is_true(reader:reset(bytes))
                assert.is_true(reader:skipBlob(width, 65535))
                assert.is_true(reader:finish().ok)
                assert.is_true(writer:reset())
                assert.is_false(writer:writeBlob(payload .. "\0", width, 65535))
                assert.equals("writer_capacity", writer:getError())
                assert.equals(0, writer:getLength())
            end
        end)

        --- Excludes intentional materialized values while measuring actual fixed-owner dispatch.
        --- @return nil
        it("keeps 10000 warmed binary-write and validating-skip cycles below 4 KiB Lua heap", function()
            local writer, reader = createWriter(), createReader()
            local payload, bytes = "\255\0\192\128x", "\5\0\255\0\192\128x"
            --- Reuses fixed output/input without finalizing or materializing binary snapshots.
            --- @param count integer Fixed complete-field iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not writer:writeBlob(payload, 2, 32) or writer:getLength() ~= 7
                        or not reader:reset(bytes) or reader:skipBlob(2, 32) ~= true or not reader:finish().ok then
                        error("blob_field_mismatch")
                    end
                end
            end
            local ok, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(ok)
            assert.is_true(growth <= 4, ("warmed binary write/skip grew %.3f KiB; limit 4 KiB"):format(growth))
        end)
    end)
end
