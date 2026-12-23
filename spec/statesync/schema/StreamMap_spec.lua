--- Tests bounded, locale-independent named-stream and entity-pool assignments.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local StreamMap = require("statesync.schema.StreamMap")

--- Registers canonical stream-map cases.
--- @return nil
describe("StreamMap", function()
    local budget, map, derive, release

    --- Creates an accounting parent for each mapping.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 5000, bytes = 262080 }) })
        derive, release = LoggerFactory.derive, Reservation.release
    end)

    --- Retires the map and its parent after each case.
    --- @return nil
    after_each(function()
        LoggerFactory.derive, Reservation.release = derive, release
        if map then map:dispose() end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Stream IDs are determined by UTF-8 byte order, independent of input order.
    --- @return nil
    it("assigns canonical names followed by entity-pool slots", function()
        local names = { "\195\169", "a", "Z", "aa", "\195\164" }
        map = StreamMap:new({ budget = budget, names = names, poolSize = 2, maxStreams = 8 })
        names[1] = "changed"
        local expected = { "Z", "a", "aa", "\195\164", "\195\169" }
        for id, name in ipairs(expected) do
            assert.equals(id, map:getId(name))
            assert.equals(name, map:getName(id))
        end
        assert.equals(6, map:getPoolId(0))
        assert.equals(7, map:getPoolId(1))
        assert.same({ 5, 2, 8, 8, 8 }, { map:getCounts() })
        assert.equals(6, budget:getUsage("items"))
        assert.equals(8, budget:getUsage("bytes"))
    end)

    --- Invalid names, duplicate bytes, sparse arrays and excess capacities fail before publication.
    --- @return nil
    it("rejects malformed, reserved, duplicate and excessive declarations", function()
        for _, name in ipairs({ "", "entity", "\0", "a\31", "\127", "\194\133", "\255", string.rep("a", 65) }) do
            assert.has_error(function() StreamMap:new({ budget = budget, names = { name } }) end)
        end
        for _, names in ipairs({ { "x", "x" }, { [1] = "x", [3] = "y" }, { a = "x" } }) do
            assert.has_error(function() StreamMap:new({ budget = budget, names = names }) end)
        end
        assert.has_error(function()
            StreamMap:new({ budget = budget, names = { "x" }, poolSize = 1, maxStreams = 2 })
        end)
        assert.equals(0, budget:getActiveReservations())
    end)

    --- The documented 4000-stream case must not alias names or confuse count with maximum ID.
    --- @return nil
    it("maps 4000 streams and a maximum 24-bit pool slot without collisions", function()
        local names = {}
        for index = 4000, 1, -1 do names[#names + 1] = string.format("stream%04d", index) end
        map = StreamMap:new({ budget = budget, names = names, poolSize = 16777216 - 4001,
            maxStreams = 16777216 })
        for index = 1, 4000 do
            local name = string.format("stream%04d", index)
            assert.equals(index, map:getId(name))
            assert.equals(name, map:getName(index))
        end
        assert.equals(16777215, map:getPoolId(16777216 - 4002))
        assert.equals(16777216, select(3, map:getCounts()))
    end)

    --- Invalid lookups and retirement never silently return a usable ID.
    --- @return nil
    it("reports invalid lookups and closed state explicitly", function()
        map = StreamMap:new({ budget = budget, names = { "x" } })
        assert.same({ nil, "stream_name_not_found" }, { map:getId("missing") })
        assert.same({ nil, "invalid_stream_name" }, { map:getId("\0") })
        assert.same({ nil, "invalid_named_stream_id" }, { map:getName(0) })
        assert.same({ nil, "invalid_stream_pool_slot" }, { map:getPoolId(0) })
        map:dispose()
        assert.same({ nil, "stream_map_closed" }, { map:getId("x") })
        assert.same({ nil, "stream_map_closed" }, { map:getCounts() })
    end)

    --- A failed logger initialization and failed rollback retain the fenced owner for retry.
    --- @return nil
    it("preserves ownership when constructor cleanup fails", function()
        LoggerFactory.derive = function() error("injected_logger_failure") end
        Reservation.release = function() error("injected_release_failure") end
        local ok, partial = pcall(StreamMap.new, StreamMap, { budget = budget, names = { "x" } })
        LoggerFactory.derive, Reservation.release = derive, release
        assert.is_false(ok)
        map = partial
        assert.same({ nil, "stream_map_closed" }, { map:getId("x") })
        assert.equals(1, budget:getActiveReservations())
        map:dispose()
        assert.equals(0, budget:getActiveReservations())
    end)

    --- Exhausted accounting fails without retaining or returning a mapping.
    --- @return nil
    it("rejects insufficient name-byte capacity without leaving a reservation", function()
        assert.is_true(budget:dispose().ok)
        budget = Budget:new({ limits = Limits:new({ items = 10, bytes = 1 }) })
        assert.has_error(function() StreamMap:new({ budget = budget, names = { "ab" } }) end,
            "stream_map_capacity_unavailable")
        assert.equals(0, budget:getActiveReservations())
    end)
end)
