--- Defines the common class-owned transform interface without requiring a world or spatial module.

local Class = require("statesync.core.Class")

--- @class SyncTransformBase
--- @field private _required string[] Required class-owned transform operations.
--- @diagnostic disable-next-line: assign-type-mismatch
local TransformBase = Class.define("SyncTransformBase")
TransformBase._required = {
    "isNoop", "getPosition", "getLocalPosition", "getRotation", "getLocalRotation",
    "getParent", "children", "toWorld", "toLocal", "toWorldAngle", "toLocalAngle",
    "setPosition", "setLocalPosition", "setRotation", "setLocalRotation", "setParent",
}

--- Validates nominal ancestry and all class-owned operations.
--- @param object any Candidate concrete transform.
--- @return SyncTransformBase transform Validated transform role.
function TransformBase.validate(object)
    return Class.assertRole(object, TransformBase, TransformBase._required)
end

--- Rejects construction of the abstract transform role.
--- @param _self SyncTransformBase Class receiver, ignored.
--- @return SyncTransformBase transform Never returned.
function TransformBase.new(_self)
    error("abstract_transform", 2)
end

--- Requires a capability check.
--- @return boolean noop Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.isNoop(_self)
    error("abstract_transform_is_noop", 2)
end

--- Requires a world-space pose read.
--- @return number x Never returned by the abstract role.
--- @return number y Never returned by the abstract role.
--- @return number depth Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.getPosition(_self)
    error("abstract_transform_position", 2)
end

--- Requires a parent-relative pose read.
--- @return number x Never returned by the abstract role.
--- @return number y Never returned by the abstract role.
--- @return number depth Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.getLocalPosition(_self)
    error("abstract_transform_local_position", 2)
end

--- Requires a world-space rotation read.
--- @return number degrees Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.getRotation(_self)
    error("abstract_transform_rotation", 2)
end

--- Requires a parent-relative rotation read.
--- @return number degrees Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.getLocalRotation(_self)
    error("abstract_transform_local_rotation", 2)
end

--- Requires a parent-transform read.
--- @return SyncTransformBase? parent Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.getParent(_self)
    error("abstract_transform_parent", 2)
end

--- Requires a callable child-transform iterator object.
--- @return SyncTransformIterator iterator Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.children(_self)
    error("abstract_transform_children", 2)
end

--- Requires conversion from local to world coordinates.
--- @param _x number Local x coordinate.
--- @param _y number Local y coordinate.
--- @return number x Never returned by the abstract role.
--- @return number y Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.toWorld(_self, _x, _y)
    error("abstract_transform_to_world", 2)
end

--- Requires conversion from world to local coordinates.
--- @param _x number World x coordinate.
--- @param _y number World y coordinate.
--- @return number x Never returned by the abstract role.
--- @return number y Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.toLocal(_self, _x, _y)
    error("abstract_transform_to_local", 2)
end

--- Requires conversion from local to world angle.
--- @param _degrees number Local degrees.
--- @return number degrees Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.toWorldAngle(_self, _degrees)
    error("abstract_transform_to_world_angle", 2)
end

--- Requires conversion from world to local angle.
--- @param _degrees number World degrees.
--- @return number degrees Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.toLocalAngle(_self, _degrees)
    error("abstract_transform_to_local_angle", 2)
end

--- Requires an explicit world-space position mutation result.
--- @param _x number Requested world x.
--- @param _y number Requested world y.
--- @param _depth number? Requested world depth; defaults to the current depth.
--- @return boolean accepted Never returned by the abstract role.
--- @return string? reason Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.setPosition(_self, _x, _y, _depth)
    error("abstract_transform_set_position", 2)
end

--- Requires an explicit parent-relative position mutation result.
--- @param _x number Requested local x.
--- @param _y number Requested local y.
--- @param _depth number? Requested local depth; defaults to the current depth.
--- @return boolean accepted Never returned by the abstract role.
--- @return string? reason Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.setLocalPosition(_self, _x, _y, _depth)
    error("abstract_transform_set_local_position", 2)
end

--- Requires an explicit world-space rotation mutation result.
--- @param _degrees number Requested world degrees.
--- @return boolean accepted Never returned by the abstract role.
--- @return string? reason Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.setRotation(_self, _degrees)
    error("abstract_transform_set_rotation", 2)
end

--- Requires an explicit parent-relative rotation mutation result.
--- @param _degrees number Requested local degrees.
--- @return boolean accepted Never returned by the abstract role.
--- @return string? reason Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.setLocalRotation(_self, _degrees)
    error("abstract_transform_set_local_rotation", 2)
end

--- Requires an explicit parent change result.
--- @param _parent SyncTransformBase? Requested parent; nil detaches.
--- @param _options table? Parent-change options; defaults to the implementation's documented policy.
--- @return boolean accepted Never returned by the abstract role.
--- @return string? reason Never returned by the abstract role.
--- @param _self SyncTransformBase Instance receiver, ignored.
function TransformBase.setParent(_self, _parent, _options)
    error("abstract_transform_set_parent", 2)
end

return TransformBase
