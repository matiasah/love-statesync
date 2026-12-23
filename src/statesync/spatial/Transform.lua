--- Provides bounded owner-managed local transform hierarchies with parent-relative geometry.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Result = require("statesync.core.Result")
local TransformBase = require("statesync.core.TransformBase")
local limits = Limits.bootstrap()
local maxVersion = limits:get("sequenceValue")

--- @class SyncSpatialIterator
--- @field private _owner SyncSpatialTransform? Borrowed transform, cleared on retirement.
--- @field private _fieldMeta table Shared class-method lookup.
--- @diagnostic disable-next-line: assign-type-mismatch
local Iterator = Class.define("SyncSpatialIterator")
Iterator._fieldMeta = { __index = Iterator }

--- Reads the next child from the generic-for control value without retaining iteration state.
--- @param _state any Generic-for state, ignored.
--- @param previous SyncSpatialTransform? Previous child; nil starts iteration.
--- @return SyncSpatialTransform? child Next current child, absent at the end or after invalidation.
function Iterator:__call(_state, previous)
    local owner = self._owner
    if not owner or owner._closing then return nil end
    local index = 1
    if previous ~= nil then
        if not Class.isInstance(previous, owner._class) or previous._parent ~= owner then return nil end
        index = previous._index + 1
    end
    if index <= owner._childCount then return owner._children[index] end
end

--- @class SyncSpatialTransformOptions
--- @field budget SyncBudget Borrowed items capacity and hierarchy ownership boundary.
--- @field logger SyncLogger? Diagnostic parent; defaults to the budget logger.
--- @field maximumChildren integer? Reserved direct child slots; defaults to eight, at most 32.
--- @field x number? Initial local horizontal position; defaults to zero.
--- @field y number? Initial local vertical position; defaults to zero.
--- @field depth number? Initial local depth; defaults to zero.
--- @field rotation number? Initial local angle in degrees; defaults to zero.

--- @class SyncSpatialTransform:SyncTransformBase
--- @field protected logger SyncLogger? Owned diagnostics, absent before initialization or after retirement.
--- @field private _class SyncClass Class identity used by the child iterator.
--- @field private _budget SyncBudget? Borrowed accounting scope; absent after retirement.
--- @field private _reservation SyncReservation? Fixed component/iterator/child-slot reservation.
--- @field private _parent SyncSpatialTransform? Parent in the same budget scope.
--- @field private _children table<integer, SyncSpatialTransform|false> Cold-reserved direct child slots.
--- @field private _childCount integer Current direct children.
--- @field private _maximumChildren integer Reserved direct child ceiling.
--- @field private _index integer? One-based position in the parent's child slots.
--- @field private _size integer Number of transforms in this subtree.
--- @field private _height integer Longest downward path including this transform.
--- @field private _x number Local x coordinate.
--- @field private _y number Local y coordinate.
--- @field private _depth number Local depth.
--- @field private _rotation number Normalized local degrees.
--- @field private _worldX number Cached world x.
--- @field private _worldY number Cached world y.
--- @field private _worldDepth number Cached world depth.
--- @field private _worldRotation number Cached normalized world degrees.
--- @field private _dirty boolean Whether the world pose needs recalculation.
--- @field private _version integer Nonwrapping own-or-ancestor change version.
--- @field private _iterator SyncSpatialIterator? Shared iterator, absent before initialization.
--- @field private _iteratorState table? Private iterator state, cleared on retirement.
--- @field private _closing boolean Whether admission has permanently closed.
--- @field private _retiring boolean Whether an owned cleanup callback is active.
--- @field private _disposed boolean Whether owned cleanup completed.
--- @field private _results table<string, SyncResult> Shared finite disposal outcomes.
--- @diagnostic disable-next-line: assign-type-mismatch
local Transform = Class.define("SyncSpatialTransform", TransformBase)
Transform._results = {
    done = Result.success(), linked = Result.failure("transform_linked"), busy = Result.failure("transform_in_use"),
    cleanup = Result.failure("transform_disposal_failed"),
}

--- Tests a finite Lua number without coercion.
--- @param value any Candidate scalar.
--- @return boolean finite Whether the number is finite.
function Transform._finite(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

--- Normalizes a previously validated finite angle to the inclusive -180..180 interval.
--- @param degrees number Finite degrees.
--- @return number degrees Normalized angle.
function Transform._normalize(degrees)
    degrees = math.fmod(degrees, 360)
    if degrees < -180 then return degrees + 360 end
    if degrees > 180 then return degrees - 360 end
    return degrees
end

--- Rejects ordinary mutation of the shared owner-bound iterator.
--- @param _self any Target iterator, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function Transform._immutable(_self, _key, _value)
    error("transform_iterator_is_immutable", 2)
end

--- Allocates cold child slots and a shared iterator before acquiring diagnostics.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function Transform:_initialize(parent)
    for index = 1, self._maximumChildren do self._children[index] = false end
    local state = setmetatable({ _owner = self }, Iterator._fieldMeta)
    self._iteratorState = state
    self._iterator = setmetatable({}, {
        __index = state, __call = Iterator.__call,
        __newindex = Transform._immutable, __metatable = Iterator,
    })
    self.logger = LoggerFactory.derive(parent, "Transform")
end

--- Constructs a finite local transform with reserved children and dedicated diagnostics.
--- @param options SyncSpatialTransformOptions Borrowed budget and optional finite initial values.
--- @return SyncSpatialTransform transform Independently owned root transform.
function Transform:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_transform_options")
    for key in next, options do
        assert(key == "budget" or key == "logger" or key == "maximumChildren" or key == "x"
            or key == "y" or key == "depth" or key == "rotation", "invalid_transform_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_transform_budget")
    local maximum = options.maximumChildren
    if maximum == nil then maximum = 8 end
    assert(type(maximum) == "number" and maximum >= 0 and maximum <= limits:get("transformChildren")
        and maximum % 1 == 0, "invalid_transform_child_limit")
    local x, y, depth, rotation = options.x, options.y, options.depth, options.rotation
    if x == nil then x = 0 end
    if y == nil then y = 0 end
    if depth == nil then depth = 0 end
    if rotation == nil then rotation = 0 end
    assert(Transform._finite(x) and Transform._finite(y) and Transform._finite(depth)
        and Transform._finite(rotation), "invalid_transform_pose")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _class = Transform, _budget = options.budget, _children = {}, _childCount = 0,
        _maximumChildren = maximum, _size = 1, _height = 1, _x = x, _y = y, _depth = depth,
        _rotation = Transform._normalize(rotation), _worldX = 0, _worldY = 0, _worldDepth = 0,
        _worldRotation = 0, _dirty = true, _version = 0, _closing = false, _retiring = false, _disposed = false,
    }, self)
    assert(Class.isInstance(owner, Transform), "invalid_transform_class")
    local admission = options.budget:reserve({ items = maximum + 2 })
    assert(admission.ok, "transform_capacity_unavailable")
    owner._reservation = admission.value
    if not pcall(Transform._initialize, owner, parent) then
        owner._closing = true
        if not pcall(Transform._retire, owner) then error(owner, 0) end
        error("transform_initialization_failed", 2)
    end
    return owner
end

--- Lazily recomputes an invalidated world pose through the bounded parent chain.
--- @return nil
function Transform:_world()
    if not self._dirty then return end
    local parent = self._parent
    if parent then
        Transform._world(parent)
        local radians = math.rad(parent._worldRotation)
        local cosine, sine = math.cos(radians), math.sin(radians)
        self._worldX = parent._worldX + cosine * self._x - sine * self._y
        self._worldY = parent._worldY + sine * self._x + cosine * self._y
        self._worldDepth = parent._worldDepth + self._depth
        self._worldRotation = Transform._normalize(parent._worldRotation + self._rotation)
    else
        self._worldX, self._worldY, self._worldDepth, self._worldRotation =
            self._x, self._y, self._depth, self._rotation
    end
    self._dirty = false
end

--- Validates an entire prospective subtree without modifying pose, versions or links.
--- @param px number Prospective parent world x.
--- @param py number Prospective parent world y.
--- @param pz number Prospective parent world depth.
--- @param pr number Prospective parent world rotation.
--- @param x number Prospective local x.
--- @param y number Prospective local y.
--- @param depth number Prospective local depth.
--- @param rotation number Prospective normalized local rotation.
--- @return boolean valid Whether every resulting world pose and version is representable.
--- @return string? reason Stable refusal; absent on success.
function Transform:_preview(px, py, pz, pr, x, y, depth, rotation)
    if self._version >= maxVersion then return false, "transform_version_exhausted" end
    local radians = math.rad(pr)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local wx, wy, wz = px + cosine * x - sine * y, py + sine * x + cosine * y, pz + depth
    if not Transform._finite(wx) or not Transform._finite(wy) or not Transform._finite(wz) then
        return false, "transform_coordinate_overflow"
    end
    local worldRotation = Transform._normalize(pr + rotation)
    for index = 1, self._childCount do
        local child = self._children[index]
        local ok, reason = Transform._preview(child, wx, wy, wz, worldRotation,
            child._x, child._y, child._depth, child._rotation)
        if not ok then return false, reason end
    end
    return true
end

--- Invalidates every descendant and increments each independently observed change version.
--- @return nil
function Transform:_touch()
    self._version, self._dirty = self._version + 1, true
    for index = 1, self._childCount do Transform._touch(self._children[index]) end
end

--- Applies a fully validated local pose under the current parent after subtree preflight.
--- @param x number Finite local x.
--- @param y number Finite local y.
--- @param depth number Finite local depth.
--- @param rotation number Normalized finite local degrees.
--- @return boolean accepted Whether the complete change was applied.
--- @return string? reason Stable refusal; absent on success.
function Transform:_apply(x, y, depth, rotation)
    if self._closing then return false, "transform_closed" end
    if not Transform._finite(x) or not Transform._finite(y) or not Transform._finite(depth)
        or not Transform._finite(rotation) then return false, "invalid_transform_pose" end
    if x == self._x and y == self._y and depth == self._depth and rotation == self._rotation then
        return true
    end
    local px, py, pz, pr = 0, 0, 0, 0
    if self._parent then
        Transform._world(self._parent)
        px, py, pz, pr = self._parent._worldX, self._parent._worldY,
            self._parent._worldDepth, self._parent._worldRotation
    end
    local ok, reason = Transform._preview(self, px, py, pz, pr, x, y, depth, rotation)
    if not ok then return false, reason end
    self._x, self._y, self._depth, self._rotation = x, y, depth, rotation
    Transform._touch(self)
    return true
end

--- Recalculates bounded subtree heights along an ancestor chain.
--- @return nil
function Transform:_refreshHeights()
    local current = self
    while current do
        local height = 1
        for index = 1, current._childCount do
            height = math.max(height, current._children[index]._height + 1)
        end
        current._height = height
        current = current._parent
    end
end

--- Adjusts exact subtree counts along an ancestor chain.
--- @param delta integer Signed subtree-size change.
--- @return nil
function Transform:_adjustSize(delta)
    local current = self
    while current do
        current._size = current._size + delta
        current = current._parent
    end
end

--- Distinguishes this real transform from a non-spatial no-op.
--- @param _self SyncSpatialTransform Instance receiver, ignored.
--- @return boolean noop Always false.
function Transform.isNoop(_self)
    return false
end

--- Reads the cached or recomputed world position.
--- @return number x World x.
--- @return number y World y.
--- @return number depth World depth.
function Transform:getPosition()
    assert(not self._closing, "transform_closed")
    Transform._world(self)
    return self._worldX, self._worldY, self._worldDepth
end

--- Reads the parent-relative position.
--- @return number x Local x.
--- @return number y Local y.
--- @return number depth Local depth.
function Transform:getLocalPosition()
    assert(not self._closing, "transform_closed")
    return self._x, self._y, self._depth
end

--- Reads the normalized world rotation.
--- @return number degrees World degrees.
function Transform:getRotation()
    assert(not self._closing, "transform_closed")
    Transform._world(self)
    return self._worldRotation
end

--- Reads the normalized parent-relative rotation.
--- @return number degrees Local degrees.
function Transform:getLocalRotation()
    assert(not self._closing, "transform_closed")
    return self._rotation
end

--- Reads the current parent without transferring ownership.
--- @return SyncSpatialTransform? parent Parent transform, or nil for a root.
function Transform:getParent()
    assert(not self._closing, "transform_closed")
    return self._parent
end

--- Returns a reusable non-owning child iterator; structural mutation can invalidate a traversal.
--- @return SyncSpatialIterator iterator Callable child iterator.
function Transform:children()
    assert(not self._closing, "transform_closed")
    return self._iterator
end

--- Reads this transform's nonwrapping own-or-ancestor change version.
--- @return integer version Monotonic version, initially zero.
function Transform:getVersion()
    assert(not self._closing, "transform_closed")
    return self._version
end

--- Converts a finite local point through this transform's current world pose.
--- @param x number Local x.
--- @param y number Local y.
--- @return number x World x.
--- @return number y World y.
function Transform:toWorld(x, y)
    assert(not self._closing, "transform_closed")
    assert(Transform._finite(x) and Transform._finite(y), "invalid_transform_point")
    Transform._world(self)
    local radians = math.rad(self._worldRotation)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local wx, wy = self._worldX + cosine * x - sine * y, self._worldY + sine * x + cosine * y
    assert(Transform._finite(wx) and Transform._finite(wy), "transform_coordinate_overflow")
    return wx, wy
end

--- Converts a finite world point into this transform's local frame.
--- @param x number World x.
--- @param y number World y.
--- @return number x Local x.
--- @return number y Local y.
function Transform:toLocal(x, y)
    assert(not self._closing, "transform_closed")
    assert(Transform._finite(x) and Transform._finite(y), "invalid_transform_point")
    Transform._world(self)
    local dx, dy = x - self._worldX, y - self._worldY
    local radians = math.rad(self._worldRotation)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local lx, ly = cosine * dx + sine * dy, -sine * dx + cosine * dy
    assert(Transform._finite(lx) and Transform._finite(ly), "transform_coordinate_overflow")
    return lx, ly
end

--- Converts a finite local angle to normalized world degrees.
--- @param degrees number Local degrees.
--- @return number degrees Normalized world angle.
function Transform:toWorldAngle(degrees)
    assert(not self._closing, "transform_closed")
    assert(Transform._finite(degrees), "invalid_transform_angle")
    Transform._world(self)
    return Transform._normalize(Transform._normalize(degrees) + self._worldRotation)
end

--- Converts a finite world angle to normalized local degrees.
--- @param degrees number World degrees.
--- @return number degrees Normalized local angle.
function Transform:toLocalAngle(degrees)
    assert(not self._closing, "transform_closed")
    assert(Transform._finite(degrees), "invalid_transform_angle")
    Transform._world(self)
    return Transform._normalize(Transform._normalize(degrees) - self._worldRotation)
end

--- Sets a complete local position after finite descendant preflight.
--- @param x number Local x.
--- @param y number Local y.
--- @param depth number? Local depth; defaults to the current local depth.
--- @return boolean accepted Whether the complete change succeeded.
--- @return string? reason Stable refusal; absent on success.
function Transform:setLocalPosition(x, y, depth)
    if depth == nil then depth = self._depth end
    return Transform._apply(self, x, y, depth, self._rotation)
end

--- Converts and sets a world position without publishing partial coordinates.
--- @param x number World x.
--- @param y number World y.
--- @param depth number? World depth; defaults to the current world depth.
--- @return boolean accepted Whether the complete change succeeded.
--- @return string? reason Stable refusal; absent on success.
function Transform:setPosition(x, y, depth)
    if self._closing then return false, "transform_closed" end
    if not Transform._finite(x) or not Transform._finite(y)
        or (depth ~= nil and not Transform._finite(depth)) then return false, "invalid_transform_pose" end
    Transform._world(self)
    if depth == nil then depth = self._worldDepth end
    local parent = self._parent
    if parent then
        Transform._world(parent)
        local dx, dy = x - parent._worldX, y - parent._worldY
        local radians = math.rad(parent._worldRotation)
        local cosine, sine = math.cos(radians), math.sin(radians)
        return Transform._apply(self, cosine * dx + sine * dy, -sine * dx + cosine * dy,
            depth - parent._worldDepth, self._rotation)
    end
    return Transform._apply(self, x, y, depth, self._rotation)
end

--- Sets normalized local rotation after finite descendant preflight.
--- @param degrees number Local degrees.
--- @return boolean accepted Whether the complete change succeeded.
--- @return string? reason Stable refusal; absent on success.
function Transform:setLocalRotation(degrees)
    if self._closing then return false, "transform_closed" end
    if not Transform._finite(degrees) then return false, "invalid_transform_pose" end
    return Transform._apply(self, self._x, self._y, self._depth, Transform._normalize(degrees))
end

--- Converts and sets a normalized world rotation.
--- @param degrees number World degrees.
--- @return boolean accepted Whether the complete change succeeded.
--- @return string? reason Stable refusal; absent on success.
function Transform:setRotation(degrees)
    if self._closing then return false, "transform_closed" end
    if not Transform._finite(degrees) then return false, "invalid_transform_pose" end
    degrees = Transform._normalize(degrees)
    if self._parent then
        Transform._world(self._parent)
        degrees = Transform._normalize(degrees - self._parent._worldRotation)
    end
    return Transform._apply(self, self._x, self._y, self._depth, degrees)
end

--- Validates and atomically changes parent, preserving world pose by default.
--- @param parent SyncSpatialTransform? New transform in the same budget scope; nil detaches.
--- @param options table? Plain keepWorld boolean; defaults to true.
--- @return boolean accepted Whether the complete change succeeded.
--- @return string? reason Stable refusal; absent on success.
function Transform:setParent(parent, options)
    if self._closing then return false, "transform_closed" end
    if options ~= nil then
        if type(options) ~= "table" or getmetatable(options) ~= nil then return false, "invalid_transform_options" end
        for key in next, options do if key ~= "keepWorld" then return false, "invalid_transform_options" end end
        if options.keepWorld ~= nil and type(options.keepWorld) ~= "boolean" then
            return false, "invalid_transform_options"
        end
    end
    if parent ~= nil then
        if not Class.isInstance(parent, Transform) or parent._closing then return false, "invalid_transform_parent" end
        if parent._budget ~= self._budget then return false, "transform_scope_mismatch" end
    end
    if parent == self._parent then return true end
    local root, depth = parent, 0
    while root do
        if root == self then return false, "transform_cycle" end
        depth = depth + 1
        if not root._parent then break end
        root = root._parent
    end
    if depth + self._height > limits:get("transformDepth") then return false, "transform_depth_capacity" end
    if parent and parent._childCount >= parent._maximumChildren then return false, "transform_child_capacity" end
    local oldRoot = self
    while oldRoot._parent do oldRoot = oldRoot._parent end
    if root and root ~= oldRoot and root._size + self._size > limits:get("transformNodes") then
        return false, "transform_tree_capacity"
    end
    local px, py, pz, pr = 0, 0, 0, 0
    if parent then
        Transform._world(parent)
        px, py, pz, pr = parent._worldX, parent._worldY, parent._worldDepth, parent._worldRotation
    end
    local x, y, z, rotation = self._x, self._y, self._depth, self._rotation
    if not options or options.keepWorld ~= false then
        Transform._world(self)
        local dx, dy = self._worldX - px, self._worldY - py
        local radians = math.rad(pr)
        local cosine, sine = math.cos(radians), math.sin(radians)
        x, y, z = cosine * dx + sine * dy, -sine * dx + cosine * dy, self._worldDepth - pz
        rotation = Transform._normalize(self._worldRotation - pr)
        if not Transform._finite(x) or not Transform._finite(y) or not Transform._finite(z) then
            return false, "transform_coordinate_overflow"
        end
    end
    local ok, reason = Transform._preview(self, px, py, pz, pr, x, y, z, rotation)
    if not ok then return false, reason end
    local old = self._parent
    if old then
        for index = self._index, old._childCount - 1 do
            local child = old._children[index + 1]
            old._children[index], child._index = child, index
        end
        old._children[old._childCount] = false
        old._childCount = old._childCount - 1
        Transform._adjustSize(old, -self._size)
    end
    self._parent, self._index = parent, nil
    if parent then
        parent._childCount = parent._childCount + 1
        self._index, parent._children[parent._childCount] = parent._childCount, self
        Transform._adjustSize(parent, self._size)
    end
    self._x, self._y, self._depth, self._rotation = x, y, z, rotation
    if old then Transform._refreshHeights(old) end
    if parent then Transform._refreshHeights(parent) end
    Transform._touch(self)
    return true
end

--- Releases already detached owned resources in retryable order.
--- @return nil
function Transform:_retire()
    if self._iteratorState then self._iteratorState._owner = nil end
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "transform_reservation_release_failed")
        self._reservation = nil
    end
    self._budget, self._disposed = nil, true
end

--- Retires only a detached childless transform, retaining accounting on cleanup failure.
--- @return SyncResult result Success, linked refusal, or retryable disposal failure.
function Transform:dispose()
    if self._disposed then return Transform._results.done end
    if self._retiring then return Transform._results.busy end
    if self._parent or self._childCount > 0 then return Transform._results.linked end
    self._closing, self._retiring = true, true
    local ok = pcall(Transform._retire, self)
    self._retiring = false
    if not ok then return Transform._results.cleanup end
    return Transform._results.done
end

return Transform
