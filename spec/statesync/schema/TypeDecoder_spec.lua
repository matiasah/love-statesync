--- Exercises canonical, bounded and incremental wire-type descriptor reconstruction.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local WireType = require("statesync.codec.WireType")
local T = require("statesync.codec.WireTypes")
local TypeDecoder = require("statesync.schema.TypeDecoder")
local Schema = require("statesync.schema.Schema")
local MessageBinding = require("statesync.schema.MessageBinding")

--- Registers canonical descriptor and ownership cases.
--- @return nil
describe("TypeDecoder", function()
    local budget, decoder, release, derive

    --- Creates a finite decoder with sufficient per-result accounting capacity.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 300000, bytes = 2000000 }) })
        release, derive = Reservation.release, LoggerFactory.derive
        decoder = TypeDecoder:new({ budget = budget, maximumNodes = 256 })
    end)

    --- Restores injected capabilities and retires all owners.
    --- @return nil
    after_each(function()
        Reservation.release, LoggerFactory.derive = release, derive
        decoder:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Runs one valid descriptor one transition at a time and transfers its reservation.
    --- @param original SyncWireType Qualified original declaration.
    --- @return SyncWireType decoded Reconstructed qualified declaration.
    --- @return SyncReservation reservation Consumer-owned result accounting.
    local function decode(original)
        assert.is_true(decoder:begin(original:getSignature()))
        local state, total = "pending", 0
        while state == "pending" do
            local processed
            state, processed = decoder:step(1)
            assert.is_not_nil(state)
            assert.equals(1, processed)
            total = total + 1
            assert.is_true(total <= 10000)
        end
        local result, lease = decoder:take()
        assert.is_true(WireType.isQualified(result))
        assert.equals(original:getSignature(), result:getSignature())
        return result, lease
    end

    --- Every built-in descriptor kind reconstructs its exact canonical signature.
    --- @return nil
    it("rebuilds primitive, named and recursively composed qualified types", function()
        local types = {
            T.bool, T.uint8, T.int16, T.varuint, T.varint, T.float32, T.float64,
            T.string(2, 1024), T.blob(4, 2048), T.bytes(17), T.uint64, T.int64, T.uintBits(37),
            T.enum({ "red", "青", "green" }), T.flags({ "first", "second" }),
            T.fixed(-10, 10, 0.5, { clamp = true }), T.optional(T.uint16),
            T.array(T.optional(T.bool), 7),
            T.struct({ { "value", T.uint16 }, { "visible", T.bool } }),
            T.named("Meaning", T.array(T.uintBits(3), 9)),
            T.nativeUint64(), T.nativeInt64(),
        }
        for _, original in ipairs(types) do
            local result, lease = decode(original)
            assert.same({ original:getBitBounds() }, { result:getBitBounds() })
            assert.is_true(lease:release().ok)
        end
    end)

    --- A slice never includes adjacent bytes or requires copying its entire parent buffer.
    --- @return nil
    it("rebuilds an exact bounded slice of a larger enclosing input", function()
        local signature = T.named("Record", T.optional(T.uint16)):getSignature()
        local enclosing = string.rep("x", 70000) .. signature .. T.bool:getSignature()
        assert.is_true(decoder:beginSlice(enclosing, 70001, #signature))
        local state = "pending"
        while state == "pending" do state = decoder:step(1) end
        assert.equals("ready", state)
        local result, lease = decoder:take()
        assert.equals(signature, result:getSignature())
        assert.is_true(lease:release().ok)
        assert.is_true(decoder:beginSlice(enclosing, 70001, #signature - 1))
        local reason
        state = "pending"
        while state == "pending" do state, reason = decoder:step(1) end
        assert.is_nil(state)
        assert.is_string(reason)
        assert.is_true(decoder:abort())
    end)

    --- Short descriptors admit only the nodes that can fit in their encoding.
    --- @return nil
    it("decodes a nested descriptor within a modest item budget", function()
        local small = Budget:new({ limits = Limits:new({ items = 512, bytes = 4096 }) })
        local limited = TypeDecoder:new({ budget = small, maximumNodes = 256 })
        local signature = T.optional(T.uint8):getSignature()
        assert.is_true(limited:begin(signature))
        local state = "pending"
        while state == "pending" do state = limited:step(1) end
        assert.equals("ready", state)
        local result, lease = limited:take()
        assert.equals(signature, result:getSignature())
        assert.is_true(lease:release().ok)
        limited:dispose()
        assert.equals(0, small:getActiveReservations())
        assert.is_true(small:dispose().ok)
    end)

    --- Invalid coordinates neither reserve output nor begin parsing.
    --- @return nil
    it("rejects malformed descriptor slices before admission", function()
        local bytes = T.bool:getSignature()
        for _, slice in ipairs({ { 0, 2 }, { 1, 1 }, { 1, #bytes + 1 },
            { #bytes + 1, 2 }, { 1.5, 2 }, { 1, 0 / 0 }, { math.huge, 2 } }) do
            assert.same({ false, "invalid_type_descriptor" }, { decoder:beginSlice(bytes, slice[1], slice[2]) })
            assert.equals(0, budget:getUsage("bytes"))
            assert.same({ nil, "type_decoder_not_started" }, { decoder:step(1) })
        end
    end)

    --- A reconstructed type produces the same actual wire payload as the original.
    --- @return nil
    it("rebuilds a codec that interoperates with the original declaration", function()
        local original = T.struct({ { "count", T.uint16 }, { "visible", T.bool } })
        local rebuilt, lease = decode(original)
        local serverSchema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1,
            maximumBytes = 512 })
        local clientSchema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1,
            maximumBytes = 512 })
        serverSchema:message("Record", "reliable"):field("value", original)
        clientSchema:message("Record", "reliable"):field("value", rebuilt)
        assert.is_true(serverSchema:freeze())
        assert.is_true(clientSchema:freeze())
        local options = { budget = budget, schema = serverSchema, maximumTypeId = 16,
            maximumUnreliableBytes = 0, maximumReliableBytes = 32 }
        local serverBinding = MessageBinding:new(options)
        options.schema = clientSchema
        local clientBinding = MessageBinding:new(options)
        assert.same({ "ready", 1 }, { serverBinding:step(1) })
        assert.same({ "ready", 1 }, { clientBinding:step(1) })
        local encoder = assert(serverBinding:get(16))
        local readerCodec = assert(clientBinding:get(16))
        local writer = Writer:new({ budget = budget, capacity = 32 })
        local reader = Reader:new({ budget = budget, maximumBytes = 32 })
        assert.is_true(encoder:write(writer, { count = 513, visible = true }))
        assert.is_true(reader:reset(writer:finish()))
        assert.same({ count = 513, visible = true }, readerCodec:readExact(reader))
        writer:dispose()
        reader:dispose()
        serverBinding:dispose()
        clientBinding:dispose()
        serverSchema:dispose()
        clientSchema:dispose()
        assert.is_true(lease:release().ok)
    end)

    --- Truncated recursive descriptors must fail without exposing a partial type.
    --- @return nil
    it("rejects every truncated prefix of a nested descriptor", function()
        local original = T.named("Record", T.array(T.struct({
            { "id", T.uint16 }, { "state", T.enum({ "on", "off" }) },
        }), 8)):getSignature()
        for length = 2, #original - 1 do
            assert.is_true(decoder:begin(original:sub(1, length)))
            local state, reason = "pending", nil
            while state == "pending" do state, reason = decoder:step(32) end
            assert.is_nil(state)
            assert.is_string(reason)
            assert.same({ nil, reason }, { decoder:take() })
            assert.is_true(decoder:abort())
        end
    end)

    --- Invalid versions, malformed names, noncanonical leaves and node excess are fenced.
    --- @return nil
    it("rejects malformed, noncanonical and over-node-budget descriptors", function()
        local cases = {
            "\2\1" .. string.rep("\0", 8),
            "\1\255",
            "\1\1\0\0\0\0\1\0\0\0",
            "\1\14\2\0\1x\1x",
            "\1\16\0",
            "\1\21\1\1x\2\0\1\255",
        }
        for _, bytes in ipairs(cases) do
            assert.is_true(decoder:begin(bytes))
            local state, reason = "pending", nil
            while state == "pending" do state, reason = decoder:step(32) end
            assert.is_nil(state)
            assert.is_string(reason)
            assert.is_true(decoder:abort())
        end
        decoder:dispose()
        decoder = TypeDecoder:new({ budget = budget, maximumNodes = 1 })
        assert.is_true(decoder:begin(T.optional(T.bool):getSignature()))
        assert.same({ nil, "type_descriptor_node_limit" }, { decoder:step(32) })
        assert.is_true(decoder:abort())
    end)

    --- Recursive descriptor depth is checked before any deeply nested constructor runs.
    --- @return nil
    it("rejects nested descriptors beyond the type-depth ceiling", function()
        local bytes = T.bool:getSignature()
        for _ = 1, 17 do
            bytes = "\1\15" .. string.char(#bytes % 256, math.floor(#bytes / 256)) .. bytes
        end
        assert.is_true(decoder:begin(bytes))
        assert.same({ nil, "type_descriptor_depth_limit" }, { decoder:step(32) })
        assert.is_true(decoder:abort())
    end)

    --- Every single-byte primitive mutation either fails or reconstructs its exact input.
    --- @return nil
    it("safely handles every single-byte primitive descriptor mutation", function()
        local original = T.bool:getSignature()
        for position = 1, #original do
            for value = 0, 255 do
                local bytes = original:sub(1, position - 1) .. string.char(value) .. original:sub(position + 1)
                assert.is_true(decoder:begin(bytes))
                local state = "pending"
                while state == "pending" do state = decoder:step(32) end
                if state == "ready" then
                    local wireType, lease = decoder:take()
                    assert.equals(bytes, wireType:getSignature())
                    assert.is_true(lease:release().ok)
                else
                    assert.is_nil(state)
                    assert.is_true(decoder:abort())
                end
            end
        end
    end)

    --- Result accounting must be admitted before any untrusted descriptor work.
    --- @return nil
    it("refuses insufficient output capacity without starting a decode", function()
        local small = Budget:new({ limits = Limits:new({ items = 100, bytes = 1 }) })
        local limited = TypeDecoder:new({ budget = small, maximumBytes = 10, maximumNodes = 1 })
        assert.same({ false, "type_descriptor_capacity_unavailable" }, { limited:begin(T.bool:getSignature()) })
        assert.same({ nil, "type_decoder_not_started" }, { limited:step(1) })
        limited:dispose()
        assert.is_true(small:dispose().ok)
    end)

    --- Maximum array declarations reconstruct without element-count-sized constructor work.
    --- @return nil
    it("reconstructs the maximum permitted array count", function()
        local result, lease = decode(T.array(T.bool, 65535))
        assert.equals(65536, result:getMaximumDecodedItems())
        assert.is_true(lease:release().ok)
    end)

    --- Result ownership remains charged after take until the consumer explicitly releases it.
    --- @return nil
    it("transfers output accounting instead of releasing it during take", function()
        local _, lease = decode(T.uint8)
        local bytes = budget:getUsage("bytes")
        assert.is_true(bytes > 0)
        decoder:dispose()
        assert.equals(bytes, budget:getUsage("bytes"))
        assert.is_true(lease:release().ok)
    end)

    --- A failed output release fences reuse until cleanup succeeds on explicit retry.
    --- @return nil
    it("retains a failed abort reservation for retry", function()
        assert.is_true(decoder:begin(T.uint8:getSignature()))
        local lease = decoder._outputReservation
        Reservation.release = function(owner)
            if rawequal(owner, lease) then error("injected_release_failure") end
            return release(owner)
        end
        assert.same({ false, "type_decoder_cleanup_failed" }, { decoder:abort() })
        assert.same({ false, "type_decoder_in_use" }, { decoder:begin(T.uint8:getSignature()) })
        Reservation.release = release
        assert.is_true(decoder:abort())
        local _, transferred = decode(T.bool)
        assert.is_true(transferred:release().ok)
    end)

    --- Constructor cleanup exposes its fenced owner if its reservation cannot be released.
    --- @return nil
    it("preserves failed constructor retirement for explicit retry", function()
        decoder:dispose()
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(TypeDecoder.new, TypeDecoder, { budget = budget, maximumNodes = 1 })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        decoder = partial
        assert.same({ false, "type_decoder_closed" }, { decoder:begin(T.bool:getSignature()) })
        decoder:dispose()
    end)
end)
