--- Verifies the owner-free no-op transform's nominal role, identity and explicit refusals.

local Class = require("statesync.core.Class")
local TransformBase = require("statesync.core.TransformBase")
local NoopTransform = require("statesync.core.NoopTransform")

--- Registers focused capability, immutability and iterator cases.
--- @return nil
describe("NoopTransform", function()
    --- A no-op is a shared role implementation, not a spatial entity at the origin.
    --- @return nil
    it("provides an immutable, nominal no-op with a complete zero pose", function()
        local transform = NoopTransform:new()
        assert.equals(transform, NoopTransform:new())
        assert.equals(transform, TransformBase.validate(transform))
        assert.is_true(Class.isInstance(transform, TransformBase))
        assert.is_true(transform:isNoop())
        local x, y, depth = transform:getPosition()
        assert.equals(0, x)
        assert.equals(0, y)
        assert.equals(0, depth)
        x, y, depth = transform:getLocalPosition()
        assert.equals(0, x)
        assert.equals(0, y)
        assert.equals(0, depth)
        assert.equals(0, transform:getRotation())
        assert.equals(0, transform:getLocalRotation())
        assert.is_nil(transform:getParent())
        assert.has_error(function() transform.position = 5 end, "noop_transform_is_immutable")
        assert.has_error(function() TransformBase:new() end, "abstract_transform")
        assert.is_false(pcall(TransformBase.validate, {}))
    end)

    --- No-op conversion preserves coordinates and angles rather than fabricating motion.
    --- @return nil
    it("preserves points and angles across both identity conversions", function()
        local transform = NoopTransform:new()
        local x, y = transform:toWorld(-12.5, 37.25)
        assert.equals(-12.5, x)
        assert.equals(37.25, y)
        x, y = transform:toLocal(-12.5, 37.25)
        assert.equals(-12.5, x)
        assert.equals(37.25, y)
        assert.equals(-270, transform:toWorldAngle(-270))
        assert.equals(450, transform:toLocalAngle(450))
    end)

    --- Every mutator returns the same explicit refusal without changing the shared value.
    --- @return nil
    it("refuses all pose and parent mutations without creating spatial state", function()
        local transform = NoopTransform:new()
        for _, name in ipairs({ "setPosition", "setLocalPosition", "setRotation", "setLocalRotation", "setParent" }) do
            local accepted, reason = transform[name](transform, 1, 2, 3)
            assert.is_false(accepted)
            assert.equals("not_spatial", reason)
        end
        local accepted, reason = transform:setParent(nil)
        assert.is_false(accepted)
        assert.equals("not_spatial", reason)
        assert.is_nil(transform:getParent())
        assert.equals(0, transform:getPosition())
    end)

    --- Concurrent readers may share the stateless iterator without consuming or retaining owners.
    --- @return nil
    it("returns an immutable, reusable empty callable iterator", function()
        local transform = NoopTransform:new()
        local iterator = transform:children()
        assert.equals(iterator, transform:children())
        assert.is_nil(iterator())
        local count = 0
        for _ in iterator do count = count + 1 end
        assert.equals(0, count)
        assert.has_error(function() iterator.value = 1 end, "noop_transform_is_immutable")
        assert.is_nil(iterator())
    end)
end)
