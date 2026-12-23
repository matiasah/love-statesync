--- Verifies finite fragment-width selection and exact minimum-datagram feasibility.

local FragmentProfile = require("statesync.connection.FragmentProfile")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Writer = require("statesync.codec.ByteWriter")
local Reader = require("statesync.codec.ByteReader")
local FragmentHeader = require("statesync.connection.FragmentHeader")
local ReliableBlock = require("statesync.connection.ReliableBlock")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")

--- Registers deterministic fragment fixed-point cases.
--- @return nil
describe("FragmentProfile", function()
    local options

    --- Creates a small profile whose width changes increase the identity extent.
    --- @return nil
    before_each(function()
        options = {
            blockBytes = 128, datagramBytes = 100, fixedBytes = 90, blockBits = 8,
            minimumPayload = 1, maximumFragments = 32,
            localIndex = { minimum = 1, maximum = 8, ceiling = 255 },
            remoteIndex = { minimum = 1, maximum = 8, ceiling = 255 },
            localCount = { minimum = 1, maximum = 8, ceiling = 255 },
            remoteCount = { minimum = 1, maximum = 8, ceiling = 255 },
        }
    end)

    --- Increasing widths reduces usable payload and can require another width increase.
    --- @return nil
    it("iterates to the smallest stable aligned fragment geometry", function()
        assert.same({ 5, 5, 19, 7, 31, 31 }, { FragmentProfile.solve(options) })
    end)

    --- Selected widths and payload capacity fit each fragment and reassemble the full parent.
    --- @return nil
    it("drives the existing fragment sender and receiver at the selected minimum MTU", function()
        local indexBits, countBits, count, payloadSize, indexMaximum, countMaximum = FragmentProfile.solve(options)
        local budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 2048 }) })
        local payload = string.rep("a", options.blockBytes)
        local sender = ReliableBlock:new({ budget = budget, payload = payload, fragmentBytes = payloadSize,
            maximumFragments = options.maximumFragments, maximumRetries = 0, now = 0, deadline = 10 })
        local receiver = FragmentReceiver:new({ budget = budget, totalBytes = #payload, fragmentBytes = payloadSize,
            maximumFragments = options.maximumFragments, now = 0, deadline = 10 })
        local header = FragmentHeader:new({ budget = budget, blockBits = options.blockBits, blockMaximum = 255,
            indexBits = indexBits, indexMaximum = indexMaximum, countBits = countBits, countMaximum = countMaximum })
        local writer = Writer:new({ budget = budget, capacity = options.datagramBytes })
        local reader = Reader:new({ budget = budget, maximumBytes = options.datagramBytes })
        for index = 0, count - 1 do
            local parent, offset, length = sender:prepare(index, 0, 1)
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBytes(string.rep("x", options.fixedBytes)))
            assert.is_true(header:write(writer, 1, index, count))
            assert.is_true(writer:writeBytesSlice(parent, offset, length))
            local bytes = writer:finish()
            assert.equals(options.fixedBytes + 3 + length, #bytes)
            if index < count - 1 then assert.equals(options.datagramBytes, #bytes) end
            assert.is_true(sender:commit(index))
            assert.is_true(reader:reset(bytes, options.fixedBytes + 1))
            assert.same({ true, 1, index, count }, { header:read(reader) })
            local fragment = reader:readBytes(length)
            assert.is_true(reader:finish().ok)
            assert.is_true(receiver:beginPacket())
            assert.is_true(receiver:stage(index, fragment))
            if index == count - 1 then assert.is_true(receiver:prepareCompletion()) end
            assert.is_true(receiver:commitPacket())
            assert.is_true(sender:acknowledge(index))
        end
        local assembled, lease = receiver:take()
        assert.equals(payload, assembled)
        assert.is_true(lease:release().ok)
        assert.is_true(sender:dispose())
        assert.is_true(receiver:dispose())
        header:dispose()
        writer:dispose()
        reader:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- The maximum block is evaluated using the actual minimum packet size and metadata.
    --- @return nil
    it("calculates a full-size block using exact header alignment", function()
        options.blockBytes, options.datagramBytes, options.fixedBytes, options.blockBits = 262144, 1200, 23, 16
        options.minimumPayload, options.maximumFragments = 256, 1024
        options.localCount.maximum, options.remoteCount.maximum = 11, 11
        options.localCount.ceiling, options.remoteCount.ceiling = 2047, 2047
        assert.same({ 8, 8, 224, 1173, 255, 255 }, { FragmentProfile.solve(options) })
    end)

    --- A negotiated field or geometry cap must reject rather than silently shrink the block.
    --- @return nil
    it("rejects insufficient payload, fragment count or semantic ceilings", function()
        options.minimumPayload = 8
        assert.same({ nil, "unsupported_wire_profile" }, { FragmentProfile.solve(options) })
        options.minimumPayload, options.maximumFragments = 1, 18
        assert.same({ nil, "unsupported_wire_profile" }, { FragmentProfile.solve(options) })
        options.maximumFragments = 32
        options.remoteCount.ceiling = 18
        assert.same({ nil, "unsupported_wire_profile" }, { FragmentProfile.solve(options) })
        options.remoteCount.ceiling = 255
        options.remoteIndex.maximum, options.remoteIndex.ceiling = 3, 7
        assert.same({ nil, "unsupported_wire_profile" }, { FragmentProfile.solve(options) })
    end)

    --- Width count represents the count itself while index represents count minus one.
    --- @return nil
    it("distinguishes exact power-of-two count and final index", function()
        options.blockBytes, options.datagramBytes, options.fixedBytes = 8, 20, 17
        options.maximumFragments = 8
        assert.same({ 3, 4, 8, 1, 7, 15 }, { FragmentProfile.solve(options) })
    end)

    --- Exhaustive small cases compare the monotone solver against every supported width pair.
    --- @return nil
    it("matches exhaustive width selection across small packet and block boundaries", function()
        for bytes = 1, 64 do
            for mtu = 93, 100 do
                options.blockBytes, options.datagramBytes = bytes, mtu
                local bestIndex, bestCount, bestFragments, bestPayload
                for index = 1, 8 do
                    for count = 1, 8 do
                        local available = mtu - options.fixedBytes - math.ceil((options.blockBits + index + count) / 8)
                        if available >= options.minimumPayload then
                            local fragments = math.ceil(bytes / available)
                            if fragments <= options.maximumFragments and fragments - 1 < 2 ^ index
                                and fragments < 2 ^ count and
                                (not bestIndex or index + count < bestIndex + bestCount) then
                                bestIndex, bestCount, bestFragments, bestPayload = index, count, fragments, available
                            end
                        end
                    end
                end
                local actualIndex, actualCount, fragments, available = FragmentProfile.solve(options)
                if bestIndex then
                    assert.same({ bestIndex, bestCount, bestFragments, bestPayload },
                        { actualIndex, actualCount, fragments, available })
                else
                    assert.same({ nil, "unsupported_wire_profile" }, { actualIndex, actualCount })
                end
            end
        end
    end)

    --- Invalid limits and malformed offer records fail without executing a solver.
    --- @return nil
    it("rejects invalid and unrepresentable profile inputs", function()
        options.blockBytes = 262145
        assert.same({ nil, "invalid_fragment_profile" }, { FragmentProfile.solve(options) })
        options.blockBytes = 128
        options.localIndex.extra = true
        assert.same({ nil, "invalid_fragment_profile" }, { FragmentProfile.solve(options) })
        options.localIndex.extra = nil
        options.remoteCount.maximum = 33
        assert.same({ nil, "invalid_fragment_profile" }, { FragmentProfile.solve(options) })
        assert.same({ nil, "invalid_fragment_profile" }, { FragmentProfile.solve("invalid") })
    end)
end)
