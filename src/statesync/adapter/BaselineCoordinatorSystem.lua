--- Drives an authorized session baseline coordinator at server tick boundaries.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local GuardedClock = require("statesync.core.GuardedClock")
local Server = require("statesync.Server")
local ServerSystem = require("statesync.session.ServerSystem")
local BaselineCoordinator = require("statesync.replication.BaselineCoordinator")
local ReplicationBaselineSender = require("statesync.adapter.ReplicationBaselineSender")
local ReplicationStateSender = require("statesync.adapter.ReplicationStateSender")
local EntityViews = require("statesync.replication.EntityViews")
local StateRecord = require("statesync.replication.StateRecord")

--- @class SyncBaselineCoordinatorSystemOptions
--- @field budget SyncBudget Borrowed metadata accounting scope.
--- @field server SyncServer Server owning the caller-authorized session.
--- @field coordinator SyncBaselineCoordinator Preparing borrowed coordinator.
--- @field workPerTick integer? Maximum record or state inspections per tick, default 32.
--- @field sender SyncReplicationBaselineSender? Caller-authorized ordered baseline sender.
--- @field clock SyncGuardedClock? Borrowed monotonic clock, required with sender.
--- @field deliveryTimeout number? Positive delivery timeout, required with sender.
--- @field applicationTimeout number? Positive application-confirmation timeout; defaults to no barrier.
--- @field views SyncEntityViews? Reserved baseline views, activated after validated confirmation.
--- @field stateSender SyncReplicationStateSender? Caller-authorized state sender on the same connection.
--- @field stateCodec SyncStateRecord? Profile-bound codec required with stateSender.

--- @class SyncBaselineCoordinatorSystem:SyncServerSystem
--- @field phase "afterWorlds" Server scheduling phase.
--- @field private _reservation SyncReservation? Owned metadata admission.
--- @field private _server SyncServer? Borrowed server until disposal.
--- @field private _coordinator SyncBaselineCoordinator? Borrowed coordinator until disposal.
--- @field private _work integer Maximum record or state inspections per tick.
--- @field private _sender SyncReplicationBaselineSender? Exclusively borrowed sender.
--- @field private _clock SyncGuardedClock? Borrowed monotonic clock.
--- @field private _timeout number? Delivery timeout.
--- @field private _deadline number? Absolute deadline after transfer starts.
--- @field private _applicationTimeout number? Bounded client-application confirmation interval.
--- @field private _applicationDeadline number? Absolute confirmation deadline after transport acknowledgement.
--- @field private _applicationConfirmed boolean Whether the caller validated baseline application.
--- @field private _views SyncEntityViews? Borrowed lifecycle table for selected baseline views.
--- @field private _nextRecord integer Next snapshot record to enqueue.
--- @field private _recordCount integer Fixed number of selected records.
--- @field private _lastMessageId integer? Last successfully enqueued ordered message.
--- @field private _transfer "disabled"|"capturing"|"sending"|"blocked"|"queued"|"acknowledged" Transfer status.
--- @field private _backpressure string? Latest bounded admission refusal.
--- @field private _stateSender SyncReplicationStateSender? Exclusively borrowed state sender.
--- @field private _stateCodec SyncStateRecord? Borrowed state codec.
--- @field private _stateView integer Next selected view to inspect.
--- @field private _stateSlot integer Next attribute slot to inspect.
--- @field private _stateSlots integer[]? Reusable one-slot selection.
--- @field private _stateStatus "disabled"|"waiting"|"active"|"blocked" State scheduling status.
--- @field private _stateBackpressure string? Latest state send refusal.
--- @field private _failure string? Most recent terminal failure.
--- @field private _closed boolean Whether cleanup began.
--- @field private _busy boolean Whether update or cleanup is active.
local BaselineCoordinatorSystem = Class.define("SyncBaselineCoordinatorSystem", ServerSystem)

--- Binds one preparing coordinator to its actual local server.
--- @param options SyncBaselineCoordinatorSystemOptions Server, coordinator and finite work.
--- @return SyncBaselineCoordinatorSystem system Open server system.
function BaselineCoordinatorSystem:new(options)
    assert(self == BaselineCoordinatorSystem and type(options) == "table" and getmetatable(options) == nil,
        "invalid_baseline_coordinator_system_options")
    for key in next, options do
        assert(key == "budget" or key == "server" or key == "coordinator" or key == "workPerTick"
            or key == "sender" or key == "clock" or key == "deliveryTimeout" or key == "applicationTimeout"
            or key == "views"
            or key == "stateSender" or key == "stateCodec",
            "invalid_baseline_coordinator_system_option")
    end
    local budget, server, coordinator = options.budget, options.server, options.coordinator
    assert(Class.isInstance(budget, Budget) and not budget._disposed,
        "invalid_baseline_coordinator_system_budget")
    assert(Class.isInstance(server, Server) and server._started and not server._closed,
        "invalid_baseline_coordinator_system_server")
    assert(Class.isInstance(coordinator, BaselineCoordinator) and coordinator._state == "preparing"
        and not coordinator._systemOwner,
        "invalid_baseline_coordinator_system_coordinator")
    local snapshot = assert(coordinator._snapshot, "baseline_system_snapshot_missing")
    local work = options.workPerTick
    if work == nil then work = 32 end
    assert(type(work) == "number" and work >= 1 and work <= 256 and work % 1 == 0,
        "invalid_baseline_coordinator_system_work")
    local sender, clock, timeout = options.sender, options.clock, options.deliveryTimeout
    if sender ~= nil or clock ~= nil or timeout ~= nil then
        assert(Class.isInstance(sender, ReplicationBaselineSender) and not sender._closed
            and not sender._failed and not sender._busy and not sender._systemOwner
            and sender._recordCodec == snapshot._codec,
            "invalid_baseline_system_sender")
        assert(Class.isInstance(clock, GuardedClock) and not clock._closing
            and not clock._disposed and not clock:getFault(), "invalid_baseline_system_clock")
        assert(type(timeout) == "number" and timeout > 0
            and timeout <= Limits.bootstrap():get("clockSeconds"), "invalid_baseline_system_timeout")
    end
    local applicationTimeout = options.applicationTimeout
    if applicationTimeout ~= nil then
        assert(sender and type(applicationTimeout) == "number" and applicationTimeout > 0
            and applicationTimeout <= Limits.bootstrap():get("clockSeconds"),
            "invalid_baseline_system_application_timeout")
    end
    local views = options.views
    if views ~= nil then
        assert(applicationTimeout and Class.isInstance(views, EntityViews) and not views._closed,
            "invalid_baseline_system_views")
        for index = 1, #coordinator._entries do
            local entry = coordinator._entries[index]
            local state, entity, exposure = views:get(entry.id, entry.generation)
            assert(state == "spawning" and entity == entry.entity and exposure == entry.exposure
                and views._views[entry.id].spawn == nil, "invalid_baseline_system_view")
        end
    end
    local stateSender, stateCodec = options.stateSender, options.stateCodec
    if stateSender ~= nil or stateCodec ~= nil then
        assert(sender and work >= 2 and Class.isInstance(stateSender, ReplicationStateSender)
            and not stateSender._closed and not stateSender._failed and not stateSender._busy
            and not stateSender._systemOwner and not stateSender._active and not stateSender._outcome
            and stateSender._count == 0 and stateSender._connection == sender._connection,
            "invalid_baseline_system_state_sender")
        assert(Class.isInstance(stateCodec, StateRecord) and not stateCodec._closed
            and stateCodec._schema == snapshot._world.schema, "invalid_baseline_system_state_codec")
    end
    local admitted = Budget.reserve(budget, { items = stateSender and 2 or 1 })
    assert(admitted.ok, "baseline_coordinator_system_capacity_unavailable")
    local system = setmetatable({
        phase = "afterWorlds", _reservation = admitted.value, _server = server,
        _coordinator = coordinator, _work = work, _closed = false, _busy = false,
        _sender = sender, _clock = clock, _timeout = timeout, _nextRecord = 1,
        _applicationTimeout = applicationTimeout, _applicationConfirmed = false,
        _views = views,
        _recordCount = #coordinator._entries,
        _transfer = sender and "capturing" or "disabled",
        _stateSender = stateSender, _stateCodec = stateCodec, _stateView = 1, _stateSlot = 1,
        _stateSlots = stateSender and {} or nil, _stateStatus = stateSender and "waiting" or "disabled",
    }, BaselineCoordinatorSystem)
    coordinator._systemOwner = system
    if sender then sender._systemOwner = system end
    if stateSender then stateSender._systemOwner = system end
    return system
end

--- Verifies local server membership and the fan-out's live world-system registration.
--- @param server SyncServer Active server.
--- @param coordinator SyncBaselineCoordinator Borrowed coordinator.
--- @return boolean valid Whether local scheduler and session identities still match.
function BaselineCoordinatorSystem._valid(server, coordinator)
    local session, snapshot, fanout = coordinator._session, coordinator._snapshot, coordinator._fanout
    if server._closed or not server._started or not session or not snapshot or not fanout or not session.peer
        or server.worlds[snapshot._world.name] ~= snapshot._world then return false end
    local peerFound, sessionFound, fanoutFound = false, false, false
    for index = 1, #server.peers do
        if server.peers[index] == session.peer then peerFound = true; break end
    end
    if not peerFound then return false end
    for index = 1, #session.peer._sessions do
        if session.peer._sessions[index] == session then sessionFound = true; break end
    end
    if not sessionFound then return false end
    local world = snapshot._world
    for index = 1, #world._systems do
        local entry = world._systems[index]
        if entry and entry.system == fanout and not world._pendingRemovals[index] then
            fanoutFound = true
            break
        end
    end
    return fanoutFound
end

--- Accepts caller-validated client application of this exact baseline.
--- Authentication, session binding and acknowledgement replay protection remain caller obligations.
--- @return boolean confirmed Whether the confirmation was accepted.
--- @return string? reason Stable lifecycle, timing or clock refusal.
function BaselineCoordinatorSystem:confirmBaselineApplied()
    if self._closed then return false, "baseline_system_closed" end
    if self._busy then return false, "baseline_system_in_use" end
    if self._failure then return false, self._failure end
    if not self._applicationTimeout then return false, "baseline_system_confirmation_disabled" end
    if self._transfer ~= "queued" and self._transfer ~= "acknowledged" then
        return false, "baseline_system_not_queued"
    end
    local server, coordinator = self._server, self._coordinator
    if not server or not coordinator or not BaselineCoordinatorSystem._valid(server, coordinator) then
        return false, "baseline_system_membership_inactive"
    end
    if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
    if self._applicationConfirmed then return true end
    self._busy = true
    local called, now, reason = pcall(self._clock.now, self._clock)
    self._busy = false
    if not called or not now then
        self._failure = called and reason or "baseline_system_clock_failed"
        return false, self._failure
    end
    if not BaselineCoordinatorSystem._valid(server, coordinator) then
        return false, "baseline_system_membership_inactive"
    end
    if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
    if self._transfer == "queued" and self._deadline and now >= self._deadline then
        self._failure = "baseline_system_delivery_timeout"
        return false, self._failure
    end
    if self._applicationDeadline and now >= self._applicationDeadline then
        self._failure = "baseline_system_confirmation_timeout"
        return false, self._failure
    end
    if self._views then
        local views = self._views
        for index = 1, #coordinator._entries do
            local entry = coordinator._entries[index]
            local state, entity, exposure = views:get(entry.id, entry.generation)
            if state ~= "spawning" or entity ~= entry.entity or exposure ~= entry.exposure
                or views._views[entry.id].spawn ~= nil then
                return false, "baseline_system_view_inactive"
            end
        end
        for index = 1, #coordinator._entries do
            local entry = coordinator._entries[index]
            assert(EntityViews.activateBaseline(views, entry.id, entry.generation),
                "baseline_system_view_activation_failed")
        end
    end
    self._applicationConfirmed = true
    return true
end

--- Reports whether application confirmation is disabled, pending or accepted.
--- @return "disabled"|"waiting"|"confirmed" status Application acknowledgement status.
function BaselineCoordinatorSystem:getConfirmationStatus()
    if not self._applicationTimeout then return "disabled" end
    return self._applicationConfirmed and "confirmed" or "waiting"
end

--- Checks that an optional lifecycle view still authorizes a selected state entry.
--- @param entry table Selected immutable snapshot entry.
--- @return boolean active Whether the exact view remains alive.
function BaselineCoordinatorSystem:_viewActive(entry)
    if not self._views then return true end
    local state, entity, exposure = self._views:get(entry.id, entry.generation)
    return state == "alive" and entity == entry.entity and exposure == entry.exposure
end

--- Begins at the declared tick and advances bounded capture after world systems.
--- @param server SyncServer Active server scheduler.
--- @param _dt number Fixed tick duration, unused by baseline encoding.
--- @return boolean updated Whether coordination completed its bounded work.
function BaselineCoordinatorSystem:update(server, _dt)
    if self._closed or self._busy or self._failure then return false end
    if server ~= self._server then self._failure = "baseline_system_foreign_server"; return false end
    self._busy = true
    local called, updated, reason = pcall(BaselineCoordinatorSystem._update, self, server)
    self._busy = false
    if not called then self._failure = "baseline_system_failed"; return false end
    if not updated then self._failure = reason or "baseline_system_failed"; return false end
    return true
end

--- Advances observed outcomes and fairly inspects selected attribute slots.
--- @param server SyncServer Active server scheduler.
--- @param coordinator SyncBaselineCoordinator Authorized view coordinator.
--- @param maximumWork integer Remaining bounded work for this tick.
--- @return boolean updated Whether the state scheduler remains healthy.
--- @return string? reason Stable lifecycle, encoding or transport refusal.
function BaselineCoordinatorSystem:_updateState(server, coordinator, maximumWork)
    local sender = assert(self._stateSender, "baseline_system_state_sender_missing")
    local codec = assert(self._stateCodec, "baseline_system_state_codec_missing")
    local slots = assert(self._stateSlots, "baseline_system_state_slots_missing")
    local count = #coordinator._entries
    local work = 0
    self._stateStatus, self._stateBackpressure = "active", nil
    while sender._count > 0 and work < maximumWork - 1 do
        local outcome, reason = sender:poll(self)
        work = work + 1
        if not outcome then
            if reason ~= "established_observation_empty" then return false, reason end
            break
        end
        if (outcome ~= "acked" and outcome ~= "lost") or type(reason) ~= "number"
            or reason < 0 or reason % 1 ~= 0 then return false, "baseline_system_invalid_state_outcome" end
        if not BaselineCoordinatorSystem._valid(server, coordinator) then
            return false, "baseline_system_membership_inactive"
        end
        if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
    end
    local now
    while work < maximumWork and count > 0 do
        local view = self._stateView
        local entry, tracker = coordinator._entries[view], coordinator._trackers[view]
        if not self:_viewActive(entry) then return false, "baseline_system_view_inactive" end
        if not entry.entity:isAlive() then return false, "baseline_system_entity_inactive" end
        local slot = self._stateSlot
        if tracker._attributes == 0 or slot >= tracker._attributes then
            self._stateView, self._stateSlot = view % count + 1, 1
        else
            self._stateSlot = slot + 1
        end
        work = work + 1
        if tracker._attributes > 0 and tracker._pending[slot] then
            if not now then
                local failure
                now, failure = assert(self._clock, "baseline_system_clock_missing"):now()
                if not now then return false, failure end
                if not BaselineCoordinatorSystem._valid(server, coordinator) then
                    return false, "baseline_system_membership_inactive"
                end
                if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
                if not entry.entity:isAlive() then return false, "baseline_system_entity_inactive" end
                if not self:_viewActive(entry) then return false, "baseline_system_view_inactive" end
            end
            slots[1] = slot
            local accepted, reason, uncertain = sender:send(entry.entity, codec, tracker, slots,
                entry.id, entry.generation, entry.exposure, entry.audience, server._tick:getTick(), now, self)
            if not BaselineCoordinatorSystem._valid(server, coordinator) then
                return false, "baseline_system_membership_inactive"
            end
            if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
            if not self:_viewActive(entry) then return false, "baseline_system_view_inactive" end
            if type(accepted) ~= "boolean" or (accepted and (type(reason) ~= "number"
                or reason < 0 or reason % 1 ~= 0 or uncertain ~= nil)) then
                return false, "baseline_system_invalid_state_result"
            end
            if not accepted then
                if not uncertain and (reason == "replication_state_sender_full"
                    or reason == "pending_changes_full" or reason == "established_observation_full"
                    or reason == "packet_tracker_full" or reason == "packet_references_full"
                    or reason == "congestion_rate_limited" or reason == "would_block"
                    or reason == "queue_full") then
                    self._stateStatus, self._stateBackpressure = "blocked", reason
                    return true
                end
                return false, reason
            end
        end
    end
    return true
end

--- Reports whether automatic state delivery is waiting, active or backpressured.
--- @return string status Disabled, waiting, active or blocked.
--- @return string? reason Most recent bounded send refusal.
function BaselineCoordinatorSystem:getStateStatus()
    return self._stateStatus, self._stateBackpressure
end

--- Performs bounded capture, transfer and acknowledgement checks.
--- @param server SyncServer Active server scheduler.
--- @return boolean updated Whether coordination completed its bounded work.
--- @return string? reason Stable identity, tick or capture refusal.
function BaselineCoordinatorSystem:_update(server)
    local coordinator = assert(self._coordinator, "baseline_system_coordinator_missing")
    if not BaselineCoordinatorSystem._valid(server, coordinator) then
        return false, "baseline_system_membership_inactive"
    end
    if coordinator._state == "preparing" then
        local snapshot = assert(coordinator._snapshot, "baseline_system_snapshot_missing")
        if snapshot:getTick() ~= server._tick:getTick() then
            return false, "baseline_system_tick_mismatch"
        end
        local started, reason = coordinator:begin(self)
        if not started then return false, reason end
    end
    local state, processed = coordinator:step(self._work, self)
    if not state then return false, processed end
    if (state ~= "pending" and state ~= "ready") or type(processed) ~= "number"
        or processed < 0 or processed > self._work or processed % 1 ~= 0 then
        return false, "baseline_system_invalid_progress"
    end
    if state == "ready" and self._sender and self._transfer == "queued" then
        local connection = self._sender._connection
        if connection._closed or connection._failed then return false, "established_connection_closed" end
        local last = self._lastMessageId
        if not last then
            self._transfer = "acknowledged"
        else
            local base, reason = connection._bindings[self._sender._typeId].sender:getStatus()
            if base == nil then return false, reason end
            local now, failure = assert(self._clock, "baseline_system_clock_missing"):now()
            if not now then return false, failure end
            if not BaselineCoordinatorSystem._valid(server, coordinator) then
                return false, "baseline_system_membership_inactive"
            end
            if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
            if now >= assert(self._deadline, "baseline_system_deadline_missing") then
                return false, "baseline_system_delivery_timeout"
            end
            if base > last then self._transfer = "acknowledged" end
        end
    elseif state == "ready" and self._sender and self._transfer ~= "acknowledged" then
        local remaining = self._work - processed
        if self._nextRecord > self._recordCount then self._transfer = "queued"; return true end
        if remaining == 0 then self._transfer = "sending"; return true end
        local clock = assert(self._clock, "baseline_system_clock_missing")
        local now, reason = clock:now()
        if not now then return false, reason end
        if not BaselineCoordinatorSystem._valid(server, coordinator) then
            return false, "baseline_system_membership_inactive"
        end
        if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
        if not self._deadline then
            self._deadline = math.min(Limits.bootstrap():get("clockSeconds"),
                now + assert(self._timeout, "baseline_system_timeout_missing"))
        end
        if now >= self._deadline then return false, "baseline_system_delivery_timeout" end
        self._transfer, self._backpressure = "sending", nil
        local snapshot = assert(coordinator._snapshot, "baseline_system_snapshot_missing")
        for _ = 1, remaining do
            if self._nextRecord > self._recordCount then break end
            local id, failure = self._sender:sendSnapshot(snapshot, self._nextRecord, now, self._deadline, self)
            if id ~= nil then
                if type(id) ~= "number" or id < 0 or id % 1 ~= 0 then
                    return false, "baseline_system_invalid_message_id"
                end
                self._nextRecord, self._lastMessageId = self._nextRecord + 1, id
            end
            if not BaselineCoordinatorSystem._valid(server, coordinator) then
                return false, "baseline_system_membership_inactive"
            end
            if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
            if id == nil then
                if failure == "reliable_window_full" or failure == "reliable_bytes_full"
                    or failure == "reliable_payload_capacity" then
                    self._transfer, self._backpressure = "blocked", failure
                    return true
                end
                return false, failure
            end
        end
        if self._nextRecord > self._recordCount then self._transfer = "queued" end
    end
    if self._transfer == "acknowledged" and self._applicationTimeout and not self._applicationConfirmed then
        local now, reason = assert(self._clock, "baseline_system_clock_missing"):now()
        if not now then return false, reason end
        if not BaselineCoordinatorSystem._valid(server, coordinator) then
            return false, "baseline_system_membership_inactive"
        end
        if not coordinator:_sessionActive() then return false, "baseline_coordinator_session_inactive" end
        if not self._applicationDeadline then
            self._applicationDeadline = math.min(Limits.bootstrap():get("clockSeconds"),
                now + self._applicationTimeout)
        end
        if now >= self._applicationDeadline then return false, "baseline_system_confirmation_timeout" end
        return true
    end
    if self._transfer == "acknowledged" and self._stateSender then
        return self:_updateState(server, coordinator, self._work - processed)
    end
    return true
end

--- Reports baseline queue progress without implying remote receipt or acknowledgment.
--- @return string status Disabled, capturing, sending, blocked, queued or acknowledged.
--- @return integer queued Number of records admitted to the reliable sender.
--- @return integer total Total selected records.
--- @return string? reason Most recent explicit backpressure reason.
function BaselineCoordinatorSystem:getTransferStatus()
    return self._transfer, self._nextRecord - 1, self._recordCount, self._backpressure
end

--- Reads the terminal coordination failure without advancing work.
--- @return string? reason Stable failure, absent while healthy.
function BaselineCoordinatorSystem:getFailure()
    return self._failure
end

--- Releases system metadata without removing its registration or disposing borrowed owners.
--- @return boolean disposed Whether cleanup completed.
--- @return string? reason Busy or retryable accounting failure.
function BaselineCoordinatorSystem:dispose()
    if self._closed and not self._reservation then return true end
    if self._busy then return false, "baseline_system_in_use" end
    self._closed, self._busy = true, true
    local coordinator = assert(self._coordinator, "baseline_system_coordinator_missing")
    if coordinator._systemOwner ~= self then
        self._busy = false
        return false, "baseline_system_ownership_lost"
    end
    if self._sender and self._sender._systemOwner ~= self then
        self._busy = false
        return false, "baseline_system_sender_ownership_lost"
    end
    if self._stateSender and self._stateSender._systemOwner ~= self then
        self._busy = false
        return false, "baseline_system_state_sender_ownership_lost"
    end
    if self._reservation then
        local called, result = pcall(self._reservation.release, self._reservation)
        if not called or type(result) ~= "table" or not result.ok then
            self._busy = false
            return false, (called and type(result) == "table" and result.error)
                or "baseline_system_disposal_failed"
        end
        self._reservation = nil
    end
    coordinator._systemOwner = nil
    if self._sender then self._sender._systemOwner = nil end
    if self._stateSender then self._stateSender._systemOwner = nil end
    self._server, self._coordinator, self._sender, self._clock = nil, nil, nil, nil
    self._stateSender, self._stateCodec, self._stateSlots, self._views, self._busy = nil, nil, nil, nil, false
    return true
end

return BaselineCoordinatorSystem
