# Entities

> **Status: plan.** The API shown is the intended shape. Every class and name in the examples
> (`Player`, `Health`, `Body`) belongs to a game or to the demo. Concrete gameplay classes
> are game-owned; the generic `StiWorldEntity`/`BasicStiWorldEntity` provisioning classes are
> the documented integration exception. Every entity exposes a `Transform`; its bundled
> component is the optional spatial transform; see [Transforms](Transforms.md).

The world layer is a small entity component system built for replication. It stores typed
state so that it is cheap to iterate, to diff, and to capture, and it knows nothing about
sockets or peers.

Each runtime entity/owning subsystem has its own protected scoped logger, sharing the
[library logging policy](Logging.md#library-configuration-and-component-ownership).
Immutable `Component`/`EntityClass` definitions and individual attribute cells do not hold
runtime loggers. Logging never serializes the entity or its state automatically, and
neither an entity nor its class can select a private format.

## Model

```text
   Schema (definitions, immutable after freeze)        World (instances)

   +-------------+        +----------------+           +------------------+
   |  Component  |<-------+  EntityClass   |<----------+   EntityStore    |
   |  attributes |  with  |  components    |  one per  |   columns, masks |
   |  operations |        |  attributes    |  class    +---------+--------+
   +------+------+        |  operations    |                     | rows
          |               |  methods       |           +---------v--------+
          |               +-------+--------+           |     Entity       |
   +------v------+                |                    |  id, class, row  |
   |  Attribute  |<---------------+                    |  owner, role     |
   |  name, type |                |                    |  local fields    |
   |  options    |        +-------v--------+           +------------------+
   +-------------+        |   Operation    |
                          |  see Operations|
                          +----------------+
```

- A **component** is a reusable, named group of attributes and operations.
- An **entity class** is a named archetype: a fixed list of components plus its own
  attributes, operations, methods and named local behaviour attachments. The state layout
  is fixed so that the class id alone tells a receiver how to decode its state; behaviour
  classes are installed local code, not downloaded as part of that layout.
- A **behaviour** is an optional entity-scoped decision/resource class, distinct from a
  component's state and a system's bulk processing. Attachments have explicit authority or
  presentation roles, no automatic per-entity tick, and reconstructible runtime memory;
  see [Entity behaviours](Behaviours.md).
- An **entity** is one instance in a world: a net id, a class, a row in the class's store, an
  optional owner, and whatever unreplicated fields the game puts on it.
- Every entity has `entity.transform`. It is an identifiable immutable no-op for a
  non-spatial class, or the real entity transform for a class declaring the spatial
  component. The no-op's zero coordinates do **not** locate it at the world origin.
- **Entities are abstract.** They hold state and expose operations. They do not send packets,
  read sockets, or know which peers exist.

Adding and removing components on a live entity is deliberately not planned for the first
versions; see [Roadmap](Roadmap.md#open-questions).

### Physical environments and stateful parts

Maps/environments are game-declared entities or compositions of them, not special `World`
data. A root may hold content identity, pose and bounded aggregate state; an independently
interactive door, object or item is an ordinary entity with its own attributes, operations,
authority and optional body. Static decoration can remain immutable shared content.
No bundled `Door`, `Item` or gameplay-specific environment class is added. The replaceable
basic STI root provides only generic mapping/provisioning and system-contribution behavior;
see [STI world entity classes](Maps.md#extensible-sti-world-entity-classes).

Assembly membership, transform parenting, physics-space membership and lifetime ownership
are separate relationships. Declare the references and dependency policy actually needed;
do not infer cascade deletion or control grants from a parent/root reference. A detached
item can survive its former root. Current gameplay state and removed-member tombstones
must survive snapshots without respawning pristine objects from a content template.
See [entity-backed environments](Maps.md#representing-state-and-identity) for the import,
replacement and recovery contract.

## Declaring components and classes

```lua
-- demo/shared/schema.lua: example game code, not part of the library
local sync = require("statesync")
local T = sync.types

local Stamina = sync.Component:new("Stamina")
    :attribute("stamina", T.fixed(0, 100, 0.5), { interpolate = "linear" })

local Health = sync.Component:new("Health")
    :attribute("health", T.uint8, { default = 100 })

-- optional bundled component: position, rotation, and parenting; see Transforms
local Body = sync.spatial.TransformComponent:new({ position = T.fixed(-8192, 8192, 0.05) })

local Player = sync.EntityClass:new("Player")
    :with(Body, Health, Stamina)
    :attribute("name",   T.string8, { send = "initial" })
    :attribute("ammo",   T.uint16,  { audience = "owner" })
    :attribute("cheatScore", T.float32, { audience = "server" })
```

`sync.types` is the `WireTypes` factory class; `T` is an alias for that class.
`T.fixed(...)` is a static factory method on `WireTypes`, not a standalone function.
`T.uint8` and the other predefined types are fields of that factory. See
[Codec](Codec.md#wire-types).

`sync.EntityClass:new("Player")` returns the same class table for that name within the
default schema, so server and client files can extend it without losing shared identity.
Other schemas have independent definitions; duplicate attributes and operations remain
errors. Declarations are ordered, because declaration order is the wire order.

On a client that does not load the server's declarations, the class starts with only a name
and the client's own methods. Its attributes and operations arrive with the manifest; see
[Schema](Schema.md#binding-on-the-client).

`EntityClass:extend(name, options?)` creates a named single-base entity archetype inheriting
fields, operations, components, named behaviour attachments and methods. It is the extension
path for `BasicStiWorldEntity`: override `mapObject` or `createSystems` without copying its entire
implementation. Derived definitions are fixed before freeze; inherited field/operation
collisions or incompatible redeclarations fail compilation. Runtime bindings retain the
base method contract and per-world identity, not mutable state on shared definitions.
All game classes, including mapping targets and root subclasses, must be present in the
server's constructor-captured registry; content never registers classes at runtime.
Declare `:behaviour(name, BehaviourClass, options)` before that capture. Explicit
`:replaceBehaviour(...)` replaces an inherited attachment in its existing position; it
does not permit runtime composition changes or implicit duplicate-name overrides.
Client presentation attachments are local declarations frozen before connection binding.
See [behaviour declarations](Behaviours.md#declarations-and-apis).

## Attributes

| Option | Values | Default | Meaning |
| --- | --- | --- | --- |
| type | any wire type | required | See [Codec](Codec.md#wire-types) |
| `default` | value | type's zero value | Initial value for new entities |
| `audience` | `"all"`, `"owner"`, `"others"`, `"server"` | `"all"` | Who receives it. `"server"` attributes never reach clients but are included in zone handoffs and persistence captures. |
| `send` | `"onChange"`, `"initial"` | `"onChange"` | `"initial"` values are sent with the spawn only |
| `rate` | updates per second | class rate | Upper bound on how often this attribute is sent |
| `offscreenRate` | positive updates per second or `"normal"` | 50% of normal rate | Overrides the default off-screen cap for `onChange` state; `"normal"` disables that reduction. See [Replication](Replication.md#viewport-aware-attribute-rates). |
| `ratePolicy` | `AttributeRatePolicy` instance | viewport policy | Replaces the default attribute scheduling policy; cannot be combined with `offscreenRate`. |
| `interpolate` | `"none"`, `"linear"`, `"angle"`, `Interpolator` instance | `"none"` | Presentation hint for mirrors; see [Replication](Replication.md#interpolation) |
| `predicted` | boolean | `false` | A controller whose grant includes it may write local prediction when enabled; never an authoritative client write. See [Entity control](Control.md). |
| `dependency` | boolean | `false` | `entity` references only: the referenced entity is kept in scope with this one, spawns before it on mirrors, and is not sent less often |
| `frame` | attribute name | none | Interpolated attributes only: a change to the named attribute starts a new interpolation segment instead of blending |

Every declared attribute has a value from spawn onward; there is no wire-level "missing
attribute" state. `default` is copied/validated for each new entity, and `optional(T)` is
the only way to represent `nil` as a value. Resetting an attribute means assigning its
declared default through the normal validated setter, so it marks the field dirty when the
value changes. `send = "initial"` omits later updates by design; it is not a reset policy.

Attribute names within a class are flat: `player.health`, not `player.Health.health`. Two
components that define the same attribute name cannot be combined in one class; the schema
reports the collision when it is frozen.

### Components with behavior

A component may declare entity methods and a **world extension**: an object created once
per world that observes spawn, despawn, and attribute changes for classes including that
component. The extension is a `WorldExtension` subclass instance; it is not a
standalone callback. The bundled transform component uses one to maintain the parent
hierarchy; see [Transforms](Transforms.md).

Component method composition is not multiple inheritance. The entity's runtime class keeps
its single-inheritance base contract and resolves methods in this order:

1. The entity class's own method, including an override of an inherited base method.
2. The first matching component method, in the order passed to `:with(...)`.
3. An inherited entity base method when neither the class nor a component supplies one.

The selected method is called with the entity as `self`; the entity is not an instance of
the component. A class method therefore takes precedence over component methods, and the
first component wins when components share a method name. This method lookup rule does not
permit duplicate attribute or operation declarations: those remain schema errors.

For independent entity-scoped logic use named `Behaviour` attachments rather than composing
more competing hook methods. Behaviour methods are never inserted into this lookup order.
`entity:getBehaviour(name)` explicitly retrieves only an active local instance. A component
world extension remains one per world, while behaviour instances belong to eligible entity
activations; neither replaces bulk systems or implicitly subscribes network events.

## Entities at run time

```lua
-- server
local player = world:spawn(Player, { name = "Ana", x = 120, y = 80 }, { owner = peer })

player.health = player.health - 10      -- replicated: marks the attribute dirty
player.lastHitBy = attacker             -- not an attribute: a plain local field
world:despawn(player)
```

An entity is a Lua table whose metatable is generated for its class **and its world**. Reads
and writes resolve as follows.

An avatar entity is distinct from optional [game-defined session state](SessionState.md):
the latter belongs to a peer session and does not despawn when the avatar changes worlds.

| Access | Resolution |
| --- | --- |
| `entity.id`, `.class`, `.world`, `.owner`, `.transform` | Built-in fields; `.transform` is always present, including for non-spatial entities. |
| `entity:getBehaviour(name)` | Active named local behaviour or `nil, reason`; lookup never constructs/ticks it. Presentation bindings use restricted read-only entity/context views. See [Behaviours](Behaviours.md). |
| A field the game set that is not an attribute | Stored on the entity table; never replicated |
| An attribute | Read from, or written to, the class's column store |
| An operation this side sends | A per-world binding object with a class-defined `__call` method, not a standalone function; see [Operations](Operations.md). |
| An ordinary method | The class's own method, the first matching component method, or an inherited entity base method, in that order. |

Writes to attributes are checked against the entity's **role**:

| Role | Where | Attribute writes |
| --- | --- | --- |
| `authority` | The server or zone that manages the entity, meaning it runs its updates | Allowed; mark the attribute dirty when the value changes |
| `owner` | A client associated as owner for audiences and lifecycle | No authority. Local prediction requires an independent current control grant and an included `predicted` attribute. |
| `observer` | A client that is not the owner | No authority. Local prediction is allowed only with an independent current control grant and an included `predicted` attribute. |
| `ghost` | A zone holding a replica of an entity that another zone manages | Rejected |
| `local` | A world with no network attached | Allowed |

A rejected property write raises a typed programmer-facing error in every build; it is
never ignored in release mode. Code that needs a recoverable runtime outcome uses
`entity:setAttribute(name, value) -> Result`. Assigning to an operation name or a reserved
member is always a declaration/programmer error.

Use `entity.transform:isNoop()` before treating an entity as spatial. The no-op cannot
be parented or made into a physics body; explicit attempted mutations fail without
changing state. Spatial transforms are independent of whether the entity is stationary,
moving, parented, or attached to a physics body. See [Transforms](Transforms.md) and
[Physics](Physics.md).

The owner association is not the server's simulation authority or a control grant. A
session may control multiple entities without owning them; see [Entity control](Control.md).

Every attribute write is validated against the attribute's wire type before it reaches the
column: the Lua type, the range, the length, and, for numbers, that the value is finite. A
value that could not be encoded is refused at the write, where the mistake is, instead of
failing later in every packet that carries the entity. NaN and infinity are refused in every
role, so they can never enter replicated state.

Composite attributes (`struct` and `array`) are values, not mutable aliases into the column
store. Read them through an immutable value view and replace the whole attribute through its
setter to record a change. Mutating a nested table in place is rejected; it cannot bypass
validation, dirty tracking, transaction staging, or revision capture. This preserves the
no-op fast path for unchanged scalar writes and makes a composite update one atomic
attribute revision.

| Method | Result |
| --- | --- |
| `entity:setAttribute(name, value)` | Validates role, type and bounds; returns `Result` with `ok` or a stable failure code. |
| `entity:resetAttribute(name)` | Assigns the declaration's validated default through `setAttribute`; returns `unknown_attribute` or the setter result on failure. |

In a cluster an entity's role can change while it lives: `ghost` to `authority` when a zone
takes it over, and back when it is handed off. Replicated attributes and required identity,
membership, ownership, and durable metadata travel; plain Lua fields stay behind. Game
state that must survive belongs in attributes (use the `server` audience for values clients
must not see); see [Cluster failover](ClusterFailover.md#what-survives-a-takeover).

An entity belongs to exactly one registered world. An authorized transfer preserves its
stable identity and managed attributes while atomically changing its world membership and
per-world indexes; it does not by itself change the managing zone. See
[Worlds](Worlds.md) for handles, dependencies, client switches, and crash guarantees.

## Storage

Each class stores its entities as rows in per-attribute arrays. Iteration touches dense
arrays instead of chasing one table per entity, and a state capture is a walk over columns.
`world:each` visits the live dense-store order, not a stable identity order. The order is
stable for one uninterrupted iteration; deferred removals keep rows from moving under that
iterator, but swap-removal and later spawns may change order between iterations. Game logic
that needs deterministic ordering must use an explicit stable key in its own system. The
library does not promise deterministic replay merely because system phases are ordered.

```text
   EntityStore for class "Player" (three live entities)

   row          1          2          3        dense; swap-removed on despawn
            +----------+----------+----------+
   netId    |    12    |     7    |    31    |
            +----------+----------+----------+
   x        |  100.05  |  220.00  |   64.50  |   one array per attribute slot
   y        |   40.00  |   12.25  |  300.10  |
   health   |    100   |     35   |     80   |
   name     |  "Ana"   |  "Bo"    |  "Cy"    |
            +----------+----------+----------+
   dirty    |  0b0001  |  0b0000  |  0b0110  |   change mask: one bit per slot
            +----------+----------+----------+
```

- Change masks are 32-bit words; a class may use several, up to the schema's attribute limit.
- Numeric columns may be backed by FFI arrays where that measurably helps; the store hides
  the choice.
- Mirrors on the client keep two versions of interpolated columns: the latest received value
  and the presented value sampled for the current render time.

## Change tracking

Owner/visibility mutation is not just another dirty bit (R037). Clustered changes that
narrow audiences participate in the [exposure gate](Worlds.md#visibility-revisions-and-owner-audience-changes)
and reserve their metadata before commit. Atomic scopes without that supported participant
fail before mutation. Payloads and cached mirror data use the decided exposure revision;
an eventual ghost's old `owner` cannot authorize newly private values.

Reserve behaviour/logger/lifecycle observation and required tombstone capacity with the
spawn/despawn plan (R040/R092). Logical death may precede physical retirement in game state,
but full retention queues cannot be bypassed by discarding admitted historical obligations.

```text
   player.health = 90
        |
        v
   entity setter:     value differs?  --no-->  done
        | yes
        v
   column[slot][row] = 90
   dirty[row] |= bit(slot)
   first change this tick?  --yes-->  ChangeTracker.list += entity
```

At the end of a tick the replication layer reads the tracker, folds each entity's mask into
the pending mask of every peer that has it in scope, and clears the tracker. An entity that
does not change costs nothing per tick. See [Replication](Replication.md).

## World API

`World:new(...)` is a class constructor. The other methods below belong to a `World`
instance named `world`; none is a standalone function. `world.events` is a field holding
the world's event emitter, not a method.

| Method | Description |
| --- | --- |
| `World:new({ schema = schema, behaviourServices = services })` | Low-level map-free world construction; retains the frozen schema until disposal, with optional bounded borrowed class-instance dependencies for behaviours. Server provisions its constructor-declared worlds/roots; Client creates only authorized mirrors. |
| `world:spawn(class, values?, options?)` | Creates an entity. The implemented local world requires a class from its own schema. Target options: `owner`, `group`, `dormant`. Authority only. Returns the entity, or nil and a reason on refusal. |
| `world:despawn(entity, reason?)` | Destroys an entity. Authority only. |
| `world:get(netId)` | Returns the entity or nil. |
| `world:each(classOrComponent)` | Returns a callable iterator object over entities of a class, or of every class that includes a component. |
| `world:count(classOrComponent)` | Number of live entities. |
| `world:addSystem(system)`, `world:removeSystem(handle)` | Registers a system for a phase, or removes it. |
| `world:update(dt)` | Runs systems for one tick. Called by `Server` and `Client`. |
| `world:capture(options?)` | Initiates an incremental, revision-consistent capture; returns an admission `Result` containing a completion handle, whose terminal result contains the bytes. |
| `world:restore(bytes)` | Initiates incremental staged validation/restore and returns an admission `Result` containing a completion handle. A damaged or mismatched capture fails the handle and leaves the world unchanged. Provisioned server worlds additionally coordinate root pins/registration metadata through the registry owner. |
| `world:atomic(command)` | Executes an `AtomicCommand` instance, staging bounded managed changes and committing all or none; see [Atomic state changes](Transactions.md). |
| `world.events` | Event emitter for `spawned`, `despawned`, and `ownerChanged`. |

`server.worlds` owns the registry and `server.worlds:transfer(...)` starts transfers;
`server.world` remains the default world for existing one-world usage.

### Transactional mutations

Ordinary attribute setters keep their immediate-write behavior. Inside `world:atomic` or an
atomic operation, reads see staged writes and hooks, dirty masks, spawns, despawns, ownership,
and outbound operations are held until commit. A command error discards that scope without
changing the committed world. Plain Lua fields and external I/O are not covered.

The world exposes a generic mutation scope and commit gate; optional durability and cluster
adapters supply journal/quorum commit without adding network dependencies to `world/`.
Reserved entities reject conflicting updates with `transaction_busy`. Durable-protected
entities require every writer, including systems, to use that gate. Do not mix immediate
simulation writes into an entity whose critical state needs durable history.

## Entity lifetime and safe handles

Game code keeps references to entities, iterates while it changes the world, and despawns
things from inside their own handlers. All of that has to be safe.

| Situation | Behavior |
| --- | --- |
| Spawning while iterating | The new entity is appended and usable at once. An iteration already in progress does not visit it. |
| Despawning while iterating | The entity is marked dead at once: `entity:isAlive()` is false and iterators skip it. Its row is released at the end of the current system or handler, so rows never move under an iterator. |
| Despawning an entity inside its own handler or hook | Allowed. It is deferred the same way. |
| Using a handle after its entity is gone | Recoverable setters/operation calls return `entity_gone`; direct property misuse raises a typed error in every build. A stale handle can never read or write another entity's row. |
| A hook or handler that triggers itself | Nested spawn and despawn hooks are limited in depth by `Limits`. Past the limit the change is refused and reported. |
| An entity whose state cannot be encoded or applied | That entity alone is skipped and reported. The rest of the packet and the tick continue. It is retried after its next change; see [Resilience](Resilience.md#failure-catalog). |
| A hook that raises | Contained; the spawn or despawn still completes. |

`despawned` and `onDespawn` run while the entity's attributes can still be read, and before
its row is released. Separately, bounded tombstones and immutable, admitted
[entity-associated events](Events.md#entity-associated-events-after-despawn) may outlive
the live row. The planned `entity:identity()` captures its stable identity and current
world-instance id while live. Neither it nor a tombstone makes a dead handle usable or
permits stale operations.

## Systems

A system is an instance of a `System` subclass with a phase and an overridden `update`
method. The scheduler is intentionally small: ordered phases, no dependency solver. Systems
within one phase run in registration order; removal and re-registration gives a system a new
position. This tie-break is deterministic and is part of the local simulation contract.

This is the **world-scoped** base. A distinct `ServerSystem:update(server, dt)` runs once
per server fixed tick in `beforeWorlds`/`afterWorlds`, not once per World. Configured STI
roots can supply world systems through `createSystems(context)`, with root-owned registration
and cleanup. See [Systems](Systems.md) for all scopes, constructor options and exact ordering.
Behaviours add no independent update loop. Opted-in state reactions run in one ordinary
runtime-owned dispatch system; continuous work remains a normal explicitly phased system.

```lua
local MovementSystem = sync.Class.define("MovementSystem", sync.System)

function MovementSystem:update(world, dt)
    for entity in world:each(Body) do
        entity.x = entity.x + (entity.vx or 0) * dt
    end
end

world:addSystem(MovementSystem:new({ name = "movement", phase = "simulate" }))
```

| Side | Phases, in order |
| --- | --- |
| Server | `input` (apply received operations and inputs), `simulate`, `postSimulate` |
| Client | `preApply`, `interpolate` (library), `predict` (optional), `present` |

## Lifecycle hooks

Hooks are ordinary methods overriding the entity base contract on the class. Each is optional.

| Method | Called when |
| --- | --- |
| `onSpawn()` | The entity exists in this world. On a mirror, its initial state is already applied. |
| `onDespawn(reason)` | The entity's local handle is destroyed or leaves a client's scope. `reason` is `"destroyed"`, `"scope"`, `"reset"`, or `"worldSwitch"`. A server world transfer uses the transfer hook instead of implying destruction. |
| `onWorldChanged(world, previous)` | The authoritative transfer committed; runs once locally after indexes and membership are updated. Recovery emits a separate notification, not repeated gameplay hooks. |
| `onAttributeChanged(name, value, previous)` | A replicated value changed on a mirror. Called after the whole update is applied, so related attributes are consistent. |
| `onOwnerChanged(owner, previous)` | Ownership moved. |
| `onRoleChanged(role, previous)` | Authority moved between zones, or prediction was enabled. |

Hooks run after the change they describe is complete, never in the middle of it. A hook that
raises is reported and does not undo the change or stop the other hooks.
Aborted scopes run no hooks. Journal replay does not repeat gameplay hooks or external
effects; recovery emits a distinct notification after restoring the committed revision.

Behaviour lifecycle is separate from entity gameplay hooks. Revoke ended activations before
game hooks, tear down old bindings, run the applicable entity hook, then bind/activate new
eligible attachments. Enablement alone emits no synthetic spawn/despawn hook. Recovery
reconstructs behaviour resources with a recovery cause without replaying gameplay creation.
Exact ordering, cleanup errors and state-reaction timing are specified in
[behaviour lifecycle](Behaviours.md#lifecycle-and-post-commit-ordering).

## Identity

- A **net id** is a small integer, dense and recycled within one zone, encoded at the
  connection profile's width. Its configured maximum is negotiated before use.
- Each net id carries a profile-width **generation** that increases on reuse. Spawn records and
  entity references include it, so a stale reference never resolves to a new entity.
- A net id is reused only after every peer that had the entity in scope has acknowledged its
  despawn or has been reset by a new baseline.
- Freed net ids are reused oldest first and never sooner than a quarantine time. A slot is
  retired before its generation would wrap; no stale reference may resolve to a new entity.
- A peer cannot hold net ids hostage. If its unacknowledged despawns keep ids from being
  reused beyond a bound, that peer is given a new baseline, which releases them.
- Net ids are meaningful within one **world epoch**. Each server start or restore begins a
  new epoch, so ids from before a crash are never confused with ids after it; see
  [Resilience](Resilience.md#checkpoints-and-warm-restart).
- Every entity also has a stable global identity allocated in standalone or clustered mode,
  unique across world and zone moves. Its allocation includes a non-reused deployment
  incarnation and creator identity; see [Worlds](Worlds.md#identity-storage-and-lifetimes).

## Capturing state

"Easy to snapshot" is a property of the storage: all replicated state of a class lives in its
columns, and one compiled `StateCodec` object per class reads and writes them.

| Capture | Contents | Used for |
| --- | --- | --- |
| Spawn record | One entity, attributes filtered by audience | Scope enter |
| Baseline | Every entity in a peer's scope, filtered by audience | Join, reconnect, redirect |
| Full capture | Every entity and every attribute, including `server` audience | Zone handoff, checkpoints, replay keyframes |
| Backup batch | Every change in a slot for a span of ticks, applied as a whole | Backup replicas in a cluster; see [Cluster failover](ClusterFailover.md) |
| History frame | Selected attributes per tick in a ring buffer | Lag compensation, interpolation |

## Using another ECS

A game that already has an ECS does not need to move its data. It can declare thin entity
classes for the networked part of each object, keep the synced entity as a component of its
own entity, and copy between the two in a system. The world layer does not need to be the
game's only store.
