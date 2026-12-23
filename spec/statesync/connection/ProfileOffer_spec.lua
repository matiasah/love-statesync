--- Tests bounded bootstrap numeric-offer framing and vector selection.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local ProfileOffer = require("statesync.connection.ProfileOffer")
local ProfileVector = require("statesync.connection.ProfileVector")
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")
local Envelope = require("statesync.connection.RoutingEnvelope")

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared numeric-offer wire cases for one writer backend.
    --- @return nil
    describe("ProfileOffer " .. backend, function()
        local budget, reader, writer, localOffer, remoteOffer, vector, release

        --- Creates bounded offers, codec buffers and a selector.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 128, bytes = 128 }) })
            release = Reservation.release
            reader = Reader:new({ budget = budget, maximumBytes = 32 })
            writer = Writer:new({ budget = budget, capacity = 32, backend = backend })
            localOffer = ProfileOffer:new({ budget = budget, slots = 2 })
            remoteOffer = ProfileOffer:new({ budget = budget, slots = 2 })
            vector = ProfileVector:new({ budget = budget, slots = 2 })
        end)

        --- Restores injected providers and retires all owners.
        --- @return nil
        after_each(function()
            Reservation.release = release
            assert.is_true(vector:dispose())
            assert.is_true(localOffer:dispose())
            assert.is_true(remoteOffer:dispose())
            writer:dispose()
            reader:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end)

        --- Exact bytes cover the fixed uint64 ceiling including the zero high word.
        --- @return nil
        it("round-trips golden offers into an atomic profile selection", function()
            assert.is_true(localOffer:set(1, 1, 8, 255))
            assert.is_true(localOffer:set(2, 8, 48, 2 ^ 48 - 1))
            assert.is_true(localOffer:write(writer))
            local bytes = writer:finish()
            assert.equals("\1\8\255\0\0\0\0\0\0\0" ..
                "\8\48\255\255\255\255\255\255\0\0", bytes)
            assert.is_true(reader:reset(bytes))
            assert.is_true(remoteOffer:read(reader))
            assert.is_true(reader:finish().ok)
            assert.same({ 8, 48, 2 ^ 48 - 1 }, { remoteOffer:get(2) })
            assert.is_true(vector:selectOffers(localOffer, remoteOffer, { 200, 2 ^ 32 }))
            assert.same({ 8, 255 }, { vector:get(1) })
            assert.same({ 33, 2 ^ 33 - 1 }, { vector:get(2) })
        end)

        --- Selection bytes must exactly match a separately computed numeric vector.
        --- @return nil
        it("writes and verifies a canonical selection without partial input consumption", function()
            assert.is_true(localOffer:set(1, 1, 8, 255))
            assert.is_true(localOffer:set(2, 8, 48, 2 ^ 48 - 1))
            assert.is_true(remoteOffer:set(1, 1, 8, 255))
            assert.is_true(remoteOffer:set(2, 8, 48, 2 ^ 48 - 1))
            assert.is_true(vector:selectOffers(localOffer, remoteOffer, { 200, 2 ^ 32 }))
            assert.is_true(vector:write(writer))
            local bytes = writer:finish()
            assert.equals("\8\255\0\0\0\0\0\0\0" ..
                "\33\255\255\255\255\1\0\0\0", bytes)
            assert.is_true(reader:reset(bytes))
            assert.is_true(vector:verify(reader))
            assert.is_true(reader:finish().ok)
            for length = 0, #bytes - 1 do
                assert.is_true(reader:reset(bytes, 1, length))
                assert.same({ false, "truncated_input" }, { vector:verify(reader) })
                assert.equals(1, reader:getPosition())
            end
            for _, position in ipairs({ 1, 2, 8, 10, 17 }) do
                local bad = bytes:sub(1, position - 1) .. "\254" .. bytes:sub(position + 1)
                assert.is_true(reader:reset(bad))
                assert.same({ false, "invalid_value" }, { vector:verify(reader) })
                assert.equals(1, reader:getPosition())
            end
        end)

        --- A client validates selected widths and ceilings without knowing the server's requirements.
        --- @return nil
        it("atomically validates received selections against the original offer", function()
            assert.is_true(localOffer:set(1, 2, 8, 200))
            assert.is_true(localOffer:set(2, 8, 48, 2 ^ 48 - 1))

            --- Encodes two raw selected slots for admission probes.
            --- @param firstWidth integer First selected width.
            --- @param firstMaximum integer First selected semantic maximum.
            --- @param secondWidth integer Second selected width.
            --- @param secondMaximum integer Second selected semantic maximum.
            --- @param high integer Second selected uint64 high word.
            --- @return string bytes Complete encoded selected vector.
            local function selection(firstWidth, firstMaximum, secondWidth, secondMaximum, high)
                assert.is_true(writer:reset())
                assert.is_true(writer:writeUnsigned(firstWidth, 1))
                assert.is_true(writer:writeUnsigned(firstMaximum, 6))
                assert.is_true(writer:writeUnsigned(0, 2))
                assert.is_true(writer:writeUnsigned(secondWidth, 1))
                assert.is_true(writer:writeUnsigned(secondMaximum, 6))
                assert.is_true(writer:writeUnsigned(high, 2))
                return writer:finish()
            end

            local valid = selection(7, 127, 40, 2 ^ 40 - 1, 0)
            assert.is_true(reader:reset(valid))
            assert.is_true(vector:readOffered(reader, localOffer, { 20, 2 ^ 32 }))
            assert.is_true(reader:finish().ok)
            assert.same({ 7, 127 }, { vector:get(1) })
            assert.same({ 40, 2 ^ 40 - 1 }, { vector:get(2) })
            for length = 0, #valid - 1 do
                assert.is_true(reader:reset(valid, 1, length))
                assert.same({ false, "truncated_input" }, { vector:readOffered(reader, localOffer, { 20, 2 ^ 32 }) })
                assert.equals(1, reader:getPosition())
                assert.same({ 7, 127 }, { vector:get(1) })
                assert.same({ 40, 2 ^ 40 - 1 }, { vector:get(2) })
            end
            local invalid = {
                { 1, 1, 40, 2 ^ 40 - 1, 0 },
                { 7, 128, 40, 2 ^ 40 - 1, 0 },
                { 8, 201, 40, 2 ^ 40 - 1, 0 },
                { 7, 19, 40, 2 ^ 40 - 1, 0 },
                { 7, 127, 49, 2 ^ 40 - 1, 0 },
                { 7, 127, 40, 2 ^ 40, 0 },
                { 7, 127, 40, 2 ^ 40 - 1, 1 },
            }
            for _, values in ipairs(invalid) do
                assert.is_true(reader:reset(selection(unpack(values))))
                assert.same({ false, "invalid_value" }, { vector:readOffered(reader, localOffer, { 20, 2 ^ 32 }) })
                assert.equals(1, reader:getPosition())
                assert.same({ 7, 127 }, { vector:get(1) })
                assert.same({ 40, 2 ^ 40 - 1 }, { vector:get(2) })
            end
            assert.is_true(reader:reset(valid))
            assert.same({ false, "invalid_profile_vector" }, { vector:readOffered(reader, localOffer, { 20, 2 ^ 48 }) })
            assert.equals(1, reader:getPosition())
            assert.same({ 40, 2 ^ 40 - 1 }, { vector:get(2) })
        end)

        --- A bootstrap prefix and numeric vector cross an actual in-memory datagram boundary.
        --- @return nil
        it("selects numeric slots from an in-memory bootstrap datagram", function()
            local network = MemoryNetwork:new()
            local client = MemoryTransport:new({ network = network })
            local server = MemoryTransport:new({ network = network })
            local clientAddress = assert(client:bind("client", 21001).value)
            local serverAddress = assert(server:bind("server", 21002).value)
            assert.is_true(localOffer:set(1, 1, 8, 255))
            assert.is_true(localOffer:set(2, 8, 48, 2 ^ 48 - 1))
            assert.is_true(Envelope.writeBootstrap(writer))
            assert.is_true(localOffer:write(writer))
            assert.is_true(client:send(writer:finish(), serverAddress).ok)
            local bytes, source = server:receive()
            assert.equals(clientAddress.key, source.key)
            local kind, _, _, offset = Envelope.inspect(bytes)
            assert.equals("bootstrap", kind)
            assert.is_true(reader:reset(bytes, offset))
            assert.is_true(remoteOffer:read(reader))
            assert.is_true(reader:finish().ok)
            assert.is_true(vector:selectOffers(localOffer, remoteOffer, { 200, 2 ^ 32 }))
            assert.same({ 33, 2 ^ 33 - 1 }, { vector:get(2) })
            assert.is_true(client:close().ok)
            assert.is_true(server:close().ok)
            assert.is_true(network:dispose().ok)
        end)

        --- Failed reads restore their cursor and retain the prior published offer.
        --- @return nil
        it("rejects every truncation and noncanonical high bits without partial publication", function()
            assert.is_true(localOffer:set(1, 1, 8, 255))
            assert.is_true(localOffer:set(2, 8, 16, 65535))
            assert.is_true(localOffer:write(writer))
            local bytes = writer:finish()
            assert.is_true(remoteOffer:set(1, 2, 8, 3))
            for length = 0, #bytes - 1 do
                assert.is_true(reader:reset(bytes, 1, length))
                assert.same({ false, "truncated_input" }, { remoteOffer:read(reader) })
                assert.equals(1, reader:getPosition())
                assert.same({ 2, 8, 3 }, { remoteOffer:get(1) })
                assert.same({ nil, "profile_offer_slot_unset" }, { remoteOffer:get(2) })
            end
            local bad = bytes:sub(1, 18) .. "\1" .. bytes:sub(20)
            assert.is_true(reader:reset(bad))
            assert.same({ false, "invalid_value" }, { remoteOffer:read(reader) })
            assert.equals(1, reader:getPosition())
            assert.same({ 2, 8, 3 }, { remoteOffer:get(1) })
        end)

        --- Every byte mutation is either a valid bounded offer or a non-raising parse refusal.
        --- @return nil
        it("rejects hostile single-byte mutations without raising", function()
            assert.is_true(localOffer:set(1, 1, 8, 255))
            assert.is_true(localOffer:set(2, 8, 16, 65535))
            assert.is_true(localOffer:write(writer))
            local bytes = writer:finish()
            for position = 1, #bytes do
                for value = 0, 255 do
                    local changed = bytes:sub(1, position - 1) .. string.char(value) .. bytes:sub(position + 1)
                    assert.is_true(reader:reset(changed))
                    local ok, accepted = pcall(remoteOffer.read, remoteOffer, reader)
                    assert.is_true(ok)
                    if accepted then
                        assert.is_true(reader:finish().ok)
                        for index = 1, 2 do
                            local minimum, maximum, ceiling = remoteOffer:get(index)
                            assert.is_true(minimum >= 1 and maximum >= minimum and maximum <= 48)
                            assert.is_true(ceiling <= 2 ^ maximum - 1)
                        end
                    else
                        assert.equals(1, reader:getPosition())
                    end
                end
            end
        end)

        --- Invalid slots and unavailable writer space never append an offer prefix.
        --- @return nil
        it("preflights completeness, semantic ranges and entire writer capacity", function()
            assert.same({ false, "profile_offer_incomplete" }, { localOffer:write(writer) })
            assert.same({ false, "invalid_profile_width_offer" }, { localOffer:set(1, 1, 8, 256) })
            assert.is_true(localOffer:set(1, 1, 8, 255))
            assert.is_true(localOffer:set(2, 1, 8, 255))
            assert.is_true(writer:writeBytes(string.rep("x", 13)))
            local position = writer:getLength()
            assert.same({ false, "writer_capacity" }, { localOffer:write(writer) })
            assert.equals(position, writer:getLength())
            assert.same({ false, "profile_offer_incomplete" },
                { vector:selectOffers(localOffer, remoteOffer, { 1, 1 }) })
        end)

        --- Cleanup failure preserves accounting and fences the owner until retry.
        --- @return nil
        it("retains accounting across a cleanup failure", function()
            Reservation.release = function() error("injected_release_failure") end
            assert.same({ false, "profile_offer_disposal_failed" }, { localOffer:dispose() })
            assert.same({ nil, "profile_offer_closed" }, { localOffer:get(1) })
            Reservation.release = release
            assert.is_true(localOffer:dispose())
        end)
    end)
end
