--- Tests profiled packet-header bytes, canonical input and atomic reader/writer failure.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local AckWindow = require("statesync.connection.AckWindow")
local PacketHeader = require("statesync.connection.PacketHeader")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared connected-header cases against one byte backend.
    --- @return nil
    describe("PacketHeader " .. backend, function()
        local budget, reader, writer, window, header

        --- Constructs bounded reusable codec owners.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend })
            window = AckWindow:new({ budget = budget, width = 8, maximum = 65535 })
            header = PacketHeader:new({ budget = budget, kindBits = 3, flagBits = 4,
                packetBits = 16, ackBits = 8, ackValidBit = 0 })
        end)

        --- Retires every owner and verifies accounting returns to its parent.
        --- @return nil
        after_each(function()
            header:dispose()
            window:dispose()
            writer:dispose()
            reader:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end)

        --- A literal golden vector fixes packing order and the acknowledgement flag.
        --- @return nil
        it("writes and reads a golden header between an envelope and payload", function()
            assert.is_true(window:record(0))
            assert.is_true(window:record(1))
            assert.is_true(window:record(3))
            assert.is_true(writer:writeUnsigned(29, 1))
            assert.is_true(header:write(writer, 5, 2, 0x1234, window))
            assert.is_true(writer:writeUnsigned(0x7e, 1))
            local bytes = writer:finish()
            assert.equals("\29\29\26\137\1\0\3\126", bytes)
            assert.is_true(reader:reset(bytes))
            assert.equals(29, reader:readUnsigned(1))
            assert.same({ true, 5, 3, 0x1234, true, 3 }, { header:read(reader) })
            assert.equals(6, header:getAckByte(0))
            assert.equals(0x7e, reader:readUnsigned(1))
            assert.is_true(reader:finish().ok)
        end)

        --- An empty acknowledgement differs from one that acknowledges sequence zero.
        --- @return nil
        it("encodes and distinguishes empty and zero acknowledgements", function()
            assert.is_true(header:write(writer, 0, 0, 0, window))
            assert.is_true(reader:reset(writer:finish()))
            assert.same({ true, 0, 0, 0, false, 0 }, { header:read(reader) })
            assert.equals(0, header:getAckByte(0))
            assert.is_true(window:record(0))
            assert.is_true(writer:reset())
            assert.is_true(header:write(writer, 0, 0, 1, window))
            assert.is_true(reader:reset(writer:finish()))
            assert.same({ true, 0, 1, 1, true, 0 }, { header:read(reader) })
        end)

        --- Every truncated prefix restores the cursor and invalidates earlier decoded state.
        --- @return nil
        it("rejects every truncation without exposing partial data or cursor progress", function()
            assert.is_true(header:write(writer, 5, 0, 2, window))
            local bytes = writer:finish()
            assert.is_true(reader:reset(bytes))
            assert.is_true(header:read(reader))
            for length = 0, #bytes - 1 do
                assert.is_true(reader:reset(bytes, 1, length))
                assert.same({ false, "truncated_input" }, { header:read(reader) })
                assert.equals(1, reader:getPosition())
                assert.equals(0, reader:getBitOffset())
                assert.same({ nil, "packet_header_unavailable" }, { header:getAckByte(0) })
            end
        end)

        --- Malformed flags, impossible history bits and nonzero padding cannot reach callers.
        --- @return nil
        it("rejects noncanonical acknowledgement and padding bits", function()
            local cases = {
                { 0, 1, 0, 0 }, -- ack without acknowledgement-valid
                { 0, 0, 1, 0 }, -- bitmap without acknowledgement-valid
                { 1, 2, 4, 0 }, -- bit acknowledges a negative sequence
                { 0, 0, 0, 1 }, -- nonzero terminal padding
            }
            for _, case in ipairs(cases) do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeBits(0, 3))
                assert.is_true(writer:writeBits(case[1], 4))
                assert.is_true(writer:writeBits(0, 16))
                assert.is_true(writer:writeBits(case[2], 16))
                assert.is_true(writer:writeBits(case[3], 8))
                assert.is_true(writer:writeBits(case[4], 1))
                assert.is_true(reader:reset(writer:finish()))
                assert.same({ false, "invalid_value" }, { header:read(reader) })
                assert.equals(1, reader:getPosition())
                assert.same({ nil, "packet_header_unavailable" }, { header:getAckByte(0) })
            end
        end)

        --- Bounded byte mutations cannot raise or publish impossible acknowledgement history.
        --- @return nil
        it("safely parses every single-byte mutation of an empty header", function()
            assert.is_true(header:write(writer, 0, 0, 0, window))
            local bytes = writer:finish()
            for position = 1, #bytes do
                for value = 0, 255 do
                    local changed = bytes:sub(1, position - 1) .. string.char(value) .. bytes:sub(position + 1)
                    assert.is_true(reader:reset(changed))
                    local ok, accepted, _, _, _, ackValid, ack = pcall(header.read, header, reader)
                    assert.is_true(ok)
                    if accepted then
                        local bits = header:getAckByte(0)
                        if ackValid then
                            assert.is_true(bits < 2 ^ math.min(8, ack))
                        else
                            assert.equals(0, ack)
                            assert.equals(0, bits)
                        end
                    else
                        assert.equals(1, reader:getPosition())
                        assert.same({ nil, "packet_header_unavailable" }, { header:getAckByte(0) })
                    end
                end
            end
        end)

        --- Invalid inputs and inadequate writer capacity never append a partial header.
        --- @return nil
        it("preflights complete headers before changing output", function()
            assert.is_true(writer:writeUnsigned(7, 1))
            assert.same({ false, "invalid_value" }, { header:write(writer, 8, 0, 0, window) })
            assert.equals(1, writer:getLength())
            assert.is_true(writer:reset())
            assert.same({ false, "invalid_value" }, { header:write(writer, 0, 1, 0, window) })
            assert.equals(0, writer:getLength())
            assert.is_true(writer:reset())
            assert.is_true(window:record(65535))
            assert.same({ false, "invalid_value" }, { header:write(writer, 0, 0, 65536, window) })
            assert.equals(0, writer:getLength())
            local small = Writer:new({ budget = budget, capacity = 5, backend = backend })
            assert.same({ false, "writer_capacity" }, { header:write(small, 0, 0, 0, window) })
            assert.equals(0, small:getLength())
            small:dispose()
        end)

        --- The full bitmap and 48-bit sequence are preserved even at non-byte-aligned widths.
        --- @return nil
        it("handles 128-bit history and maximum 48-bit sequences", function()
            header:dispose()
            window:dispose()
            window = AckWindow:new({ budget = budget, width = 128, maximum = 281474976710655 })
            header = PacketHeader:new({ budget = budget, kindBits = 1, flagBits = 3,
                packetBits = 48, ackBits = 128, ackValidBit = 2 })
            assert.is_true(window:record(281474976710527))
            assert.is_true(window:record(281474976710655))
            assert.is_true(header:write(writer, 1, 1, 281474976710655, window))
            assert.is_true(reader:reset(writer:finish()))
            assert.same({ true, 1, 5, 281474976710655, true, 281474976710655 }, { header:read(reader) })
            assert.equals(128, header:getAckByte(15))
            assert.is_true(reader:finish().ok)
        end)

        --- Non-byte-aligned bitmap widths preserve only their declared low bits.
        --- @return nil
        it("round-trips partial bitmap bytes through several profile widths", function()
            for _, width in ipairs({ 9, 31, 127 }) do
                header:dispose()
                window:dispose()
                window = AckWindow:new({ budget = budget, width = width, maximum = 1000 })
                header = PacketHeader:new({ budget = budget, kindBits = 2, flagBits = 2,
                    packetBits = 10, ackBits = width, ackValidBit = 1 })
                assert.is_true(window:record(130 - width))
                assert.is_true(window:record(129))
                assert.is_true(window:record(130))
                assert.is_true(writer:reset())
                assert.is_true(header:write(writer, 2, 1, 200, window))
                assert.is_true(reader:reset(writer:finish()))
                assert.same({ true, 2, 3, 200, true, 130 }, { header:read(reader) })
                for index = 0, math.ceil(width / 8) - 1 do
                    assert.equals(window:getByte(index), header:getAckByte(index))
                end
                assert.is_true(reader:finish().ok)
            end
        end)
    end)
end
