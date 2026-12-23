--- Tests profiled fragment identity framing and malformed-input rejection.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local FragmentHeader = require("statesync.connection.FragmentHeader")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared fragment framing cases for one writer backend.
    --- @return nil
    describe("FragmentHeader " .. backend, function()
        local budget, reader, writer, header, derive, release

        --- Creates an explicitly bounded non-byte-aligned profile.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            reader = Reader:new({ budget = budget, maximumBytes = 128 })
            writer = Writer:new({ budget = budget, capacity = 128, backend = backend })
            header = FragmentHeader:new({ budget = budget, blockBits = 8, blockMaximum = 200,
                indexBits = 2, indexMaximum = 3, countBits = 3, countMaximum = 5 })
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

        --- A literal vector fixes packed fields and terminal padding.
        --- @return nil
        it("round-trips the exact profiled identity", function()
            assert.is_true(header:write(writer, 18, 1, 3))
            assert.is_true(writer:writeUnsigned(126, 1))
            assert.equals("\18\13\126", writer:finish())
            assert.is_true(reader:reset(writer:finish()))
            assert.same({ true, 18, 1, 3 }, { header:read(reader) })
            assert.equals(126, reader:readUnsigned(1))
            assert.is_true(reader:finish().ok)
        end)

        --- Every truncated prefix restores the fragment identity cursor.
        --- @return nil
        it("rejects every truncated prefix without consuming metadata", function()
            assert.is_true(header:write(writer, 18, 1, 3))
            local bytes = writer:finish()
            for length = 0, #bytes - 1 do
                assert.is_true(reader:reset(bytes, 1, length))
                assert.same({ false, "truncated_input" }, { header:read(reader) })
                assert.equals(1, reader:getPosition())
                assert.equals(0, reader:getBitOffset())
            end
        end)

        --- Padding, maxima, zero counts and indices outside the count are noncanonical.
        --- @return nil
        it("rejects malformed, out-of-profile and noncanonical identity fields", function()
            for _, bytes in ipairs({
                "\201\13", "\18\141", "\18\0", "\18\10", "\18\25",
            }) do
                assert.is_true(reader:reset(bytes))
                assert.same({ false, "invalid_value" }, { header:read(reader) })
                assert.equals(1, reader:getPosition())
            end
            for _, case in ipairs({
                { 201, 0, 1 }, { 0, 4, 5 }, { 0, 0, 0 }, { 0, 1, 1 }, { 0, 0, 6 },
            }) do
                assert.is_true(writer:reset())
                assert.is_true(writer:writeUnsigned(7, 1))
                assert.same({ false, "invalid_value" }, { header:write(writer, case[1], case[2], case[3]) })
                assert.equals(1, writer:getLength())
            end
        end)

        --- Fragment metadata retains exact 48-bit block IDs and full 32-bit counts.
        --- @return nil
        it("round-trips maximum-width fields without aliasing", function()
            header:dispose()
            header = FragmentHeader:new({ budget = budget, blockBits = 48, blockMaximum = 281474976710655,
                indexBits = 32, indexMaximum = 4294967294, countBits = 32, countMaximum = 4294967295 })
            assert.is_true(header:write(writer, 281474976710655, 4294967294, 4294967295))
            assert.is_true(reader:reset(writer:finish()))
            assert.same({ true, 281474976710655, 4294967294, 4294967295 }, { header:read(reader) })
            assert.is_true(reader:finish().ok)
        end)

        --- A 1,024-fragment profile needs ten index bits and eleven count bits.
        --- @return nil
        it("represents the documented fragment-count boundary exactly", function()
            header:dispose()
            header = FragmentHeader:new({ budget = budget, blockBits = 8, blockMaximum = 255,
                indexBits = 10, indexMaximum = 1023, countBits = 11, countMaximum = 1024 })
            assert.is_true(header:write(writer, 0, 1023, 1024))
            assert.is_true(reader:reset(writer:finish()))
            assert.same({ true, 0, 1023, 1024 }, { header:read(reader) })
            assert.is_true(reader:finish().ok)
        end)

        --- Constructor rollback exposes the fenced owner if cleanup fails.
        --- @return nil
        it("retains failed constructor cleanup for explicit retry", function()
            header:dispose()
            LoggerFactory.derive = function() error("injected_logger_failure") end
            Reservation.release = function() error("injected_release_failure") end
            local ok, partial = pcall(FragmentHeader.new, FragmentHeader, {
                budget = budget, blockBits = 8, blockMaximum = 255,
                indexBits = 2, indexMaximum = 3, countBits = 2, countMaximum = 3,
            })
            LoggerFactory.derive, Reservation.release = derive, release
            assert.is_false(ok)
            header = partial
            assert.same({ false, "fragment_header_closed" }, { header:read(reader) })
            header:dispose()
        end)
    end)
end
