--- Selects independent numeric profile slots atomically within a fixed work and storage bound.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local ProfileWidth = require("statesync.connection.ProfileWidth")
local ProfileOffer = require("statesync.connection.ProfileOffer")

--- @class SyncProfileVectorOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field slots integer Number of fixed ordered numeric slots, from 1 through 32.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncProfileVector
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _slots integer Fixed numeric slot count.
--- @field private _widths integer[]? Published widths.
--- @field private _ceilings integer[]? Published semantic ceilings.
--- @field private _stagedWidths integer[]? Tentative widths.
--- @field private _stagedCeilings integer[]? Tentative semantic ceilings.
--- @field private _ready boolean Whether a complete vector has been selected.
--- @field private _closed boolean Whether use has been fenced.
--- @field private _retiring boolean Whether cleanup is in progress.
--- @diagnostic disable-next-line: assign-type-mismatch
local ProfileVector = Class.define("SyncProfileVector")

--- Initializes fixed selection buffers and the diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function ProfileVector:_initialize(parent)
    for index = 1, self._slots do
        self._widths[index], self._ceilings[index] = 0, 0
        self._stagedWidths[index], self._stagedCeilings[index] = 0, 0
    end
    self.logger = LoggerFactory.derive(parent, "ProfileVector")
end

--- Creates an empty fixed-size numeric profile selector.
--- Failed constructor rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncProfileVectorOptions Borrowed budget and fixed ordered slot count.
--- @return SyncProfileVector vector Open selector without a published selection.
function ProfileVector:new(options)
    assert(self == ProfileVector, "invalid_profile_vector_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_profile_vector_options")
    for key in next, options do
        assert(key == "budget" or key == "slots" or key == "logger", "invalid_profile_vector_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_profile_vector_budget")
    assert(options.budget:getLimits():has("items"), "profile_vector_budget_requires_items")
    assert(ProfileWidth._integer(options.slots, 1, 32), "invalid_profile_vector_slots")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _slots = options.slots, _widths = {}, _ceilings = {}, _stagedWidths = {}, _stagedCeilings = {},
        _ready = false, _closed = false, _retiring = false,
    }, ProfileVector)
    local admitted = Budget.reserve(options.budget, { items = 1 + 4 * options.slots })
    assert(admitted.ok, "profile_vector_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(ProfileVector._initialize, owner, parent) then
        local retired, disposed = pcall(ProfileVector.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("profile_vector_initialization_failed", 2)
    end
    return owner
end

--- Validates an exact dense vector without traversing more than its allowed key count.
--- @param value any Candidate untrusted vector.
--- @param slots integer Required number of entries.
--- @return boolean valid Whether it is a plain dense ordered array of the required size.
function ProfileVector._dense(value, slots)
    if type(value) ~= "table" or getmetatable(value) ~= nil then return false end
    local count = 0
    for key in next, value do
        count = count + 1
        if count > slots or not ProfileWidth._integer(key, 1, slots) then return false end
    end
    return count == slots
end

--- Validates one three-field plain offer record without retaining or invoking it.
--- @param value any Candidate untrusted offer.
--- @return boolean valid Whether only the expected keys are present.
function ProfileVector._record(value)
    if type(value) ~= "table" or getmetatable(value) ~= nil then return false end
    local count = 0
    for key in next, value do
        count = count + 1
        if count > 3 or (key ~= "minimum" and key ~= "maximum" and key ~= "ceiling") then return false end
    end
    return count == 3
end

--- Selects all independent slots, publishing none unless the entire vector succeeds.
--- @param localOffers any Dense plain array of local minimum/maximum/ceiling records.
--- @param remoteOffers any Dense plain array of remote minimum/maximum/ceiling records.
--- @param requirements any Dense plain array of highest required semantic values.
--- @return boolean selected Whether the complete vector was published.
--- @return string? reason Stable invalid-vector, invalid-offer, unsupported or closed reason.
--- @return integer? slot One-based failed numeric slot when applicable.
function ProfileVector:select(localOffers, remoteOffers, requirements)
    if self._closed then return false, "profile_vector_closed" end
    if not ProfileVector._dense(localOffers, self._slots)
        or not ProfileVector._dense(remoteOffers, self._slots)
        or not ProfileVector._dense(requirements, self._slots) then return false, "invalid_profile_vector" end
    for index = 1, self._slots do
        local left, right = localOffers[index], remoteOffers[index]
        if not ProfileVector._record(left) or not ProfileVector._record(right) then
            return false, "invalid_profile_width_offer", index
        end
        local width, ceiling = ProfileWidth.select(left.minimum, left.maximum, left.ceiling,
            right.minimum, right.maximum, right.ceiling, requirements[index])
        if not width then return false, ceiling, index end
        self._stagedWidths[index], self._stagedCeilings[index] = width, ceiling
    end
    self._widths, self._stagedWidths = self._stagedWidths, self._widths
    self._ceilings, self._stagedCeilings = self._stagedCeilings, self._ceilings
    self._ready = true
    return true
end

--- Selects independent numeric slots from two complete parsed or locally constructed offers.
--- @param localOffer SyncProfileOffer Complete local offer with the same slot count.
--- @param remoteOffer SyncProfileOffer Complete remote offer with the same slot count.
--- @param requirements any Dense plain array of highest required semantic values.
--- @return boolean selected Whether the complete vector was published.
--- @return string? reason Stable invalid-vector, incomplete, unsupported or closed reason.
--- @return integer? slot One-based failed numeric slot when applicable.
function ProfileVector:selectOffers(localOffer, remoteOffer, requirements)
    if self._closed then return false, "profile_vector_closed" end
    if not Class.isInstance(localOffer, ProfileOffer) or not Class.isInstance(remoteOffer, ProfileOffer)
        or not ProfileVector._dense(requirements, self._slots) then return false, "invalid_profile_vector" end
    local localSlots, localReady = localOffer:getStatus()
    local remoteSlots, remoteReady = remoteOffer:getStatus()
    if localSlots ~= self._slots or remoteSlots ~= self._slots or localReady ~= true or remoteReady ~= true then
        return false, "profile_offer_incomplete"
    end
    for index = 1, self._slots do
        local localMinimum, localMaximum, localCeiling = localOffer:get(index)
        local remoteMinimum, remoteMaximum, remoteCeiling = remoteOffer:get(index)
        local width, ceiling = ProfileWidth.select(localMinimum, localMaximum, localCeiling,
            remoteMinimum, remoteMaximum, remoteCeiling, requirements[index])
        if not width then return false, ceiling, index end
        self._stagedWidths[index], self._stagedCeilings[index] = width, ceiling
    end
    self._widths, self._stagedWidths = self._stagedWidths, self._widths
    self._ceilings, self._stagedCeilings = self._stagedCeilings, self._ceilings
    self._ready = true
    return true
end

--- Reads one published slot without exposing mutable storage.
--- @param index any One-based numeric slot position.
--- @return integer? width Selected field width, absent on refusal.
--- @return integer|string ceiling Selected semantic ceiling or stable failure reason.
function ProfileVector:get(index)
    if self._closed then return nil, "profile_vector_closed" end
    if not self._ready then return nil, "profile_vector_not_ready" end
    if not ProfileWidth._integer(index, 1, self._slots) then return nil, "invalid_profile_vector_slot" end
    return self._widths[index], self._ceilings[index]
end

--- Writes the published selection as width byte and little-endian uint64 ceiling per slot.
--- @param writer SyncByteWriter Borrowed byte-aligned writer.
--- @return boolean written Whether the complete vector was appended.
--- @return string? reason Closed, unavailable selection or sticky writer failure.
function ProfileVector:write(writer)
    if self._closed then return false, "profile_vector_closed" end
    if not self._ready then return false, "profile_vector_not_ready" end
    assert(Class.isInstance(writer, Writer), "invalid_profile_vector_writer")
    if not writer:ok() then return false, writer:getError() end
    if writer:getBitOffset() ~= 0 then return writer:reject() end
    if not writer:checkCapacity(self._slots * 9) then return false, writer:getError() end
    for index = 1, self._slots do
        writer:writeUnsigned(self._widths[index], 1)
        writer:writeUnsigned(self._ceilings[index], 6)
        writer:writeUnsigned(0, 2)
    end
    return true
end

--- Verifies an encoded selection exactly against this independently computed vector.
--- @param reader SyncByteReader Borrowed byte-aligned reader.
--- @return boolean accepted Whether the complete canonical vector matched.
--- @return string? reason Closed, unavailable selection or sticky reader failure.
function ProfileVector:verify(reader)
    if self._closed then return false, "profile_vector_closed" end
    if not self._ready then return false, "profile_vector_not_ready" end
    assert(Class.isInstance(reader, Reader), "invalid_profile_vector_reader")
    if not reader:ok() then return false, reader:getError() end
    local position, bits, remaining = reader:_saveCursor()
    if reader:getBitOffset() ~= 0 then reader:reject() end
    for index = 1, self._slots do
        local width, ceiling, high = reader:readUnsigned(1), reader:readUnsigned(6), reader:readUnsigned(2)
        if reader:ok() and (high ~= 0 or width ~= self._widths[index] or ceiling ~= self._ceilings[index]) then
            reader:reject()
        end
        if not reader:ok() then
            reader:_restoreFailedCursor(position, bits, remaining)
            return false, reader:getError()
        end
    end
    return true
end

--- Validates and atomically publishes a peer selection against the original local offer.
--- This validates numeric slots only; the caller must validate the entire profile and transcript.
--- @param reader SyncByteReader Borrowed byte-aligned selection bytes.
--- @param offer SyncProfileOffer Complete original local numeric offer.
--- @param requirements any Dense vector of locally required highest semantic values.
--- @return boolean accepted Whether every selected slot was admitted.
--- @return string? reason Invalid requirements, incomplete offer, closed or sticky reader failure.
function ProfileVector:readOffered(reader, offer, requirements)
    if self._closed then return false, "profile_vector_closed" end
    assert(Class.isInstance(reader, Reader), "invalid_profile_vector_reader")
    if not Class.isInstance(offer, ProfileOffer) or not ProfileVector._dense(requirements, self._slots) then
        return false, "invalid_profile_vector"
    end
    local slots, complete = offer:getStatus()
    if slots ~= self._slots or complete ~= true then return false, "profile_offer_incomplete" end
    for index = 1, self._slots do
        if not ProfileWidth._integer(requirements[index], 0, Limits.bootstrap():get("sequenceValue")) then
            return false, "invalid_profile_vector"
        end
    end
    if not reader:ok() then return false, reader:getError() end
    local position, bits, remaining = reader:_saveCursor()
    if reader:getBitOffset() ~= 0 then reader:reject() end
    for index = 1, self._slots do
        local width, ceiling, high = reader:readUnsigned(1), reader:readUnsigned(6), reader:readUnsigned(2)
        if reader:ok() then
            local minimum, maximum, offeredCeiling = offer:get(index)
            if high ~= 0 or not ProfileWidth._integer(width, minimum, maximum)
                or ceiling > offeredCeiling or ceiling > 2 ^ width - 1 or ceiling < requirements[index] then
                reader:reject()
            end
        end
        if not reader:ok() then
            reader:_restoreFailedCursor(position, bits, remaining)
            return false, reader:getError()
        end
        self._stagedWidths[index], self._stagedCeilings[index] = width, ceiling
    end
    self._widths, self._stagedWidths = self._stagedWidths, self._widths
    self._ceilings, self._stagedCeilings = self._stagedCeilings, self._ceilings
    self._ready = true
    return true
end

--- Fences the selector and retires only owned accounting and diagnostics.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function ProfileVector:dispose()
    if self._retiring then return false, "profile_vector_in_use" end
    if not self._reservation then return true end
    self._closed, self._retiring = true, true
    local retired = pcall(ProfileVector._retire, self)
    self._retiring = false
    if not retired then return false, "profile_vector_disposal_failed" end
    return true
end

--- Releases fixed storage, diagnostics and accounting without closing borrowed parents.
--- @return nil
function ProfileVector:_retire()
    self._widths, self._ceilings, self._stagedWidths, self._stagedCeilings = nil, nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "profile_vector_reservation_release_failed")
        self._reservation = nil
    end
end

return ProfileVector
