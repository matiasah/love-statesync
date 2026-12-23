# Transforms and parenting

> **Status: standalone no-op and spatial transform primitives implemented; entity integration planned.**
> The common role, standalone no-op value, and bounded spatial hierarchy exist. Worlds,
> entities, transform components, authority, physics integration, and replication described
> below are not implemented.
> `Platform` and `Player` in the examples are demo code.

Every entity exposes `entity.transform`, a common transform interface. Non-spatial classes
use a no-op transform; spatial classes opt into a hierarchical transform with local position,
rotation, optional parent and local/world conversion. This standardizes position without
claiming that every entity is physically located or moving.

The transform class is based on `Transform` from love-theme-gui
(`src/interface/Transform.lua`): local `x`, `y`, and depth, rotation in degrees, parent and
children, `ToWorld`/`ToLocal`, cycle rejection, and change propagation to descendants.

The minimal interface and no-op implementation belong to the baseline, without LÖVE or
`spatial/` dependencies. The hierarchy, attributes and math remain in the **optional**
spatial module. A class opts in by including the transform component.

## Implemented no-op transform

`statesync.core.TransformBase` defines and validates the common class-owned role.
`statesync.core.NoopTransform:new()` returns one shared immutable, stateless value with
no world, entity, logger, or platform dependency. Its zero pose is **not a location**:
`isNoop()` distinguishes it from a spatial object at the origin. Point and angle
conversions preserve their inputs; `children()` returns a reusable empty callable
iterator. All position, rotation, and parenting mutators return `false, "not_spatial"`.
Ordinary writes to the shared value and iterator are rejected.

```lua
local NoopTransform = require("statesync.core.NoopTransform")
local transform = NoopTransform:new()
assert(transform:isNoop())
local x, y = transform:toWorld(10, 20) -- unchanged; no location is implied
local accepted, reason = transform:setPosition(x, y)
assert(not accepted and reason == "not_spatial")
```

The primitive is independently usable but is **not attached to entities**, because the
world/entity runtime does not exist yet. Entity-bound spatial classes, physics bindings,
and network replication remain planned. See [Testing](Testing.md) for qualification.
The standalone role/no-op cases pass on Windows LÖVE and Linux standalone/LÖVE;
the complete local suites pass 559 on each LÖVE host and 553 on Linux standalone.
An actual plain Lua 5.1 source smoke test also passes without LÖVE, LuaJIT, or LuaSocket.
These results qualify the primitive, not the planned integration.

## Implemented standalone spatial transform

`statesync.spatial.Transform` implements the common role without requiring LÖVE. Each
instance reserves its own child slots and borrows a `Budget`; only transforms sharing
the exact same budget may be linked. This is a resource ownership boundary, **not**
the planned same-world or authority check. The constructor accepts finite local `x`,
`y`, `depth`, and `rotation` values (all default to zero), an optional parent logger,
and `maximumChildren` (default 8, maximum 32). Parent assignment is explicit.

```lua
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Transform = require("statesync.spatial.Transform")

local budget = Budget:new({ limits = Limits:new({ items = 100 }) })
local platform = Transform:new({ budget = budget, x = 10, rotation = 90 })
local rider = Transform:new({ budget = budget, x = 2 })
assert(rider:setParent(platform, { keepWorld = false }))
local x, y, depth = rider:getPosition() -- approximately 10, 2, 0
assert(rider:setParent(nil))            -- preserves the world pose by default
assert(rider:dispose().ok)
assert(platform:dispose().ok)
assert(budget:dispose().ok)
```

Coordinates compose in the parent's rotated 2D frame, and depths add. Angles are
degrees normalized to -180 through 180. Point and angle conversion use the current
world pose. The position setters preserve the current local or world depth respectively
when omitted. `setParent(parent, { keepWorld = false })` retains the local pose; the
default preserves the world pose, including when detaching with a nil parent. Setters
return `true` or `false, reason`; malformed or non-finite constructor options throw.
Descendant poses and versions are preflighted before mutation, including overflow.

Trees admit at most 64 levels and 256 transforms, with at most 32 direct children per
transform. Moves reject cycles, exceeded capacities, different budgets, invalid parents,
and unrepresentable poses without partially changing links. `getVersion()` starts at zero
and increments on a transform or ancestor change; it never wraps. The reusable `children()`
iterator does not own its children, and structural mutation may invalidate a traversal.

Dispose each transform only after detaching it and its direct children; linked disposal
returns `transform_linked`. Disposal is idempotent. If diagnostic cleanup fails,
`transform_disposal_failed` leaves the transform closed and its reservation held for a
retry; reentrant cleanup returns `transform_in_use`. Dispose the budget only after all
transform reservations have been released. These standalone objects do not represent
entities and do not implement replication, world membership, authority, or physics.
The standalone-transform checkpoint passed the 573-case Windows and Linux LÖVE suites,
the 567-case Linux standalone LuaJIT selection, and a plain Lua 5.1 spatial lifecycle
smoke. These are source tests, not evidence of entity integration or installed-package
qualification. Later source qualification is reported in [Testing](Testing.md).

## Universal transform contract

| Capability | No-op transform | Spatial entity transform |
| --- | --- | --- |
| `isNoop()` | `true` | `false` |
| Position and rotation | Local/world `x`, `y`, `depth` and rotation are always zero. | Local attributes and composed world pose; depth is optional and defaults to zero. |
| Parent and children | No parent; an empty children iterator. It cannot be parented or used as a parent. | Optional same-world spatial parent, with cycle and depth checks. |
| Mutations | No state changes. A mutation/parenting request returns an explicit `not_spatial` failure; it must not claim success. | Authority-only, subject to physics driver and safe-boundary rules. |
| Location | **Unknown**, not the origin; it has no automatic spatial locator or bounds. | The composed authoritative world position supplies the default locator. |
| Cost and wire | Immutable stateless no-op may be shared within one Lua state; no per-entity spatial attributes, hierarchy or transform updates are allocated or transmitted. | Declared component attributes, parent dependencies and versions are stored and replicated. |

`entity.transform:isNoop()` is available in every world and on server/client mirrors.
The property always returns a transform object, never `nil`; a spatial entity keeps its
entity-bound transform handle through a healthy local world transfer, rebaseline or
management handoff. Separate processes have separate objects. The no-op does not hold a
mutable per-entity owner or shared state. Its point/angle conversions are identity
operations; its pose reads zero and `isNoop()` distinguishes it from a real entity at
the origin. No-op `depth` is zero even when a spatial class elects not to replicate depth.

Spatial capability is fixed by the class/schema in the first version; attaching a body
to a no-op entity or parenting to/from one fails explicitly, without silently promoting
the class or inventing coordinates. Schema/manifest binding conveys whether a class has
the spatial component, including on clients that only declared its name. No-op instances
never acquire a parent. All methods use the same return shapes for both implementations;
mutators expose explicit failure rather than silently ignoring a request.

| Common method on `entity.transform` | Contract |
| --- | --- |
| `isNoop()` | Boolean capability check; never infer spatial capability from zero coordinates. |
| `getPosition()`, `getLocalPosition()` | Return `x, y, depth`; when local depth is not declared it is zero, while world depth includes any spatial ancestors. |
| `getRotation()`, `getLocalRotation()` | Return world/local degrees. |
| `getParent()`, `children()` | Return the parent transform or nil, and an iterator object over child transforms. |
| `toWorld(x, y)`, `toLocal(x, y)`, `toWorldAngle(degrees)`, `toLocalAngle(degrees)` | Convert a point or angle; no-op transforms return the input unchanged. |
| `setPosition(...)`, `setLocalPosition(...)`, `setRotation(...)`, `setLocalRotation(...)`, `setParent(...)` | Return explicit success or failure; no-op transforms always return `not_spatial` without changing state. Spatial implementations enforce authority and physics driver rules. |

```lua
-- Game code, valid for either kind of entity.
local transform = entity.transform
if not transform:isNoop() then
    local x, y, depth = transform:getPosition()
    renderer:place(x, y, depth)
end
```

The shared no-op is immutable and safe to retain but carries no entity identity. A spatial
transform is tied to its entity's checked handle; despawn invalidates it and must never
make it refer to a recycled entity. The interface and no-op live in `core/`; the `world/`
layer supplies the property, and optional `spatial/` provides actual entity hierarchy
behavior without making core import that module.

## Parent-relative presentation

For entities with a spatial transform but **no body**, or with a compatible explicit
transform-driven binding, parent composition makes an unchanged local pose follow its
parent. A parent relationship is not a physics constraint: a body-driven child can move
relative to its parent, be asleep, or stay fixed in native physics coordinates while the
parent moves. Contacts, forces and joints are determined by the body's physics world,
not inferred from hierarchy.

## Why replicate relative to a parent

```text
   TRANSFORM-ONLY CHILD: WORLD-SPACE STATE     PARENT-RELATIVE STATE

   platform   x: 300 -> 340     sent           platform   x: 300 -> 340     sent
   rider      x: 320 -> 360     sent           rider      parent = platform
                                                          local x = 20      unchanged,
   Two independent value streams,                                           nothing sent
   sampled from different packets.
   The rider slides and jitters                The client composes the rider's local
   against the platform.                       pose with the platform's presented pose
                                               in the same frame. The rider is rigid.
```

| Property | Result |
| --- | --- |
| Bandwidth | A rider that stands still on a moving platform has no changed attributes, so it sends nothing. |
| Consistency | Compatible parent and child samples are composed in the same presentation frame; frame changes start new segments. Loss and interpolation still have their ordinary limits. |
| Prediction | An authorized controller may predict in the parent's space; this alone does not eliminate prediction error. |
| Simulation | A transform-only child follows through composition. A body-driven child instead follows its simulated body unless game logic or an explicit physics constraint moves it. |

Unreal's based movement and Source's move-parent solve the same problem the same way.

## Components

```text
+---------------------- core/ + optional spatial/ ----------------------------+
|                                                                             |
|  TransformBase         common interface; NoopTransform is stateless         |
|       ^                                                                     |
|  Transform             optional math: local pose, parent, children,         |
|       ^                toWorld and toLocal, cycle rejection                 |
|       |                                                                     |
|       | extends                                                             |
|  EntityTransform       local values read from an entity's attribute         |
|       ^                columns (the presented values on a mirror)           |
|       |                                                                     |
|       | creates and links                                                   |
|  Hierarchy             world extension: follows spawn, despawn, and         |
|       ^                parent changes; keeps the tree consistent            |
|       |                                                                     |
|       | installed by                                                        |
|  TransformComponent   component factory: x, y, rotation, depth, and         |
|                        parent attributes with wire types the game chooses   |
|                                                                             |
+------------+----------------------------+---------------------------+-------+
             |                            |                           |
             v                            v                           v
      world extension             attribute options            locator used by
      interface                   (dependency, frame)          interest policies
                                                               and partitioners
```

## Declaring

The game chooses the wire types, because quantization ranges depend on its world size.

```lua
-- demo code
local sync = require("statesync")
local T = sync.types

local Body = sync.spatial.TransformComponent:new({
    position = T.fixed(-8192, 8192, 0.05),
    rotation = T.fixed(-180, 180, 0.5),     -- omit for position-only transforms
    depth = false,                          -- optional additive depth, as in love-theme-gui
    interpolate = true,
})

local Platform = sync.EntityClass:new("Platform"):with(Body)
local Player = sync.EntityClass:new("Player"):with(Body)
```

The constructor creates a configured component definition, not an entity instance. Reusing
that definition is valid; conflicting transform definitions in the same schema fail
explicitly instead of silently replacing their wire types.

The component adds these attributes to a class:

| Attribute | Type | Notes |
| --- | --- | --- |
| `x`, `y` | `position` option | Local position, relative to the parent or to the world for a root |
| `rotation` | `rotation` option | Local rotation in degrees, normalized to -180..180 |
| `depth` | `depth` option | Local depth; added along the chain, not rotated |
| `parent` | `entity` reference | The parent entity, or nil for a root |

## Using

```lua
-- server (demo code)
local platform = world:spawn(Platform, { x = 300, y = 120 })
local player = world:spawn(Player, { x = 320, y = 104 }, { owner = peer })

player:setParent(platform)            -- world pose is kept; local becomes (20, -16)
platform.x = platform.x + 40          -- only the platform changes; the player follows

local wx, wy = player:getPosition()   -- 360, 104 in world coordinates
player:setParent(nil)                 -- detaches; local pose becomes the world pose
```

```lua
-- client (demo code): identical read API, driven by replicated state
local wx, wy = player:getPosition()
local angle = player:getRotation()

-- unreplicated, client-only things can hang off a synced entity
local emitter = sync.spatial.Transform:new(0, -8)
emitter:setParent(player.transform)
```

### Entity methods added by the component

| Method | Description |
| --- | --- |
| `getPosition()` | World position: `x, y` (and depth when enabled) |
| `setPosition(x, y)` | Sets the world position by converting to the parent's space. Authority only. |
| `getLocalPosition()`, `setLocalPosition(x, y)` | Local position; same as the `x` and `y` attributes |
| `getRotation()`, `setRotation(degrees)` | World rotation |
| `getLocalRotation()`, `setLocalRotation(degrees)` | Local rotation; same as the `rotation` attribute |
| `setParent(entity?, options?)` | Changes the parent. `keepWorld` (default true) recomputes the local pose so the world pose does not change. Rejects cycles. Authority only. |
| `getParent()` | The parent entity or nil |
| `children()` | Iterates child entities |
| `toWorld(x, y)`, `toLocal(x, y)` | Converts a point between this entity's space and world space |
| `toWorldAngle(degrees)`, `toLocalAngle(degrees)` | Converts an angle |
| `transform` | The entity's `EntityTransform`, for parenting unreplicated transforms |

The table above describes the spatial component's entity convenience methods. The universal
API is `entity.transform`, including `isNoop()`; a non-spatial class does not gain `x`, `y`
or these convenience methods merely because its no-op transform exists.

Hooks: `onParentChanged(parent, previous)` is called on both sides after the change is
applied.

Parent and child must belong to the same world instance. Moving an entity to another world
requires transferring its whole dependent hierarchy, or an explicit validated detach policy;
never leave a cross-world parent reference. Destination placement is game-supplied because
coordinate systems can differ. See [Worlds](Worlds.md#identity-storage-and-lifetimes).

A game's environment root can be a transform parent, but content/assembly membership alone
does not parent a door or item, create physical attachment or imply cascade despawn.
Multiple roots sharing geometry retain separate transform hierarchies. Removing a root
must use the existing explicit dependent policy; a detached item must not be retired by
an obsolete content association. See [entity-backed environments](Maps.md).

## Optional physics binding

An entity can optionally attach an authoritative physics body, but the entity must have a
spatial transform and a validated binding. Its native physics-space
pose is converted through that space's anchor and the transform's actual parent frame before
being published as local attributes. The physics space is a separate simulation within the
same synchronized world, not a transform parent or a new world. A body-driven transform
rejects competing direct pose writes except through an explicit safe-boundary teleport or
frame change. Render interpolation never drives the authoritative native body.

Entity-anchored physics spaces, ownership, step order, transfers and replication are planned
in [Physics bodies and relative spaces](Physics.md); they are not required by `spatial/`.

## External objects and native transforms

Game-owned objects from another library can be represented by an entity when their
identity/state need synchronization; otherwise they can remain local presentation objects.
An optional game-supplied adapter subclass creates or receives the external object and
maps declared entity state and the entity transform's composed pose into its constructor,
getters and setters. This is a local integration boundary, not a way to serialize arbitrary
objects or expose their methods as network operations.

The entity transform remains the hierarchy/pose authority. A LÖVE
`love.math.Transform` or another library's transform can receive a composed matrix as an
output; its own lack of parent semantics does not replace the entity hierarchy. An adapter
must preserve unrelated external scale/shear or reject an unsupported conversion, not
silently overwrite it. A
body-driven physics adapter is the explicit exception that supplies authoritative pose to
the entity transform at the fixed-tick boundary; do not attach a second competing writer.
Only declared adapters may rebuild or retarget external objects after transfer, native body
replacement, reconnect or recovery. Report missing capabilities, keep borrowed ownership,
and never promise native object identity across a rebuild or process boundary.

## The Transform class

`sync.spatial.Transform` is usable on its own, for cameras, effects, or anything else a game
wants in the same hierarchy.

| love-theme-gui `Transform` | Planned `Transform` | Reason |
| --- | --- | --- |
| `SetParent`, `GetPosition`, `ToWorld`, ... | `setParent`, `getPosition`, `toWorld`, ... | This library's naming |
| Local `x`, `y`, `z`; rotation in degrees normalized to -180..180 | The same model; `z` is called `depth` | Same semantics |
| Rotation matrices stored as nested tables, rebuilt on change | Four numbers on the transform | No garbage when rotation changes |
| World pose recomputed up the chain on every call | Cached world pose, recomputed lazily after a change | Read many times per tick by interest, systems, and drawing |
| `HasChanged` flag set on the transform and its descendants | A change version propagated the same way | Several consumers each need to notice a change |
| `ToWorldPoints` returns a new table | Takes an optional output table | No garbage |
| `GetPositionVector` returns a table | Not provided | Allocation |
| Cycles rejected by assertion | Reject explicitly on the authority; a cycle received from the network is hostile input | See [Security](Security.md) |

Recomputing a cached pose on read is not advancing time: the result depends only on current
values.

## Parenting rules

| Rule | Behavior |
| --- | --- |
| Who may parent | Only the authority changes `parent`. Mirrors apply what they receive. |
| What may be a parent | A same-world entity with a non-no-op spatial transform. |
| Cycles | Rejected when set. Depth is limited by `Limits.maxHierarchyDepth`. |
| Ownership | Parent and child may have different owners. Parenting does not transfer ownership. |
| Parent despawned | Each class chooses `whenParentDespawned`: `"detach"` (default; children keep their world pose and become roots) or `"despawn"`. |
| Who decides to attach | The game. The library provides the mechanism; detecting that a player landed on a platform is game logic. |

## Replication

| Concern | Design |
| --- | --- |
| On the wire | Local `x`, `y`, `rotation`, and the `parent` reference. World pose is never sent. |
| Atomic reparent | A parent change and the recomputed local pose travel in one state record and are applied together, so a mirror never combines a new parent with an old local pose. |
| Interpolation | Local attributes are interpolated in local space. `parent` is their **frame**: when it changes, interpolation starts a new segment and does not blend values from two different spaces. With `keepWorld`, the world pose is continuous across the change. |
| Scope | `parent` is a **dependency** reference: if a child is in a peer's scope, its ancestors are too. |
| Spawn order | A mirror delays a child's `onSpawn` until its parent is present. The wait is bounded; on expiry the child is spawned detached and the event is counted. |
| Priority | An ancestor is sent at least as often as its most urgent descendant in scope, so a platform is never staler than its riders. |
| Interest and partitioning | The component supplies the entity's world position as its location. |
| Prediction | Predicted attributes are local, so the authorized controller predicts in the parent's space. |
| Lag compensation | History stores local pose and parent; rewinding reconstructs world poses for the rewound tick. |
| Hostile input | A mirror validates received parents: unknown class, a cycle, or excessive depth leaves the entity detached and is counted as a violation. |
| Cluster | A hierarchy is partitioned by its root's world position and handed off as one unit; a parent and child are never authoritative in different zones. |

```text
   SERVER                                          CLIENT

   tick:  platform.x = 340                         state record: Platform { x }
          rider untouched            ------------> interpolate platform.x (local = world)
                                                   rider:getPosition() follows

   jump:  rider:setParent(nil)                     state record: Player { parent, x, y }
          local pose recomputed      ------------> applied together; new interpolation
          to keep the world pose                   segment; world pose is continuous
```

## Neutral hooks in the core

The core layers stay free of spatial concepts. The module uses four general mechanisms that
other components can use as well:

| Mechanism | Layer | General meaning |
| --- | --- | --- |
| World extension | World | A component may attach a per-world helper that observes spawn, despawn, and attribute changes for its classes. |
| Dependency reference | Schema, replication | An `entity` attribute may be marked `dependency`: the target is kept in scope with the holder, spawns before it on mirrors, and is not sent less often. |
| Frame attribute | Schema, replication | Interpolated attributes may name a frame attribute; a change to it starts a new interpolation segment. Phase 9b extends this generically to composite frame keys and coherent sample groups. |
| Locator | Replication, cluster | A `Locator` subclass instance returns an entity's location through a method. `locatedBy("x", "y")` selects the simple built-in locator; the transform component supplies world position. |

## Verification

Keep the sibling libraries independent but use neutral golden vectors for units, direction,
composition, inverse conversion and invalidation (R009/R076/R080). A shared class name is
not semantic compatibility. Test moving/nested frames using same-tick snapshots and reject
unsupported scale/shear or physical-coupling assumptions.

Stable entity/binding handles survive only their documented generations; old native
userdata never aliases a new resource. Exercise replacement notifications and late game
callbacks across reparent, rebuild and recovery.

Test a no-op on standalone, server and generic client classes: zero local/world pose,
identity conversions, empty hierarchy, explicit mutation failures, no cross-entity state
and no implicit origin locator or viewport classification. Verify a real origin transform
is distinguishable, absent spatial capability fails binding explicitly, and scripts can
inspect both implementations without loading LÖVE.

Test parent-relative composition, depth and rotation, reparent/detach, cycle and world
guards, delayed/out-of-order frames, and handle identity through world transfer, rebaseline
and healthy cluster handoff. Destroy an entity and ensure its former spatial transform
cannot access a recycled entity. The complementary native-body, collider and transfer
matrix is in [Physics](Physics.md#phases-and-verification).

## Not planned

- Scale and shear. The love-theme-gui class has neither, and no requirement needs them.
- Three-dimensional transforms.
- Built-in ground detection. Game logic decides when to parent an entity; optional
  [physics integration](Physics.md) does not automatically connect separate simulations.
