--- Fans authoritative world changes into bounded, caller-authorized replica views.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Entity = require("statesync.world.Entity")
local System = require("statesync.world.System")
local World = require("statesync.world.World")
local PendingChanges = require("statesync.replication.PendingChanges")

--- @class SyncReplicationFanoutOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field world SyncWorld Borrowed authoritative world.
--- @field maximumViews integer Maximum simultaneously registered entity views.
--- @field workPerUpdate integer? Slot inspections per world update; defaults to 32.

--- @class SyncReplicationFanoutView
--- @field entity SyncEntity Borrowed exact authoritative entity.
--- @field tracker SyncPendingChanges Borrowed per-recipient tracker.
--- @field audience "owner"|"other" Caller-authorized recipient category.
--- @field attributes integer Number of resolved attribute slots.

--- @class SyncReplicationFanout:SyncWorldSystem
--- @field phase "postSimulate" World scheduling phase.
--- @field private _reservation SyncReservation? Owned view and dirty-snapshot accounting.
--- @field private _world SyncWorld Borrowed authoritative world.
--- @field private _views table<integer, SyncReplicationFanoutView|false> Fixed registered view slots.
--- @field private _capacity integer Maximum registered views.
--- @field private _workPerUpdate integer Maximum slot inspections per world update.
--- @field private _changes table<integer, table<string, boolean>>? Retained dirty snapshot.
--- @field private _view integer Next view slot to inspect.
--- @field private _slot integer Next resolved attribute to inspect.
--- @field private _failure string? Most recent update refusal.
--- @field private _claimed boolean Whether the world dirty queue is claimed.
--- @field private _closed boolean Whether cleanup began.
--- @field private _busy boolean Whether update or cleanup is active.
local ReplicationFanout = Class.define("SyncReplicationFanout", System)

--- Claims a world's dirty queue and reserves bounded view and snapshot metadata.
--- @param options SyncReplicationFanoutOptions World, accounting and finite limits.
--- @return SyncReplicationFanout fanout Empty fan-out system.
function ReplicationFanout:new(options)
    assert(self == ReplicationFanout and type(options) == "table" and getmetatable(options) == nil,
        "invalid_replication_fanout_options")
    for key in next, options do
        assert(key == "budget" or key == "world" or key == "maximumViews" or key == "workPerUpdate",
            "invalid_replication_fanout_option")
    end
    local budget, world, capacity = options.budget, options.world, options.maximumViews
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_replication_fanout_budget")
    assert(Class.isInstance(world, World) and not world._closed and not world._disposing
        and not world._dirtyConsumer, "invalid_replication_fanout_world")
    assert(type(capacity) == "number" and capacity >= 1 and capacity <= 256 and capacity % 1 == 0,
        "invalid_replication_fanout_capacity")
    local work = options.workPerUpdate
    if work == nil then work = 32 end
    assert(type(work) == "number" and work >= 1 and work <= 256 and work % 1 == 0,
        "invalid_replication_fanout_work")
    local items = 1 + capacity * 5 + world.entities._maximum * (1 + Limits.bootstrap():get("formatFields"))
    assert(items <= Limits.bootstrap():get("poolItems"), "replication_fanout_capacity")
    local admitted = budget:reserve({ items = items })
    assert(admitted.ok, "replication_fanout_capacity_unavailable")
    local owner = setmetatable({
        phase = "postSimulate", _reservation = admitted.value, _world = world, _views = {},
        _capacity = capacity, _workPerUpdate = work, _view = 1, _slot = 1,
        _claimed = false, _closed = false, _busy = false,
    }, ReplicationFanout)
    for index = 1, capacity do owner._views[index] = false end
    local claimed, reason = world:_claimDirty(owner)
    if not claimed then
        local retired = owner:dispose()
        if not retired then error(owner, 0) end
        error(reason, 2)
    end
    owner._claimed = true
    return owner
end

--- Registers one already-authorized entity and recipient tracker.
--- @param entity SyncEntity Live entity in the claimed world.
--- @param tracker SyncPendingChanges Exclusive tracker for this entity view.
--- @param audience "owner"|"other" Caller-authorized recipient category.
--- @return boolean registered Whether the view was admitted.
--- @return string? reason Stable lifecycle, identity or capacity refusal.
function ReplicationFanout:add(entity, tracker, audience)
    if self._closed then return false, "replication_fanout_closed" end
    if self._busy or self._changes then return false, "replication_fanout_in_use" end
    if not Class.isInstance(entity, Entity) or not entity:isAlive() or entity.world ~= self._world
        or not Class.isInstance(tracker, PendingChanges) or tracker._closed
        or tracker._attributes ~= entity.class:getResolvedAttributeCount()
        or (audience ~= "owner" and audience ~= "other") then
        return false, "invalid_replication_fanout_view"
    end
    local free
    for index = 1, self._capacity do
        local view = self._views[index]
        if view then
            if view.tracker == tracker then return false, "duplicate_replication_fanout_tracker" end
        elseif not free then free = index end
    end
    if not free then return false, "replication_fanout_full" end
    local claimed, reason = PendingChanges._claimFanout(tracker, self)
    if not claimed then return false, reason end
    self._views[free] = { entity = entity, tracker = tracker, audience = audience,
        attributes = tracker._attributes }
    return true
end

--- Removes one exact view without disposing its borrowed tracker.
--- @param tracker SyncPendingChanges Previously registered tracker.
--- @return boolean removed Whether the view was removed.
--- @return string? reason Stable busy or unknown-view refusal.
function ReplicationFanout:remove(tracker)
    if self._closed then return false, "replication_fanout_closed" end
    if self._busy then return false, "replication_fanout_in_use" end
    for index = 1, self._capacity do
        local view = self._views[index]
        if view and view.tracker == tracker then
            local released, reason = PendingChanges._releaseFanout(tracker, self)
            if not released then return false, reason end
            self._views[index] = false
            return true
        end
    end
    return false, "replication_fanout_view_not_found"
end

--- Fans out a bounded number of view/attribute inspections.
--- @param maximumWork integer Maximum inspections, from 1 through 256.
--- @return "pending"|"ready"|nil state Snapshot progress, absent on failure.
--- @return integer|string processed Inspections performed or stable refusal.
function ReplicationFanout:step(maximumWork)
    if self._closed then return nil, "replication_fanout_closed" end
    if self._busy then return nil, "replication_fanout_in_use" end
    if type(maximumWork) ~= "number" or maximumWork < 1 or maximumWork > 256
        or maximumWork % 1 ~= 0 then return nil, "invalid_replication_fanout_work" end
    self._busy = true
    if not self._changes then
        local changes, reason = self._world:_takeDirtyChanges(self)
        if not changes then self._busy = false; return nil, reason end
        self._changes, self._view, self._slot = changes, 1, 1
    end
    local processed = 0
    while processed < maximumWork and self._view <= self._capacity do
        local view = self._views[self._view]
        local changed = view and self._changes[view.entity.id]
        if not view or not view.entity:isAlive() or not changed then
            self._view, self._slot = self._view + 1, 1
        else
            local name, _, audience, send = view.entity.class:getResolvedAttribute(self._slot)
            if not name then self._busy = false; return nil, "replication_fanout_schema_unavailable" end
            if changed[name] and send == "onChange"
                and (audience == "all" or (audience == "owner" and view.audience == "owner")
                    or (audience == "others" and view.audience == "other")) then
                local called, marked, reason = pcall(PendingChanges.mark, view.tracker, self._slot)
                if not called then self._busy = false; return nil, "replication_fanout_mark_exception" end
                if not marked then self._busy = false; return nil, reason end
            end
            self._slot = self._slot + 1
            if self._slot > view.attributes then self._view, self._slot = self._view + 1, 1 end
        end
        processed = processed + 1
    end
    local state = self._view > self._capacity and "ready" or "pending"
    if state == "ready" then self._changes = nil end
    self._failure, self._busy = nil, false
    return state, processed
end

--- Advances bounded fan-out after simulation when registered as a world system.
--- @param world SyncWorld World invoking this system.
--- @param _dt number Fixed tick delta.
--- @return boolean updated Whether fan-out progressed.
function ReplicationFanout:update(world, _dt)
    if world ~= self._world then self._failure = "invalid_replication_fanout_world"; return false end
    local state, reason = self:step(self._workPerUpdate)
    if not state then self._failure = reason; return false end
    return true
end

--- Reads the last world-update refusal without driving progress.
--- @return string? reason Most recent update failure, absent after successful progress.
function ReplicationFanout:getFailure()
    return self._failure
end

--- Releases the queue claim and accounting after retained work has drained.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Outstanding work or retryable cleanup refusal.
function ReplicationFanout:dispose()
    if self._busy or self._changes then return false, "replication_fanout_in_use" end
    self._closed, self._busy = true, true
    for index = 1, self._capacity do
        local view = self._views[index]
        if view then
            local released, reason = PendingChanges._releaseFanout(view.tracker, self)
            if not released then self._busy = false; return false, reason end
            self._views[index] = false
        end
    end
    if self._claimed then
        local released, reason = self._world:_releaseDirty(self)
        if not released then self._busy = false; return false, reason end
        self._claimed = false
    end
    if self._reservation then
        local called, released = pcall(self._reservation.release, self._reservation)
        if not called or type(released) ~= "table" or not released.ok then
            self._busy = false
            return false, (called and type(released) == "table" and released.error)
                or "replication_fanout_disposal_failed"
        end
        self._reservation = nil
    end
    self._views, self._busy = {}, false
    return true
end

return ReplicationFanout
