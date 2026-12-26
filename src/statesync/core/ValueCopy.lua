--- Copies bounded decoded value trees without exposing mutable table aliases.

local ValueCopy = {}

--- Copies a validated scalar or plain recursively bounded value tree.
--- @param value any Validated scalar or plain table value.
--- @return any copy Independent table tree or original scalar.
function ValueCopy.copy(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for key, item in next, value do copy[key] = ValueCopy.copy(item) end
    return copy
end

return ValueCopy
