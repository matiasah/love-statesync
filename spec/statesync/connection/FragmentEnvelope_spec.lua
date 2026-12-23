--- Exercises versioned parent-fragment framing and bounded reassembly composition.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local FragmentHeader = require("statesync.connection.FragmentHeader")
local MessageHeader = require("statesync.connection.MessageHeader")
local FragmentEnvelope = require("statesync.connection.FragmentEnvelope")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared fragment-envelope cases for one output backend.
    --- @return nil
    describe("FragmentEnvelope " .. backend, function()
        local budget, reader, writer, fragments, messages, envelope, release

        --- Creates bounded explicit profile codecs and one envelope owner.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 4096 }) })
            release = Reservation.release
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend })
            fragments = FragmentHeader:new({ budget = budget, blockBits = 8, blockMaximum = 255,
                indexBits = 4, indexMaximum = 15, countBits = 4, countMaximum = 15 })
            messages = MessageHeader:new({ budget = budget, typeBits = 8, typeMaximum = 255,
                streamBits = 5, streamMaximum = 31, sequencedBits = 8, sequencedMaximum = 255,
                reliableBits = 8, reliableMaximum = 255, orderedBits = 8, orderedMaximum = 255 })
            envelope = FragmentEnvelope:new({ budget = budget, fragments = fragments, messages = messages,
                maximumBytes = 256, maximumFragments = 8, maximumFragmentBytes = 64 })
        end)

        --- Retires all owners and verifies accounting is fully released.
        --- @return nil
        after_each(function()
            Reservation.release = release
            envelope:dispose()
            messages:dispose()
            fragments:dispose()
            writer:dispose()
            reader:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end)

        --- Encoding borrows the parent and preserves all identity and geometry fields.
        --- @return nil
        it("writes exact ordered parent metadata and a bounded final slice", function()
            assert.is_true(envelope:write(writer, 7, 2, 22, "ordered", 3, 17, "abcdefghi", 4))
            local bytes = writer:finish()
            assert.equals("\7\50\1\22\35\2\9\0\0\0\4\0i", bytes)
            assert.is_true(reader:reset(bytes))
            assert.same({ true, 22 }, { envelope:begin(reader) })
            local ok, block, index, count, parentType, stream, id, total, size, offset, length =
                envelope:finish("ordered")
            assert.is_true(ok)
            assert.same({ 7, 2, 3, 22, 3, 17, 9, 4, 13, 1 },
                { block, index, count, parentType, stream, id, total, size, offset, length })
            assert.equals("i", bytes:sub(offset, offset + length - 1))
            assert.is_true(reader:finish().ok)
        end)

        --- Fragments can feed the existing receiver in arbitrary order after admission.
        --- @return nil
        it("reassembles a reliable parent from its independently framed fragments", function()
            local receiver = FragmentReceiver:new({ budget = budget, totalBytes = 9, fragmentBytes = 4,
                maximumFragments = 8, now = 0, deadline = 10 })
            for position, index in ipairs({ 2, 0, 1 }) do
                assert.is_true(writer:reset())
                assert.is_true(envelope:write(writer, 4, index, 18, "reliable", nil, 12, "abcdefghi", 4))
                local bytes = writer:finish()
                assert.is_true(reader:reset(bytes))
                assert.same({ true, 18 }, { envelope:begin(reader) })
                local ok, block, gotIndex, count, parentType, stream, id, total, size, offset, length =
                    envelope:finish("reliable")
                assert.is_true(ok)
                assert.equals(4, block)
                assert.equals(index, gotIndex)
                assert.equals(3, count)
                assert.equals(18, parentType)
                assert.is_nil(stream)
                assert.equals(12, id)
                assert.equals(9, total)
                assert.equals(4, size)
                assert.is_true(receiver:beginPacket())
                assert.same({ true, "new" }, { receiver:stage(index, bytes:sub(offset, offset + length - 1)) })
                if position == 3 then assert.is_true(receiver:prepareCompletion()) end
                assert.is_true(receiver:commitPacket())
            end
            local payload, lease = receiver:take()
            assert.equals("abcdefghi", payload)
            assert.is_true(lease:release().ok)
            assert.is_true(receiver:dispose())
        end)

        --- No truncated or malformed fragment exposes a successful payload slice.
        --- @return nil
        it("rejects every truncation and inconsistent geometry with full cursor rollback", function()
            assert.is_true(envelope:write(writer, 7, 2, 22, "ordered", 3, 17, "abcdefghi", 4))
            local bytes = writer:finish()
            for length = 0, #bytes - 1 do
                assert.is_true(reader:reset(bytes, 1, length))
                local accepted = envelope:begin(reader)
                if accepted then accepted = envelope:finish("ordered") end
                assert.is_false(accepted)
                assert.equals(1, reader:getPosition())
                assert.is_false(reader:ok())
            end
            for _, changed in ipairs({
                bytes:sub(1, 1) .. "\66" .. bytes:sub(3),
                bytes:sub(1, 2) .. "\2" .. bytes:sub(4),
                bytes:sub(1, 6) .. "\8" .. bytes:sub(8),
            }) do
                assert.is_true(reader:reset(changed))
                local accepted = envelope:begin(reader)
                if accepted then accepted = envelope:finish("ordered") end
                assert.is_false(accepted)
                assert.equals(1, reader:getPosition())
                assert.is_false(reader:ok())
            end
        end)

        --- A hostile byte mutation either yields a fully bounded slice or a non-raising refusal.
        --- @return nil
        it("handles all single-byte mutations without raising or escaping the reader slice", function()
            assert.is_true(envelope:write(writer, 7, 2, 22, "ordered", 3, 17, "abcdefghi", 4))
            local bytes = writer:finish()
            for position = 1, #bytes do
                for value = 0, 255 do
                    local changed = bytes:sub(1, position - 1) .. string.char(value) .. bytes:sub(position + 1)
                    assert.is_true(reader:reset(changed))
                    local called, accepted, _, _, _, _, _, _, _, _, offset, length = pcall(function()
                        if not envelope:begin(reader) then return false end
                        return envelope:finish("ordered")
                    end)
                    assert.is_true(called)
                    if accepted then
                        assert.is_true(offset >= 1 and length >= 1 and offset + length - 1 <= #changed)
                    else
                        assert.equals(1, reader:getPosition())
                    end
                end
            end
        end)

        --- Only reliable parents and complete preflighted output are allowed.
        --- @return nil
        it("rejects invalid modes and insufficient output without partial writes", function()
            assert.same({ false, "invalid_value" },
                { envelope:write(writer, 1, 0, 16, "unreliable", nil, nil, "abcdef", 4) })
            assert.equals(0, writer:getLength())
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBytes(string.rep("x", 120)))
            assert.same({ false, "writer_capacity" },
                { envelope:write(writer, 1, 0, 16, "reliable", nil, 0, "abcdef", 4) })
            assert.equals(120, writer:getLength())
        end)

        --- Pending resolution fences the reader and can be explicitly aborted.
        --- @return nil
        it("fences an unfinished parse and detects reader replacement", function()
            assert.is_true(envelope:write(writer, 7, 0, 22, "reliable", nil, 17, "abcdefghi", 4))
            local bytes = writer:finish()
            assert.is_true(reader:reset(bytes))
            assert.is_true(envelope:begin(reader))
            assert.has_error(function() envelope:dispose() end, "fragment_envelope_in_use")
            assert.same({ false, "fragment_envelope_in_use" }, { envelope:begin(reader) })
            assert.same({ false, "invalid_value" }, { envelope:abort() })
            assert.equals(1, reader:getPosition())
            assert.is_true(reader:reset(bytes))
            assert.is_true(envelope:begin(reader))
            assert.is_true(reader:reset("different"))
            assert.same({ false, "fragment_envelope_reader_changed" }, { envelope:finish("reliable") })
        end)

        --- Failed metadata cleanup retains the fenced owner until it can be retried.
        --- @return nil
        it("retains accounting across cleanup failure", function()
            local lease = envelope._reservation
            Reservation.release = function(owner)
                if rawequal(owner, lease) then error("injected_release_failure") end
                return release(owner)
            end
            assert.has_error(function() envelope:dispose() end, "fragment_envelope_disposal_failed")
            assert.same({ false, "fragment_envelope_closed" }, { envelope:begin(reader) })
            Reservation.release = release
            envelope:dispose()
        end)
    end)
end
