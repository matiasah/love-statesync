--- Owns bounded client/server handshake state and transcript data for connection admission.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local ProfileWidth = require("statesync.connection.ProfileWidth")

--- @class SyncHandshakeOptions
--- @field budget SyncBudget Borrowed items and bytes accounting scope.
--- @field role "client"|"server" Handshake endpoint role.
--- @field protocolId integer Fixed 32-bit protocol identifier.
--- @field minimumVersion integer Inclusive supported protocol version.
--- @field maximumVersion integer Inclusive supported protocol version.
--- @field logger SyncLogger? Borrowed diagnostic parent.

--- @class SyncHandshake
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned handshake admission.
--- @field private _role "client"|"server" Handshake endpoint role.
--- @field private _protocolId integer Fixed protocol identifier.
--- @field private _minimumVersion integer Inclusive supported protocol version.
--- @field private _maximumVersion integer Inclusive supported protocol version.
--- @field private _state "disconnected"|"requesting"|"responding"|"connected"|"rejected"|"failed"|"disconnecting" Handshake state.
--- @field private _request table? Bounded client offer transcript.
--- @field private _challenge table? Bounded challenge transcript.
--- @field private _response table? Bounded challenge response transcript.
--- @field private _selection table? Accepted profile selection.
--- @field private _routingToken string? Accepted routing token.
--- @field private _closed boolean Whether the owner is fenced.
--- @field private _retiring boolean Whether cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local Handshake = Class.define("SyncHandshake")

--- Validates a fixed unsigned protocol field.
--- @param value any Candidate unsigned integer.
--- @return boolean valid Whether value is representable by the fixed field.
function Handshake._uint32(value)
    return type(value) == "number" and value >= 0 and value <= 4294967295 and value % 1 == 0
end

--- Validates a bounded plaintext transcript record.
--- @param value any Candidate opaque table.
--- @param maximumFields integer Maximum number of plain fields.
--- @param keys table<string, boolean> Allowed plain field names.
--- @return boolean valid Whether the record has bounded plain content.
function Handshake._record(value, maximumFields, keys)
    if type(value) ~= "table" or getmetatable(value) ~= nil then return false end
    local count = 0
    for key in next, value do
        count = count + 1
        if count > maximumFields or type(key) ~= "string" or not keys[key] then return false end
    end
    return true
end

--- Copies the top-level fields of an optional transcript record.
--- @param record table? Staged record.
--- @return table? copy Shallow copy, or nil if no record exists.
function Handshake._copy(record)
    if not record then return nil end
    local copy = {}
    for key, value in next, record do copy[key] = value end
    return copy
end

--- Copies a bounded dense array of numeric offer or selection records.
--- @param vector any Candidate plain numeric profile.
--- @param offer boolean Whether records are offers rather than selections.
--- @return table? copy Detached vector, absent if any entry is invalid.
function Handshake._profile(vector, offer)
    if type(vector) ~= "table" or getmetatable(vector) ~= nil then return nil end
    local count = 0
    for key in next, vector do
        count = count + 1
        if count > 32 or not ProfileWidth._integer(key, 1, 32) then return nil end
    end
    if count == 0 then return nil end
    local copy = {}
    for index = 1, count do
        local item = vector[index]
        local keys = offer and { minimum = true, maximum = true, ceiling = true, required = true }
            or { width = true, ceiling = true }
        if not Handshake._record(item, offer and 4 or 2, keys) then return nil end
        if offer then
            local required = item.required
            if required == nil then required = 0 end
            if not ProfileWidth._offer(item.minimum, item.maximum, item.ceiling)
                or not ProfileWidth._integer(required, 0, item.ceiling) then return nil end
            copy[index] = { minimum = item.minimum, maximum = item.maximum,
                ceiling = item.ceiling, required = required }
        else
            if not ProfileWidth._integer(item.width, 1, 48)
                or not ProfileWidth._integer(item.ceiling, 0, 2 ^ item.width - 1) then return nil end
            copy[index] = { width = item.width, ceiling = item.ceiling }
        end
    end
    return copy
end

--- Checks that every selected capability bit was offered.
--- @param selected integer Selected 32-bit bitmap.
--- @param offered integer Offered 32-bit bitmap.
--- @return boolean supported Whether the selection is a subset.
function Handshake._subset(selected, offered)
    while selected > 0 do
        if selected % 2 == 1 and offered % 2 == 0 then return false end
        selected, offered = math.floor(selected / 2), math.floor(offered / 2)
    end
    return true
end

--- Constructs a bounded handshake state owner.
--- @param options SyncHandshakeOptions Handshake role and supported version range.
--- @return SyncHandshake handshake Open handshake state.
function Handshake:new(options)
    assert(self == Handshake, "invalid_handshake_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_handshake_options")
    for key in next, options do
        assert(key == "budget" or key == "role" or key == "protocolId"
            or key == "minimumVersion" or key == "maximumVersion" or key == "logger",
            "invalid_handshake_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_handshake_budget")
    assert(options.role == "client" or options.role == "server", "invalid_handshake_role")
    assert(Handshake._uint32(options.protocolId), "invalid_handshake_protocol")
    assert(Handshake._uint32(options.minimumVersion) and Handshake._uint32(options.maximumVersion)
        and options.minimumVersion <= options.maximumVersion, "invalid_handshake_version")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _role = options.role,
        _protocolId = options.protocolId,
        _minimumVersion = options.minimumVersion,
        _maximumVersion = options.maximumVersion,
        _state = "disconnected",
        _closed = false,
        _retiring = false,
    }, Handshake)
    local bytes = 2 * (Limits.bootstrap():get("bootstrapDatagramBytes") + 128 + 64) + 16
    local admitted = Budget.reserve(options.budget, { items = 33 + 32 * 11, bytes = bytes })
    assert(admitted.ok, "handshake_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "Handshake")
    if not initialized then
        local retired, disposed = pcall(Handshake.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("handshake_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Starts a client connect request or rejects an invalid server-side transition.
--- @param offer table Plain bounded profile/request record.
--- @param hello string? Opaque bounded session hello.
--- @return boolean started Whether the request was staged.
--- @return string? reason Stable state or validation refusal.
function Handshake:beginRequest(offer, hello)
    if self._closed then return false, "handshake_closed" end
    if self._role ~= "client" or self._state ~= "disconnected" then
        return false, "invalid_handshake_transition"
    end
    local keys = { protocolId = true, minimumVersion = true, maximumVersion = true,
        capabilities = true, profile = true }
    if not Handshake._record(offer, 5, keys) then return false, "invalid_handshake_offer" end
    if offer.protocolId ~= self._protocolId
        or not Handshake._uint32(offer.minimumVersion) or not Handshake._uint32(offer.maximumVersion)
        or offer.maximumVersion < offer.minimumVersion
        or offer.minimumVersion > self._maximumVersion
        or offer.maximumVersion < self._minimumVersion
        or not Handshake._uint32(offer.capabilities) then
        return false, "invalid_handshake_offer"
    end
    local profile = Handshake._profile(offer.profile, true)
    if not profile then return false, "invalid_handshake_offer" end
    if hello ~= nil and (type(hello) ~= "string" or #hello > Limits.bootstrap():get("bootstrapDatagramBytes")) then
        return false, "invalid_handshake_hello"
    end
    self._request = { protocolId = offer.protocolId, minimumVersion = offer.minimumVersion,
        maximumVersion = offer.maximumVersion, capabilities = offer.capabilities, profile = profile,
        hello = hello }
    self._state = "requesting"
    return true
end

--- Records a server challenge for a client request.
--- @param nonce string Challenge nonce.
--- @param cookie string Stateless authentication cookie.
--- @return boolean accepted Whether the challenge was staged.
--- @return string? reason Stable state or validation refusal.
function Handshake:receiveChallenge(nonce, cookie)
    if self._closed then return false, "handshake_closed" end
    if self._role ~= "client" or self._state ~= "requesting" then
        return false, "invalid_handshake_transition"
    end
    if type(nonce) ~= "string" or #nonce == 0 or #nonce > 64
        or type(cookie) ~= "string" or #cookie == 0 or #cookie > 128 then
        return false, "invalid_handshake_challenge"
    end
    self._challenge = { nonce = nonce, cookie = cookie }
    self._state = "responding"
    return true
end

--- Records a client response matching its staged challenge and hello.
--- @param response table Plain bounded challenge-response record.
--- @return boolean accepted Whether the response was staged.
--- @return string? reason Stable state or validation refusal.
function Handshake:respond(response)
    if self._closed then return false, "handshake_closed" end
    if self._role ~= "client" or self._state ~= "responding" then
        return false, "invalid_handshake_transition"
    end
    local keys = { cookie = true, nonce = true, hello = true }
    if not Handshake._record(response, 3, keys)
        or response.cookie ~= self._challenge.cookie
        or response.nonce ~= self._challenge.nonce
        or response.hello ~= self._request.hello then
        return false, "invalid_handshake_response"
    end
    self._response = { cookie = response.cookie, nonce = response.nonce, hello = response.hello }
    return true
end

--- Installs a validated peer selection on either endpoint.
--- @param selection table Plain bounded numeric/profile selection.
--- @param routingToken string Binary routing token of 4, 8, 12 or 16 bytes.
--- @return boolean accepted Whether the complete selection was installed.
--- @return string? reason Stable state or validation refusal.
function Handshake:accept(selection, routingToken)
    if self._closed then return false, "handshake_closed" end
    if type(routingToken) ~= "string"
        or not ({ [4] = true, [8] = true, [12] = true, [16] = true })[#routingToken] then
        return false, "invalid_handshake_routing_token"
    end
    if self._state ~= "connected"
        and ((self._role == "client" and (self._state ~= "responding" or not self._response))
        or (self._role == "server" and self._state ~= "disconnected")) then
        return false, "invalid_handshake_transition"
    end
    local keys = { protocolVersion = true, slots = true, features = true }
    if not Handshake._record(selection, 3, keys)
        or not Handshake._uint32(selection.protocolVersion)
        or selection.protocolVersion < self._minimumVersion
        or selection.protocolVersion > self._maximumVersion
        or not Handshake._uint32(selection.features)
        or (self._role == "client" and (selection.protocolVersion < self._request.minimumVersion
            or selection.protocolVersion > self._request.maximumVersion
            or not Handshake._subset(selection.features, self._request.capabilities))) then
        return false, "invalid_handshake_selection"
    end
    local slots = Handshake._profile(selection.slots, false)
    if not slots then return false, "invalid_handshake_selection" end
    if self._role == "client" then
        local offered = self._request.profile
        if #slots ~= #offered then return false, "invalid_handshake_selection" end
        for index = 1, #slots do
            local chosen, original = slots[index], offered[index]
            if chosen.width < original.minimum or chosen.width > original.maximum
                or chosen.ceiling > original.ceiling or chosen.ceiling < original.required then
                return false, "invalid_handshake_selection"
            end
        end
    end
    if self._state == "connected" then
        local prior = self._selection
        if self._routingToken ~= routingToken or prior.protocolVersion ~= selection.protocolVersion
            or prior.features ~= selection.features or #prior.slots ~= #slots then
            return false, "invalid_handshake_transition"
        end
        for index = 1, #slots do
            if prior.slots[index].width ~= slots[index].width
                or prior.slots[index].ceiling ~= slots[index].ceiling then
                return false, "invalid_handshake_transition"
            end
        end
        return true
    end
    self._selection = { protocolVersion = selection.protocolVersion,
        slots = slots, features = selection.features }
    self._routingToken = routingToken
    self._state = "connected"
    return true
end

--- Rejects the handshake with a bounded stable reason.
--- @param reason string Stable rejection reason.
--- @return boolean rejected Whether the rejection was recorded.
--- @return string? reason Validation refusal.
function Handshake:reject(reason)
    if self._closed then return false, "handshake_closed" end
    if type(reason) ~= "string" or #reason == 0 or #reason > 64 then
        return false, "invalid_handshake_rejection"
    end
    self._state = "rejected"
    return true
end

--- Marks a terminal handshake failure.
--- @param reason string Stable terminal reason.
--- @return boolean failed Whether the failure was recorded.
--- @return string? reason Validation refusal.
function Handshake:fail(reason)
    if self._closed then return false, "handshake_closed" end
    if type(reason) ~= "string" or #reason == 0 or #reason > 64 then
        return false, "invalid_handshake_failure"
    end
    self._state = "failed"
    return true
end

--- Returns the current handshake state and protocol identity.
--- @return string state Current handshake state.
--- @return integer protocolId Fixed protocol identifier.
--- @return integer minimumVersion Minimum supported protocol version.
--- @return integer maximumVersion Maximum supported protocol version.
function Handshake:getState()
    if self._closed then return "handshake_closed", self._protocolId,
        self._minimumVersion, self._maximumVersion end
    return self._state, self._protocolId, self._minimumVersion, self._maximumVersion
end

--- Returns detached copies of the staged transcript records and numeric profiles.
--- The transcript is not authenticated.
--- @return table? request Bounded staged request.
--- @return table? challenge Bounded staged challenge.
--- @return table? response Bounded staged response.
--- @return table? selection Bounded accepted selection.
--- @return string? routingToken Accepted routing token.
function Handshake:getTranscript()
    if self._closed then return nil end
    local request, selection = Handshake._copy(self._request), Handshake._copy(self._selection)
    if request then request.profile = Handshake._profile(request.profile, true) end
    if selection then selection.slots = Handshake._profile(selection.slots, false) end
    return request, Handshake._copy(self._challenge), Handshake._copy(self._response), selection, self._routingToken
end

--- Fences handshake use and retires owned resources.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason Retryable cleanup or lifecycle refusal.
function Handshake:dispose()
    if self._retiring then return false, "handshake_in_use" end
    if not self._reservation then return true end
    self._closed, self._retiring = true, true
    local retired = pcall(Handshake._retire, self)
    self._retiring = false
    if not retired then return false, "handshake_disposal_failed" end
    return true
end

--- Releases the owned logger and accounting.
--- @return nil
function Handshake:_retire()
    self._request, self._challenge, self._response = nil, nil, nil
    self._selection, self._routingToken = nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "handshake_reservation_release_failed")
        self._reservation = nil
    end
end

return Handshake
