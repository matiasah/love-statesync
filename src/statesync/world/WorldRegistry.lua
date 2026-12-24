--- Provides bounded construction-fixed named world lookup.

local Class = require("statesync.core.Class")

--- @class SyncWorldRegistry
--- @field private _worlds table<string, SyncWorld> Named worlds.
--- @field private _order table<integer, string> Constructor order.
--- @field private _closed boolean Whether registry is fenced.
--- @diagnostic disable-next-line: assign-type-mismatch
local WorldRegistry = Class.define("SyncWorldRegistry")

--- Constructs an immutable lookup view over a bounded world set.
--- @param _self SyncWorldRegistry Unused receiver.
--- @param worlds table<string, SyncWorld> Named world map.
--- @param order table<integer, string> Constructor order.
--- @return SyncWorldRegistry registry Frozen lookup registry.
function WorldRegistry.new(_self, worlds, order)
    assert(type(worlds) == "table" and type(order) == "table",
        "invalid_world_registry")
    local copied, copiedOrder = {}, {}
    for index = 1, #order do
        copiedOrder[index] = order[index]
        copied[order[index]] = worlds[order[index]]
    end
    return setmetatable({
        _worlds = copied,
        _order = copiedOrder,
        _closed = false,
    }, WorldRegistry)
end

--- Finds a world by stable name.
--- @param name string World configuration name.
--- @return SyncWorld? world Named world.
--- @return string? reason Stable lookup reason.
function WorldRegistry:get(name)
    if self._closed then return nil, "world_registry_closed" end
    if type(name) ~= "string" or not self._worlds[name] then
        return nil, "world_not_found"
    end
    return self._worlds[name]
end

--- Returns an independent constructor-order snapshot.
--- @return string[] names Ordered world names.
function WorldRegistry:names()
    local names = {}
    for index = 1, #self._order do names[index] = self._order[index] end
    return names
end

--- Fences lookup.
--- @return boolean disposed Whether cleanup succeeded.
function WorldRegistry:dispose()
    self._closed = true
    self._worlds = {}
    self._order = {}
    return true
end

return WorldRegistry
