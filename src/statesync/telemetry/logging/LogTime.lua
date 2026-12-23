--- Renders supplied diagnostic time without clocks, host time zones or floating-point nanosecond conversion.

local Class = require("statesync.core.Class")
local Encoding = require("statesync.telemetry.logging.LogEncoding")

--- @class SyncLogTime
--- @field private _monthDays integer[] Common-year Gregorian month lengths.
local Time = Class.define("SyncLogTime")
Time._monthDays = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

--- Counts complete Gregorian days from the Unix epoch to a supplied year.
--- @param year integer Admitted UTC year from 1970 through 2555.
--- @return integer days Days before January first.
function Time._daysBeforeYear(year)
    local previous = year - 1
    return 365 * (year - 1970) + math.floor(previous / 4) - math.floor(previous / 100)
        + math.floor(previous / 400) - 477
end

--- Displays exact admitted unsigned nanoseconds as UTC, truncating only the displayed fraction.
--- @param timestamp string Canonical admitted uint64 decimal Unix nanoseconds.
--- @return string displayed Gregorian UTC with exactly three fractional digits.
function Time.utc(timestamp)
    local seconds, fraction = 0
    if #timestamp > 9 then
        seconds, fraction = tonumber(timestamp:sub(1, -10)), timestamp:sub(-9)
    else
        fraction = string.rep("0", 9 - #timestamp) .. timestamp
    end
    local days, withinDay = math.floor(seconds / 86400), seconds % 86400
    local year = 1970 + math.floor(days / 365.2425)
    local start = Time._daysBeforeYear(year)
    if days < start then
        year = year - 1
        start = Time._daysBeforeYear(year)
    else
        local following = Time._daysBeforeYear(year + 1)
        if days >= following then year, start = year + 1, following end
    end
    local remaining, month = days - start, 1
    local leap = year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)
    for index = 1, 12 do
        local length = Time._monthDays[index]
        if index == 2 and leap then length = 29 end
        if remaining < length then month = index; break end
        remaining = remaining - length
    end
    return string.format("%04d-%02d-%02dT%02d:%02d:%02d.%sZ", year, month, remaining + 1,
        math.floor(withinDay / 3600), math.floor(withinDay / 60) % 60, withinDay % 60, fraction:sub(1, 3))
end

--- Chooses supplied UTC or an explicitly local monotonic display without inventing epoch time.
--- @param record SyncLogRecord Checked immutable captured record.
--- @return string? displayed UTC or three-digit rounded monotonic seconds, absent on unsupported stdio output.
function Time.display(record)
    if record.timestampUnixNano ~= nil then return Time.utc(record.timestampUnixNano) end
    local seconds = Encoding._decimal(record.monotonicSeconds, "%.3f")
    if seconds == "-0.000" then seconds = "0.000" end
    if not seconds or not seconds:match("^[0-9]+%.[0-9][0-9][0-9]$") then return end
    return "mono+" .. seconds .. "s"
end

return Time
