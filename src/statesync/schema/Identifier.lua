--- Validates and compares schema identifiers by their exact UTF-8 bytes.

local Class = require("statesync.core.Class")
local Utf8 = require("statesync.core.Utf8")

--- @class SyncSchemaIdentifier
--- @diagnostic disable-next-line: assign-type-mismatch
local Identifier = Class.define("SyncSchemaIdentifier")

--- Checks a nonempty UTF-8 identifier with no C0 or C1 control code points.
--- @param name any Candidate identifier.
--- @param maximumBytes integer Maximum encoded byte length.
--- @return boolean valid Whether it is a bounded valid identifier.
function Identifier.valid(name, maximumBytes)
    if type(name) ~= "string" or #name == 0 or not Utf8.validate(name, maximumBytes) then return false end
    for index = 1, #name do
        local byte = name:byte(index)
        if byte < 32 or byte == 127 then return false end
        if byte == 194 then
            local second = name:byte(index + 1)
            if second >= 128 and second <= 159 then return false end
        end
    end
    return true
end

--- Compares UTF-8 byte sequences independently of the host locale.
--- @param left string Valid UTF-8 identifier.
--- @param right string Valid UTF-8 identifier.
--- @return boolean less Whether left precedes right in unsigned byte order.
function Identifier.less(left, right)
    local limit = math.min(#left, #right)
    for index = 1, limit do
        local a, b = left:byte(index), right:byte(index)
        if a ~= b then return a < b end
    end
    return #left < #right
end

return Identifier
