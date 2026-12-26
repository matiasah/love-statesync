--- Owns server-authorized bounded entity control grants.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Entity = require("statesync.world.Entity")
local ControlGrant = require("statesync.world.ControlGrant")

--- @class SyncControlRegistryOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field maximumGrants integer? Maximum live grants; defaults to 256.
--- @field shared boolean? Whether shared per-entity grants are allowed; defaults to false.

--- @class SyncControlRegistry
--- @field private _reservation SyncReservation? Owned grant accounting.
--- @field private _grants table<integer, SyncControlGrant|false> Reusable grant slots.
--- @field private _maximum integer Maximum live grants.
--- @field private _shared boolean Shared-control policy.
--- @field private _nextRevision integer Never-reused revision.
--- @field private _closed boolean Whether grants are fenced.
--- @field private _disposing boolean Whether disposal is already active.
--- @diagnostic disable-next-line: assign-type-mismatch
local ControlRegistry = Class.define("SyncControlRegistry")

--- Constructs a bounded server control registry.
--- @param _self SyncControlRegistry Unused receiver.
--- @param options SyncControlRegistryOptions Budget and policy.
--- @return SyncControlRegistry registry Open registry.
function ControlRegistry.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_control_registry_options")
    for key in next, options do
        assert(key == "budget" or key == "maximumGrants" or key == "shared",
            "invalid_control_registry_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_control_registry_budget")
    local maximum = options.maximumGrants or 256
    assert(type(maximum) == "number" and maximum >= 1 and maximum <= 4096
        and maximum % 1 == 0, "invalid_control_registry_capacity")
    local owner = setmetatable({
        _grants = {},
        _maximum = maximum,
        _shared = options.shared == true,
        _nextRevision = 1,
        _closed = false,
        _disposing = false,
    }, ControlRegistry)
    local admitted = Budget.reserve(options.budget, { items = maximum })
    assert(admitted.ok, "control_registry_capacity_unavailable")
    owner._reservation = admitted.value
    return owner
end

--- Validates operation and attribute subsets against the entity class.
--- @param _self SyncControlRegistry Unused receiver.
--- @param entity SyncEntity Controlled entity.
--- @param options table Operation/attribute lists.
--- @return table<string, boolean>? operations Permitted operation map, absent on failure.
--- @return table<string, boolean>? attributes Permitted attribute map, absent on failure.
--- @return string? reason Stable failure reason.
function ControlRegistry._subset(_self, entity, options)
    if type(options) ~= "table" or getmetatable(options) ~= nil then
        return nil, nil, "invalid_control_options"
    end
    for key in next, options do
        if key ~= "operations" and key ~= "attributes" then return nil, nil, "invalid_control_options" end
    end
    local operations, attributes = rawget(options, "operations"), rawget(options, "attributes")
    if operations == nil then operations = {} end
    if attributes == nil then attributes = {} end
    if type(operations) ~= "table" or type(attributes) ~= "table"
        or getmetatable(operations) ~= nil or getmetatable(attributes) ~= nil then
        return nil, nil, "invalid_control_options"
    end
    local counts = {}
    for listIndex, list in ipairs({ operations, attributes }) do
        local count = 0
        for key in next, list do
            count = count + 1
            if type(key) ~= "number" or key < 1 or key > Limits.bootstrap():get("formatFields")
                or key % 1 ~= 0 then return nil, nil, "invalid_control_options" end
        end
        for index = 1, count do
            if type(rawget(list, index)) ~= "string" then return nil, nil, "invalid_control_options" end
        end
        counts[listIndex] = count
    end
    local operationMap, attributeMap = {}, {}
    local resolved = entity.class._resolved
    if not resolved then return nil, nil, "entity_class_not_frozen" end
    for index = 1, counts[1] do
        local name = operations[index]
        local found = false
        for operationIndex = 1, resolved.operationCount do
            local operation = resolved.operations[operationIndex]
            if operation._name == name then
                local runsOn, access = operation:getPolicy()
                if runsOn == "server" and (access == "controller" or access == "owner") then
                    found = true
                end
            end
        end
        if not found or operationMap[name] then return nil, nil, "invalid_control_operation" end
        operationMap[name] = true
    end
    for index = 1, counts[2] do
        local name = attributes[index]
        local found = false
        for attributeIndex = 1, resolved.count do
            if resolved.names[attributeIndex] == name then
                -- Predicted attribute support is not yet declared on WireType; server only
                -- permits attributes explicitly visible outside server-only audiences.
                if resolved.audiences[attributeIndex] ~= "server" then found = true end
            end
        end
        if not found or attributeMap[name] then return nil, nil, "invalid_control_attribute" end
        attributeMap[name] = true
    end
    return operationMap, attributeMap
end

--- Validates and publishes a fresh grant, optionally replacing the exact existing grant.
--- @param peer SyncPeer Server peer session.
--- @param entity SyncEntity Live entity.
--- @param options table Operation/attribute subset.
--- @param replace boolean Whether an existing grant may be replaced.
--- @return SyncResult result Admission result containing a grant.
function ControlRegistry:_grant(peer, entity, options, replace)
    if self._closed then return Result.failure("control_registry_closed") end
    if type(peer) ~= "table" or type(peer.isConnected) ~= "function"
        or not peer:isConnected() then
        return Result.failure("peer_not_connected")
    end
    if not Class.isInstance(entity, Entity) or not entity:isAlive()
        or entity.world ~= peer.world then
        return Result.failure("entity_not_in_peer_world")
    end
    local operationMap, attributeMap, reason = self:_subset(entity, options)
    if not operationMap then return Result.failure(reason) end
    local activeForEntity, existing, free = 0, nil, nil
    for index = 1, #self._grants do
        local grant = self._grants[index]
        if grant and grant:isActive() and grant.entity == entity then
            activeForEntity = activeForEntity + 1
            if grant.peer == peer then
                existing = index
                if not replace then return Result.failure("control_already_granted") end
            elseif not self._shared then
                return Result.failure("control_already_granted")
            end
        elseif (not grant or not grant:isActive()) and not free then
            free = index
        end
    end
    if activeForEntity >= 64 and not existing then
        return Result.failure("control_capacity")
    end
    local slot = existing or free
    if not slot then
        if #self._grants >= self._maximum then return Result.failure("control_capacity") end
        slot = #self._grants + 1
    end
    if self._nextRevision > Limits.bootstrap():get("sequenceValue") then
        return Result.failure("control_revision_exhausted")
    end
    local grant = ControlGrant:new(peer, entity, self._nextRevision,
        operationMap, attributeMap)
    if self._grants[slot] then self._grants[slot]:_revoke() end
    self._nextRevision = self._nextRevision + 1
    self._grants[slot] = grant
    return Result.success(grant)
end

--- Grants a session control of one live entity.
--- @param peer SyncPeer Server peer session.
--- @param entity SyncEntity Live entity.
--- @param options table Operation/attribute subset.
--- @return SyncResult result Admission result containing a grant.
function ControlRegistry:grant(peer, entity, options)
    return self:_grant(peer, entity, options, false)
end

--- Revokes one peer/entity grant pair.
--- @param peer SyncPeer Peer session.
--- @param entity SyncEntity Entity.
--- @return SyncResult result Idempotent revocation result.
function ControlRegistry:revoke(peer, entity)
    if self._closed then return Result.failure("control_registry_closed") end
    local revoked = false
    for index = 1, #self._grants do
        local grant = self._grants[index]
        if grant and grant.peer == peer and grant.entity == entity and grant:isActive() then
            grant:_revoke()
            self._grants[index] = false
            revoked = true
        end
    end
    return Result.success(revoked)
end

--- Replaces one peer/entity grant atomically with a fresh revision.
--- @param peer SyncPeer Peer session.
--- @param entity SyncEntity Entity.
--- @param options table Operation/attribute subset.
--- @return SyncResult result Replacement result.
function ControlRegistry:replace(peer, entity, options)
    return self:_grant(peer, entity, options, true)
end

--- Finds the live grant for one peer/entity pair.
--- @param peer SyncPeer Peer session.
--- @param entity SyncEntity Entity.
--- @return SyncControlGrant? grant Live grant.
function ControlRegistry:get(peer, entity)
    for index = 1, #self._grants do
        local grant = self._grants[index]
        if grant and grant.peer == peer and grant.entity == entity and grant:isActive() then
            return grant
        end
    end
end

--- Fences and retires all live grants.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function ControlRegistry:dispose()
    if self._disposing then return false, "control_registry_in_use" end
    self._disposing = true
    if not self._closed then
        self._closed = true
        for index = 1, #self._grants do
            if self._grants[index] then self._grants[index]:_revoke() end
        end
    end
    if self._reservation then
        local released = pcall(function() assert(self._reservation:release().ok) end)
        if not released then
            self._disposing = false
            return false, "control_registry_disposal_failed"
        end
        self._reservation = nil
    end
    self._disposing = false
    return true
end

return ControlRegistry
