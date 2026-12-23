# Optional physics bodies and relative spaces

> **Status: plan.** No physics integration or API below exists yet. The initial backend is
> optional LÖVE 11.x `love.physics`; the library does not claim deterministic physics,
> cross-space collision, or crash-safe reconstruction merely because it synchronizes state.

Every entity exposes a [transform](Transforms.md#universal-transform-contract). An entity
may additionally attach a physics body; body attachment requires a spatial, non-no-op
transform and an explicit binding that keeps body and transform poses coherent. Separately,
a spatial entity may anchor a physics space whose bodies are simulated in coordinates
relative to that entity. Physics remains optional for every world, server and client.

The server or the zone holding authority simulates authoritative bodies. Clients normally
present replicated transforms; prediction is a separate, optional later capability.
Initially, physics spaces are isolated simulations: a body participates in one space at a
time, and bodies in different spaces do not collide. Cross-space interactions are research,
not part of the initial contract.

## Model and boundaries

```text
 synchronized World W (one client-visible world boundary)
 |
 +-- PhysicsSpace A: its own native physics world
 |     +-- entity A: optional native body + spatial Transform
 |                    |
 |                    +-- anchors PhysicsSpace B
 |                          +-- entity B: body in B's local coordinates
 |
 +-- other entities: spatial or no-op Transform, with or without bodies

 Transform hierarchy and physics-space ownership are related but distinct graphs.
```

| Term | Meaning |
| --- | --- |
| Synchronized world | Existing ECS, authorization, and client-isolation namespace. |
| Physics space | One separately stepped physics simulation associated with exactly one synchronized world. It is not a synchronized world, a zone, or a new client session. |
| Anchor | Optional same-world entity whose authoritative transform defines a physics space's coordinate frame. A root space uses the synchronized world's coordinates. |
| Body binding | Association between one entity and one native body in one physics space. A body cannot be attached to two entities or spaces at once. |
| Transform binding | Required for an entity-attached body: a declared single pose driver and synchronization at defined tick boundaries. Body-less entities need no binding. |

### Motion, parenting and collisions are independent

| Case | Contract |
| --- | --- |
| No-op transform, no body | No position, parent, physics work or automatic locator. |
| Spatial transform, no body | May be stationary or move in its parent frame; no physics collision is implied. |
| Static/kinematic body | The native type and explicit binding determine movement. A static collider can remain fixed in its physics space; a kinematic body can move without becoming dynamic. |
| Dynamic body | May move due to simulation or remain asleep/stationary. Body-driven pose is read even when the transform parent moves. |
| Entity in an anchored physics space | May be stationary relative to the anchor while moving in synchronized-world coordinates. It can collide with eligible bodies in the **same** physics space. |

Hierarchy and space anchoring do not themselves create a joint, contact, force, collision
exemption or cross-space collision. A child body does not automatically ride a moving
transform parent. Whether its space-frame pose changes is decided by its configured driver
and native simulation. Fixtures, sensors, body types, masks, group filters and the selected
backend determine same-space contact; for LÖVE, static and kinematic bodies do not collide
with one another, and a sensor reports overlaps rather than resolving them as solid contact.
An attached body's depth is presentation/state only and does not separate 2D collisions.

Moving between physics spaces inside the same synchronized world does not by itself change
the client's active world, session epoch, ownership, or world membership. Moving to a
different synchronized world still uses [world transfer](Worlds.md), including its
authorization and exposure barriers. A physics space never bypasses those rules.

Each space has a stable, incarnation-qualified identity and membership/frame revision,
separate from world ids and native pointers. Spaces, their body counts, nesting depth,
fixture/joint counts, contacts and queued work are bounded. Validate that anchors, bodies,
transform parents and spaces belong to the same synchronized world; reject combined
anchor/transform dependency cycles and excessive depth. An anchor can have a body in a
different, containing space; it cannot belong to the space it anchors, directly or
indirectly. A revision changes for membership or frame-definition discontinuities, not for
ordinary continuous anchor movement.

### Environment entities and collision content

A physical environment is an ordinary game entity/composition, not the synchronized
world or its native physics world. An environment root may own a supported compound body,
anchor an isolated space, have children with independent bodies, or have no physics.
No map file implicitly creates a space or chooses where every body's collision occurs.

Terrain, doors and characters that must collide share an explicitly selected space.
A door with independent motion/state normally has its own entity/body and a supported joint
or driver; neither a content-object association nor transform parenting supplies that
joint. An environment anchoring an interior space does not create cross-space collisions.
Its containing-space body and anchored-space occupants still obey the acyclic anchor rules.

Geometry loaded from immutable content is construction data. Mutable collider changes,
door state and destruction require declared authoritative state or supported reconstruction
descriptors. Stage replacement fixtures/bodies at unlocked boundaries and coordinate their
activation with the entity revision; do not invoke irreversible native changes inside a
mutation scope and claim rollback. Preserve the active representation on pre-commit failure;
post-commit uncertainty pauses/fences the affected simulation. Despawn/unload resolves
current joints, borrowed objects, surviving items and anchored-space occupants explicitly.
See [environment composition](Maps.md#physics-environment-frame-and-collider-are-different).

## Interfaces and ownership

These illustrative interfaces follow [Object model](ObjectModel.md). All extension points
are instances of their documented base classes, not function callbacks.

| Planned class / method | Responsibility |
| --- | --- |
| `PhysicsContext:new(options)` | Optional per-owner coordinator, with an injected `PhysicsBackend` subclass and explicit limits. |
| `context:createSpace(options)` | Return a `Result` containing a `PhysicsSpace`; options select an optional anchor, gravity, stepping mode and ownership. |
| `context:attach(entity, bodyAdapter, options)` | Validate a `PhysicsBodyAdapter` subclass instance, spatial transform, native space, authority, ownership and explicit pose driver; atomically return a synchronized binding or explicit failure. |
| `context:transfer(binding, destination, options)` | Request a tick-boundary space move; return a handle/result without implying a synchronized-world transfer. |
| `context:detach(binding)` / `space:close()` | Detach or close under the declared ownership and dependency policy; report outstanding work and failures. |
| `binding:getBody()`, `binding:getGeneration()`, `binding:getSpace()` | Inspect the current local native body, replacement generation and logical space; the binding remains stable across successful rebuilds, but raw userdata does not. |
| `PhysicsBackend`, `PhysicsBodyAdapter`, `PhysicsRebuilder` | Adapter/Factory Method contracts for supported native bodies and, when needed, reconstruction from bounded declared data. |
| `PhysicsListener` | Observer for copied, validated contact and lifecycle events after the step. |

The LÖVE adapter wraps `love.physics` objects behind these interfaces. A binding declares
whether the library owns the native object or borrows it. Borrowed objects remain owned by
the game: detaching or shutting down must not destroy them. Ownership, lifetime, existing
callbacks and stepping responsibility are checked at registration; the library must never
destroy a borrowed world, body, fixture or joint. Destroying a LÖVE body or world may also
destroy dependent objects, so managed cleanup must honor native ownership: reject
destruction of an owned container while it still contains borrowed dependents unless the
host has explicitly resolved their lifetimes. A destroyed or foreign native object is
reported and detached or causes a documented failure.

Use the adapter explicitly; no core module imports `love.physics`. Plain LuaJIT continues
to work without LÖVE when physics is disabled. Enabling LÖVE physics without the module or
an applicable backend fails explicitly rather than silently disabling simulation.

### Illustrative use

```lua
-- Game-owned values are illustrative; all APIs are planned.
local context = sync.physics.PhysicsContext:new({ backend = physicsBackend })
local spaceResult = context:createSpace({ anchor = anchorEntity })
assert(spaceResult.ok, spaceResult.error)

-- bodyAdapter wraps a native body already belonging to this space's native world.
local bindingResult = context:attach(entity, bodyAdapter, {
    space = spaceResult.value,
    ownership = "borrowed",
    driver = "body",
})
assert(bindingResult.ok, bindingResult.error)
```

The game creates or obtains a body through the selected adapter/backend before binding it.
The adapter verifies native world membership; an already-created body cannot simply be
treated as belonging to another native world.

## Coordinate and time contract

- The existing transform stores position and rotation **relative to its transform parent**;
  LÖVE body pose is relative to its native physics world's coordinates. A space's anchor
  supplies that world's authoritative frame. Convert body pose through the space frame to
  synchronized-world coordinates, then through the inverse transform-parent frame into the
  entity's local attributes. The transform parent need not equal the space anchor.
- LÖVE body angles and angular velocities are in radians; synchronized transforms use
  degrees. Convert explicitly and test direction, normalization and wraparound. Define
  linear units at adapter configuration, check LÖVE's shared meter scale, and do not
  silently change the game's global physics configuration. Depth has no native 2D physics
  equivalent and remains a transform concern.
- A binding has **one pose driver**. In body-driven mode, sample the native pose after
  stepping and convert it into the current transform-parent frame. Recompute when a parent
  or space frame changes even if the body is sleeping or its local pose is unchanged. An
  ordinary competing transform write is rejected; teleports and reparenting are explicit
  validated safe-boundary requests, with coherent frame/pose updates.
- Transform-driven bindings accept only supported native body types and explicit movement
  semantics. Static bodies remain fixed in their native space; a requested discontinuous
  change is an explicit safe-boundary teleport, not a silently repositioned collider.
  Continuously moving transform-driven colliders require a supported kinematic target
  adapter that supplies correct native motion to the solver before the step, then samples
  the resulting pose. Reject unsupported drivers or combinations rather than moving
  dynamic/static bodies by repeated hidden teleports. A frame's visual motion alone does
  not push a body in another frame. Validate the entire affected descendant group before
  accepting an ancestor motion or reparent that would require moving a static body within
  its native space. If the motion cannot be rejected in advance, reject the incompatible
  binding rather than let transform and body diverge. Static bodies in a moving anchored
  space can remain fixed in that native space without repeated teleportation.
- A transform-driven kinematic target must be available before its physics space steps.
  If it depends on a same-space dynamic parent's not-yet-computed post-step pose, reject
  that binding unless a separately specified causal controller supplies a valid pre-step
  target. Never read a future sample or imply that an automatically lagged target is
  exact. Body-driven children may compute their local pose after both bodies are stepped.
- A frame is a coordinate convention, not a fully coupled physical simulation. Gravity is
  explicitly configured in each space's local coordinates. Motion or rotation of the anchor
  changes world-space presentation but does not automatically produce inertial forces,
  reciprocal impulses, or cross-space collisions. Games requiring those effects need an
  explicitly designed model; do not imply they occur.
- Each authoritative fixed tick applies admitted inputs, steps the selected spaces once in
  stable parent-before-dependent order, reads bodies,
  publishes one coherent post-step transform revision, then runs the documented
  post-simulation/replication work. Each dependent space uses its anchor's authoritative
  post-step snapshot from the same tick, after any containing space has stepped, using
  staged snapshots before publication; anchors without a simulated body use the
  game-updated snapshot for that tick. A physics context either owns stepping or receives a
  verified game-owned step completion at the same tick boundary; it must not step an
  externally stepped world twice. Reject ambiguous ownership and out-of-order steps.
  Getters never step physics or advance time. A variable LÖVE render frame is not a
  physics tick; existing bounded catch-up and overload rules still apply.

### Preserving motion across spaces

A transfer specifies whether it preserves world pose and world velocity or uses an explicit
destination pose and velocity. Within one synchronized world, default to preserving world
pose and velocity; if the same-tick frame data or native body type cannot represent the
requested result, fail explicitly instead of guessing or silently changing body type.
Across synchronized worlds, destination placement is explicit and the game also supplies
or explicitly chooses a valid destination velocity policy. Do not copy local velocity
unchanged between moving frames.
For a frame with world origin `O`, orientation `R`, linear origin velocity `V`, and angular
velocity `w`, the velocity at the same world point `P` is:

```text
v_world = V + w cross (P - O) + R * v_local
v_local = transpose(R) * (v_world - V - w cross (P - O))
```

Use the equivalent 2D perpendicular-vector operation for the cross product, and subtract
the destination frame's angular velocity for local angular velocity. Anchor pose and
velocities come from the **same authoritative tick**, never interpolated presentation.
Account for the body's center-of-mass offset: LÖVE's linear velocity is measured at its
center of mass, so compare and convert velocities at the same physical point. Nested frames
compose position, rotation, linear velocity and angular velocity from root to leaf.

On teleport, discontinuous parent motion, missing frame velocity or incompatible tick
samples, do not infer velocity from a visual frame or silently manufacture momentum.
Require explicit valid velocity or fail the preserve-motion request. Validate finite values,
units and declared type ranges before committing.

## Step, contact and lifecycle safety

LÖVE's native physics world can be locked during its update. Do not create, destroy, move,
reparent, or transfer bodies, fixtures or joints while locked. Native contact notifications
may also occur during destruction outside a step. The adapter copies bounded event data and
queues it for an owner-state `PhysicsListener` method after the current safe boundary; it
must not retain a native contact object beyond its documented lifetime.

LÖVE's `World:setCallbacks` uses host-required Lua function entry points. If contact events
are enabled, narrowly scoped adapter bridge functions delegate immediately to the adapter
instance; user extensions remain subclass methods. The adapter must not overwrite
game-owned callbacks or filters silently. Require explicit exclusive ownership or a
game-supplied cooperative adapter that preserves existing behavior. Synchronous `preSolve`
or custom contact filtering cannot be emulated by deferred observers; they are unsupported
initially unless a separately specified synchronous, bounded adapter contract is selected.
On contact-queue overflow the bridge records a gap without throwing through native code;
the owner reports it and pauses the affected simulation at the safe boundary until the
game explicitly resolves the gap. Invalid userdata, listener errors and step failures
are counted and reported; an uncertain partially stepped simulation is fenced for recovery.

One entity owns at most one transform-driving body binding. A body may have multiple
fixtures. Detaching, despawning, reparenting or destroying an anchor must explicitly reject,
transfer, detach or destroy its dependents according to configured ownership and the
existing hierarchy/world rules; never leave a dangling space or implicitly destroy borrowed
native objects. A joint cannot span native worlds. Moving one endpoint must transfer a
supported joint group together or reject the request; do not silently drop joints.

## Space transfer and synchronized world transfer

A transfer preserves the **logical entity**, its spatial transform handle and supported
body/shape semantics; it must not promise the same native userdata in every destination.
Distinguish these cases before changing anything:

| Dependency | World/space transfer rule |
| --- | --- |
| Transform parents and children | Move the required same-world hierarchy together, explicitly detach under its configured policy, or reject before commit. |
| Body and destination space | Select an eligible destination space explicitly; a synchronized-world move must not leave the body in the old world's space. |
| Entity anchoring a space | Move the space and all required bodies/anchors/dependents as a validated closure, explicitly resolve them first, or reject. No cross-world dangling anchor. |
| Joints | Move every required endpoint/joint in a supported closed group, or reject. Contacts alone are transient and do not force unrelated colliders to move. |
| Foreign native members or borrowed objects | The host supplies their declared migration/retirement cooperation and ownership proof; otherwise reject a move that would affect them. |

| Request | Native body and fixture behavior |
| --- | --- |
| Reparent or teleport within the same physics space | Keep the same native body, fixtures and shapes. Convert the pose at an unlocked boundary and apply the requested motion policy; a reparent alone does not move a body-driven body. |
| Move a body to a different native physics world | Rebuild a supported body, fixtures, shapes and closed joint group in the destination; the native body/fixture handles change. Preserve declared geometry and settings, not pointer identity. |
| Move an entire eligible physics space to another synchronized world without changing its native world | Preserve its existing native world, bodies, fixtures and shapes **if** every body, joint, anchor and dependent migrates as a closed group in the same Lua state, both world boundaries can commit it safely, and the backend proves the required placement/ownership operations. Treat this as a separately validated capability, not a fallback that silently carries unrelated entities. |
| Cross-process handoff or recovery | Rebuild from declared transferable descriptions; native handles and arbitrary Lua userdata cannot cross processes. |

For a preserved whole-space move, transfer its context registration, space identity,
anchor/frame revision, pending safe-boundary work and step ownership together with the
entities. Reserve destination capacity and ensure the old scheduler stops before the new
one steps it. Coordinate fixed-tick/timebase compatibility explicitly; reject if it cannot
be proven. World privacy, control grants, contacts and replica exposure still follow the
world-transfer protocol; reusing a native world cannot make it visible in both worlds.

LÖVE's body is constructed in a native `World` and its public API exposes
`Body:getWorld()` but no operation to reassign an existing body to another native world.
`love.physics.newFixture` copies the supplied shape; the fixture owns the resulting shape.
Do not promise that a fixture-owned shape or body reference survives fixture/body/world
destruction. A host-owned original shape or descriptor may be reused only where its
actual lifetime and the backend allow it. Verify this against the supported LÖVE version;
see the [community API](https://github.com/love2d-community/love-api/blob/master/modules/physics/Physics.lua)
and [body API](https://github.com/love2d-community/love-api/blob/master/modules/physics/types/Body.lua).

Prefer preserving a native object when the validated operation stays in its native world;
otherwise reconstruct rather than silently dropping physics. A request can explicitly
require native-handle preservation; reject it before mutation if that cannot be met. The
completion result reports `preserved` or `rebuilt`, the new binding generation and
whether host action remains. `PhysicsListener` receives a post-commit replacement
notification with old/new handles while ownership rules permit; a held old handle is not
silently redirected and may become invalid. Game objects that cache native bodies or
fixture references must update from that notification or use the stable binding handle.

The reconstruction descriptor is versioned, bounded and validated against backend
capabilities before source mutation. It captures supported body type, position, angle,
linear/angular velocity and center-of-mass data, enabled/awake and fixed-rotation state,
gravity scale and damping, and mass overrides when configured; every fixture's shape
geometry, local offset, density, friction, restitution, sensor flag and collision filter;
and joint definitions, endpoints and relevant parameters. Unsupported shape/joint types,
host callbacks, user data or native settings must be explicitly supplied by a
game-owned adapter or cause refusal; never claim an equivalent reconstruction by silently
discarding them. Native contacts, solver caches and warm-start state are not transferable.
No exact future trajectory or contact ordering is promised.

The bundled LÖVE rebuilder should capture supported native body and fixture settings at an
unlocked boundary without requiring the game to redeclare ordinary geometry. Cover common
circle and polygon fixtures first, and edge/chain and joint forms only when the target
LÖVE version exposes enough data to recreate them faithfully. Validate each capability,
including custom mass and filter data; fail explicitly if it cannot be captured or restored.
The host provides adapters for uninspectable game user data, custom callbacks and other
unsupported fields. Pending game-side forces, impulses or effects must either be consumed
before the seal or included through an explicit transferable adapter; never silently lose
them during reconstruction.

A space change is a transaction-like lifecycle operation at an unlocked tick boundary:

1. Validate authority, membership revisions, anchor graph, destination capacity, configured
   reconstruction support, joint closure, finite pose/velocity and the requested motion
   policy. Resolve anchor dependencies and reserve bounded work before changing membership.
2. Select a verified same-native-world preservation path or stage destination
   reconstruction from declared body/fixture/joint data through a `PhysicsRebuilder`
   subclass. Staged destination bodies must be disabled and excluded from contacts and
   stepping while the source remains active. Reject the operation if the backend cannot
   provide that isolation, or if native objects or joint data are unsupported.
3. Switch logical space membership and the transform frame/pose together at the safe
   boundary, ensure only one native representation can participate in simulation, and
   publish the new space/frame revision. Before commit, failure leaves the source usable.
   After commit, a failed activation or cleanup is reported and the affected simulation is
   paused/fenced for recovery; do not claim a rollback of an already visible commit.
4. On reconstruction, retire the old native representation only when ownership permits.
   Never implicitly destroy borrowed objects: a cooperative host must explicitly provide
   a safe disable/retire and cleanup protocol, or transfer ownership before destruction.
   If exclusive simulation and required cleanup cannot be guaranteed, refuse before commit.
   A preserved same-world body does not require reconstruction or disposal.

For a move between synchronized worlds, these stages participate in the existing world
transfer's validation, group reservation, commit gate, membership revision and exposure
barrier. They cannot publish a physics transfer before the world transfer commits or
restore old-world access afterwards. Cross-slot groups require the existing durable
cross-slot protocol or fail before mutation. The exact native activation/recovery adapter
must be proven against those guarantees before cross-world physics transfers ship.
Destination placement is explicit because synchronized worlds need not share coordinates;
do not equate numerically identical poses across them unless the game selects that
mapping. For a change of physics space inside one synchronized world, an explicit
preserve-world-pose/velocity request uses the frame conversion above. If a body is static,
sleeping, or stationary in a moving anchored space, transfer still preserves the requested
pose and motion semantics; zero local velocity need not mean zero world velocity.

An admitted contact occurrence retains the immutable identity/payload and delivery
guarantees of its declared event; a transfer or later despawn must not mutate it or invent
an impact. Old-world contact objects are not portable. The adapter reports discontinuity,
allows native contacts to be recomputed in the destination, and does not promise matching
begin/end callbacks or fabricated collision history across reconstruction.

## Replication, prediction and interest

Authoritative pose is replicated through the existing transform attributes and change
tracking. Optional declared physics state uses schema-defined typed values, not LÖVE
userdata, pointers, closures, fixtures or arbitrary game objects. A physics-space
membership/frame revision and any required authorized anchor are part of the state needed
to interpret a sample. A frame change and its converted pose are applied atomically and
start a new interpolation segment; delayed samples from an old revision are rejected.
Because a transform parent and a physics-space frame can change independently, phase 9b
extends the generic schema/interpolation contract to allow a composite frame key containing
the parent, space identity and space revision. Its schema-declared coherent sample group
must preserve pose and frame together even with out-of-order deltas; per-attribute
staleness handling must not split that group. Each group update carries a complete sample,
including on baseline and retransmission, with group-level version/acknowledgement; it is
never partially applied. Reserve enough packet budget for the complete encoded record or
defer it, and reject a declared group that cannot fit the supported record size. The
ordinary single-frame transform path remains valid when physics is disabled.

The space anchor and transform parent are independent dependencies. When a peer is entitled
to a dependent entity, its necessary anchors must be authorized and available in the same
synchronized world before the entity is presented. Reuse generic dependency, scope and
frame mechanisms; do not leak a server-only anchor. If the required representation is
unauthorized or missing, reject the configuration or defer under a bounded explicit policy,
not silently send hidden data or present a sample in the wrong frame. This stricter rule
does not change the ordinary detached-parent fallback for entities without physics-frame
dependencies. All-world server replication includes declared
physics-related state in every world; client filtering remains unchanged.

Clients do not step authoritative remote bodies. Optional client-only proxies or owned
prediction may be explored after the ordinary integration works; predicted results are
never authoritative and must reconcile on correction, transfer, reconnect and frame epoch
changes. LÖVE/Box2D is not assumed deterministic across hosts, platforms or frame orders.
Any client input that can influence an authoritative body requires a declared operation,
the applicable server-issued control grant and authority-side validation; attaching a body
does not grant control. See [Entity control](Control.md).
Do not expose secret fixture geometry to make prediction work. Lag compensation must use a
coherent historical frame and pose, not mutate the live authoritative physics world during
query; unsupported historical shape queries fail explicitly.

## Clustering, recovery and transactions

[Cluster absorption/rejoin](ClusterRecovery.md) validates complete interacting groups and
their pinned descriptions. Optional adapter-supported inert preparation is not authority:
native activation/stepping waits for current grants and coherent state. A missing rebuilder
or content revision keeps the group unavailable, and a returning process's native handles
are rebuilt rather than uploaded or used to resume its former authority.

- Every body that can collide or be joined within one physics space must be simulated by
  one authoritative zone. The space anchor and nested dependent spaces follow the same
  affinity/ownership group. Ordinary ghost replicas never run an independent authoritative
  copy. Existing transform-root affinity and world-isolation rules still apply.
- A shared root space spanning many zones would require a single manager and can limit
  scaling. Initial cluster support must co-locate each interacting space/group in one slot
  or reject the configuration; it must not silently partition a space and drop collisions.
  Reassignment or transfer of a group across already distinct management slots needs the
  existing durable cross-slot protocol, or must be rejected before mutation.
- Handoff and takeover rebuild supported bodies in the destination only after the existing
  ownership grant, state barrier and fencing checks. Transfer bounded versioned descriptions
  of spaces, body/fixture/joint definitions, pose, velocity, ownership and frame revision;
  native userdata and solver internals do not cross a process. A missing rebuilder or
  unsupported joint makes the group unavailable, not partially simulated.
- Checkpoints/backups contain declared, authorized reconstructible state at a coherent tick
  and world/space transfer boundary. Ordinary asynchronous failover can lose state since
  its last recoverable copy. Rebuilding does not promise identical solver warm-start state,
  contact ordering, or bit-for-bit future trajectories. Emit an explicit recovery
  notification rather than fabricating historical contacts; report unrecoverable bodies.
- Native physics side effects are not covered by `world:atomic` or durable commits. Initial
  support must reject physics bindings/steps for durability-protected entities unless a
  separately specified physics-aware commit adapter stages and recovers all affected
  changes. Do not mutate a native body inside a transaction and imply it will roll back.
  Capacity reservations and prepared cross-slot state remain governed by their existing
  contracts.

## Performance, limits and security

Bound spaces, bodies, fixtures, joints, hierarchy depth, pending transfers, contact events,
per-tick work and reconstruction bytes. Validate body/shape definitions and operations
before allocation, including finite values and allowed body types. Client requests are
untrusted input; authorize and rate-limit forces, impulses, transfers and expensive body
creation on the authority. Never accept native handles or executable definitions from the
wire.

Physics work competes with the fixed tick. Measure step and synchronization time
percentiles, body/contact counts, reconstruction cost, queue high-water marks and
replication bytes under declared fixture sizes. Bound catch-up, report overload and reject
or defer new work; do not arbitrarily skip already committed physics changes. Physics and
all native objects stay in the owning Lua state; a socket or telemetry worker cannot touch
them. Threaded multi-zone simulation requires the existing independent-zone contracts.

## Phases and verification

The [risk decisions](RiskResolutionPlan.md#game-and-native-integration) retain these initial
limits (R074-R076/R080): one manager per interacting affinity group, declared-state rather
than solver-history reconstruction, isolated moving frames and replaceable native handles.
Publish largest-group capacity and reject a world whose required group fits no manager.
No distributed collision solve or native-physics durability is enabled by configuring a
cluster.

Qualification compares every supported reconstructed setting, not exact future trajectory
or contact order. Reset incompatible caches, emit one replacement/recovery notification and
never replay contact history. Critical collision-driven effects require the selected
state/idempotent-intent contract. Game code should keep stable binding handles rather than
cached native userdata; borrowed disable/retire cooperation is a precommit requirement.

Maximum native rebuild/step units, inactive staging and memory peaks require real-LÖVE
measurements. A completion handle cannot preempt one excessive native call. Test stale
cached handles, delayed callbacks and missing host cooperation as negative cases.

The concrete milestones and prerequisites are in [Roadmap](Roadmap.md). Before any
implementation, verify the targeted LÖVE 11.x API and platform behavior. The community
LÖVE API descriptions for [World](https://github.com/love2d-community/love-api/blob/master/modules/physics/types/World.lua),
[Body](https://github.com/love2d-community/love-api/blob/master/modules/physics/types/Body.lua),
and [physics](https://github.com/love2d-community/love-api/blob/master/modules/physics/Physics.lua)
are useful references, not proof of behavior on every supported version.

Focused unit tests use fake backend subclass instances and virtual ticks. Supplemental LÖVE
integration tests create real worlds and bodies and cover:

- Attach/detach, borrowed/owned cleanup, destroyed or mismatched native objects, duplicate
  attachment, no-op-transform rejection, missing backend and disabled-physics standalone
  behavior.
- Body-to-transform tracking under translated/rotated transform parents and nested moving
  anchors, angle/unit conversion, fixed-step order, teleports, competing-writer rejection,
  sleeping/static bodies with moving parents, and no double-step for game-owned worlds.
- Static, kinematic, dynamic, sleeping and sensor bodies; same-space collision filters and
  cross-space isolation. A stationary body in an anchored moving space remains stationary
  relative to that space yet participates in supported local collisions.
- Position and velocity transfer with moving/rotating frames and nonzero center-of-mass
  offsets; preserve native identity in the same world, prove or reject closed-space
  preservation, and compare reconstructed shape/fixture/joint settings across native
  worlds. Exercise borrowed ownership, old-handle notification, unsupported joints,
  anchor cycles, full queues, precommit failure and postcommit recovery. Confirm
  independent physics worlds do not collide across their boundary.
- Frame revisions and parent/anchor dependencies under delayed and reordered replication,
  unauthorized scope, world switches, reconnect and client presentation.
- Lock-safe contact and destruction handling, callback ownership conflicts, queue overflow,
  listener failure and no hidden replacement of existing game handlers.
- Cluster affinity and handoff, failed grants, restart/rebuild and ordinary backup lag;
  strict and cross-slot scenarios only after their separate prerequisites exist. Test that
  protected entities cannot bypass commit gates.

No test or benchmark result is claimed until the corresponding implementation and harness
exist.
