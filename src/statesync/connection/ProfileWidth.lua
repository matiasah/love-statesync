--- Selects one exact numeric field width from two bounded profile offers.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")

--- @class SyncProfileWidth
--- @diagnostic disable-next-line: assign-type-mismatch
local ProfileWidth = Class.define("SyncProfileWidth")

--- Checks a bounded whole number without coercion.
--- @param value any Candidate number.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether it is a finite integer within the bounds.
function ProfileWidth._integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Validates one contiguous supported width range and its semantic ceiling.
--- @param minimum any Smallest supported width in bits.
--- @param maximum any Largest supported width in bits.
--- @param ceiling any Largest accepted semantic value.
--- @return boolean valid Whether the offer is representable and bounded.
function ProfileWidth._offer(minimum, maximum, ceiling)
    return ProfileWidth._integer(minimum, 1, 48)
        and ProfileWidth._integer(maximum, minimum, 48)
        and ProfileWidth._integer(ceiling, 0, math.min(2 ^ maximum - 1, Limits.bootstrap():get("sequenceValue")))
end

--- Selects the smallest common width representing the supplied required maximum.
--- The agreed ceiling is limited by both offers and the selected width.
--- @param localMinimum any Local minimum width, 1 through 48.
--- @param localMaximum any Local maximum width, at least localMinimum and at most 48.
--- @param localCeiling any Largest exact semantic value accepted locally.
--- @param remoteMinimum any Remote minimum width, 1 through 48.
--- @param remoteMaximum any Remote maximum width, at least remoteMinimum and at most 48.
--- @param remoteCeiling any Largest exact semantic value accepted remotely.
--- @param required any Highest semantic value required by the selected profile.
--- @return integer? width Smallest mutually supported width, absent on failure.
--- @return integer|string ceiling Agreed maximum representable value or stable failure reason.
function ProfileWidth.select(localMinimum, localMaximum, localCeiling,
    remoteMinimum, remoteMaximum, remoteCeiling, required)
    if not ProfileWidth._offer(localMinimum, localMaximum, localCeiling)
        or not ProfileWidth._offer(remoteMinimum, remoteMaximum, remoteCeiling)
        or not ProfileWidth._integer(required, 0, Limits.bootstrap():get("sequenceValue")) then
        return nil, "invalid_profile_width_offer"
    end
    local width = math.max(localMinimum, remoteMinimum)
    local last = math.min(localMaximum, remoteMaximum)
    local ceiling = math.min(localCeiling, remoteCeiling)
    if width > last or required > ceiling then return nil, "unsupported_wire_profile" end
    while width <= last do
        local representable = 2 ^ width - 1
        if required <= representable then return width, math.min(ceiling, representable) end
        width = width + 1
    end
    return nil, "unsupported_wire_profile"
end

return ProfileWidth
