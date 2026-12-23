--- Encodes and parses fixed-order bootstrap numeric width offers with atomic publication.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local ProfileWidth = require("statesync.connection.ProfileWidth")

--- @class SyncProfileOfferOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field slots integer Fixed numeric slot count, 1 through 32.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncProfileOffer
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _slots integer Fixed numeric slot count.
--- @field private _minimum integer[]? Published minimum widths, zero if unset.
--- @field private _maximum integer[]? Published maximum widths.
--- @field private _ceilings integer[]? Published semantic ceilings.
--- @field private _nextMinimum integer[]? Tentative parsed minimum widths.
--- @field private _nextMaximum integer[]? Tentative parsed maximum widths.
--- @field private _nextCeilings integer[]? Tentative parsed ceilings.
--- @field private _count integer Number of populated published slots.
--- @field private _closed boolean Whether use has been fenced.
--- @field private _retiring boolean Whether cleanup is in progress.
--- @diagnostic disable-next-line: assign-type-mismatch
local ProfileOffer = Class.define("SyncProfileOffer")

--- Preallocates fixed slot buffers and derives the diagnostic handle.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function ProfileOffer:_initialize(parent)
    for index = 1, self._slots do
        self._minimum[index], self._maximum[index], self._ceilings[index] = 0, 0, 0
        self._nextMinimum[index], self._nextMaximum[index], self._nextCeilings[index] = 0, 0, 0
    end
    self.logger = LoggerFactory.derive(parent, "ProfileOffer")
end

--- Creates an empty bounded bootstrap numeric-offer owner.
--- Failed constructor rollback throws the fenced owner for explicit cleanup retry.
--- @param options SyncProfileOfferOptions Borrowed budget and fixed slot count.
--- @return SyncProfileOffer offer Empty offer.
function ProfileOffer:new(options)
    assert(self == ProfileOffer, "invalid_profile_offer_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_profile_offer_options")
    for key in next, options do
        assert(key == "budget" or key == "slots" or key == "logger", "invalid_profile_offer_option")
    end
    assert(Class.isInstance(options.budget, Budget) and not options.budget._disposed,
        "invalid_profile_offer_budget")
    assert(options.budget:getLimits():has("items"), "profile_offer_budget_requires_items")
    assert(ProfileWidth._integer(options.slots, 1, 32), "invalid_profile_offer_slots")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _slots = options.slots, _minimum = {}, _maximum = {}, _ceilings = {},
        _nextMinimum = {}, _nextMaximum = {}, _nextCeilings = {},
        _count = 0, _closed = false, _retiring = false,
    }, ProfileOffer)
    local admitted = Budget.reserve(options.budget, { items = 1 + 6 * options.slots })
    assert(admitted.ok, "profile_offer_capacity_unavailable")
    owner._reservation = admitted.value
    if not pcall(ProfileOffer._initialize, owner, parent) then
        local retired, disposed = pcall(ProfileOffer.dispose, owner)
        if not retired or not disposed then error(owner, 0) end
        error("profile_offer_initialization_failed", 2)
    end
    return owner
end

--- Sets one locally validated slot without modifying any other entry.
--- @param index any One-based numeric slot position.
--- @param minimum any Smallest supported width in bits.
--- @param maximum any Largest supported width in bits.
--- @param ceiling any Largest accepted semantic value.
--- @return boolean set Whether the complete slot was recorded.
--- @return string? reason Closed, invalid slot or invalid numeric offer.
function ProfileOffer:set(index, minimum, maximum, ceiling)
    if self._closed then return false, "profile_offer_closed" end
    if not ProfileWidth._integer(index, 1, self._slots) then return false, "invalid_profile_offer_slot" end
    if not ProfileWidth._offer(minimum, maximum, ceiling) then return false, "invalid_profile_width_offer" end
    if self._minimum[index] == 0 then self._count = self._count + 1 end
    self._minimum[index], self._maximum[index], self._ceilings[index] = minimum, maximum, ceiling
    return true
end

--- Reads one populated slot without exposing mutable storage.
--- @param index any One-based numeric slot position.
--- @return integer? minimum Smallest supported width, absent on failure.
--- @return integer|string maximum Largest supported width or stable failure reason.
--- @return integer? ceiling Largest accepted semantic value.
function ProfileOffer:get(index)
    if self._closed then return nil, "profile_offer_closed" end
    if not ProfileWidth._integer(index, 1, self._slots) then return nil, "invalid_profile_offer_slot" end
    if self._minimum[index] == 0 then return nil, "profile_offer_slot_unset" end
    return self._minimum[index], self._maximum[index], self._ceilings[index]
end

--- Reads the fixed slot count and completeness without exposing mutable storage.
--- @return integer? slots Fixed slot count, absent after closure.
--- @return boolean|string complete Whether all slots are set, or the closed reason.
function ProfileOffer:getStatus()
    if self._closed then return nil, "profile_offer_closed" end
    return self._slots, self._count == self._slots
end

--- Writes all slots as minimum byte, maximum byte and little-endian uint64 ceiling.
--- @param writer SyncByteWriter Borrowed byte-aligned writer.
--- @return boolean written Whether the complete vector was appended.
--- @return string? reason Closed, incomplete offer or sticky writer failure.
function ProfileOffer:write(writer)
    if self._closed then return false, "profile_offer_closed" end
    assert(Class.isInstance(writer, Writer), "invalid_profile_offer_writer")
    if self._count ~= self._slots then return false, "profile_offer_incomplete" end
    if not writer:ok() then return false, writer:getError() end
    if writer:getBitOffset() ~= 0 then return writer:reject() end
    if not writer:checkCapacity(self._slots * 10) then return false, writer:getError() end
    for index = 1, self._slots do
        writer:writeUnsigned(self._minimum[index], 1)
        writer:writeUnsigned(self._maximum[index], 1)
        writer:writeUnsigned(self._ceilings[index], 6)
        writer:writeUnsigned(0, 2)
    end
    return true
end

--- Parses the complete numeric vector and preserves any earlier offer on failure.
--- @param reader SyncByteReader Borrowed byte-aligned reader.
--- @return boolean accepted Whether all numeric slots were published.
--- @return string? reason Closed or sticky reader failure.
function ProfileOffer:read(reader)
    if self._closed then return false, "profile_offer_closed" end
    assert(Class.isInstance(reader, Reader), "invalid_profile_offer_reader")
    if not reader:ok() then return false, reader:getError() end
    local position, bits, remaining = reader:_saveCursor()
    if reader:getBitOffset() ~= 0 then reader:reject() end
    for index = 1, self._slots do
        local minimum, maximum = reader:readUnsigned(1), reader:readUnsigned(1)
        local ceiling, high = reader:readUnsigned(6), reader:readUnsigned(2)
        if reader:ok() and (high ~= 0 or not ProfileWidth._offer(minimum, maximum, ceiling)) then
            reader:reject()
        end
        if not reader:ok() then
            reader:_restoreFailedCursor(position, bits, remaining)
            return false, reader:getError()
        end
        self._nextMinimum[index], self._nextMaximum[index], self._nextCeilings[index] = minimum, maximum, ceiling
    end
    self._minimum, self._nextMinimum = self._nextMinimum, self._minimum
    self._maximum, self._nextMaximum = self._nextMaximum, self._maximum
    self._ceilings, self._nextCeilings = self._nextCeilings, self._ceilings
    self._count = self._slots
    return true
end

--- Fences the offer and retires only owned accounting and diagnostics.
--- @return boolean disposed Whether retirement succeeded or was already complete.
--- @return string? reason In-use or retryable disposal failure.
function ProfileOffer:dispose()
    if self._retiring then return false, "profile_offer_in_use" end
    if not self._reservation then return true end
    self._closed, self._retiring = true, true
    local retired = pcall(ProfileOffer._retire, self)
    self._retiring = false
    if not retired then return false, "profile_offer_disposal_failed" end
    return true
end

--- Releases fixed storage, diagnostics and accounting without closing borrowed parents.
--- @return nil
function ProfileOffer:_retire()
    self._minimum, self._maximum, self._ceilings = nil, nil, nil
    self._nextMinimum, self._nextMaximum, self._nextCeilings = nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "profile_offer_reservation_release_failed")
        self._reservation = nil
    end
end

return ProfileOffer
