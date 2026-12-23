--- Enforces atomic hierarchical integer-resource reservations with finite metadata.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reservation = require("statesync.core.Reservation")
local Result = require("statesync.core.Result")
local bootstrap = Limits.bootstrap()

--- @class SyncBudget
--- @field protected logger SyncLogger Dedicated diagnostic handle.
--- @field private _limits SyncLimits Immutable local resource ceilings.
--- @field private _caps table<string, integer> Private copied ceilings.
--- @field private _used table<string, integer> Current local-plus-descendant accounting.
--- @field private _parent SyncBudget? Parent, cleared on retirement.
--- @field private _ancestors SyncBudget[] Self followed by ancestors, at most eight.
--- @field private _children table<SyncBudget, boolean> Live direct child registrations.
--- @field private _childCount integer Number of live direct children.
--- @field private _leases table<integer, table<string, integer>> Owner-local admitted amounts.
--- @field private _activeCount integer Active local-plus-descendant reservations.
--- @field private _maximumReservations integer Local-plus-descendant handle ceiling.
--- @field private _nextId integer Next owner-local never-reused admission id.
--- @field private _disposed boolean Whether this node has retired.
--- @field private _nodeCount integer Shared Lua-state live-node count.
--- @field private _reservationCount integer Shared Lua-state live-reservation count.
--- @field private _results table<string, SyncResult> Shared bounded accounting outcomes.
local Budget = Class.define("SyncBudget")
Budget._nodeCount = 0
Budget._reservationCount = 0
Budget._results = {
    closed = Result.failure("budget_closed"),
    capacity = Result.failure("capacity_exhausted"),
    reservations = Result.failure("reservation_capacity"),
    invalid = Result.failure("invalid_reservation"),
    unknown = Result.failure("unknown_resource"),
    counter = Result.failure("counter_exhausted"),
    inUse = Result.failure("budget_in_use"),
    released = Result.success(),
}

--- Constructs one finite resource scope after complete parent/capacity validation.
--- @param options table Limits, optional parent/logger and optional maximumReservations.
--- @return SyncBudget budget Dedicated live accounting scope.
function Budget:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_budget_options")
    for key in next, options do
        assert(key == "limits" or key == "parent" or key == "logger"
            or key == "maximumReservations", "invalid_budget_option")
    end
    assert(Class.isInstance(options.limits, Limits), "invalid_budget_limits")
    local parent = options.parent
    assert(parent == nil or (Class.isInstance(parent, Budget) and not parent._disposed), "invalid_budget_parent")
    assert(Budget._nodeCount < bootstrap:get("budgetNodes"), "budget_node_capacity")
    local depth = parent and #parent._ancestors + 1 or 1
    assert(depth <= bootstrap:get("budgetDepth"), "budget_depth_capacity")
    if parent then assert(parent._childCount < bootstrap:get("budgetChildren"), "budget_child_capacity") end
    local maximum = options.maximumReservations
    if maximum == nil then
        maximum = parent and parent._maximumReservations or bootstrap:get("budgetLocalReservations")
    end
    assert(type(maximum) == "number" and maximum >= 1
        and maximum <= bootstrap:get("budgetReservations") and maximum % 1 == 0, "invalid_reservation_limit")
    assert(parent == nil or maximum <= parent._maximumReservations, "invalid_child_reservation_limit")
    local caps, used = options.limits:toTable(), {}
    for name, value in next, caps do
        assert(parent == nil or (parent._caps[name] ~= nil and value <= parent._caps[name]), "invalid_child_resource_limit")
        used[name] = 0
    end
    local budget = setmetatable({
        _limits = options.limits, _caps = caps, _used = used, _parent = parent,
        _ancestors = {}, _children = {}, _childCount = 0, _leases = {},
        _activeCount = 0, _maximumReservations = maximum, _nextId = 1, _disposed = false,
    }, self)
    assert(Class.isInstance(budget, Budget), "invalid_budget_class")
    budget._ancestors[1] = budget
    if parent then
        for index, ancestor in ipairs(parent._ancestors) do budget._ancestors[index + 1] = ancestor end
    end
    local parentLogger = options.logger
    if parentLogger == nil and parent then parentLogger = parent.logger end
    budget.logger = LoggerFactory.derive(parentLogger, "Budget")
    if parent then
        parent._children[budget] = true
        parent._childCount = parent._childCount + 1
    end
    Budget._nodeCount = Budget._nodeCount + 1
    return budget
end

--- Validates/copies a request without coercion, callbacks or unbounded traversal.
--- @param request any Candidate resource-name/amount map.
--- @return table<string, integer>? amounts Owned valid request copy.
--- @return SyncResult? failure Explicit validation failure.
function Budget:_request(request)
    if type(request) ~= "table" or getmetatable(request) ~= nil then return nil, Budget._results.invalid end
    local amounts, count = {}, 0
    for name, value in next, request do
        count = count + 1
        if count > 64 or type(name) ~= "string" or #name > 64
            or type(value) ~= "number" or value < 0 or value > 281474976710655 or value % 1 ~= 0 then
            return nil, Budget._results.invalid
        end
        if self._caps[name] == nil then return nil, Budget._results.unknown end
        amounts[name] = value
    end
    if count == 0 then return nil, Budget._results.invalid end
    return amounts
end

--- Atomically reserves all requested dimensions in this scope and every ancestor.
--- @param request table<string, integer> Nonempty resource amounts, including explicit zero.
--- @return SyncResult result Admission with an immutable Reservation, or explicit failure.
function Budget:reserve(request)
    if self._disposed then return Budget._results.closed end
    local amounts, failure = self:_request(request)
    if not amounts then return assert(failure, "invalid_reservation_state") end
    if Budget._reservationCount >= bootstrap:get("budgetReservations") then return Budget._results.reservations end
    if self._nextId > 281474976710655 then return Budget._results.counter end
    for _, ancestor in ipairs(self._ancestors) do
        if ancestor._activeCount >= ancestor._maximumReservations then return Budget._results.reservations end
        for name, value in next, amounts do
            if value > ancestor._caps[name] - ancestor._used[name] then return Budget._results.capacity end
        end
    end
    local id = self._nextId
    local result = Result.success(Reservation._create(self, id))
    self._leases[id] = amounts
    for _, ancestor in ipairs(self._ancestors) do
        ancestor._activeCount = ancestor._activeCount + 1
        for name, value in next, amounts do ancestor._used[name] = ancestor._used[name] + value end
    end
    self._nextId = id + 1
    Budget._reservationCount = Budget._reservationCount + 1
    return result
end

--- Releases one admitted request without repeating accounting or retaining tombstones.
--- @param id integer Owner-local capability id.
--- @return SyncResult result Successful idempotent accounting release.
function Budget:_release(id)
    if type(id) ~= "number" or id < 1 or id >= self._nextId or id % 1 ~= 0 then return Budget._results.invalid end
    local amounts = self._leases[id]
    if not amounts then return Budget._results.released end
    for _, ancestor in ipairs(self._ancestors) do
        ancestor._activeCount = ancestor._activeCount - 1
        for name, value in next, amounts do ancestor._used[name] = ancestor._used[name] - value end
    end
    self._leases[id] = nil
    Budget._reservationCount = Budget._reservationCount - 1
    return Budget._results.released
end

--- Reads capability activity without changing resource ownership.
--- @param id integer Owner-local capability id.
--- @return boolean active Whether this owner still retains the admitted amounts.
function Budget:_isActive(id)
    return self._leases[id] ~= nil
end

--- Reads local-plus-descendant usage for one declared dimension.
--- @param name string Declared resource name.
--- @return integer amount Current accounted units.
function Budget:getUsage(name)
    assert(type(name) == "string" and self._used[name] ~= nil, "unknown_resource")
    return self._used[name]
end

--- Reads the active local-plus-descendant reservation count.
--- @return integer count Current admitted capabilities.
function Budget:getActiveReservations()
    return self._activeCount
end

--- Returns the immutable configured local ceilings without advancing work.
--- @return SyncLimits limits Original immutable profile.
function Budget:getLimits()
    return self._limits
end

--- Retires an empty leaf; active ownership is never silently released.
--- @return SyncResult result Success or budget_in_use with the node unchanged.
function Budget:dispose()
    if self._disposed then return Budget._results.released end
    if self._activeCount ~= 0 or self._childCount ~= 0 then return Budget._results.inUse end
    self.logger:dispose()
    self._disposed = true
    if self._parent then
        self._parent._children[self] = nil
        self._parent._childCount = self._parent._childCount - 1
    end
    self._parent = nil
    self._ancestors = {}
    Budget._nodeCount = Budget._nodeCount - 1
    return Budget._results.released
end

return Budget
