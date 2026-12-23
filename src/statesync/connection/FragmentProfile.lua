--- Solves bounded fragment index/count widths against a selected minimum datagram size.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local ProfileWidth = require("statesync.connection.ProfileWidth")
local ProfileVector = require("statesync.connection.ProfileVector")

--- @class SyncFragmentProfile
--- @diagnostic disable-next-line: assign-type-mismatch
local FragmentProfile = Class.define("SyncFragmentProfile")

--- Validates one explicit fragment width offer with its version-specific width ceiling.
--- @param offer any Candidate plain offer record.
--- @return boolean valid Whether it is a bounded fragment-field offer.
function FragmentProfile._offer(offer)
    return ProfileVector._record(offer)
        and ProfileWidth._offer(offer.minimum, offer.maximum, offer.ceiling)
        and offer.maximum <= 32
end

--- Selects one width at or above the current width without decreasing a prior choice.
--- @param current integer Existing selected width.
--- @param left table Local valid width offer.
--- @param right table Remote valid width offer.
--- @param required integer Highest value that the selected field must represent.
--- @return integer? width Smallest valid nondecreasing width, absent on failure.
--- @return integer|string ceiling Selected ceiling or unsupported reason.
function FragmentProfile._advance(current, left, right, required)
    return ProfileWidth.select(math.max(current, left.minimum), left.maximum, left.ceiling,
        math.max(current, right.minimum), right.maximum, right.ceiling, required)
end

--- Computes the smallest fixed point for the profiled fragment identity extent.
--- fixedBytes includes all other mandatory bytes, including protection and parent metadata.
--- @param options table Plain finite block, datagram, header and offer declarations.
--- @return integer? indexBits Selected index width, absent on failure.
--- @return integer|string countBits Selected count width or stable refusal reason.
--- @return integer? count Required fragment count at the minimum datagram size.
--- @return integer? payload Maximum fragment data bytes at that datagram size.
--- @return integer? indexMaximum Selected semantic index ceiling.
--- @return integer? countMaximum Selected semantic count ceiling.
function FragmentProfile.solve(options)
    if type(options) ~= "table" or getmetatable(options) ~= nil then return nil, "invalid_fragment_profile" end
    for key in next, options do
        if key ~= "blockBytes" and key ~= "datagramBytes" and key ~= "fixedBytes" and key ~= "blockBits"
            and key ~= "minimumPayload" and key ~= "maximumFragments" and key ~= "localIndex"
            and key ~= "remoteIndex" and key ~= "localCount" and key ~= "remoteCount" then
            return nil, "invalid_fragment_profile"
        end
    end
    local integer = ProfileWidth._integer
    local maximumDatagram = Limits.bootstrap():get("bootstrapDatagramBytes")
    if not integer(options.blockBytes, 1, Limits.bootstrap():get("codecBufferBytes"))
        or not integer(options.datagramBytes, 1, maximumDatagram)
        or not integer(options.fixedBytes, 0, maximumDatagram)
        or not integer(options.blockBits, 8, 48)
        or not integer(options.minimumPayload, 1, maximumDatagram)
        or not integer(options.maximumFragments, 1, 1024)
        or not FragmentProfile._offer(options.localIndex) or not FragmentProfile._offer(options.remoteIndex)
        or not FragmentProfile._offer(options.localCount) or not FragmentProfile._offer(options.remoteCount) then
        return nil, "invalid_fragment_profile"
    end
    local li, ri, lc, rc = options.localIndex, options.remoteIndex, options.localCount, options.remoteCount
    local indexBits = ProfileWidth.select(li.minimum, li.maximum, li.ceiling, ri.minimum, ri.maximum, ri.ceiling, 0)
    local countBits = ProfileWidth.select(lc.minimum, lc.maximum, lc.ceiling, rc.minimum, rc.maximum, rc.ceiling, 1)
    if not indexBits or not countBits then return nil, "unsupported_wire_profile" end
    for _ = 1, 64 do
        local payload = options.datagramBytes - options.fixedBytes - math.ceil((options.blockBits + indexBits + countBits) / 8)
        if payload < options.minimumPayload then return nil, "unsupported_wire_profile" end
        local count = math.ceil(options.blockBytes / payload)
        if count > options.maximumFragments then return nil, "unsupported_wire_profile" end
        local nextIndex, indexMaximum = FragmentProfile._advance(indexBits, li, ri, count - 1)
        local nextCount, countMaximum = FragmentProfile._advance(countBits, lc, rc, count)
        if not nextIndex or not nextCount then return nil, "unsupported_wire_profile" end
        if nextIndex == indexBits and nextCount == countBits then
            return indexBits, countBits, count, payload, indexMaximum, countMaximum
        end
        indexBits, countBits = nextIndex, nextCount
    end
    return nil, "unsupported_wire_profile"
end

return FragmentProfile
