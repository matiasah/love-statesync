--- Tracks bounded per-session entity identities through ordered spawn and despawn acknowledgements.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Entity = require("statesync.world.Entity")

--- @class SyncEntityViewsOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field capacity integer Largest network ID and maximum concurrent views.
--- @field generationMaximum integer Largest negotiated entity generation.
--- @field exposureMaximum integer Largest negotiated exposure revision.
--- @field orderedMaximum integer Largest negotiated ordered message ID.

--- @class SyncEntityView
--- @field generation integer Last assigned generation, including canceled assignments.
--- @field state "absent"|"spawning"|"alive"|"despawning" Current lifecycle state.
--- @field entity SyncEntity? Borrowed authority entity while assigned.
--- @field exposure integer? Authorized exposure revision while assigned.
--- @field spawn integer? Admitted spawn message ID.
--- @field despawn integer? Admitted despawn message ID.
--- @field baseline boolean Whether this view was activated by a confirmed baseline.
--- @field horizon integer Latest confirmed contiguous ordered acknowledgement horizon.

--- @class SyncEntityViews
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _capacity integer Largest network ID.
--- @field private _generationMaximum integer Largest permitted generation.
--- @field private _exposureMaximum integer Largest permitted exposure revision.
--- @field private _orderedMaximum integer Largest ordered message ID.
--- @field private _views SyncEntityView[]? Fixed network ID slots.
--- @field private _free integer[]? Stack of reusable network IDs.
--- @field private _freeCount integer Number of reusable IDs.
--- @field private _byEntity table<SyncEntity, integer>? Active entity-to-ID map.
--- @field private _count integer Number of assigned views.
--- @field private _closed boolean Whether use is fenced.
--- @field private _busy boolean Whether retirement is active.
local EntityViews = Class.define("SyncEntityViews")

--- Checks a bounded integral value without coercion.
--- @param value any Candidate value.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether the value is within the range.
function EntityViews._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Creates a fixed-capacity identity and lifecycle table.
--- Failed constructor cleanup throws the fenced owner for an explicit retry.
--- @param options SyncEntityViewsOptions Negotiated bounds and metadata budget.
--- @return SyncEntityViews views Empty view table.
function EntityViews:new(options)
    assert(self == EntityViews and type(options) == "table" and getmetatable(options) == nil,
        "invalid_entity_views_options")
    for key in next, options do
        assert(key == "budget" or key == "capacity" or key == "generationMaximum"
            or key == "exposureMaximum" or key == "orderedMaximum", "invalid_entity_views_option")
    end
    local budget, maximum = options.budget, Limits.bootstrap():get("sequenceValue")
    assert(Class.isInstance(budget, Budget) and not budget._disposed and budget:getLimits():has("items"),
        "invalid_entity_views_budget")
    assert(EntityViews._integer(options.capacity, 1, Limits.bootstrap():get("poolItems"))
        and EntityViews._integer(options.generationMaximum, 1, maximum)
        and EntityViews._integer(options.exposureMaximum, 1, maximum)
        and EntityViews._integer(options.orderedMaximum, 0, maximum), "invalid_entity_views_bounds")
    local owner = setmetatable({
        _capacity = options.capacity,
        _generationMaximum = options.generationMaximum, _exposureMaximum = options.exposureMaximum,
        _orderedMaximum = options.orderedMaximum, _views = {}, _free = {}, _byEntity = {},
        _freeCount = options.capacity, _count = 0, _closed = false, _busy = false,
    }, EntityViews)
    local admitted = Budget.reserve(budget, { items = 1 + options.capacity * 8 })
    assert(admitted.ok, "entity_views_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(EntityViews._initialize, owner) then
        local retired, disposed = pcall(EntityViews.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("entity_views_initialization_failed", 2)
    end
    return owner
end

--- Initializes every pre-admitted view and reusable ID slot.
--- @return nil
function EntityViews:_initialize()
    for id = 1, self._capacity do
        self._views[id] = { generation = 0, state = "absent", baseline = false, horizon = 0 }
        self._free[id] = self._capacity - id + 1
    end
end

--- Finds an exact active identity without accepting stale generations.
--- @param id any Candidate network ID.
--- @param generation any Candidate generation.
--- @return SyncEntityView? view Matching assigned view.
--- @return string? reason Closed or invalid/stale identity.
function EntityViews:_get(id, generation)
    if self._closed then return nil, "entity_views_closed" end
    if not EntityViews._integer(id, 1, self._capacity)
        or not EntityViews._integer(generation, 1, self._generationMaximum) then
        return nil, "invalid_entity_view_identity"
    end
    local view = self._views[id]
    if view.state == "absent" or view.generation ~= generation then
        return nil, "entity_view_not_found"
    end
    return view
end

--- Reserves an identity for an already authorized live entity.
--- @param entity SyncEntity Authorized authoritative entity.
--- @param exposure integer Authorized exposure revision.
--- @return integer? id Reserved network ID.
--- @return integer|string generation Assigned generation or stable refusal.
function EntityViews:reserve(entity, exposure)
    if self._closed then return nil, "entity_views_closed" end
    if not Class.isInstance(entity, Entity) or not entity:isAlive()
        or not EntityViews._integer(exposure, 1, self._exposureMaximum) then
        return nil, "invalid_entity_view"
    end
    if self._byEntity[entity] then return nil, "entity_view_already_tracked" end
    if self._freeCount == 0 then return nil, "entity_views_full_or_exhausted" end
    local id = self._free[self._freeCount]
    self._free[self._freeCount], self._freeCount = nil, self._freeCount - 1
    local view = self._views[id]
    view.generation, view.state, view.entity, view.exposure =
        view.generation + 1, "spawning", entity, exposure
    view.spawn, view.despawn, view.baseline = nil, nil, false
    self._byEntity[entity], self._count = id, self._count + 1
    return id, view.generation
end

--- Records a spawn admitted to this entity's ordered stream.
--- @param id integer Reserved network ID.
--- @param generation integer Exact assigned generation.
--- @param messageId integer Admitted ordered message ID.
--- @return boolean queued Whether the spawn was recorded.
--- @return string? reason Identity, state or message refusal.
function EntityViews:queueSpawn(id, generation, messageId)
    local view, reason = self:_get(id, generation)
    if not view then return false, reason end
    if view.state ~= "spawning" or view.spawn ~= nil then return false, "invalid_entity_view_transition" end
    if not EntityViews._integer(messageId, view.horizon, self._orderedMaximum) then
        return false, "invalid_entity_view_message"
    end
    view.spawn = messageId
    return true
end

--- Activates a view only after the caller validates the client's baseline application acknowledgement.
--- @param id integer Reserved network ID.
--- @param generation integer Exact assigned generation.
--- @return boolean activated Whether the baseline view became alive.
--- @return string? reason Identity or lifecycle refusal.
function EntityViews:activateBaseline(id, generation)
    local view, reason = self:_get(id, generation)
    if not view then return false, reason end
    if view.state ~= "spawning" or view.spawn ~= nil then return false, "invalid_entity_view_transition" end
    view.state, view.baseline = "alive", true
    return true
end

--- Marks an issued spawn or live view as leaving scope.
--- @param id integer Reserved network ID.
--- @param generation integer Exact assigned generation.
--- @return boolean leaving Whether the view entered despawning.
--- @return string? reason Identity or lifecycle refusal.
function EntityViews:leave(id, generation)
    local view, reason = self:_get(id, generation)
    if not view then return false, reason end
    if (view.state ~= "spawning" and view.state ~= "alive")
        or (view.spawn == nil and not view.baseline) then
        return false, "invalid_entity_view_transition"
    end
    view.state = "despawning"
    return true
end

--- Records a despawn admitted after the spawn on the same ordered stream.
--- @param id integer Reserved network ID.
--- @param generation integer Exact assigned generation.
--- @param messageId integer Admitted ordered message ID.
--- @return boolean queued Whether the despawn was recorded.
--- @return string? reason Identity, state or ordering refusal.
function EntityViews:queueDespawn(id, generation, messageId)
    local view, reason = self:_get(id, generation)
    if not view then return false, reason end
    if view.state ~= "despawning" or view.despawn ~= nil then
        return false, "invalid_entity_view_transition"
    end
    local minimum = view.spawn and math.max(view.horizon, view.spawn + 1) or view.horizon
    if not EntityViews._integer(messageId, minimum, self._orderedMaximum) then
        return false, "invalid_entity_view_message"
    end
    view.despawn = messageId
    return true
end

--- Retires one assignment and returns its ID only if its generation can advance.
--- @param id integer Assigned network ID.
--- @param view SyncEntityView Matching active view.
--- @return nil
function EntityViews:_release(id, view)
    self._byEntity[view.entity] = nil
    self._count = self._count - 1
    view.state, view.entity, view.exposure = "absent", nil, nil
    view.spawn, view.despawn, view.baseline = nil, nil, false
    if view.generation < self._generationMaximum then
        self._freeCount = self._freeCount + 1
        self._free[self._freeCount] = id
    end
end

--- Cancels a reservation only when its spawn was never admitted.
--- @param id integer Reserved network ID.
--- @param generation integer Exact assigned generation.
--- @return boolean canceled Whether the unissued view was retired.
--- @return string? reason Identity or lifecycle refusal.
function EntityViews:cancelUnissued(id, generation)
    local view, reason = self:_get(id, generation)
    if not view then return false, reason end
    if view.state ~= "spawning" or view.spawn ~= nil then return false, "invalid_entity_view_transition" end
    self:_release(id, view)
    return true
end

--- Applies the contiguous acknowledgement horizon for this entity's ordered stream.
--- @param id integer Reserved network ID.
--- @param generation integer Exact assigned generation.
--- @param horizon integer First ordered message ID not contiguously acknowledged.
--- @return string? state Current lifecycle state, or "retired" after despawn acknowledgement.
--- @return string? reason Identity or nonmonotonic/invalid horizon refusal.
function EntityViews:acknowledge(id, generation, horizon)
    local view, reason = self:_get(id, generation)
    if not view then return nil, reason end
    if not EntityViews._integer(horizon, view.horizon, self._orderedMaximum + 1) then
        return nil, "invalid_entity_view_horizon"
    end
    view.horizon = horizon
    if view.state == "despawning" and view.despawn ~= nil and horizon > view.despawn then
        self:_release(id, view)
        return "retired"
    end
    if view.state == "spawning" and view.spawn ~= nil and horizon > view.spawn then
        view.state = "alive"
    end
    return view.state
end

--- Reads an exact active view without exposing mutable lifecycle metadata.
--- @param id integer Reserved network ID.
--- @param generation integer Exact assigned generation.
--- @return string? state Current view lifecycle.
--- @return SyncEntity|string entity Borrowed entity or stable refusal.
--- @return integer? exposure Authorized exposure revision.
function EntityViews:get(id, generation)
    local view, reason = self:_get(id, generation)
    if not view then return nil, reason end
    return view.state, view.entity, view.exposure
end

--- Reads the assigned and reusable ID counts.
--- @return integer assigned Number of active views.
--- @return integer available Number of IDs with remaining generations.
function EntityViews:getCounts()
    return self._count, self._freeCount
end

--- Abandons all views after the caller has permanently fenced the delivery path.
--- This does not cancel queued frames or settle change trackers.
--- @return boolean abandoned Whether all view references were released.
--- @return string? reason Closed or busy refusal.
function EntityViews:abandon()
    if self._closed then return false, "entity_views_closed" end
    if self._busy then return false, "entity_views_in_use" end
    for id = 1, self._capacity do
        local view = self._views[id]
        if view.state ~= "absent" then self:_release(id, view) end
    end
    self._closed = true
    return true
end

--- Releases metadata after all views have retired or the caller has fenced and abandoned them.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Outstanding views, busy or retryable accounting failure.
function EntityViews:dispose()
    if self._busy then return false, "entity_views_in_use" end
    if self._count ~= 0 then return false, "entity_views_in_use" end
    self._closed, self._busy = true, true
    if self._reservation then
        local called, result = pcall(self._reservation.release, self._reservation)
        if not called or type(result) ~= "table" or not result.ok then
            self._busy = false
            return false, (called and type(result) == "table" and result.error) or "entity_views_disposal_failed"
        end
        self._reservation = nil
    end
    self._views, self._free, self._byEntity, self._busy = nil, nil, nil, false
    return true
end

return EntityViews
