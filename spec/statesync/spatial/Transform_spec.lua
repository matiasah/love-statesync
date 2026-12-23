--- Verifies finite parent-relative spatial transforms, bounded hierarchy and owned cleanup.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")
local TransformBase = require("statesync.core.TransformBase")
local Noop = require("statesync.core.NoopTransform")
local Transform = require("statesync.spatial.Transform")

--- @class SyncSpatialFaultLogger:SyncNoopLogger
--- @field private _fail boolean Whether transform diagnostics refuse retirement.
--- @field private _failChild boolean Whether transform diagnostics reject derivation.
--- @field private _owner SyncSpatialTransform? Explicit cleanup reentrancy target.
--- @field private _nested SyncResult? Nested disposal refusal.
--- @diagnostic disable-next-line: assign-type-mismatch
local Fault = Class.define("SyncSpatialFaultLogger", NoopLogger)
Fault._fail = false
Fault._failChild = false

--- Derives independently owned fixture diagnostics.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncSpatialFaultLogger logger Fault-capable child handle.
function Fault:child(component, context)
    if Fault._failChild and component == "Transform" then error("injected_transform_derivation") end
    return setmetatable(NoopLogger.child(self, component, context), Fault)
end

--- Injects cleanup reentrancy and a temporary retirement failure.
--- @return nil
function Fault:dispose()
    if Fault._owner and self._scope:find("Transform", 1, true) then
        Fault._nested = Fault._owner:dispose()
    end
    if Fault._fail and self._scope:find("Transform", 1, true) then error("injected_transform_cleanup") end
    NoopLogger.dispose(self)
end

--- Compares independently computed geometric values with a tight floating-point tolerance.
--- @param expected number Intended value.
--- @param actual number Computed value.
--- @return nil
local function close(expected, actual)
    assert.is_true(math.abs(expected - actual) < 0.000000001)
end

--- Registers focused standalone transform and failure-boundary cases.
--- @return nil
describe("Spatial Transform", function()
    local budget, otherBudget, values, parent

    --- Constructs and tracks a locally owned transform.
    --- @param options table? Constructor overrides; defaults to an empty root.
    --- @return SyncSpatialTransform transform Tracked owned transform.
    local function make(options)
        options = options or {}
        if options.budget == nil then options.budget = budget end
        local transform = Transform:new(options)
        values[#values + 1] = transform
        return transform
    end

    --- Provisions finite child/owner admissions for independently owned trees.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 20000 }) })
        otherBudget, values, parent = nil, {}, nil
        Fault._fail, Fault._failChild, Fault._owner, Fault._nested = false, false, nil, nil
    end)

    --- Detaches and retires only fixture-owned transforms before their borrowed budgets.
    --- @return nil
    after_each(function()
        Fault._fail, Fault._failChild, Fault._owner = false, false, nil
        for index = #values, 1, -1 do
            local transform = values[index]
            if not transform._disposed and transform:getParent() then
                assert.is_true(transform:setParent(nil, { keepWorld = false }))
            end
        end
        for index = #values, 1, -1 do assert.is_true(values[index]:dispose().ok) end
        if parent then parent:dispose() end
        if otherBudget then assert.is_true(otherBudget:dispose().ok) end
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- A real origin is spatial and satisfies the same nominal interface as the no-op.
    --- @return nil
    it("constructs an owned spatial role and preserves exact local/world zero poses", function()
        local transform = make()
        assert.equals(transform, TransformBase.validate(transform))
        assert.is_false(transform:isNoop())
        assert.is_true(Noop:new():isNoop())
        local x, y, depth = transform:getPosition()
        assert.equals(0, x)
        assert.equals(0, y)
        assert.equals(0, depth)
        assert.equals(0, transform:getVersion())
        assert.equals(10, budget:getUsage("items"))
    end)

    --- Child world coordinates are composed in the parent's rotated frame and invert correctly.
    --- @return nil
    it("composes nested position, depth and rotation and converts points both ways", function()
        local root = make({ x = 10, y = 20, depth = 3, rotation = 90 })
        local child = make({ x = 2, y = 0, depth = 4, rotation = 30 })
        local grandchild = make({ x = 1, y = 0, depth = 5, rotation = -10 })
        assert.is_true(child:setParent(root, { keepWorld = false }))
        assert.is_true(grandchild:setParent(child, { keepWorld = false }))
        local x, y, depth = child:getPosition()
        close(10, x)
        close(22, y)
        close(7, depth)
        close(120, child:getRotation())
        x, y, depth = grandchild:getPosition()
        close(9.5, x)
        close(22 + math.sqrt(3) / 2, y)
        close(12, depth)
        close(110, grandchild:getRotation())
        local wx, wy = child:toWorld(3, -4)
        local lx, ly = child:toLocal(wx, wy)
        close(3, lx)
        close(-4, ly)
        close(-150, child:toWorldAngle(90))
        close(90, child:toLocalAngle(-150))
    end)

    --- Reparenting and detaching preserve world pose unless explicitly requested otherwise.
    --- @return nil
    it("preserves world pose by default and supports explicit local-pose preservation", function()
        local parentA = make({ x = 10, y = 20, depth = 3, rotation = 90 })
        local parentB = make({ x = -4, y = 3, depth = -2, rotation = -45 })
        local child = make({ x = 13, y = 25, depth = 7, rotation = 30 })
        assert.is_true(child:setParent(parentA))
        local x, y, z = child:getPosition()
        close(13, x); close(25, y); close(7, z); close(30, child:getRotation())
        assert.is_true(child:setParent(parentB))
        x, y, z = child:getPosition()
        close(13, x); close(25, y); close(7, z); close(30, child:getRotation())
        assert.is_true(child:setParent(nil))
        x, y, z = child:getLocalPosition()
        close(13, x); close(25, y); close(7, z); close(30, child:getLocalRotation())
        assert.is_true(child:setParent(parentA, { keepWorld = false }))
        x, y, z = child:getLocalPosition()
        close(13, x); close(25, y); close(7, z); close(30, child:getLocalRotation())
    end)

    --- Changing an ancestor invalidates descendants once while no-op writes keep versions stable.
    --- @return nil
    it("propagates change versions and lazily updates cached descendant world poses", function()
        local root, child, leaf = make(), make({ x = 2 }), make({ x = 3 })
        assert.is_true(child:setParent(root, { keepWorld = false }))
        assert.is_true(leaf:setParent(child, { keepWorld = false }))
        close(5, leaf:getPosition())
        local rootVersion, childVersion, leafVersion = root:getVersion(), child:getVersion(), leaf:getVersion()
        assert.is_true(root:setLocalPosition(10, 0))
        assert.equals(rootVersion + 1, root:getVersion())
        assert.equals(childVersion + 1, child:getVersion())
        assert.equals(leafVersion + 1, leaf:getVersion())
        close(15, leaf:getPosition())
        assert.is_true(root:setLocalPosition(10, 0))
        assert.equals(rootVersion + 1, root:getVersion())
        assert.equals(leafVersion + 1, leaf:getVersion())
    end)

    --- World setters use inverse parent geometry and preserve unspecified world depth.
    --- @return nil
    it("sets world and local poses with finite validation and rotation normalization", function()
        local root = make({ x = 10, y = 20, depth = 4, rotation = 90 })
        local child = make({ depth = 3 })
        assert.is_true(child:setParent(root, { keepWorld = false }))
        assert.is_true(child:setPosition(10, 22))
        local x, y, z = child:getLocalPosition()
        close(2, x); close(0, y); close(3, z)
        assert.is_true(child:setRotation(450))
        close(90, child:getRotation())
        close(0, child:getLocalRotation())
        assert.is_true(child:setLocalRotation(-450))
        close(-90, child:getLocalRotation())
        local accepted, reason = child:setLocalPosition(0 / 0, 0)
        assert.is_false(accepted)
        assert.equals("invalid_transform_pose", reason)
        x, y, z = child:getLocalPosition()
        close(2, x); close(0, y); close(3, z)
    end)

    --- Overflow and exhausted descendants reject the entire proposed mutation.
    --- @return nil
    it("preflights descendant overflow and version exhaustion without partial mutation", function()
        local root, child = make({ x = 1e308 }), make({ x = 1e308 })
        local accepted, reason = child:setParent(root, { keepWorld = false })
        assert.is_false(accepted)
        assert.equals("transform_coordinate_overflow", reason)
        assert.is_nil(child:getParent())
        assert.is_true(child:setLocalPosition(1, 0))
        assert.is_true(child:setParent(root, { keepWorld = false }))
        child._version = Limits.bootstrap():get("sequenceValue")
        local prior = root:getVersion()
        accepted, reason = root:setLocalPosition(3, 0)
        assert.is_false(accepted)
        assert.equals("transform_version_exhausted", reason)
        assert.equals(prior, root:getVersion())
        assert.equals(1e308, root:getLocalPosition())
        child._version = 1
    end)

    --- A finite root change cannot leave a descendant with an infinite composed pose.
    --- @return nil
    it("rejects an ancestor change that would overflow an existing descendant", function()
        local root, child = make(), make({ x = 1e308 })
        assert.is_true(child:setParent(root, { keepWorld = false }))
        local version = child:getVersion()
        local accepted, reason = root:setLocalPosition(1e308, 0)
        assert.is_false(accepted)
        assert.equals("transform_coordinate_overflow", reason)
        assert.equals(0, root:getLocalPosition())
        assert.equals(1e308, child:getPosition())
        assert.equals(version, child:getVersion())
    end)

    --- Linked transforms cannot be reclaimed while parent/child obligations remain.
    --- @return nil
    it("rejects cycles, cross-budget parents and linked disposal without changing the graph", function()
        local root, child = make({ maximumChildren = 1 }), make()
        local sibling = make()
        otherBudget = Budget:new({ limits = Limits:new({ items = 100 }) })
        local foreign = make({ budget = otherBudget })
        assert.is_true(child:setParent(root))
        local accepted, reason = root:setParent(child)
        assert.is_false(accepted); assert.equals("transform_cycle", reason)
        accepted, reason = sibling:setParent(root)
        assert.is_false(accepted); assert.equals("transform_child_capacity", reason)
        accepted, reason = child:setParent(foreign)
        assert.is_false(accepted); assert.equals("transform_scope_mismatch", reason)
        accepted, reason = child:setParent(Noop:new())
        assert.is_false(accepted); assert.equals("invalid_transform_parent", reason)
        assert.equals(root, child:getParent())
        assert.equals("transform_linked", root:dispose().error)
        assert.equals("transform_linked", child:dispose().error)
    end)

    --- Tree depth is checked including the complete moved subtree, not just its root.
    --- @return nil
    it("enforces the complete 64-level bound before attaching a deeper subtree", function()
        local root = make({ maximumChildren = 1 })
        local tail = root
        for _ = 1, 62 do
            local child = make({ maximumChildren = 1 })
            assert.is_true(child:setParent(tail, { keepWorld = false }))
            tail = child
        end
        local branch, leaf = make({ maximumChildren = 1 }), make({ maximumChildren = 0 })
        assert.is_true(leaf:setParent(branch, { keepWorld = false }))
        local accepted, reason = branch:setParent(tail, { keepWorld = false })
        assert.is_false(accepted)
        assert.equals("transform_depth_capacity", reason)
        assert.is_nil(branch:getParent())
        assert.equals(branch, leaf:getParent())
    end)

    --- Same-tree moves preserve exact counts, update ancestor heights, and compact sibling order.
    --- @return nil
    it("updates both branches and sibling order when moving a subtree inside one tree", function()
        local root, left, right, first, moved, last, leaf =
            make(), make(), make(), make(), make(), make(), make()
        assert.is_true(left:setParent(root))
        assert.is_true(right:setParent(root))
        assert.is_true(first:setParent(left))
        assert.is_true(moved:setParent(left))
        assert.is_true(last:setParent(left))
        assert.is_true(leaf:setParent(moved))
        assert.equals(7, root._size)
        assert.equals(5, left._size)
        assert.equals(4, root._height)
        assert.is_true(moved:setParent(right))
        assert.equals(7, root._size)
        assert.equals(3, left._size)
        assert.equals(3, right._size)
        assert.equals(2, left._height)
        assert.equals(3, right._height)
        local seen = {}
        for child in left:children() do seen[#seen + 1] = child end
        assert.same({ first, last }, seen)
        assert.equals(moved, leaf:getParent())
    end)

    --- Independent bounded trees cannot be merged beyond the admitted per-tree work ceiling.
    --- @return nil
    it("rejects a 257th tree member before linking it", function()
        local root = make({ maximumChildren = 32 })
        local last
        for branch = 1, 8 do
            last = make({ maximumChildren = 32 })
            assert.is_true(last:setParent(root, { keepWorld = false }))
            local count = branch == 8 and 30 or 31
            for _ = 1, count do
                local leaf = make({ maximumChildren = 0 })
                assert.is_true(leaf:setParent(last, { keepWorld = false }))
            end
        end
        local extra = make({ maximumChildren = 0 })
        local accepted, reason = extra:setParent(last, { keepWorld = false })
        assert.is_false(accepted)
        assert.equals("transform_tree_capacity", reason)
        assert.is_nil(extra:getParent())
        assert.equals(256, root._size)
    end)

    --- Iterator instances are bounded and reused; retired owners do not leak through retained iterators.
    --- @return nil
    it("iterates children independently and invalidates its iterator on retirement", function()
        local root, first, second = make(), make(), make()
        assert.is_true(first:setParent(root))
        assert.is_true(second:setParent(root))
        local iterator = root:children()
        assert.equals(iterator, root:children())
        local seen = {}
        for child in iterator do seen[#seen + 1] = child end
        assert.same({ first, second }, seen)
        assert.equals(first, iterator())
        assert.has_error(function() iterator.value = 1 end, "transform_iterator_is_immutable")
        assert.is_true(first:setParent(nil))
        assert.is_true(second:setParent(nil))
        assert.is_true(root:dispose().ok)
        assert.is_nil(iterator())
    end)

    --- Failed cleanup keeps admission fenced and charged, while nested disposal cannot recurse.
    --- @return nil
    it("fences failed cleanup and retries after a reentrant diagnostic owner recovers", function()
        parent = setmetatable(NoopLogger:new({ component = "SpatialFault" }), Fault)
        local transform = make({ logger = parent })
        Fault._owner, Fault._fail = transform, true
        local before = budget:getUsage("items")
        assert.equals("transform_disposal_failed", transform:dispose().error)
        assert.equals("transform_in_use", Fault._nested.error)
        assert.equals(before, budget:getUsage("items"))
        local accepted, reason = transform:setLocalRotation(5)
        assert.is_false(accepted); assert.equals("transform_closed", reason)
        Fault._owner, Fault._fail = nil, false
        assert.is_true(transform:dispose().ok)
        assert.equals(0, budget:getUsage("items"))
    end)

    --- Constructor refusals and a failed logger derivation never strand admitted budget.
    --- @return nil
    it("rolls back admission when construction fails", function()
        parent = setmetatable(NoopLogger:new({ component = "SpatialFault" }), Fault)
        assert.has_error(function() Transform:new({ budget = budget, maximumChildren = 33 }) end)
        assert.has_error(function() Transform:new({ budget = budget, x = math.huge }) end)
        assert.has_error(function() Transform:new({ budget = budget, unexpected = true }) end)
        Fault._failChild = true
        assert.has_error(function() Transform:new({ budget = budget, logger = parent }) end)
        Fault._failChild = false
        assert.equals(0, budget:getUsage("items"))
        assert.equals(0, budget:getActiveReservations())
    end)
end)
