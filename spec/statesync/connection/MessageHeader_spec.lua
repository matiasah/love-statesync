--- Tests profiled message metadata framing and canonical malformed-input rejection.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local MessageHeader = require("statesync.connection.MessageHeader")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared framing cases for one writer backend.
    --- @return nil
    describe("MessageHeader " .. backend, function()
        local budget, reader, writer, header, derive, release

        --- Creates an explicitly bounded profile with non-byte-aligned fields.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend })
            header = MessageHeader:new({
                budget = budget, typeBits = 5, typeMaximum = 25, streamBits = 5, streamMaximum = 20,
                sequencedBits = 10, sequencedMaximum = 500, reliableBits = 9, reliableMaximum = 400,
                orderedBits = 11, orderedMaximum = 1200,
            })
            derive, release = LoggerFactory.derive, Reservation.release
        end)

        --- Restores injected providers and retires all owners.
        --- @return nil
        after_each(function()
            LoggerFactory.derive, Reservation.release = derive, release
            header:dispose()
            writer:dispose()
            reader:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end)

        --- Literal vectors fix type padding, mode fields, ordering and delivery padding.
        --- @return nil
        it("round-trips golden headers for all four delivery modes", function()
            local cases = {
                { "unreliable", nil, nil, "\21" },
                { "sequenced", 19, 341, "\21\179\42" },
                { "reliable", nil, 257, "\21\1\1" },
                { "ordered", 19, 1025, "\21\51\128" },
            }
            for _, case in ipairs(cases) do
                assert.is_true(writer:reset())
                assert.is_true(header:write(writer, case[1], 21, case[2], case[3]))
                assert.is_true(writer:writeUnsigned(126, 1))
                local bytes = writer:finish()
                assert.equals(case[4] .. "\126", bytes)
                assert.is_true(reader:reset(bytes))
                assert.same({ true, 21 }, { header:readType(reader) })
                assert.same({ true, case[2], case[3] }, { header:readDelivery(reader, case[1]) })
                assert.equals(126, reader:readUnsigned(1))
                assert.is_true(reader:finish().ok)
            end
        end)

        --- Both phases restore their own cursor after any truncated metadata prefix.
        --- @return nil
        it("rejects every truncated prefix without partial phase consumption", function()
            assert.is_true(header:write(writer, "sequenced", 21, 19, 341))
            local bytes = writer:finish()
            for length = 0, #bytes - 1 do
                assert.is_true(reader:reset(bytes, 1, length))
                if length == 0 then
                    assert.same({ false, "truncated_input" }, { header:readType(reader) })
                    assert.equals(1, reader:getPosition())
                else
                    assert.is_true(header:readType(reader))
                    assert.same({ false, "truncated_input" }, { header:readDelivery(reader, "sequenced") })
                    assert.equals(2, reader:getPosition())
                end
                assert.equals(0, reader:getBitOffset())
            end
        end)

        --- Semantic maxima are independent of representable width and padding must be zero.
        --- @return nil
        it("rejects noncanonical padding and values beyond selected maxima", function()
            for _, bytes in ipairs({ "\26", "\149" }) do
                assert.is_true(reader:reset(bytes))
                assert.same({ false, "invalid_value" }, { header:readType(reader) })
                assert.equals(1, reader:getPosition())
            end
            for _, bytes in ipairs({
                "\21\22\0", -- stream exceeds 20
                "\21\0\128", -- nonzero terminal padding
            }) do
                assert.is_true(reader:reset(bytes))
                assert.is_true(header:readType(reader))
                assert.same({ false, "invalid_value" }, { header:readDelivery(reader, "sequenced") })
                assert.equals(2, reader:getPosition())
            end
            assert.is_true(reader:reset("\21\145\1")) -- reliable ID 401 exceeds 400
            assert.is_true(header:readType(reader))
            assert.same({ false, "invalid_value" }, { header:readDelivery(reader, "reliable") })
            assert.equals(2, reader:getPosition())
        end)

        --- Invalid type IDs, mismatched fields and insufficient capacity never append bytes.
        --- @return nil
        it("preflights full output and refuses invalid delivery metadata", function()
            local cases = {
                { "unreliable", 26, nil, nil },
                { "unreliable", 0, 0, nil },
                { "unreliable", 0, nil, 0 },
                { "sequenced", 0, 21, 0 },
                { "sequenced", 0, 0, 501 },
                { "reliable", 0, 0, 1 },
                { "reliable", 0, nil, 401 },
                { "ordered", 0, 0, 1201 },
                { "invalid", 0, nil, nil },
            }
            for _, case in ipairs(cases) do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeUnsigned(7, 1))
                assert.same({ false, "invalid_value" }, { header:write(writer, case[1], case[2], case[3], case[4]) })
                assert.equals(1, writer:getLength())
            end
            local small = Writer:new({ budget = budget, capacity = 2, backend = backend })
            assert.same({ false, "writer_capacity" }, { header:write(small, "sequenced", 0, 0, 0) })
            assert.equals(0, small:getLength())
            small:dispose()
        end)

        --- Type and delivery parsing refuse a caller-selected invalid mode or unaligned cursor.
        --- @return nil
        it("rejects invalid mode and alignment without advancing the failing phase", function()
            assert.is_true(reader:reset("\0\0"))
            assert.same({ false, "invalid_value" }, { header:readDelivery(reader, "invalid") })
            assert.equals(1, reader:getPosition())
            assert.is_true(reader:reset("\0\0"))
            assert.equals(0, reader:readBits(1))
            assert.same({ false, "invalid_value" }, { header:readType(reader) })
            assert.equals(1, reader:getPosition())
            assert.equals(1, reader:getBitOffset())
        end)

        --- The largest defined widths retain exact 48-bit IDs without cross-field truncation.
        --- @return nil
        it("round-trips maximum-width fields and exact lifetime limits", function()
            header:dispose()
            header = MessageHeader:new({
                budget = budget, typeBits = 32, typeMaximum = 4294967295,
                streamBits = 24, streamMaximum = 16777215,
                sequencedBits = 48, sequencedMaximum = 281474976710655,
                reliableBits = 48, reliableMaximum = 281474976710655,
                orderedBits = 48, orderedMaximum = 281474976710655,
            })
            assert.is_true(header:write(writer, "ordered", 4294967295, 16777215, 281474976710655))
            assert.equals(string.rep("\255", 13), writer:finish())
            assert.is_true(reader:reset(writer:finish()))
            assert.same({ true, 4294967295 }, { header:readType(reader) })
            assert.same({ true, 16777215, 281474976710655 }, { header:readDelivery(reader, "ordered") })
            assert.is_true(reader:finish().ok)
        end)

        --- Constructor rollback retains its fenced owner when reservation release fails.
        --- @return nil
        it("retains failed constructor cleanup for retry", function()
            header:dispose()
            LoggerFactory.derive = function() error("injected_logger_failure") end
            Reservation.release = function() error("injected_release_failure") end
            local ok, partial = pcall(MessageHeader.new, MessageHeader, {
                budget = budget, typeBits = 4, typeMaximum = 15, streamBits = 5, streamMaximum = 31,
                sequencedBits = 8, sequencedMaximum = 255, reliableBits = 8, reliableMaximum = 255,
                orderedBits = 8, orderedMaximum = 255,
            })
            LoggerFactory.derive, Reservation.release = derive, release
            assert.is_false(ok)
            header = partial
            assert.same({ false, "message_header_closed" }, { header:readType(reader) })
            header:dispose()
        end)
    end)
end
