--- Defines a named game-owned session-state class and immutable attribute declarations.

local Class = require("statesync.core.Class")
local Identifier = require("statesync.schema.Identifier")
local Limits = require("statesync.core.Limits")

--- @class SyncSessionStateClass
--- @field readonly name string Semantic state-class name.
--- @field private _attributes table<integer, table> Ordered declared attributes.
--- @field private _frozen boolean Whether declarations are frozen.
--- @diagnostic disable-next-line: assign-type-mismatch
local SessionStateClass = Class.define("SyncSessionStateClass")

--- Creates or initializes a named session-state declaration.
--- @param _self SyncSessionStateClass Unused receiver.
--- @param name string Session-state class name.
--- @param options table? Optional schema and capacity options.
--- @return SyncSessionStateClass stateClass Named declaration.
function SessionStateClass.new(_self, name, options)
    if options == nil then options = {} end
    assert(type(name) == "string"
        and Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")),
        "invalid_session_state_class_name")
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_session_state_class_options")
    for key in next, options do assert(key == "schema", "invalid_session_state_class_option") end
    local owner = setmetatable({
        name = name,
        _attributes = {},
        _frozen = false,
    }, SessionStateClass)
    return owner
end

--- Declares one typed attribute.
--- @param name string Attribute name.
--- @param wireType table Qualified wire type.
--- @param options table? Default and audience options.
--- @return SyncSessionStateClass stateClass This declaration.
function SessionStateClass:attribute(name, wireType, options)
    assert(not self._frozen, "session_state_class_frozen")
    assert(type(name) == "string"
        and Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")),
        "invalid_session_state_attribute")
    if options == nil then options = {} end
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_session_state_attribute_options")
    for key in next, options do
        assert(key == "default" or key == "audience", "invalid_session_state_attribute_option")
    end
    local audience = options.audience or "owner"
    assert(audience == "owner" or audience == "all", "invalid_session_state_audience")
    for index = 1, #self._attributes do
        assert(self._attributes[index].name ~= name, "duplicate_session_state_attribute")
    end
    self._attributes[#self._attributes + 1] = {
        name = name,
        wireType = wireType,
        defaultValue = options.default,
        audience = audience,
    }
    return self
end

--- Freezes declarations and returns immutable initialization values.
--- @return boolean frozen Whether freeze succeeded.
function SessionStateClass:freeze()
    if self._frozen then return true end
    self._frozen = true
    return true
end

--- Reads the declared attribute count.
--- @return integer count Attribute count.
function SessionStateClass:getAttributeCount()
    return #self._attributes
end

--- Reads one declared attribute.
--- @param index integer One-based attribute position.
--- @return table? attribute Declarative field record.
--- @return string? reason Stable refusal.
function SessionStateClass:getAttribute(index)
    if type(index) ~= "number" or index < 1 or index > #self._attributes
        or index % 1 ~= 0 then
        return nil, "invalid_session_state_attribute_index"
    end
    return self._attributes[index]
end

return SessionStateClass
