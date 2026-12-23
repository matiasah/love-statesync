--- Exercises canonical bounded UTF-8 fields, skip parity and whole-field admission.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteReader = require("statesync.codec.ByteReader")
local ByteWriter = require("statesync.codec.ByteWriter")
local AllocationProbe = require("spec.support.AllocationProbe")

for _, kind in ipairs({ "pure", "ffi" }) do
    --- Registers shared text-field cases against one actual storage implementation.
    --- @return nil
    describe("Text fields " .. kind, function()
        local budget, readers, writers

        --- Creates and tracks one bounded input owner.
        --- @param maximum integer? Whole input bound; defaults to 128.
        --- @return SyncByteReader reader Uninitialized reader.
        local function createReader(maximum)
            local reader = ByteReader:new({ budget = budget, maximumBytes = maximum or 128 })
            readers[#readers + 1] = reader
            return reader
        end

        --- Creates and tracks one concrete-backed output owner.
        --- @param capacity integer? Fixed buffer bytes; defaults to 64.
        --- @return SyncByteWriter writer Empty writer.
        local function createWriter(capacity)
            local writer = ByteWriter:new({ budget = budget, capacity = capacity or 64, backend = kind })
            writers[#writers + 1] = writer
            return writer
        end

        --- Establishes sufficient finite space for the largest paired fixture.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ bytes = 512, items = 512 }) })
            readers, writers = {}, {}
        end)

        --- Releases only test-owned objects and verifies capacity reclamation.
        --- @return nil
        after_each(function()
            for _, reader in ipairs(readers) do reader:dispose() end
            for _, writer in ipairs(writers) do writer:dispose() end
            assert.is_true(budget:dispose().ok)
        end)

        --- Checks each prefix width independently of the decoding round trip.
        --- @return nil
        it("writes exact UTF-8 length bytes and round trips all prefix widths after packed bits", function()
            local writer, reader = createWriter(), createReader()
            assert.is_true(writer:writeBool(true))
            assert.is_true(writer:writeString("\226\130\172", 1, 3))
            assert.is_true(writer:writeString("", 2, 0))
            assert.is_true(writer:writeString("a\0", 4, 2))
            local bytes = writer:finish()
            assert.equals("\1\3\226\130\172\0\0\2\0\0\0a\0", bytes)
            assert.is_true(reader:reset(bytes))
            assert.is_true(reader:readBool())
            assert.equals("\226\130\172", reader:readString(1, 3))
            assert.is_true(reader:skipString(2, 0))
            assert.equals("a\0", reader:readString(4, 2))
            assert.is_true(reader:finish().ok)
            assert.is_true(reader:reset("\0"))
            assert.equals("", reader:readString(1, 0))
            assert.is_true(reader:finish().ok)
        end)

        --- Exercises the unsigned length boundary rather than a character count.
        --- @return nil
        it("admits a 255-byte text value and rejects an overlong field before output", function()
            local writer, reader = createWriter(256), createReader(256)
            local text = string.rep("a", 255)
            assert.is_true(writer:writeString(text, 1, 255))
            local bytes = writer:finish()
            assert.equals("\255" .. text, bytes)
            assert.is_true(reader:reset(bytes))
            assert.equals(text, reader:readString(1, 255))
            assert.is_true(reader:finish().ok)
            assert.is_true(writer:reset())
            assert.is_false(writer:writeString(text .. "a", 1, 255))
            assert.equals("string_too_long", writer:getError())
            assert.equals(0, writer:getLength())
            assert.is_nil(writer:finish())
        end)

        --- Ensures skip cannot bypass admission or UTF-8 checks, even with adjacent bytes.
        --- @return nil
        it("rejects malformed or oversized fields without borrowing or consuming a partial field", function()
            local reader = createReader()
            local cases = {
                { "\2\194\128", 2, "truncated_input" },
                { "\1\194\128", 2, "invalid_utf8" },
                { "\3\237\160\128", 4, "invalid_utf8" },
                { "\4\244\144\128\128", 5, "invalid_utf8" },
                { "\9", 1, "string_too_long" },
            }
            for _, method in ipairs({ ByteReader.readString, ByteReader.skipString }) do
                for _, case in ipairs(cases) do
                    assert.is_true(reader:reset(case[1], 1, case[2]))
                    assert.is_nil(method(reader, 1, 8))
                    assert.equals(case[3], reader:getError())
                    assert.equals(1, reader:getPosition())
                    assert.equals(0, reader:getBitOffset())
                    assert.equals(case[3], reader:finish().error)
                    assert.is_nil(reader:readUnsigned(1))
                end
                assert.is_true(reader:reset("\1\1\194\128"))
                assert.is_true(reader:readBool())
                assert.is_nil(method(reader, 1, 8))
                assert.equals("invalid_utf8", reader:getError())
                assert.equals(1, reader:getPosition())
                assert.equals(1, reader:getBitOffset())
                assert.is_true(reader:reset("\129\0"))
                assert.is_true(reader:readBool())
                assert.is_nil(method(reader, 1, 0))
                assert.equals("nonzero_padding", reader:getError())
                assert.equals(1, reader:getBitOffset())
                assert.is_true(reader:reset("\0\0\0", 1, 3))
                assert.is_nil(method(reader, 4, 8))
                assert.equals("truncated_input", reader:getError())
                assert.equals(1, reader:getPosition())
                assert.is_true(reader:reset("\0\0\1\0"))
                assert.is_nil(method(reader, 4, 65535))
                assert.equals("string_too_long", reader:getError())
            end
        end)

        --- Keeps malformed API declarations inside the ordinary sticky-failure contract.
        --- @return nil
        it("rejects unsupported prefixes and inconsistent limits and stays closed after disposal", function()
            local writer, reader = createWriter(), createReader()
            for _, width in ipairs({ 0, 3, 5, 1.5, math.huge, 0 / 0, "1", false, {} }) do
                assert.is_true(reader:reset("\0"))
                assert.is_nil(reader:readString(width, 0))
                assert.equals("invalid_width", reader:getError())
                assert.is_true(writer:reset())
                assert.is_false(writer:writeString("", width, 0))
                assert.equals("invalid_width", writer:getError())
            end
            for _, maximum in ipairs({ -1, 256, 1.5, math.huge, 0 / 0, "1", false, {} }) do
                assert.is_true(reader:reset("\0"))
                assert.is_nil(reader:skipString(1, maximum))
                assert.equals("invalid_string_limit", reader:getError())
                assert.is_true(writer:reset())
                assert.is_false(writer:writeString("", 1, maximum))
                assert.equals("invalid_string_limit", writer:getError())
            end
            assert.is_true(reader:reset("\0\0\0\0"))
            assert.is_nil(reader:readString(4, 65536))
            assert.equals("invalid_string_limit", reader:getError())
            assert.is_true(writer:reset())
            assert.is_false(writer:writeString("", 4, 65536))
            assert.equals("invalid_string_limit", writer:getError())
            reader:dispose()
            writer:dispose()
            assert.is_nil(reader:readString(1, 0))
            assert.is_nil(reader:skipString(1, 0))
            assert.equals("reader_closed", reader:finish().error)
            assert.is_false(writer:writeString("", 1, 0))
            assert.equals("writer_closed", writer:getError())
        end)

        --- Proves validation includes alignment/prefix space before any buffer mutation.
        --- @return nil
        it("preserves pending bits and backing bytes on type, text, limit and capacity failures", function()
            local writer = createWriter(4)
            for _, case in ipairs({
                { "\194", 8, "invalid_utf8" },
                { "abc", 2, "string_too_long" },
                { false, 8, "invalid_string_type" },
                { "abc", 3, "writer_capacity" },
            }) do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBytes("old!"))
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBool(true))
                assert.is_false(writer:writeString(case[1], 1, case[2]))
                assert.equals(case[3], writer:getError())
                assert.equals(1, writer:getLength())
                assert.equals(1, writer._pendingBits)
                assert.equals("old!", writer._backend:finish(4))
                assert.is_nil(writer:finish())
            end
        end)

        --- Measures the actual reusable owner path while excluding intentional text copies.
        --- @return nil
        it("keeps 10000 warmed text-write and validating-skip cycles below 4 KiB Lua heap", function()
            local writer, reader = createWriter(), createReader()
            local text, bytes = "x\226\130\172\0", "\5\0x\226\130\172\0"
            --- Repeats one exact field without finalizing output or materializing skipped text.
            --- @param count integer Fixed complete-field iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not writer:writeString(text, 2, 32) or writer:getLength() ~= 7
                        or not reader:reset(bytes) or reader:skipString(2, 32) ~= true or not reader:finish().ok then
                        error("text_field_mismatch")
                    end
                end
            end
            local ok, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(ok)
            assert.is_true(growth <= 4, ("warmed text write/skip grew %.3f KiB; limit 4 KiB"):format(growth))
            print(("%s text write/skip probe: 10000 cycles; %.3f KiB Lua heap; limit 4 KiB"):format(kind, growth))
        end)
    end)
end
