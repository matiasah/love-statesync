--- Provides immutable release capabilities for budget-owned resource accounting.

local Class = require("statesync.core.Class")

--- @class SyncReservation
--- @field private _owner SyncBudget Accounting owner, not an independently owned resource.
--- @field private _id integer Never-reused owner-local admission id.
--- @field private _fieldMeta table Shared class-method lookup.
local Reservation = Class.define("SyncReservation")
Reservation._fieldMeta = { __index = Reservation }

--- Creates a capability after budget preflight; callers obtain it through reserve.
--- @param owner SyncBudget Accounting owner.
--- @param id integer Validated owner-local id.
--- @return SyncReservation reservation Immutable accounting capability.
function Reservation._create(owner, id)
    local state = setmetatable({ _owner = owner, _id = id }, Reservation._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = Reservation.__newindex, __metatable = Reservation,
    })
end

--- Releases this admitted accounting exactly once; repeated release is successful.
--- @return SyncResult result Immediate accounting outcome, not native-resource cleanup.
function Reservation:release()
    return self._owner:_release(self._id)
end

--- Reads whether the owner still retains this accounting without advancing work.
--- @return boolean active Whether the reservation remains admitted.
function Reservation:isActive()
    return self._owner:_isActive(self._id)
end

--- Rejects modification of a resource accounting capability.
--- @param _self SyncReservation Target value, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Reservation.__newindex(_self, _key, _value)
    error("reservation_is_immutable", 2)
end

return Reservation
