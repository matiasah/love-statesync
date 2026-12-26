--- Exercises control-grant slot reuse and atomic replacement.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local World = require("statesync.world.World")
local Peer = require("statesync.session.Peer")
local ControlRegistry = require("statesync.world.ControlRegistry")

--- Registers focused grant-lifecycle cases.
--- @return nil
describe("ControlRegistry", function()
    local budget, schema, world, entity, peer, controls

    --- Creates a one-slot grant registry and authorized entity.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 1,
            maximumFields = 2, maximumOperations = 2, maximumBytes = 4096, poolSize = 1 })
        local class = schema:entityClass("Player")
        class:operation("move"):runsOn("server"):from("controller")
        assert.is_true(schema:freeze())
        world = World:new({ budget = budget, schema = schema, name = "test", maximumEntities = 1 })
        entity = assert(world:spawn(class))
        peer = Peer:new({ id = 1, world = world })
        controls = ControlRegistry:new({ budget = budget, maximumGrants = 1 })
    end)

    --- Retires the registry and its borrowed dependencies.
    --- @return nil
    after_each(function()
        assert.is_true(controls:dispose())
        assert.is_true(world:dispose())
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Revocation frees a slot without reviving previously returned grants.
    --- @return nil
    it("reuses revoked and inactive grant slots with fresh revisions", function()
        local first = controls:grant(peer, entity, { operations = { "move" } }).value
        assert.is_true(first:allowsOperation("move"))
        assert.is_true(controls:revoke(peer, entity).ok)
        local secondResult = controls:grant(peer, entity, { operations = { "move" } })
        assert.is_true(secondResult.ok)
        assert.is_true(secondResult.value.revision > first.revision)
        assert.is_false(first:isActive())
        peer:_detach()
        local nextPeer = Peer:new({ id = 2, world = world })
        local third = controls:grant(nextPeer, entity, { operations = { "move" } })
        assert.is_true(third.ok)
        assert.is_true(third.value.revision > secondResult.value.revision)
        assert.is_false(secondResult.value:isActive())
    end)

    --- Invalid replacements cannot revoke a previously authorized grant.
    --- @return nil
    it("preserves the current grant until a replacement is admitted", function()
        local first = controls:grant(peer, entity, { operations = { "move" } }).value
        local refused = controls:replace(peer, entity, { operations = { "unknown" } })
        assert.equals("invalid_control_operation", refused.error)
        assert.equals(first, controls:get(peer, entity))
        assert.is_true(first:allowsOperation("move"))
        local replacement = controls:replace(peer, entity, { operations = {} })
        assert.is_true(replacement.ok)
        assert.is_true(replacement.value.revision > first.revision)
        assert.is_false(first:isActive())
        assert.equals(replacement.value, controls:get(peer, entity))
    end)

    --- Public grant snapshots cannot change the permissions or identity used by authorization.
    --- @return nil
    it("keeps issued grant identity and permissions independent of callers", function()
        local grant = controls:grant(peer, entity, { operations = { "move" } }).value
        local operations = grant.operations
        operations.move, operations.other = false, true
        assert.is_true(grant:allowsOperation("move"))
        assert.is_false(grant:allowsOperation("other"))
        assert.has_error(function() grant.revision = 42 end, "control_grant_read_only")
        assert.has_error(function() grant.peer = {} end, "control_grant_read_only")
        assert.equals(peer, grant.peer)
        assert.is_true(controls:revoke(peer, entity).ok)
    end)

    --- Exhausting revision identities does not revoke or replace a live grant.
    --- @return nil
    it("refuses revision exhaustion without changing the existing grant", function()
        local first = controls:grant(peer, entity, { operations = { "move" } }).value
        controls._nextRevision = Limits.bootstrap():get("sequenceValue") + 1
        local refused = controls:replace(peer, entity, { operations = {} })
        assert.equals("control_revision_exhausted", refused.error)
        assert.equals(first, controls:get(peer, entity))
        assert.is_true(first:allowsOperation("move"))
    end)

    --- Sparse, unknown and non-list options are rejected before publishing grants.
    --- @return nil
    it("rejects malformed control subsets", function()
        assert.equals("invalid_control_options",
            controls:grant(peer, entity, { operations = { [2] = "move" } }).error)
        assert.equals("invalid_control_options",
            controls:grant(peer, entity, { operations = false }).error)
        assert.equals("invalid_control_options",
            controls:grant(peer, entity, { extra = true }).error)
        assert.is_nil(controls:get(peer, entity))
    end)

    --- Shared grants have independently revocable permissions and revisions.
    --- @return nil
    it("keeps shared grants independent across revocation and replacement", function()
        assert.is_true(controls:dispose())
        controls = ControlRegistry:new({ budget = budget, maximumGrants = 2, shared = true })
        local other = Peer:new({ id = 2, world = world })
        local first = controls:grant(peer, entity, { operations = { "move" } }).value
        local second = controls:grant(other, entity, { operations = { "move" } }).value
        assert.is_true(first:isActive())
        assert.is_true(second:isActive())
        assert.is_true(controls:revoke(peer, entity).ok)
        assert.is_false(first:isActive())
        assert.is_true(second:allowsOperation("move"))
        local replacement = controls:replace(other, entity, { operations = {} })
        assert.is_true(replacement.ok)
        assert.is_false(second:isActive())
        assert.is_false(replacement.value:allowsOperation("move"))
        local regranted = controls:grant(peer, entity, { operations = { "move" } })
        assert.is_true(regranted.ok)
        assert.is_true(regranted.value:allowsOperation("move"))
        assert.is_true(replacement.value:isActive())
    end)
end)
