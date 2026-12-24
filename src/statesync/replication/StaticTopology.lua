--- Validates non-overlapping fixed authority ranges without granting dynamic cluster ownership.

local Class = require("statesync.core.Class")
local SnapshotStream = require("statesync.replication.SnapshotStream")

--- @class SyncStaticAuthority
--- @field id integer Explicit authority identifier.
--- @field firstId integer First assigned network id.
--- @field lastId integer Last assigned network id.

--- @class SyncStaticTopology
--- @field private _authorities SyncStaticAuthority[] Copied immutable-by-convention assignments.
local StaticTopology = Class.define("SyncStaticTopology")

--- Captures up to eight disjoint configured authority ranges.
--- @param authorities SyncStaticAuthority[] Dense fixed assignments.
--- @return SyncStaticTopology topology Validated topology.
function StaticTopology:new(authorities)
    assert(self == StaticTopology and type(authorities) == "table"
        and getmetatable(authorities) == nil, "invalid_static_topology")
    local count, copied = 0, {}
    for key in next, authorities do
        count = count + 1
        assert(SnapshotStream.integer(key, 1, 8) and count <= 8, "invalid_static_topology")
    end
    assert(count > 0, "invalid_static_topology")
    for index = 1, count do
        local entry = authorities[index]
        assert(type(entry) == "table"
            and SnapshotStream.integer(entry.id, 1, 65535)
            and SnapshotStream.integer(entry.firstId, 1, 256)
            and SnapshotStream.integer(entry.lastId, entry.firstId, 256), "invalid_static_authority")
        for previous = 1, index - 1 do
            local other = copied[previous]
            assert(other.id ~= entry.id, "duplicate_static_authority")
            assert(entry.lastId < other.firstId or entry.firstId > other.lastId, "overlapping_static_authority")
        end
        copied[index] = { id = entry.id, firstId = entry.firstId, lastId = entry.lastId }
    end
    return setmetatable({ _authorities = copied }, StaticTopology)
end

--- Copies the validated fixed assignments.
--- @return SyncStaticAuthority[] authorities Independent assignments.
function StaticTopology:authorities()
    local result = {}
    for index, entry in ipairs(self._authorities) do
        result[index] = { id = entry.id, firstId = entry.firstId, lastId = entry.lastId }
    end
    return result
end

--- Finds the configured authority for a network id.
--- @param id integer Network entity id.
--- @return integer? authority Owner identity, absent for unassigned ids.
function StaticTopology:owner(id)
    if not SnapshotStream.integer(id, 1, 256) then return nil end
    for _, entry in ipairs(self._authorities) do
        if id >= entry.firstId and id <= entry.lastId then return entry.id end
    end
end

return StaticTopology
