--- Provides a fenced read-only view over a completed borrowed baseline.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local BaselineReceiver = require("statesync.replication.BaselineReceiver")
local StateRecord = require("statesync.replication.StateRecord")

--- @class SyncReplicaWorldState
--- @field private _receiver SyncBaselineReceiver? Borrowed baseline owner.
--- @field private _epoch integer Authorized world incarnation.
--- @field private _reservation SyncReservation? Owned view accounting.
--- @field private _closed boolean Whether reads are fenced.
--- @field private _busy boolean Whether cleanup is active.

--- @class SyncReplicaWorld
local ReplicaWorld = Class.define("SyncReplicaWorld")
local states = setmetatable({}, { __mode = "k" })
local methods = {}
local metatable = {
    __index = methods,
    __newindex = function() error("replica_world_is_read_only", 2) end,
    __metatable = false,
}

--- Creates a view only after the supplied baseline is ready.
--- The caller retains the baseline and must keep it open while the view is used.
--- @param budget SyncBudget Borrowed view accounting scope.
--- @param receiver SyncBaselineReceiver Completed borrowed baseline.
--- @return SyncReplicaWorld? world Admitted read-only world view.
--- @return string? reason Stable validation or resource refusal.
function ReplicaWorld:tryNew(budget, receiver)
    if self ~= ReplicaWorld or not Class.isInstance(budget, Budget)
        or not Class.isInstance(receiver, BaselineReceiver) then
        return nil, "invalid_replica_world_options"
    end
    local store, reason = receiver:getStore()
    if not store then return nil, reason end
    local admitted = budget:reserve({ items = 3 })
    if not admitted.ok then return nil, admitted.error end
    local world = setmetatable({}, metatable)
    states[world] = {
        _receiver = receiver, _epoch = receiver._epoch, _reservation = admitted.value,
        _closed = false, _busy = false,
    }
    return world
end

--- Tests whether a live view belongs to the exact borrowed baseline.
--- @param receiver SyncBaselineReceiver Candidate baseline.
--- @return boolean matches Whether the view remains open over that baseline.
function ReplicaWorld:usesBaseline(receiver)
    local state = states[self]
    return state ~= nil and not state._closed and state._receiver == receiver
end

--- Reads one visible attribute without handing out the mutable replica store.
--- @param id integer Bounded network identifier.
--- @param generation integer Expected entity generation.
--- @param name string Visible attribute name.
--- @return any? value Independent decoded value.
--- @return string? reason Stable closed, identity or visibility refusal.
function methods:get(id, generation, name)
    local state = states[self]
    if not state then return nil, "invalid_replica_world" end
    if state._closed then return nil, "replica_world_closed" end
    local store, reason = state._receiver:getStore()
    if not store then return nil, reason end
    return store:get(state._epoch, id, generation, name)
end

--- Reads the identity of this world incarnation.
--- @return integer? epoch World epoch while the view is open.
--- @return string? reason Closed-view refusal.
function methods:getEpoch()
    local state = states[self]
    if not state then return nil, "invalid_replica_world" end
    if state._closed then return nil, "replica_world_closed" end
    return state._epoch
end

--- Applies one caller-authenticated state record without exposing mutable storage.
--- @param codec SyncStateRecord Profile-bound record codec for the view's schema.
--- @param tick integer Authenticated authoritative tick.
--- @param bytes string Complete framed state record.
--- @param reader SyncByteReader Exclusively borrowed record reader.
--- @param valueReader SyncByteReader Distinct exclusively borrowed value reader.
--- @return integer? applied Number of attributes applied.
--- @return string? reason Stable identity, decoding or lifecycle refusal.
function ReplicaWorld:applyState(codec, tick, bytes, reader, valueReader)
    local state = states[self]
    if not state then return nil, "invalid_replica_world" end
    if state._closed then return nil, "replica_world_closed" end
    if state._busy then return nil, "replica_world_in_use" end
    if not Class.isInstance(codec, StateRecord) or codec._schema ~= state._receiver._schema then
        return nil, "invalid_replica_world_codec"
    end
    local store, reason = state._receiver:getStore()
    if not store then return nil, reason end
    state._busy = true
    local called, applied, failure = pcall(StateRecord.apply, codec, store, state._epoch, tick, bytes, reader, valueReader)
    state._busy = false
    if not called then return nil, "replica_world_apply_failed" end
    return applied, failure
end

--- Applies a caller-authorized lifecycle spawn without exposing mutable storage.
--- @param id integer Bounded network identifier.
--- @param generation integer New entity generation.
--- @param exposure integer Authorized exposure revision.
--- @param tick integer Authoritative spawn tick.
--- @param entityClass SyncEntityClass Frozen class in the view's schema.
--- @param audience "owner"|"other" Authorized client audience.
--- @param slots integer[] Complete audience-visible slots.
--- @param reader SyncByteReader Exclusively borrowed value decoder.
--- @param bytes string Complete encoded initial values.
--- @return boolean applied Whether the replica became visible.
--- @return string? reason Stable identity, decoding or lifecycle refusal.
function ReplicaWorld:applySpawn(id, generation, exposure, tick, entityClass, audience, slots, reader, bytes)
    local state = states[self]
    if not state then return false, "invalid_replica_world" end
    if state._closed then return false, "replica_world_closed" end
    if state._busy then return false, "replica_world_in_use" end
    state._busy = true
    local called, applied, reason = pcall(BaselineReceiver.applySpawn, state._receiver,
        state._epoch, id, generation, exposure, tick, entityClass, audience, slots, reader, bytes)
    state._busy = false
    if not called then return false, "replica_world_apply_failed" end
    return applied, reason
end

--- Applies a caller-authorized lifecycle despawn without exposing mutable storage.
--- @param id integer Bounded network identifier.
--- @param generation integer Current entity generation.
--- @param exposure integer Installed exposure revision.
--- @param tick integer Authoritative despawn tick.
--- @return boolean applied Whether the replica was removed.
--- @return string? reason Stable identity or lifecycle refusal.
function ReplicaWorld:applyDespawn(id, generation, exposure, tick)
    local state = states[self]
    if not state then return false, "invalid_replica_world" end
    if state._closed then return false, "replica_world_closed" end
    if state._busy then return false, "replica_world_in_use" end
    state._busy = true
    local called, applied, reason = pcall(BaselineReceiver.applyDespawn, state._receiver,
        state._epoch, id, generation, exposure, tick)
    state._busy = false
    if not called then return false, "replica_world_apply_failed" end
    return applied, reason
end

--- Fences the view and releases its own reservation without disposing the baseline.
--- @return boolean disposed Whether retirement completed.
--- @return string? reason Retryable release failure.
function ReplicaWorld:dispose()
    local state = states[self]
    if not state then return false, "invalid_replica_world" end
    if state._busy then return false, "replica_world_in_use" end
    state._closed, state._busy = true, true
    state._receiver = nil
    if state._reservation then
        local called, result = pcall(state._reservation.release, state._reservation)
        if not called or type(result) ~= "table" or not result.ok then
            state._busy = false
            return false, called and type(result) == "table" and result.error
                or "replica_world_disposal_failed"
        end
        state._reservation = nil
    end
    state._busy = false
    return true
end

return ReplicaWorld
