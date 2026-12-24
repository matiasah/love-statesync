--- Provides one bounded authority-owned game session-state record and read-only views.

local Class = require("statesync.core.Class")
local Result = require("statesync.core.Result")

--- @class SyncSessionStateOptions
--- @field values table<string, any>? Initial state values.
--- @field privacy table<string, "owner"|"all">? Attribute privacy policy.

--- @class SyncSessionState
--- @field private _values table<string, any> Mutable authority values.
--- @field private _privacy table<string, "owner"|"all"> Attribute privacy.
--- @field private _closed boolean Whether state setters are fenced.
--- @field private _revision integer Never-decreasing state revision.
--- @field private _history table<integer, table> Bounded snapshot history.
--- @diagnostic disable-next-line: assign-type-mismatch
local SessionState = Class.define("SyncSessionState")

--- Constructs one bounded session-state record.
--- @param options SyncSessionStateOptions Initial values and privacy.
--- @return SyncSessionState state Open session state.
function SessionState:new(options)
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_session_state_options")
    for key in next, options do
        assert(key == "values" or key == "privacy", "invalid_session_state_option")
    end
    local values = options.values or {}
    local privacy = options.privacy or {}
    assert(type(values) == "table" and getmetatable(values) == nil
        and type(privacy) == "table" and getmetatable(privacy) == nil,
        "invalid_session_state")
    local copy, copiedPrivacy = {}, {}
    for name, value in next, values do
        assert(type(name) == "string", "invalid_session_state_name")
        copy[name] = value
    end
    for name, policy in next, privacy do
        assert(type(name) == "string" and (policy == "owner" or policy == "all"),
            "invalid_session_state_privacy")
        copiedPrivacy[name] = policy
    end
    return setmetatable({
        _values = copy,
        _privacy = copiedPrivacy,
        _closed = false,
        _revision = 0,
        _history = {},
    }, SessionState)
end

--- Sets an authority-owned state field.
--- @param name string State field name.
--- @param value any New state value.
--- @return SyncResult result Set result.
function SessionState:set(name, value)
    if self._closed then return Result.failure("session_state_closed") end
    if type(name) ~= "string" then return Result.failure("invalid_session_state_name") end
    self._values[name] = value
    self._revision = self._revision + 1
    self._history[#self._history + 1] = self:view(true)
    if #self._history > 64 then table.remove(self._history, 1) end
    return Result.success(true)
end

--- Reads owner-visible state through a read-only snapshot.
--- @param owner boolean Whether the requesting session is the owner.
--- @return table<string, any> Independent snapshot.
function SessionState:view(owner)
    local snapshot = {}
    for name, value in next, self._values do
        local policy = self._privacy[name] or "owner"
        if policy == "all" or owner == true then snapshot[name] = value end
    end

    --- Applies a sequenced snapshot only when it is newer than local state.
    --- @param revision integer Monotonic snapshot revision.
    --- @param snapshot table<string, any> Plain snapshot values.
    --- @return boolean applied Whether the snapshot was accepted.
    --- @return string? reason Stable refusal.
    function SessionState:applySnapshot(revision, snapshot)
        if self._closed then return false, "session_state_closed" end
        if type(revision) ~= "number" or revision % 1 ~= 0
            or revision < 0 or type(snapshot) ~= "table"
            or getmetatable(snapshot) ~= nil then
            return false, "invalid_session_state_snapshot"
        end
        if revision < self._revision then return false, "session_state_stale" end
        if revision == self._revision then return true end
        self._values = {}
        for name, value in next, snapshot do
            if type(name) == "string" then self._values[name] = value end
        end
        self._revision = revision
        return true
    end

    --- Returns the current revision and an independent owner snapshot.
    --- @param owner boolean Whether the requesting session is the owner.
    --- @return integer revision Current snapshot revision.
    --- @return table<string, any> Independent snapshot.
    function SessionState:getSnapshot(owner)
        return self._revision, self:view(owner)
    end
    return snapshot
end

--- Closes authority mutation.
--- @return nil
function SessionState:close()
    self._closed = true
end

return SessionState
