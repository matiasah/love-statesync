--- Coordinates connection state, liveness, established messaging and terminal cleanup.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncConnectionOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field peer SyncAddress? Explicit remote endpoint.
--- @field now number Initial active/wall time observation.
--- @field connectTimeout number Positive handshake timeout.
--- @field liveness SyncLiveness? Borrowed liveness tracker.
--- @field established SyncEstablishedConnection? Borrowed established message owner.
--- @field handshake SyncHandshake? Borrowed handshake owner.
--- @field logger SyncLogger? Borrowed diagnostic parent.

--- @class SyncConnection
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned connection admission.
--- @field private _peer SyncAddress? Remote endpoint.
--- @field private _state "disconnected"|"requesting"|"responding"|"connected"|"disconnecting"|"timed_out"|"failed" Connection state.
--- @field private _time number Last caller-owned observation.
--- @field private _connectStarted number? Start of the current handshake.
--- @field private _connectTimeout number Handshake timeout.
--- @field private _liveness SyncLiveness? Borrowed liveness owner.
--- @field private _established SyncEstablishedConnection? Borrowed established owner.
--- @field private _handshake SyncHandshake? Borrowed handshake owner.
--- @field private _reason string? Terminal failure or disconnect reason.
--- @field private _closed boolean Whether use is fenced.
--- @field private _retiring boolean Whether cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local Connection = Class.define("SyncConnection")

--- Validates a bounded finite active-time observation.
--- @param value any Candidate observation.
--- @return boolean valid Whether value is finite and within the clock horizon.
function Connection._time(value)
    return type(value) == "number" and value == value and value >= 0
        and value <= Limits.bootstrap():get("clockSeconds")
end

--- Constructs a bounded connection state owner.
--- @param options SyncConnectionOptions Borrowed owners and explicit time configuration.
--- @return SyncConnection connection Open connection.
function Connection:new(options)
    assert(self == Connection, "invalid_connection_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_connection_options")
    for key in next, options do
        assert(key == "budget" or key == "peer" or key == "now" or key == "connectTimeout"
            or key == "liveness" or key == "established" or key == "handshake" or key == "logger",
            "invalid_connection_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_connection_budget")
    assert(Connection._time(options.now), "invalid_connection_time")
    assert(Connection._time(options.connectTimeout) and options.connectTimeout > 0,
        "invalid_connection_timeout")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _peer = options.peer,
        _state = "disconnected",
        _time = options.now,
        _connectTimeout = options.connectTimeout,
        _liveness = options.liveness,
        _established = options.established,
        _handshake = options.handshake,
        _closed = false,
        _retiring = false,
    }, Connection)
    local admitted = Budget.reserve(options.budget, { items = 1 })
    assert(admitted.ok, "connection_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "Connection")
    if not initialized then
        local retired, disposed = pcall(Connection.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("connection_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Starts a bounded client connection attempt.
--- @param now any Nondecreasing handshake observation.
--- @return boolean started Whether the transition was accepted.
--- @return string? reason Stable state or time refusal.
function Connection:connect(now)
    if self._closed then return false, "connection_closed" end
    if self._state ~= "disconnected" then return false, "invalid_connection_transition" end
    if not Connection._time(now) or now < self._time then return false, "invalid_connection_time" end
    self._time, self._connectStarted, self._state, self._reason = now, now, "requesting", nil
    return true
end

--- Fences a handshake whose original deadline has elapsed.
--- @param now number Validated nondecreasing observation.
--- @return boolean expired Whether the handshake timed out.
function Connection:_expireHandshake(now)
    local started = assert(self._connectStarted, "connection_handshake_not_started")
    if now - started < self._connectTimeout then return false end
    self._time, self._state, self._reason = now, "timed_out", "connect_timeout"
    return true
end

--- Accepts a peer challenge and enters the responding state.
--- @param now any Nondecreasing observation.
--- @return boolean accepted Whether the transition was accepted.
--- @return string? reason Stable state or time refusal.
function Connection:challenge(now)
    if self._closed then return false, "connection_closed" end
    if self._state ~= "requesting" then return false, "invalid_connection_transition" end
    if not Connection._time(now) or now < self._time then return false, "invalid_connection_time" end
    if self:_expireHandshake(now) then return false, "connect_timeout" end
    self._time, self._state = now, "responding"
    return true
end

--- Installs a successfully established peer profile.
--- @param now any Nondecreasing observation.
--- @return boolean accepted Whether the transition was accepted.
--- @return string? reason Stable state or time refusal.
function Connection:accept(now)
    if self._closed then return false, "connection_closed" end
    if self._state ~= "responding" and self._state ~= "requesting" then
        return false, "invalid_connection_transition"
    end
    if not Connection._time(now) or now < self._time then return false, "invalid_connection_time" end
    if self:_expireHandshake(now) then return false, "connect_timeout" end
    self._time, self._state, self._reason = now, "connected", nil
    return true
end

--- Sends no packet itself; transitions to disconnection and leaves owner cleanup explicit.
--- @param now any Nondecreasing observation.
--- @param reason string Stable disconnect reason.
--- @return boolean started Whether disconnect state was entered.
--- @return string? reason Stable state or validation refusal.
function Connection:disconnect(now, reason)
    if self._closed then return false, "connection_closed" end
    if not Connection._time(now) or now < self._time then return false, "invalid_connection_time" end
    if type(reason) ~= "string" or #reason == 0 or #reason > 64 then
        return false, "invalid_connection_reason"
    end
    if self._state == "disconnected" or self._state == "failed" or self._state == "timed_out" then
        return false, "invalid_connection_transition"
    end
    self._time, self._state, self._reason = now, "disconnecting", reason
    return true
end

--- Fences the connection after a terminal failure or timeout.
--- @param now any Nondecreasing observation.
--- @param reason string Stable terminal reason.
--- @return boolean failed Whether terminal state was entered.
--- @return string? reason Stable state or validation refusal.
function Connection:fail(now, reason)
    if self._closed then return false, "connection_closed" end
    if not Connection._time(now) or now < self._time then return false, "invalid_connection_time" end
    if type(reason) ~= "string" or #reason == 0 or #reason > 64 then
        return false, "invalid_connection_reason"
    end
    self._time, self._state, self._reason = now, "failed", reason
    if self._established and self._established.fail then
        self._established:fail(32)
    end
    return true
end

--- Advances explicit handshake/liveness deadlines without reading a clock.
--- @param now any Nondecreasing active/wall observation.
--- @param maximumWork integer Bounded established/liveness work limit.
--- @return boolean updated Whether a bounded update was completed.
--- @return string? reason Timeout or stable work refusal.
function Connection:update(now, maximumWork)
    if self._closed then return false, "connection_closed" end
    if not Connection._time(now) or now < self._time then return false, "invalid_connection_time" end
    if type(maximumWork) ~= "number" or maximumWork < 1 or maximumWork > 32
        or maximumWork % 1 ~= 0 then return false, "invalid_connection_work" end
    if (self._state == "requesting" or self._state == "responding")
        and self:_expireHandshake(now) then
        return false, "connect_timeout"
    end
    self._time = now
    if self._state == "connected" and self._established and self._established.update then
        local updated, outcome = self._established:update(now, maximumWork)
        if not updated then return false, outcome end
    end
    return true
end

--- Returns connection state, peer and terminal reason.
--- @return string state Current connection state.
--- @return SyncAddress? peer Borrowed remote endpoint.
--- @return string? reason Terminal or disconnect reason.
function Connection:getState()
    if self._closed then return "connection_closed", self._peer, self._reason end
    return self._state, self._peer, self._reason
end

--- Fences the connection and retires only owned resources.
--- @return boolean disposed Whether cleanup succeeded or was already complete.
--- @return string? reason Retryable cleanup or lifecycle refusal.
function Connection:dispose()
    if self._retiring then return false, "connection_in_use" end
    if not self._reservation then return true end
    self._closed, self._retiring = true, true
    local retired = pcall(Connection._retire, self)
    self._retiring = false
    if not retired then return false, "connection_disposal_failed" end
    return true
end

--- Releases the owned logger and accounting.
--- @return nil
function Connection:_retire()
    self._peer, self._reason = nil, nil
    self._connectStarted = nil
    self._liveness, self._established, self._handshake = nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "connection_reservation_release_failed")
        self._reservation = nil
    end
end

return Connection
