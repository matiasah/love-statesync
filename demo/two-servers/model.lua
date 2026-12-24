--- Declares the demo's player schema, fixed ownership, and server-side movement validation.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")
local StaticTopology = require("statesync.replication.StaticTopology")
local ClientWritePolicy = require("statesync.replication.ClientWritePolicy")

--- @class TwoServerMovementPolicy:SyncClientWritePolicy
local MovementPolicy = Class.define("TwoServerMovementPolicy", ClientWritePolicy)

--- Accepts bounded client positions while leaving all motion calculation at the client.
--- @param _self TwoServerMovementPolicy Game validator.
--- @param entity SyncEntity Current authoritative player.
--- @param values table<string, number> Proposed position.
--- @param elapsed number Time since last accepted proposal.
--- @return boolean accepted Whether the proposal respects bounds and speed tolerance.
function MovementPolicy.accept(_self, entity, values, elapsed)
    if values.x < 20 or values.x > 480 or values.y < 20 or values.y > 260 then return false end
    local dx, dy = values.x - entity:get("x"), values.y - entity:get("y")
    local maximum = 220 * elapsed + 12
    return dx * dx + dy * dy <= maximum * maximum
end

local Model = {}

--- Creates independent declarations and resource accounting in this Lua state.
--- @return SyncBudget budget Owned accounting.
--- @return SyncSchema schema Owned frozen schema.
--- @return SyncEntityClass player Frozen player declaration.
--- @return SyncStaticTopology topology Fixed non-overlapping assignments.
--- @return TwoServerMovementPolicy policy Server validation policy.
function Model.create()
    local budget = Budget:new({ limits = Limits:new({ items = 262144, bytes = 2097152, handles = 64 }) })
    local schema = Schema:new({ budget = budget, maximumMessages = 1, maximumEntityClasses = 1,
        maximumFields = 2, maximumBytes = 4096, poolSize = 1 })
    local player = schema:entityClass("Player"):attribute("x", T.int16):attribute("y", T.int16)
    assert(schema:freeze())
    return budget, schema, player, StaticTopology:new({
        { id = 1, firstId = 1, lastId = 5 }, { id = 2, firstId = 6, lastId = 10 },
    }), setmetatable({}, MovementPolicy)
end

--- Returns a player's initial position, also used as its client-side orbit center.
--- @param id integer Player id from one through ten.
--- @return integer x Initial horizontal coordinate.
--- @return integer y Initial vertical coordinate.
function Model.position(id)
    return 65 + ((id - 1) % 5) * 90, 85 + math.floor((id - 1) / 5) * 115
end

return Model
