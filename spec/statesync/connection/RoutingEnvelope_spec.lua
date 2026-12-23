--- Qualifies fixed routing bytes, enclosing slices and atomic prefix construction without networking.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Writer = require("statesync.codec.ByteWriter")
local Envelope = require("statesync.connection.RoutingEnvelope")
local AllocationProbe = require("spec.support.AllocationProbe")

--- Registers stateless classification independent of byte-storage selection.
--- @return nil
describe("RoutingEnvelope inspection", function()
    --- A literal whitelist independently identifies every supported prefix among all 256 bytes.
    --- @return nil
    it("classifies all byte values without extracting tokens or accepting reserved encodings", function()
        local known = { [13] = 0, [29] = 4, [93] = 8, [157] = 12, [221] = 16 }
        for byte = 0, 255 do
            local bytes = string.char(byte) .. string.rep("\0", 16)
            local kind, tokenOffset, tokenLength, payloadOffset, reason = Envelope.inspect(bytes)
            assert.equals(5, select("#", Envelope.inspect(bytes)))
            if known[byte] == 0 then
                assert.equals("bootstrap", kind)
                assert.is_nil(tokenOffset)
                assert.equals(0, tokenLength)
                assert.equals(2, payloadOffset)
                assert.is_nil(reason)
            elseif known[byte] then
                assert.equals("connected", kind)
                assert.equals(2, tokenOffset)
                assert.equals(known[byte], tokenLength)
                assert.equals(known[byte] + 2, payloadOffset)
                assert.is_nil(reason)
            else
                assert.is_nil(kind)
                assert.is_nil(tokenOffset)
                assert.is_nil(tokenLength)
                assert.is_nil(payloadOffset)
                assert.equals(byte == 45 and "inert_probe" or "invalid_envelope", reason)
            end
        end
    end)

    --- Neighboring bytes outside the slice must not rescue any truncated token.
    --- @return nil
    it("preflights every token length against the actual enclosing slice", function()
        for index, length in ipairs({ 4, 8, 12, 16 }) do
            local bytes = "x" .. string.char(({ 29, 93, 157, 221 })[index]) .. string.rep("\255", length) .. "y"
            for available = 0, length do
                local kind, tokenOffset, tokenLength, payloadOffset, reason = Envelope.inspect(bytes, 2, available)
                assert.is_nil(kind)
                assert.is_nil(tokenOffset)
                assert.is_nil(tokenLength)
                assert.is_nil(payloadOffset)
                assert.equals("truncated_envelope", reason)
            end
            local kind, tokenOffset, tokenLength, payloadOffset = Envelope.inspect(bytes, 2, length + 1)
            assert.equals("connected", kind)
            assert.equals(3, tokenOffset)
            assert.equals(length, tokenLength)
            assert.equals(length + 3, payloadOffset)
        end
    end)

    --- Bootstrap size is the complete supplied slice, not the unrelated containing string.
    --- @return nil
    it("enforces the complete 1200-byte bootstrap ceiling and drops inert payloads without parsing", function()
        local bytes = "x\13" .. string.rep("\0", 1200) .. "y"
        local kind, tokenOffset, tokenLength, payloadOffset = Envelope.inspect(bytes, 2, 1200)
        assert.equals("bootstrap", kind)
        assert.is_nil(tokenOffset)
        assert.equals(0, tokenLength)
        assert.equals(3, payloadOffset)
        local reason
        kind, tokenOffset, tokenLength, payloadOffset, reason = Envelope.inspect(bytes, 2, 1201)
        assert.is_nil(kind)
        assert.is_nil(tokenOffset)
        assert.is_nil(tokenLength)
        assert.is_nil(payloadOffset)
        assert.equals("bootstrap_too_large", reason)
        for byte = 0, 255 do
            kind, tokenOffset, tokenLength, payloadOffset, reason = Envelope.inspect("\45" .. string.char(byte))
            assert.is_nil(kind)
            assert.is_nil(tokenOffset)
            assert.is_nil(tokenLength)
            assert.is_nil(payloadOffset)
            assert.equals("inert_probe", reason)
        end
    end)

    --- Bad caller coordinates and datagram values fail without conversion or out-of-slice access.
    --- @return nil
    it("rejects malformed types and slices without raising", function()
        for _, bytes in ipairs({ false, 1, {}, setmetatable({}, { __index = error, __tostring = error }) }) do
            local _, _, _, _, reason = Envelope.inspect(bytes)
            assert.equals("invalid_datagram", reason)
        end
        local _, _, _, _, reason = Envelope.inspect(nil)
        assert.equals("invalid_datagram", reason)
        for _, offset in ipairs({ 0, -1, 0.5, 3, math.huge, 0 / 0, "1", false, {} }) do
            _, _, _, _, reason = Envelope.inspect("\13", offset)
            assert.equals("invalid_envelope_slice", reason)
        end
        for _, length in ipairs({ -1, 0.5, 2, math.huge, 0 / 0, "1", false, {} }) do
            _, _, _, _, reason = Envelope.inspect("\13", 1, length)
            assert.equals("invalid_envelope_slice", reason)
        end
        _, _, _, _, reason = Envelope.inspect("")
        assert.equals("truncated_envelope", reason)
        _, _, _, _, reason = Envelope.inspect("\13", 2, 0)
        assert.equals("truncated_envelope", reason)
        assert.equals("bootstrap", Envelope.inspect("\13"))
    end)
end)

for _, backend in ipairs({ "pure", "ffi" }) do
    --- Registers shared atomic-prefix cases on one actual selected byte backend.
    --- @return nil
    describe("RoutingEnvelope construction " .. backend, function()
        local budget, writers, writer

        --- Creates and tracks one bounded empty datagram builder.
        --- @param capacity integer? Fixed bytes; defaults to 64.
        --- @return SyncByteWriter writer Tracked output owner.
        local function create(capacity)
            local value = Writer:new({ budget = budget, capacity = capacity or 64, backend = backend })
            writers[#writers + 1] = value
            return value
        end

        --- Supplies finite reusable builder storage, not a connection or response budget.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 1024 }) })
            writers = {}
            writer = create()
        end)

        --- Retires every explicitly selected output owner.
        --- @return nil
        after_each(function()
            for _, value in ipairs(writers) do value:dispose() end
            assert.equals(0, budget:getActiveReservations())
            assert.is_true(budget:dispose().ok)
        end)

        --- Independent literal vectors include binary NUL/non-UTF8 token bytes.
        --- @return nil
        it("writes exact bootstrap probe and all connected token prefix goldens", function()
            assert.is_true(Envelope.writeBootstrap(writer))
            assert.equals("\13", writer:finish())
            assert.is_true(writer:reset())
            assert.is_true(Envelope.writeProbe(writer))
            assert.equals("\45", writer:finish())
            for index, length in ipairs({ 4, 8, 12, 16 }) do
                local token = string.rep("\0\255", length / 2)
                local prefix = ({ "\29", "\93", "\157", "\221" })[index]
                assert.is_true(writer:reset())
                assert.is_true(Envelope.writeConnected(writer, token))
                assert.equals(prefix .. token, writer:finish())
                local kind, tokenOffset, tokenLength, payloadOffset = Envelope.inspect(prefix .. token)
                assert.equals("connected", kind)
                assert.equals(2, tokenOffset)
                assert.equals(length, tokenLength)
                assert.equals(length + 2, payloadOffset)
            end
        end)

        --- Token-domain and complete-prefix admission must precede the envelope byte.
        --- @return nil
        it("rejects malformed tokens and capacity failures without partial prefix output", function()
            for _, token in ipairs({ "", "abc", "abcde", string.rep("x", 20), false, 1, {} }) do
                assert.is_true(writer:reset())
                local before = writer._backend:finish(64)
                assert.is_false(Envelope.writeConnected(writer, token))
                assert.equals("invalid_value", writer:getError())
                assert.equals(0, writer:getLength())
                assert.equals(before, writer._backend:finish(64))
            end
            for _, length in ipairs({ 4, 8, 12, 16 }) do
                local short = create(length)
                assert.is_false(Envelope.writeConnected(short, string.rep("x", length)))
                assert.equals("writer_capacity", short:getError())
                assert.equals(0, short:getLength())
                assert.equals(string.rep("\0", length), short._backend:finish(length))
            end
        end)

        --- Prefixes belong at byte zero, never after existing bytes or pending packed bits.
        --- @return nil
        it("preserves started builds and respects finished or closed writer failures", function()
            assert.is_true(writer:writeBool(true))
            local before = writer._backend:finish(64)
            assert.is_false(Envelope.writeConnected(writer, "abcd"))
            assert.equals("invalid_value", writer:getError())
            assert.equals(1, writer:getBitOffset())
            assert.equals(before, writer._backend:finish(64))
            assert.is_true(writer:reset())
            assert.is_true(Envelope.writeBootstrap(writer))
            assert.is_false(Envelope.writeProbe(writer))
            assert.equals(1, writer:getLength())
            assert.is_true(writer:reset())
            assert.equals("", writer:finish())
            assert.is_false(Envelope.writeBootstrap(writer))
            assert.equals("writer_finished", writer:getError())
            writer:dispose()
            assert.is_false(Envelope.writeConnected(writer, "abcd"))
            assert.equals("writer_closed", writer:getError())
        end)

        --- Both actual prefix writing and raw classification are measured without token slicing.
        --- @return nil
        it("keeps 10000 warmed prefix write and inspect cycles below 4 KiB", function()
            local token, bytes = "\0\255abcdef", "\93\0\255abcdefBODY"
            --- Reuses one real output owner and a borrowed immutable input datagram.
            --- @param count integer Fixed complete prefix/classification iterations.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    if not writer:reset() or not Envelope.writeConnected(writer, token)
                        or writer:getLength() ~= 9 then error("envelope_write_failed") end
                    local kind, position, length, payload, reason = Envelope.inspect(bytes)
                    if kind ~= "connected" or position ~= 2 or length ~= 8 or payload ~= 10
                        or reason ~= nil then error("envelope_inspection_failed") end
                end
            end
            local completed, growth = AllocationProbe.measure(cycle, 10000)
            assert.is_true(completed)
            assert.is_true(growth <= 4, ("envelope prefix path grew %.3f KiB; limit 4 KiB"):format(growth))
            assert.equals("\93" .. token, writer:finish())
            print(("%s routing envelope: 10000 prefix/inspect cycles; %.3f KiB Lua heap; limit 4 KiB")
                :format(backend, growth))
        end)
    end)
end
