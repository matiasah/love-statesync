--- Coordinates a caller-authorized session's catch-up registrations and baseline boundary.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Session = require("statesync.session.Session")
local BaselineSnapshot = require("statesync.replication.BaselineSnapshot")
local ReplicationFanout = require("statesync.replication.ReplicationFanout")
local PendingChanges = require("statesync.replication.PendingChanges")

--- @class SyncBaselineCoordinatorOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field session SyncSession Caller-authorized open session in the snapshot world.
--- @field snapshot SyncBaselineSnapshot Preparing snapshot with fixed selected entries.
--- @field fanout SyncReplicationFanout Fan-out for the same world.
--- @field trackers SyncPendingChanges[] One distinct tracker per snapshot entry, in selection order.

--- @class SyncBaselineCoordinator
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _session SyncSession? Borrowed session until disposal.
--- @field private _sessionIdentity table? Captured local attachment epoch until disposal.
--- @field private _snapshot SyncBaselineSnapshot? Borrowed snapshot until disposal.
--- @field private _fanout SyncReplicationFanout? Borrowed fan-out until disposal.
--- @field private _entries SyncBaselineSnapshotEntry[] Captured selected-entry identities.
--- @field private _trackers SyncPendingChanges[] Captured tracker identities.
--- @field private _systemOwner table? Exclusive optional server-system driver.
--- @field private _registered integer Number of currently registered leading entries.
--- @field private _state "preparing"|"capturing"|"ready"|"failed"|"closed" Coordinator state.
--- @field private _busy boolean Whether an operation or cleanup is active.
local BaselineCoordinator = Class.define("SyncBaselineCoordinator")

--- Captures exact selection and tracker identities without starting a boundary.
--- @param options SyncBaselineCoordinatorOptions Authorized session and borrowed owners.
--- @return SyncBaselineCoordinator coordinator Preparing coordinator.
function BaselineCoordinator:new(options)
    assert(self == BaselineCoordinator and type(options) == "table" and getmetatable(options) == nil,
        "invalid_baseline_coordinator_options")
    for key in next, options do
        assert(key == "budget" or key == "session" or key == "snapshot"
            or key == "fanout" or key == "trackers", "invalid_baseline_coordinator_option")
    end
    local budget, session, snapshot, fanout = options.budget, options.session, options.snapshot, options.fanout
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_baseline_coordinator_budget")
    assert(Class.isInstance(session, Session) and session:isOpen(), "invalid_baseline_coordinator_session")
    assert(Class.isInstance(snapshot, BaselineSnapshot) and snapshot._state == "preparing"
        and Class.isInstance(fanout, ReplicationFanout) and not fanout._closed
        and snapshot._world == fanout._world and session.world == snapshot._world,
        "invalid_baseline_coordinator_world")
    local trackers, count = options.trackers, #snapshot._entries
    assert(type(trackers) == "table" and getmetatable(trackers) == nil,
        "invalid_baseline_coordinator_trackers")
    local seen, actual = {}, 0
    for key in next, trackers do
        actual = actual + 1
        assert(type(key) == "number" and key >= 1 and key <= count and key % 1 == 0,
            "invalid_baseline_coordinator_trackers")
    end
    assert(actual == count, "invalid_baseline_coordinator_trackers")
    for index = 1, count do
        local tracker = trackers[index]
        assert(Class.isInstance(tracker, PendingChanges) and not tracker._closed and not seen[tracker]
            and tracker._attributes == snapshot._entries[index].entity.class:getResolvedAttributeCount(),
            "invalid_baseline_coordinator_trackers")
        seen[tracker] = true
    end
    local admitted = Budget.reserve(budget, { items = 1 + 2 * count })
    assert(admitted.ok, "baseline_coordinator_capacity_unavailable")
    local owner = setmetatable({
        _reservation = admitted.value, _session = session, _sessionIdentity = session._attachmentIdentity,
        _snapshot = snapshot, _fanout = fanout,
        _entries = {}, _trackers = {}, _registered = 0, _state = "preparing", _busy = false,
    }, BaselineCoordinator)
    for index = 1, count do
        owner._entries[index], owner._trackers[index] = snapshot._entries[index], trackers[index]
    end
    return owner
end

--- Releases registered views in reverse order, preserving failed cleanup for retry.
--- @return boolean removed Whether every view was removed.
--- @return string? reason Stable fan-out refusal.
function BaselineCoordinator:_removeViews()
    local fanout = assert(self._fanout, "baseline_coordinator_fanout_missing")
    while self._registered > 0 do
        local tracker = self._trackers[self._registered]
        if not fanout._closed or tracker._fanoutOwner == fanout then
            local removed, reason = fanout:remove(tracker)
            if not removed then return false, reason end
        end
        self._registered = self._registered - 1
    end
    return true
end

--- Checks the borrowed session's local attachment and world without authenticating it.
--- @return boolean active Whether capture may continue.
function BaselineCoordinator:_sessionActive()
    local session = assert(self._session, "baseline_coordinator_session_missing")
    local snapshot = assert(self._snapshot, "baseline_coordinator_snapshot_missing")
    return session:isOpen() and session.world == snapshot._world
        and session._attachmentIdentity == self._sessionIdentity
        and (not session.peer or session.peer:isConnected())
        and (not session._reconnect or (not session._reconnect._closed and not session._reconnect._detached))
end

--- Registers catch-up views and pins the snapshot in one synchronous boundary.
--- The caller must establish authorization and invoke this at the declared world tick.
--- @param owner table? Exclusive driver identity, absent for direct use.
--- @return boolean started Whether every view and the baseline boundary were installed.
--- @return string? reason Stable session, selection, registration or cleanup refusal.
function BaselineCoordinator:begin(owner)
    if self._state ~= "preparing" then return false, "baseline_coordinator_not_preparing" end
    if self._busy or (self._systemOwner and self._systemOwner ~= owner) then
        return false, "baseline_coordinator_in_use"
    end
    local snapshot = assert(self._snapshot, "baseline_coordinator_snapshot_missing")
    local fanout = assert(self._fanout, "baseline_coordinator_fanout_missing")
    if not self:_sessionActive() then
        return false, "baseline_coordinator_session_inactive"
    end
    if snapshot._state ~= "preparing" or #snapshot._entries ~= #self._entries then
        return false, "baseline_coordinator_selection_changed"
    end
    for index = 1, #self._entries do
        if snapshot._entries[index] ~= self._entries[index] then
            return false, "baseline_coordinator_selection_changed"
        end
        local tracker = self._trackers[index]
        if tracker._closed or tracker._count ~= 0 or tracker._attempt or tracker._lastSequence ~= nil then
            return false, "baseline_coordinator_tracker_not_fresh"
        end
        for slot = 1, tracker._attributes do
            if tracker._pending[slot] then return false, "baseline_coordinator_tracker_not_fresh" end
        end
    end
    self._busy = true
    local reason
    for index = 1, #self._entries do
        local entry = self._entries[index]
        local added
        added, reason = fanout:add(entry.entity, self._trackers[index], entry.audience)
        if not added then reason = reason or "baseline_coordinator_registration_failed"; break end
        self._registered = index
    end
    if not reason then
        local started
        started, reason = snapshot:begin()
        if started then self._state, self._busy = "capturing", false; return true end
        reason = reason or "baseline_coordinator_boundary_failed"
    end
    local removed, cleanup = self:_removeViews()
    self._busy = false
    if not removed then self._state = "failed"; return false, cleanup end
    return false, reason
end

--- Advances capture or checks a ready view while its session remains active.
--- @param maximumWork integer Maximum records to encode, from 1 through 256.
--- @param owner table? Exclusive driver identity, absent for direct use.
--- @return "pending"|"ready"|nil state Capture progress, absent on failure.
--- @return integer|string processed Number encoded or stable refusal.
function BaselineCoordinator:step(maximumWork, owner)
    if self._state ~= "capturing" and self._state ~= "ready" then
        return nil, "baseline_coordinator_not_capturing"
    end
    if self._busy or (self._systemOwner and self._systemOwner ~= owner) then
        return nil, "baseline_coordinator_in_use"
    end
    if not self:_sessionActive() then
        self._state = "failed"
        return nil, "baseline_coordinator_session_inactive"
    end
    if type(maximumWork) ~= "number" or maximumWork < 1 or maximumWork > 256
        or maximumWork % 1 ~= 0 then return nil, "invalid_baseline_snapshot_work" end
    if self._state == "ready" then return "ready", 0 end
    self._busy = true
    local snapshot = assert(self._snapshot, "baseline_coordinator_snapshot_missing")
    local state, result = snapshot:step(maximumWork)
    if state == "ready" then self._state = "ready"
    elseif not state and result ~= "invalid_baseline_snapshot_work" then self._state = "failed" end
    self._busy = false
    return state, result
end

--- Unregisters borrowed trackers and releases metadata without disposing borrowed owners.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Retryable fan-out or accounting refusal.
function BaselineCoordinator:dispose()
    if self._state == "closed" then return true end
    if self._busy or self._systemOwner then return false, "baseline_coordinator_in_use" end
    self._state, self._busy = "failed", true
    local removed, reason = self:_removeViews()
    if not removed then self._busy = false; return false, reason end
    if self._reservation then
        local called, result = pcall(self._reservation.release, self._reservation)
        if not called or type(result) ~= "table" or not result.ok then
            self._busy = false
            return false, (called and type(result) == "table" and result.error)
                or "baseline_coordinator_disposal_failed"
        end
        self._reservation = nil
    end
    self._entries, self._trackers, self._state, self._busy = {}, {}, "closed", false
    self._session, self._sessionIdentity, self._snapshot, self._fanout = nil, nil, nil, nil
    return true
end

return BaselineCoordinator
