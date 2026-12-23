--- Provides the single-inheritance class bootstrap used by statesync objects.

--- @class SyncClass
--- @field __type string Declared class name.
--- @field __index SyncClass Instance method lookup table.
--- @field super SyncClass? Optional direct parent.
--- @field type fun(self: SyncClass): string Instance class-name inspection.
--- @field typeOf fun(self: SyncClass, name: string): boolean Instance inheritance inspection.
--- @field private _maximumDepth integer Maximum class-chain length, including the root.
local Class = {}
Class._maximumDepth = 64

--- Creates a class with instance type inspection and optional single inheritance.
--- @param name string Nonempty class name.
--- @param base SyncClass? Parent class; defaults to no parent.
--- @return SyncClass class New class table.
function Class.define(name, base)
    assert(type(name) == "string" and name ~= "", "class name must be nonempty")
    local current, depth = base, 1
    while current ~= nil do
        depth = depth + 1
        assert(depth <= Class._maximumDepth and type(current) == "table"
            and rawget(current, "__index") == current
            and type(rawget(current, "__type")) == "string", "invalid class hierarchy")
        current = rawget(current, "super")
    end
    local class = { __type = name, super = base }
    class.__index = class
    class.type = Class.type
    class.typeOf = Class.typeOf
    if base then
        setmetatable(class, { __index = base })
    end
    return class
end

--- Returns the declared class name of an instance.
--- @return string name Class name.
function Class:type()
    return self.__type
end

--- Tests an instance's complete single-inheritance chain.
--- @param name string Declared class name to find.
--- @return boolean matches Whether the instance inherits the named class.
function Class:typeOf(name)
    local current = getmetatable(self)
    local depth = 0
    while type(current) == "table" and depth < Class._maximumDepth do
        depth = depth + 1
        if rawget(current, "__type") == name then
            return true
        end
        current = rawget(current, "super")
    end
    return false
end

--- Resolves a class-owned member without invoking instance or class metamethods.
--- @param current SyncClass? First class to inspect.
--- @param name string Member name.
--- @return any value Declared member or nil.
function Class._lookup(current, name)
    local depth = 0
    while type(current) == "table" and depth < Class._maximumDepth do
        depth = depth + 1
        local value = rawget(current, name)
        if value ~= nil then return value end
        current = rawget(current, "super")
    end
end

--- Tests role identity without accepting an unrelated class with the same name.
--- @param object any Candidate runtime instance.
--- @param role SyncClass Required class identity.
--- @return boolean matches Whether the actual ancestry contains the role.
function Class.isInstance(object, role)
    if type(object) ~= "table" or type(role) ~= "table"
        or rawget(role, "__index") ~= role or type(rawget(role, "__type")) ~= "string" then
        return false
    end
    local current, depth = getmetatable(object), 0
    while type(current) == "table" and depth < Class._maximumDepth do
        depth = depth + 1
        if current == role then return true end
        current = rawget(current, "super")
    end
    return false
end

--- Rejects unrelated instances, missing role overrides and per-instance callbacks.
--- @generic T
--- @param object T Candidate runtime instance.
--- @param role SyncClass Required role base.
--- @param methods string[] Required class-owned method names, at most 32.
--- @return T object Validated original instance.
function Class.assertRole(object, role, methods)
    assert(type(role) == "table" and type(rawget(role, "__type")) == "string", "invalid_role_base")
    assert(Class.isInstance(object, role), "invalid_role")
    assert(type(methods) == "table" and getmetatable(methods) == nil, "invalid_role_methods")
    local count = 0
    for _, name in next, methods do
        count = count + 1
        assert(count <= 32 and type(name) == "string" and #name <= 64, "invalid_role_methods")
        local required = rawget(role, name)
        local implementation = Class._lookup(getmetatable(object), name)
        assert(type(required) == "function" and type(implementation) == "function"
            and implementation ~= required and rawget(object, name) == nil, "missing_role_override")
    end
    assert(count > 0, "invalid_role_methods")
    return object
end

return Class
