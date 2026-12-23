--- Provides an immutable owner-free transform for entities without spatial capability.

local Class = require("statesync.core.Class")
local TransformBase = require("statesync.core.TransformBase")

--- @class SyncTransformIterator
--- @field __call fun(self: SyncTransformIterator): SyncTransformBase? Callable iterator operation.
--- @diagnostic disable-next-line: assign-type-mismatch
local EmptyIterator = Class.define("SyncTransformIterator")

--- Ends an empty iteration without allocating or retaining an entity.
--- @return nil child There are no child transforms.
--- @param _self SyncTransformIterator Instance receiver, ignored.
function EmptyIterator.__call(_self)
    return nil
end

--- @class SyncNoopTransform:SyncTransformBase
--- @field private _instance SyncNoopTransform Shared immutable no-op value.
--- @field private _emptyChildren SyncTransformIterator Shared stateless empty iterator.
--- @diagnostic disable-next-line: assign-type-mismatch
local NoopTransform = Class.define("SyncNoopTransform", TransformBase)

--- Rejects ordinary mutation of the shared transform or iterator.
--- @param _self any Target value, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function NoopTransform._immutable(_self, _key, _value)
    error("noop_transform_is_immutable", 2)
end

NoopTransform._emptyChildren = setmetatable({}, {
    __index = EmptyIterator, __call = EmptyIterator.__call,
    __newindex = NoopTransform._immutable, __metatable = EmptyIterator,
})
NoopTransform._instance = setmetatable({}, {
    __index = NoopTransform, __newindex = NoopTransform._immutable, __metatable = NoopTransform,
})

--- Returns the owner-free shared immutable no-op transform.
--- @param _self SyncNoopTransform Class receiver, ignored.
--- @return SyncNoopTransform transform Shared immutable value.
function NoopTransform.new(_self)
    return NoopTransform._instance
end

--- Distinguishes the no-op from a real spatial transform at the origin.
--- @return boolean noop Always true; the zero pose does not establish a location.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.isNoop(_self)
    return true
end

--- Reads the identity world pose without claiming a spatial location.
--- @return number x Zero.
--- @return number y Zero.
--- @return number depth Zero.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.getPosition(_self)
    return 0, 0, 0
end

--- Reads the identity parent-relative pose.
--- @return number x Zero.
--- @return number y Zero.
--- @return number depth Zero.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.getLocalPosition(_self)
    return 0, 0, 0
end

--- Reads the identity world rotation.
--- @return number degrees Zero.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.getRotation(_self)
    return 0
end

--- Reads the identity parent-relative rotation.
--- @return number degrees Zero.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.getLocalRotation(_self)
    return 0
end

--- Reports that a non-spatial transform has no parent.
--- @return nil parent No parent.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.getParent(_self)
    return nil
end

--- Returns a shared stateless callable iterator over no children.
--- @return SyncTransformIterator iterator Empty child-transform iterator.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.children(_self)
    return NoopTransform._emptyChildren
end

--- Preserves a point when converting through the identity transform.
--- @param x number Local x coordinate.
--- @param y number Local y coordinate.
--- @return number x Unchanged x.
--- @return number y Unchanged y.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.toWorld(_self, x, y)
    return x, y
end

--- Preserves a point when converting through the identity transform.
--- @param x number World x coordinate.
--- @param y number World y coordinate.
--- @return number x Unchanged x.
--- @return number y Unchanged y.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.toLocal(_self, x, y)
    return x, y
end

--- Preserves an angle when converting through the identity transform.
--- @param degrees number Local degrees.
--- @return number degrees Unchanged angle.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.toWorldAngle(_self, degrees)
    return degrees
end

--- Preserves an angle when converting through the identity transform.
--- @param degrees number World degrees.
--- @return number degrees Unchanged angle.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.toLocalAngle(_self, degrees)
    return degrees
end

--- Refuses world-position changes on a non-spatial transform.
--- @param _x number Requested world x.
--- @param _y number Requested world y.
--- @param _depth number? Requested world depth; defaults to the current zero depth.
--- @return boolean accepted Always false.
--- @return string reason Always not_spatial.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.setPosition(_self, _x, _y, _depth)
    return false, "not_spatial"
end

--- Refuses local-position changes on a non-spatial transform.
--- @param _x number Requested local x.
--- @param _y number Requested local y.
--- @param _depth number? Requested local depth; defaults to the current zero depth.
--- @return boolean accepted Always false.
--- @return string reason Always not_spatial.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.setLocalPosition(_self, _x, _y, _depth)
    return false, "not_spatial"
end

--- Refuses world-rotation changes on a non-spatial transform.
--- @param _degrees number Requested world degrees.
--- @return boolean accepted Always false.
--- @return string reason Always not_spatial.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.setRotation(_self, _degrees)
    return false, "not_spatial"
end

--- Refuses local-rotation changes on a non-spatial transform.
--- @param _degrees number Requested local degrees.
--- @return boolean accepted Always false.
--- @return string reason Always not_spatial.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.setLocalRotation(_self, _degrees)
    return false, "not_spatial"
end

--- Refuses parenting or detaching a non-spatial transform.
--- @param _parent SyncTransformBase? Requested parent; nil requests detachment.
--- @param _options table? Parent-change options; defaults to none.
--- @return boolean accepted Always false.
--- @return string reason Always not_spatial.
--- @param _self SyncNoopTransform Instance receiver, ignored.
function NoopTransform.setParent(_self, _parent, _options)
    return false, "not_spatial"
end

return NoopTransform
