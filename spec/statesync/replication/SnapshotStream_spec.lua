--- Exercises atomic bounded snapshots independently of transport and cluster membership.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local World = require("statesync.world.World")
local SnapshotStream = require("statesync.replication.SnapshotStream")

--- Registers snapshot lifecycle and framing cases.
--- @return nil
describe("SnapshotStream", function()
    local budget, schema, world, declaration, sender, receiver, first, second

    --- Creates a two-entity authority range and isolated receiver.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 16384, bytes = 131072 }) })
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumEntityClasses = 1,
            maximumFields = 1, maximumBytes = 1024, poolSize = 1 })
        declaration = schema:entityClass("Item"):attribute("value", T.uint16)
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, schema = schema, name = "test", maximumEntities = 2 })
        first = assert(world:spawn(declaration, { value = 10 }))
        second = assert(world:spawn(declaration, { value = 20 }))
        local options = { budget = budget, entityClass = declaration, authority = 1,
            epoch = 5, firstId = 1, lastId = 2 }
        sender, receiver = SnapshotStream:new(options), SnapshotStream:new(options)
    end)

    --- Releases all peak staging and codec accounting.
    --- @return nil
    after_each(function()
        assert.is_true(sender:dispose())
        assert.is_true(receiver:dispose())
        assert.is_true(world:dispose())
        schema:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Encodes an initial complete snapshot.
    --- @return string bytes Complete frame.
    local function initial()
        return assert(sender:capture({
            { id = 1, generation = 1, entity = first }, { id = 2, generation = 1, entity = second },
        }, 1))
    end

    --- Invalid complete frames cannot publish partial state or advance the receive sequence.
    --- @return nil
    it("keeps the previous complete snapshot after truncation or trailing bytes", function()
        assert.is_true(receiver:receive(initial()))
        assert.is_true(first:set("value", 99))
        local newer = assert(sender:capture({
            { id = 1, generation = 1, entity = first }, { id = 2, generation = 1, entity = second },
        }, 2))
        assert.is_false(receiver:receive(newer:sub(1, -2)))
        assert.is_false(receiver:receive(newer .. "\0"))
        assert.equals(1, receiver:getSequence())
        assert.equals(10, receiver:get(1, "value"))
        assert.is_true(receiver:receive(newer))
        assert.equals(99, receiver:get(1, "value"))
    end)

    --- Complete membership removals are repaired by subsequent full snapshots.
    --- @return nil
    it("handles loss, reordering and lifecycle retirement without resurrection", function()
        local old = initial()
        assert.is_true(receiver:receive(old))
        local empty = assert(sender:capture({}, 3))
        assert.is_true(receiver:receive(empty))
        assert.same({ nil, "replica_not_found" }, { receiver:get(1, "value") })
        assert.same({ false, "snapshot_stale" }, { receiver:receive(old) })
        local staleGeneration = assert(sender:capture({ { id = 1, generation = 1, entity = first } }, 4))
        assert.same({ false, "stale_snapshot_generation" }, { receiver:receive(staleGeneration) })
        local nextGeneration = assert(sender:capture({ { id = 1, generation = 2, entity = first } }, 5))
        assert.is_true(receiver:receive(nextGeneration))
        assert.equals(10, receiver:get(1, "value"))
    end)

    --- Admission failures are explicit and preserve the last installed snapshot.
    --- @return nil
    it("preserves installed state when staging capacity is exhausted", function()
        assert.is_true(receiver:receive(initial()))
        local frame = assert(sender:capture({ { id = 1, generation = 1, entity = first } }, 2))
        local remaining = budget:getLimits():get("items") - budget:getUsage("items")
        local reservation = assert(budget:reserve({ items = remaining }).value)
        assert.same({ false, "capacity_exhausted" }, { receiver:receive(frame) })
        assert.equals(1, receiver:getSequence())
        assert.equals(20, receiver:get(2, "value"))
        assert.is_true(reservation:release().ok)
        assert.is_true(receiver:receive(frame))
    end)

    --- The configured authority range and world incarnation are never inferred from wire claims.
    --- @return nil
    it("rejects foreign authorities, world epochs and out-of-range ids", function()
        local frame = initial()
        local foreign = SnapshotStream:new({
            budget = budget, entityClass = declaration, authority = 2, epoch = 5, firstId = 1, lastId = 2,
        })
        assert.same({ false, "snapshot_contract_mismatch" }, { foreign:receive(frame) })
        assert.is_true(foreign:dispose())
        local wrongEpoch = frame:sub(1, 4) .. string.char(6) .. frame:sub(6)
        assert.same({ false, "snapshot_contract_mismatch" }, { receiver:receive(wrongEpoch) })
        local wrongSchema = frame:sub(1, 16) .. "J" .. frame:sub(18)
        assert.same({ false, "snapshot_contract_mismatch" }, { receiver:receive(wrongSchema) })
        assert.same({ nil, "invalid_snapshot_row" },
            { sender:capture({ { id = 3, generation = 1, entity = first } }, 2) })
    end)

    --- Worst-case framing is checked before workspaces are reserved.
    --- @return nil
    it("rejects profiles whose complete authority snapshot cannot fit", function()
        assert.has_error(function()
            SnapshotStream:new({ budget = budget, entityClass = declaration, authority = 1,
                epoch = 5, firstId = 1, lastId = 256 })
        end, "snapshot_unit_capacity")
    end)
end)
