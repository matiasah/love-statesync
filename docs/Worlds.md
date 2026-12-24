# Multiple worlds and entity transfers

> **Status: implemented for the standalone release profile.** Examples are game/demo code, not bundled entities or maps.
> Bounded `World`, `EntityStore`, `Entity`, `System`, and `OperationRouter` local runtime
> owners exist, plus phased systems, behaviour contexts, control grants and atomic mutation
> scopes. Replication, cluster authority, world transfers and optional STI/native integrations remain separate.

A server can host multiple isolated **world instances**: logical simulation and access
namespaces, not physical maps. A game may isolate an exterior and an interior, or keep
several environments in the same namespace. An entity belongs to exactly
one world at a time. Each client session has exactly one active world; its entity state and
entity operations are restricted to that world. A cluster still replicates every world's entities
to every participating game server, regardless of the clients' worlds.

Multiple authorized sessions on one connection may have different active worlds, with
separate mirrors and scoped APIs; see [Multiple sessions](MultiSession.md).
Worlds have no current map, map loader, content identity, terrain physics or map-derived
dimensions. A single standalone server with one empty or populated default world remains
valid; spatial components, physics, clustering and the STI importer remain optional.

## Components

```text
                         Server / cluster
                                |
                         WorldRegistry
                     /          |          \
                    v           v           v
                World A      World B      World C
                entities     entities     entities
                  |              |             |
                  +--------------+-------------+
                                 |
                  WorldTransferCoordinator
                                 |
              +------------------+------------------+
              |                                     |
        client replication                   cluster replication
     active world + interest              all worlds, all entities
              |                                     |
        client mirror                        every game server
```

World identity and zone identity are independent: a world is a logical simulation namespace;
a zone is a server participating in a cluster. Any zone may manage entities in multiple
worlds, and a world may contain entities managed by multiple zones.

## Physical environments are entities

Game-defined environment roots and independently stateful parts are ordinary entities.
A world can contain zero, one or many such roots, including several instances of the same
immutable content. Doors, containers, items and mutable geometry use declared entity state
and operations; they are not fields on a world map object. Local render/native resources
are reconstructed through explicit adapters. See
[entity-backed environments](Maps.md#model-and-ownership) for composition and lifecycle.

Changing an environment, entering a building, or moving into an anchored physics space
does not inherently require a world transfer. Use a world switch only when the game
intends to change its logical simulation/isolation namespace. Environment replacement
must not destroy unrelated entities, reset the world epoch or alter a session's assignment.
World-scoped asset catalogs remain generic authorization/admission scopes, not ownership
of a physical map. World join readiness does not promise that every optional per-entity
presenter has loaded; required content and game readiness follow [Assets](Assets.md).

An optional entity-anchored [physics space](Physics.md) is a separate native simulation
inside one synchronized world, not another world instance. Space changes alone do not
switch a session's active world; cross-world moves must coordinate physics dependencies
with the world transfer's commit and exposure barriers.

## Construction-time world configuration

`Server:new` receives the complete set of initial world configurations and entity classes.
Construction validates and snapshots bounded local configuration; actual provisioning runs
asynchronously in `start`/`update`. A server with omitted `worlds` configures one world named
`default` with `BasicStiWorldEntity` as its designated bootstrap entity class. It does not
load an STI file, create native physics or start networking in the constructor.

| Constructor option | Contract |
| --- | --- |
| `entityClasses = { ... }` | Ordered explicit entity-definition registry. Include every custom root and every class any object mapping may return. Missing/duplicate/conflicting definitions fail configuration. |
| `schema = schema` without `entityClasses` | Snapshot the schema's already declared entity definitions at construction, preserving the existing schema-oriented API. It is not permission to register classes later. |
| Neither registry option | Snapshot the default schema's currently declared entities and install the standard default root definition when needed. No implicit discovery from STI content is allowed. |
| `worlds = { ... }` | Nonempty ordered configuration list. Each entry has a unique nonempty `name`, an explicit `worldEntity.class` deriving from `StiWorldEntity`, optional immutable root values/content/mapping configuration and optional world `systems`. |
| `defaultWorld = name` | Select a configured world's key as `server.world`; if omitted use the first entry. Invalid keys fail, not fallback. |
| `systems = { ... }` | Server-wide `ServerSystem` instances, separate from each world's systems and root contributions; see [Systems](Systems.md). |
| `stiImporter = importer` | Optional injected `StiAdapter` instance for entries declaring `worldEntity.content = { id = ..., revision = ... }`. No importer/content is needed for an empty root; missing required capabilities fail startup explicitly. |

With an explicit `entityClasses` list, a supplied `schema` owns those definitions and the
other service/event declarations; it cannot silently expand the entity allowlist. Include
the selected basic class explicitly for an explicitly configured world. Only the omitted-
worlds preset inserts its standard default class automatically. Resolve root inheritance,
components, mapping targets and required schema declarations before freeze; borrowed
configuration tables are copied into immutable bounded descriptors, not read live later.

An entry's `name` is a stable configuration key, not its globally allocated world-instance id
or a map filename. Each configured world gets one distinct root instance even when two
entries use the same class/content. Extra ordinary environment entities remain allowed;
the designated root is only the bootstrap/configuration anchor.

```lua
-- Game definitions exist before construction; no runtime content may add classes.
local server = sync.Server:new({
    entityClasses = { OutdoorWorld, InteriorWorld, Door, Item, Player },
    worlds = {
        {
            name = "outside",
            worldEntity = { class = OutdoorWorld, mapping = outdoorMapping },
            systems = { outdoorSystem },
        },
        {
            name = "inside",
            worldEntity = { class = InteriorWorld, mapping = indoorMapping },
            systems = { indoorSystem },
        },
    },
    defaultWorld = "outside",
    systems = { serverAdmissionSystem },
})
```

The root classes derive from the [extensible STI entity contract](Maps.md#extensible-sti-world-entity-classes).
System/mapping instances are game-provided, with distinct ownership per world. Invalid
classes, targets, phases, shared system instances or world keys fail before admission.

Each world configuration may additionally supply bounded
`behaviourServices = { name = instance, ... }`: borrowed game-owned class instances for its
local behaviour contexts. These dependencies are not serialized state and are not loaded
from content. Server/client views bind separate service maps and activation owners; see
[behaviour dependency injection](Behaviours.md#context-and-dependency-injection).

### Provisioning, recovery and lifecycle

1. Capture the registry/configurations at construction. Bound world count, configuration
   bytes, mapping entries and system registrations. Reject invalid local configuration
   through the existing precise programmer-facing error path.
2. `start` compiles/freezes the captured definitions, validates capabilities and reserves
   world/root/system capacity. No gameplay admission opens yet.
3. Allocate registered worlds in constructor order. Stage their designated root entities
   and root-contributed systems. With no source content, a basic empty root is a valid ready
   environment; with required startup content, complete the authorized bounded import.
4. Publish supported root/entity/system activation at safe boundaries. Fresh-start success
   requires every configured initial world and its required systems/content ready.
   One failure fails the startup handle and admission remains closed; drain staged owned
   resources, report cleanup failures and never run a half-configured service as ready.
5. On recovery, validate configuration keys, root classes/schema and retained content
   revisions against checkpoint metadata. Adopt restored root/member identities and rebuild
   fresh system/resource instances without rerunning gameplay object spawning. Persisted
   retirement records keep intentionally destroyed configuration keys retired; do not
   recreate them as fresh worlds/roots merely because the constructor still lists them.
   Every non-retired configured world must satisfy recovery readiness before admission.

`server.worlds:get(nameOrId)` and `server.worlds:root(world)` return the local handle, or
`nil` with a stable unavailable/unknown reason while absent/pending/retired. They become
usable when their provisioning stage succeeds; `server.world` is the configured default,
not whichever root loads first. Lookup cannot substitute another world.

Cluster bootstrap commits the configured-key-to-world/root identity assignments once.
Joining/recovering zones adopt that directory and restored entities; they do not each
spawn another default root. Peers must match the configuration compatibility digest over
ordered world keys, root class/schema identities, mapping descriptors, required content
revisions and stable system names/phases/application versions. Do not hash Lua addresses
or claim that a digest proves arbitrary method behavior equal; deployments pin compatible
application builds. Reject mismatches before readiness or root-system activation.

The same application compatibility check includes server behaviour attachment keys/order,
roles, immutable configuration, component requirements and class semantic versions.
Restore rebinds fresh local behaviour instances after committed state is installed;
instances, service objects and listener handles are never checkpoint contents. Required
activation failure blocks readiness, and world retirement revokes all affected owners
before cleanup. See [behaviour lifecycle](Behaviours.md#lifecycle-and-post-commit-ordering).

The initial supported policy is a **construction-fixed world set**. This supersedes the
earlier public `server.worlds:create(options)` sketch: there is no runtime creation of an
undeclared world/configuration or root class. Runtime procedural environments can still
spawn as ordinary registered entities inside configured worlds. Dynamic world-instance
factories would require a separately designed bounded template/admission/recovery contract;
they are not implicitly supplied here.

World retirement still uses `destroy` after resolving peers/entities/resources. Its
designated root cannot be transferred or ordinarily despawned while that world is live:
return `world_root_pinned`. Controlled world teardown releases the pin, retires owned
systems/resources and then destroys the root. Environment **content** reload keeps the
same designated entity/class; changing its class is a new constructor configuration and
requires explicit restart/recovery migration, not live class mutation. Cluster zone handoff
can change root management without changing world membership or its provisioning identity.

Restoring an individual provisioned world must coordinate its designated-root association,
pins and contributed registrations through that same registry owner. A raw state install
cannot silently replace a pinned root or leave systems bound to an obsolete handle.
Snapshots lacking compatible provisioning metadata fail this composed restore explicitly;
low-level unprovisioned Worlds retain their map-free capture/restore contract. Retired keys
remain reserved for this server lifetime; reusing one needs an explicit new configuration/
recovery migration rather than a hidden runtime creation path.

## API sketch

```lua
-- Demo game code; both worlds were configured before server:start().
local exterior = server.world
local interior = server.worlds:get("inside")
local handle = server.worlds:transfer(entity, interior, {
    placement = { x = 5, y = 8 },  -- interpreted by the game's placement adapter
})

-- Transfer is asynchronous; committed is not the same as client presentation ready.
local TransferObserver = sync.Class.define("TransferObserver", sync.CompletionObserver)
function TransferObserver:onComplete(result)
    if not result.ok then self.reporter:reportTransferFailure(result) end
end
handle:onComplete(TransferObserver:new({ reporter = reporter }))
```

| API | Planned contract |
| --- | --- |
| `server.world` | The default world, retained for one-world games. |
| `Server:new({ joinWorldPolicy = policy })` | Optionally supply a `JoinWorldPolicy` instance; otherwise use `DefaultJoinWorldPolicy`, which chooses `server.world`. |
| `server:setJoinWorldPolicy(policy)`, `server:getJoinWorldPolicy()` | Replace or inspect the strategy for new selections; the setter returns a `Result` and rejects an invalid policy without replacing it. Existing requests keep their original policy. |
| `server.worlds:get(nameOrId)`, `server.worlds:each()` | Look up or enumerate configured/provisioned world instances; enumeration follows constructor order. |
| `server.worlds:root(world)` | Return the designated provisioned STI world entity or `nil, reason` while unavailable; this is a registry association, not `World.map`. |
| `server.worlds:transfer(entity, destination, options?)` | Request an authorized transfer; return a handle with status and a terminal result. |
| `server.worlds:destroy(world, options?)` | Return an admission `Result` with a bounded teardown handle. Refuse unresolved peers, external references or live non-root entities. After dependents are resolved, controlled teardown releases the designated-root pin, removes owned systems/resources and retires the root last; persist its configuration-key retirement. |
| `entity.world`, `world.id` | Current world handle and globally unique, non-reused world-instance identity. |
| `peer.world`, `localSession.world` | The session's assigned world and its client mirror. `client.world` is a single-session alias only; the mirror is `nil` before initial installation and while a committed switch is synchronizing. |
| `handle:status()`, `handle:onComplete(observer)` | Transfer state/result and `CompletionObserver` registration; repeating a request id returns the same in-flight or recorded outcome within its declared retention boundary. |

Neither ownership nor control of a transferred entity automatically moves the session.
The server explicitly requests a session world switch when desired; a session may control
multiple entities, but cannot address any outside its active world. Clients cannot choose
a destination or change world by forging an identifier. See
[Entity control](Control.md#worlds-scope-and-cameras).

## Initial join world

The server owns a swappable `JoinWorldPolicy` strategy. It selects the initial world for a
new authenticated session before its initial baseline. The built-in
`DefaultJoinWorldPolicy` selects `server.world`, so a single-world game needs no
configuration. The policy is server-side authority, not a client-provided world id.

```text
 authenticator accepts -> policy selects -> required assets -> filtered baseline -> joined
                              |
                              +-> reject / timeout / cancellation
```

| API | Planned contract |
| --- | --- |
| `JoinWorldPolicy:select(request)` | Override this bounded, non-blocking class method. Call `accept`, `reject`, or `defer` before returning; do not wait for external work. |
| `request.identity`, `request.peer`, `request.defaultWorld` | Identity returned by the configured authenticator, its server-side peer and the default world. `peer.world` is `nil` until the initial assignment commits. |
| `request:getWorld(worldId)` | Return a currently registered world by stable id, or `nil`; this local lookup does not select or authorize it. |
| `request:accept(world)` | Validate and submit a registered, live, joinable world handle; return an admission `Result`, not proof the client joined. An invalid selection fails the join explicitly, without falling back to the default. |
| `request:reject(reason)` | Reject the join with a bounded reason and return a `Result`. |
| `request:defer()` | Keep the request pending for an async service and return a `Result`; a later observer may call `accept` or `reject` before its deadline. |

For example, a game may configure a policy for an existing world:

```lua
local sync = require("statesync")
local JoinSpecificWorld = sync.Class.define("JoinSpecificWorld", sync.JoinWorldPolicy)

function JoinSpecificWorld:new(options)
    assert(options and options.worldId, "worldId is required")
    return setmetatable({ worldId = options.worldId }, self)
end

function JoinSpecificWorld:select(request)
    local world = request:getWorld(self.worldId)
    if not world then
        return request:reject("world_unavailable")
    end
    return request:accept(world)
end

-- destination is a registered world supplied by the game.
local result = server:setJoinWorldPolicy(JoinSpecificWorld:new({ worldId = destination.id }))
assert(result.ok, result.error)
```

The server invokes the policy after the configured authenticator accepts and before initial
baseline generation. Identity is only as trustworthy as that authenticator: an accept-all
policy does not verify claims. The policy may use verified identity and server-owned game
data; client-provided hints are untrusted and do not authorize a world. A joinable world is
registered, live and ready on the serving server and passes any configured admission
restrictions; the policy's decision does not create a separate ACL. Invalid, removed,
unavailable or unauthorized worlds, policy errors, missing decisions, and expired requests
fail the join explicitly.
Revalidate the selected world and access before assigning it and before baseline exposure.
An accepted assignment holds the necessary world reference until the join completes or
is cancelled; `destroy` must respect it. In a cluster the serving zone must be ready and
the assignment must obey current authoritative session and world state, not just a stale
local replica.

Bound concurrent pending requests, policy generations, per-update work and the selection
deadline within the overall join deadline. A disconnect or shutdown cancels outstanding
requests; late replies return an explicit failure and cannot change the session. A policy
swap affects only new requests; pending requests retain their original policy. Policy
configuration must not be mutated while installed or retained; replace the instance instead.
If retaining another generation would exceed the bound, the setter returns `busy` without
replacing it.
Policy methods and deferred completions follow [Non-blocking execution](NonBlocking.md).
Only one decision is accepted per request. An immediate decision is staged until
`select` returns normally; if the method raises, reject the join and report the error.
Deferred completions are applied on the server owner update, never directly from a worker;
duplicate or late decisions fail explicitly.

On successful assignment, the server sends the selected world identity/epoch and, when
enabled, synchronizes applicable server-wide and world-specific [required assets](Assets.md).
It then sends an initial baseline filtered by world, interest, audience and authorization. The client installs that
baseline before the server marks the session joined; concurrent changes are retained for
catch-up. Check authorization when serializing and before sending staged baseline chunks;
on a relevant revocation, discard unsent chunks and fail or restart the baseline. Bytes
already sent cannot be recalled. This is not a copy of server-only attributes, arbitrary
Lua fields or physics objects. Game-owned world-level data not represented by replicated entities needs
its own declared service or event contract; it is not implicitly synchronized. See
[Replication](Replication.md#baseline).

Resume, identity-based adoption of a detached session, and redirect restore an already
committed session world/epoch and do not rerun selection or reset it to the default.
If a disconnected attempt never committed an initial assignment, a subsequent attempt may
invoke the policy again. A new session selects anew.

## Identity, storage, and lifetimes

- Each world has an immutable instance id, including a deployment/cluster incarnation and a
  unique allocation; recreating a world gets a new id regardless of its entities/content.
  Creating another environment in a live world allocates entity identities, not a new world id.
  Recovery restores an existing id; an explicit disaster-recovery fork gets a new
  incarnation. Registry, allocations, and entity membership are checkpointed.
- An optional negotiated compact world reference is only a connection-local encoding of
  that stable identity. Its binding is acknowledged before use and is not reused within
  the connection; reaching its lifetime cap is reported, not aliased to another world.
- An entity keeps its stable identity through a transfer; its world membership revision
  increases. Allocate a stable id for standalone use too, so adopting a cluster never
  changes game-visible identity. Net ids and generations remain connection/zone-local
  routing handles, never global identities or authority proofs.
- World-local stores, indexes, systems, interest grids, and snapshots are separate. A world
  must not iterate or tick another world's entities. Transfers run at a safe tick boundary,
  so an entity is never updated by both world schedulers for one transfer.
- A multi-world checkpoint captures the registry, allocations, session switch epochs, and
  every world's membership/state at one coherent transfer boundary. Snapshot one immutable
  revision or block transfer commits during capture; independently timed world snapshots may
  duplicate or lose a moving entity. Strict recovery also replays committed transfer records.
- On the same Lua state, entity handles resolve via stable identity/indirection and remain
  usable after a successful transfer; a spatial entity keeps its transform handle and
  `entity.world` and per-world bindings change together.
  Despawn still invalidates handles. Remote processes and clients use their own handles;
  departing a client scope invalidates its old mirror, even when the stable id later returns.
- Replicated attributes, stable identity, ownership, and declared dependency links transfer.
  Plain Lua fields, closures, timers, third-party ECS data, and side effects are not
  serialized. Local transfers may retain plain fields on the same handle, but a game must not
  rely on that for cross-process moves or recovery. Rebuild transient state in transfer hooks.
- References and transform parents cannot silently point into a different world. Before
  transfer, the game must either include the whole parent/dependency group, explicitly
  detach/clear links using a validated policy, or fail with `cross_world_dependency`.
  Group transfer preserves internal links and validates limits and cycles. Destination
  coordinates are explicit game input; old-world coordinates are never assumed equivalent.
- Environment composition uses those same rules: a root is not permission to move or
  despawn every entity once imported with it. Validate current membership and required
  dependency closure, including physics anchors/joints and surviving or detached items.
  Content files remain in their explicitly authorized catalog scopes; world transfer does
  not automatically republish them in the destination.
- A transferred physics-bound entity retains its binding and compatible body/fixture
  semantics, subject to ownership and backend capabilities. A move staying in one native
  physics world preserves the native body where safe; a different native world requires
  reconstruction, not an imaginary native-world reassignment. Preserve an entire native
  physics space only when its full dependency closure can move safely together; otherwise
  reconstruct or fail before commit. Report whether native handles changed. See
  [Physics transfers](Physics.md#space-transfer-and-synchronized-world-transfer).

## Transfer protocol and guarantees

A world move changes membership; a zone handoff changes which server manages updates. They
are distinct. Initial transfers retain the current entity management slot, even if a spatial
partitioner would later choose a different slot. A separate normal handoff/repartition may
follow after the world move commits. A same-world door crossing needs no world move at all;
an actual namespace switch avoids an implicit second manager during its commit.

On one server, the registry's transfer coordinator uses a local multi-world commit boundary:
it reserves both stores and applies one sealed membership change across them without
yielding or invoking user methods. `world:atomic` alone is scoped to one world; it does not
silently provide this multi-world guarantee. The coordinator uses the generic commit gate,
with no networking dependency inside `world/`.

```text
  request -> validate -> reserve source + destination -> commit membership
                                     |                         |
                                     v                         v
                               reject / abort          notify and replicate
                                                               |
                                                   optional client world switch
```

1. Validate source membership revision, destination existence/capacity, permissions,
   placement, group closure, reserved entities, and the request key. Reserve storage and
   outbound work before removing anything. A conflicting move returns `busy` or the
   existing outcome for the same key; no partial group is exposed.
   In a cluster, complete the replica exposure barrier below before committing.
2. The authoritative manager stages membership, placement, links, physics dependencies
   and ownership in one
   non-yielding local mutation boundary. At commit it removes source indexes, installs
   destination indexes, updates membership revision and scheduling, and publishes one
   transfer revision. Observers see source or destination, never both. A precommit error
   leaves the source intact. Hooks and replication run only after commit.
3. Ordinary transfer success is an in-memory commit, not a crash-durable receipt. Protected
   entities instead require their existing journal/commit gate to atomically record
   membership, state, and request outcome; quorum profiles require their data quorum.
   On recovery, replay membership before admitting updates. A timeout is pending/unknown.
4. If a grouped transfer spans different management slots, require the optional durable
   cross-slot transaction protocol, including staged source removal and destination
   insertion under one membership decision, or reject before changing anything with
   `consistency_unavailable`. Never emulate atomicity by chaining ordinary remote calls.
   Reservations, placement, and new membership are prepared on every participant. The
   transfer succeeds only after the durable decision is applied to all participants.
5. Same-key retries are deduplicated against the live ledger or, for durable transfers,
   the durable request ledger. The key binds source, destination, group, placement, and
   expected membership revision. A different payload with the same key is rejected.
   Timeout never causes a second transfer or implies an abort.

A later manager handoff follows the existing committed grant/fencing protocol. Ordinary
asynchronous backups can lose changes after their last applied backup point on failure;
strict durability is opt-in. A full replica on every server is not itself a durable data
quorum or permission to promote that replica.

## Client world switching and isolation

Client-side `client.world` references in this section denote the single-session alias;
multi-session code uses the corresponding `localSession.world`. A switch and its progress,
assets, input gate and mirror invalidation affect only that session.

The server is authoritative for the active world. Client replication first intersects
the active-world boundary with normal interest, audience, and authorization filters.
Server-side entity operations are accepted only when the authenticated session's current
world and the target's current world match, with ownership/permission checks applied too.
Predicted inputs carry the same world and membership epoch and are rejected when stale.
Service operations and explicitly authorized typed events are not entity replication;
their scopes are separately declared and never bypass entity-state authorization.

For a transfer explicitly coupled to a session switch, close the session's old-world entity
admission gate before committing the move. Close or fence affected managers' control gates
as required by [Entity control](Control.md#worlds-scope-and-cameras). The authoritative
transfer record commits the destination and new session switch epoch with the selected
entity's membership. Suspend or revoke grants that do not remain valid and revalidate
destination grants before admitting input. Session-routing replicas cache this state; they
are not authorized to reopen an old epoch and must revalidate with the current authority.
If the required session gate cannot be reserved, reject before
commit. After the authoritative commit:

1. Publish the committed per-session monotonic world-switch epoch. A transition is pending;
   do not activate both worlds concurrently.
2. Notify the client of the authorized destination/epoch and applicable required asset
   bundle. Invalidate old-world mirrors, interpolation and prediction, and set
   `client.world` to `nil` while synchronizing. Optional file transfer verifies applicable
   assets; the game controls loading. The authoritative entity remains in the destination;
   reject or bound inputs under the negotiated protocol, never replay old-epoch input.
3. After applicable required assets are available, build an audience-filtered destination
   baseline at a known revision; buffer subsequent changes behind a bounded barrier.
   The client acknowledges baseline staging without exposing it. Apply authorized catch-up
   through a server-marked barrier and revalidate destination grants before activation.
   Only then atomically install the completed mirror as `client.world` and acknowledge the epoch.
   Presentation becomes ready only after this succeeds. Invalidate old-world viewport
   reports and classifications. The game must associate a camera with the destination
   world before reporting it; until then the server uses normal replication rates.
4. Tag lifecycle, state, operations, and baselines with world id and switch epoch. Drop
   delayed old-world frames before lookup/application, even when net ids were reused. The
   server rechecks world membership at actual dispatch, including forwarded calls and queued
   operations; ingress-time validation alone is insufficient during a transfer.
5. If a baseline, asset load, redirect, or acknowledgement fails, report transition failure
   and retry/reconnect to the authoritative destination; do not roll back an already
   committed world move or re-enable old-world access. Bound retries, buffers, and time.
   A newer switch supersedes older pending baselines. Reconnect recovers active world and
   epoch from the session/transfer record, not from an untrusted client claim.

No session sees another world's entities, including temporary baseline buffers; authorization
is rechecked before serialization and on scope changes. Ordinary client messages from the
wrong world fail explicitly and are counted. Old client mirrors may be destroyed on switch;
matching a stable id after a future switch does not revive stale handles.

### Headless transition policies and progress

The library has no loading screen, frame buffer, renderer or animation. A client-side
`WorldTransitionPolicy` supplies a presentation **intent** to game listeners, not permission
to change the authoritative move, retain live old-world mirrors, expose partial destination
state or bypass asset safety. The built-in default is `ClearWorldTransitionPolicy`: discard
old mirrors when the committed switch is observed and expose no active mirror until the
destination baseline is installed. This is mirror removal, not authoritative entity
destruction; the server's transferred entities retain identity and state. The game decides
what, if anything, to display during that interval. Mirror lifecycle notifications identify
the reason as a world switch, not an authoritative death or destruction; destination
mirrors are new client objects and stale source handles are not revived.

| Planned policy | Headless contract |
| --- | --- |
| `ClearWorldTransitionPolicy` | Default. Emit the `clear` intent and progress; no graphical action is performed by the library. |
| `FreezeWorldTransitionPolicy` | Emit the `freeze` intent. The game may display a previously captured frame; the library still invalidates old mirrors and does not capture or retain pixels. |
| `CrossfadeWorldTransitionPolicy` | Emit the `crossfade` intent. The game may blend its own previously captured frame with the destination after readiness; the library performs no graphics or timing. |
| `PreloadWorldTransitionPolicy` | Optional server-side preparation policy described below; prepare authorized assets before commit. It is independent of the client presentation intent. |

| API | Planned contract |
| --- | --- |
| `Client:new({ worldTransitionPolicy = policy })` | Supply a `WorldTransitionPolicy` instance; omitted uses `ClearWorldTransitionPolicy`. The instance is fixed for the lifetime of an active transition. |
| `WorldTransitionPolicy:intent(context)` | Return a bounded presentation intent using locally configured data; run on the client owner update, without blocking or changing authority. An invalid result or error is reported and uses the safe `clear` intent. |
| `Server:new({ worldTransferPreparationPolicy = policy })` | Optionally configure a server-side `WorldTransferPreparationPolicy`; the default does not preload. |
| `WorldTransferPreparationPolicy:select(request)` | Return `none`, `preload` or `reject` for an authorized transfer request without blocking. Invalid results or errors reject preparation and are reported. |
| `client:worldTransition()` | Return the latest bounded immutable progress snapshot, or `nil` before a transition. A terminal snapshot remains available until the next transition. |
| `client.events:on("worldTransitionStarted", listener)` | Register an `EventListener` for the start snapshot. |
| `client.events:on("worldTransitionProgress", listener)` | Register an `EventListener` for coalesced progress snapshots. |
| `client.events:on("worldTransitionFinished", listener)` | Register an `EventListener` for a terminal `ready`, `failed` or `superseded` snapshot. |

```lua
-- Game code; its presenter owns any UI or rendering.
local TransitionListener = sync.Class.define("TransitionListener", sync.EventListener)

function TransitionListener:onEvent(progress)
    self.presenter:updateTransition(progress)
end

local transitionListener = TransitionListener:new({ presenter = presenter })
client.events:on("worldTransitionStarted", transitionListener)
client.events:on("worldTransitionProgress", transitionListener)
client.events:on("worldTransitionFinished", transitionListener)
```

Listeners receive immutable, owned snapshots, not mutable protocol state. The game may
use a frame it already owns when the intent is `freeze` or `crossfade`; notification does
not wait for the game to capture one. No listener is required. Callbacks run during
`client:update` and must return promptly; errors are reported through the normal listener
error boundary and cannot undo a committed move. No policy or listener may wait on input,
storage or rendering. Their effects are game-owned and cannot delay security gates.

| Snapshot field | Meaning |
| --- | --- |
| `id`, `attempt`, `phaseRevision` | Local transition identifier, retry attempt and progress revision; a committed `worldEpoch` is included when known. |
| `status`, `intent` | `preparing`, `synchronizing`, `ready`, `failed` or `superseded`; client presentation intent. |
| `action` | Machine-readable current action such as `waiting_approval`, `receiving_asset`, `validating_asset`, `receiving_baseline`, `applying_baseline`, `waiting_connection` or `complete`. |
| `completed`, `total`, `unit`, `percent` | Progress for the current action in bytes or entities. `total` and `percent` are `nil` when unknown; `percent` is 0–100 only when a valid denominator is known. |
| `item` | Optional bounded current authorized asset name and item bytes/total, when applicable. It is untrusted display text; sanitize it in the game. |
| `receivedBytes`, `cachedBytes`, `verifiedBytes` | Separate bounded asset counters for the current bundle; cached bytes are not reported as newly downloaded. |
| `reason` | Explicit bounded reason on failure or supersession. |

Asset progress counts unique logical content bytes covered, not retransmitted network
bytes. For the download action, `total` is the known missing logical bytes in the pinned
bundle and `completed` counts unique new logical bytes received toward that total.
`cachedBytes` counts previously stored bytes, `receivedBytes` counts new bytes, and
`verifiedBytes` may include both after verification. For concurrent transfers,
`item` describes one active item deterministically, not every file. Entity counts cover
authorized baseline records processed or staged, not entities already exposed. Where the
protocol cannot supply an exact stable total, report an indeterminate action instead of
inventing a percentage. A zero total yields 100 only when that action completes. Do not
combine incompatible byte, entity and approval stages into a misleading overall percent.
Snapshot percentages are per action and may reset on an action, attempt or revision change;
they never imply that the whole transition is ready.

Each transition has one terminal outcome. Deliver start before progress and at most one
terminal event; progress may be coalesced under bounded dispatch budgets. Reserve bounded
lifecycle dispatch capacity separately from replaceable progress; if notification admission
fails, report it explicitly and retain the latest snapshot until the next transition. A
newer switch supersedes the previous transition, invalidates late work and starts a distinct id. Retry,
manifest change and baseline restart increment the relevant attempt or revision and never
reuse a stale percent or approval. Disconnect/reconnect reports `waiting_connection`;
after a committed switch recovery targets its authoritative destination. A `ready` event
requires the complete baseline, catch-up and applicable control-gate contract, not just
100% receipt of bytes. Scope-filter all metadata and counters.

#### Optional pre-commit asset preparation

`PreloadWorldTransitionPolicy` is an optional server-side strategy, not a graphics policy.
It is a `WorldTransferPreparationPolicy` implementation that selects `preload`. Configure
it explicitly, for example with `Server:new({ worldTransferPreparationPolicy =
sync.PreloadWorldTransitionPolicy:new() })`. Reject this configuration if required asset
transfer or provisional-scope support is unavailable; never silently skip the policy.
Before commitment the server may authorize a bounded preparation request for one destination
and offer only its applicable asset bundle. The old world remains authoritative until the
normal commit gate closes. The client applies the same local safety, approval, quarantine,
quota and verification rules; prepared bytes do not become game-readable before commit.
The server separately authorizes each provisional asset request and queued chunk against
that request's destination, session and expiration; ordinary cross-world access remains
forbidden and no destination entity baseline is exposed before commit.

Preparation progress uses the same listener snapshots with `status = "preparing"`; a
provisional id is not a committed world epoch. On client readiness the server revalidates
session, destination, permissions, bundle revision and capacity before attempting commit.
A modified client can lie about readiness, so it never grants authority. A refusal, timeout,
disconnect, revocation or changed bundle cancels or boundedly restarts preparation and
releases reservations; precommit failure leaves the old world intact. The game may retry
or choose another transfer. If commitment succeeds, normal post-commit checks and recovery
still apply; never roll back a committed move. The default does not preload, and this policy
requires the optional asset-transfer capability and separately planned protocol support.

### Replica exposure barrier

Eventual replicas may still report the old world after the manager moves an entity.
Rechecking only a local ghost before serialization is therefore insufficient. Before a
clustered move commits, its manager sends a membership-revision-bound exposure revocation
for the group to every game server that could serve clients. Each server stops serializing
those entities to clients, invalidates queued not-yet-sent entity data/calls, and
acknowledges the gate. Frames already sent while authorization was valid are not recalled.

The manager commits only after all such servers acknowledge, or after an unavailable server
is fenced from serving clients and removed through the committed membership/lease rules.
With fixed membership and no fencing mechanism, an unavailable server blocks or causes
precommit failure. New joiners must install the gate or committed revision before serving
clients. A server that loses contact while a gate is pending keeps it closed, queries the
authoritative decision after reconnect, and never opens on timeout alone. After abort it may
reopen the old revision; after commit it opens only for authorized clients in the new world.

This barrier protects client exposure, not durability of the transfer: ordinary state still
uses the in-memory/async recovery contract above. It costs a cluster-wide acknowledgement
round and can delay or block transfers during partitions. Server-to-server replication
continues regardless of the gate.

### Visibility revisions and owner-audience changes

The exposure discipline also applies to owner changes and versioned game policies that
narrow read access, not only world moves (R037). Static attribute audience declarations
remain schema-frozen. A game cannot revoke access by silently mutating an unversioned Lua
policy table behind a serving replica.

Each entity has a non-reused `exposureRevision`, qualified by its incarnation; initial
spawn establishes it before exposure. Revisions fit the negotiated bounded width and
exhaustion rejects the change before mutation. The composition-root coordinator performs:

1. Validate the proposed owner/visibility metadata, expected entity/membership/exposure
   revisions and authority. Reserve gate, control-history and snapshot/queue capacity.
   Capture every currently eligible serving admission; joining servers remain gated.
2. Send an authenticated revision-bound close request with a unique decision/attempt id.
   Each serving zone closes serialization of affected entities, invalidates unsent cached
   records/baseline pieces/calls, and ACKs only after the gate is effective. Server-to-server
   recovery/backup traffic can continue; client traffic cannot use the closed authorization.
3. Before commit, obtain every required ACK or prove that admission fenced from serving.
   If this cannot finish within the precommit deadline, fail before owner/policy mutation.
   A local atomic command without a supported exposure participant rejects the change;
   never perform network work or invoke a user callback inside critical apply.
4. In a cluster, commit the exposure decision and privacy floor through the control history,
   binding entity/group, old/new revisions and the new authorization metadata/reference.
   Then install the sealed managed change through the compatible commit gate. Ambiguous
   or partly applied decisions keep exposure closed while recovery resolves the decision.
   Standalone uses its local non-yielding serialization/mutation boundary.
5. Each serving zone opens only after installing coherent authorization metadata and
   values for the decided revision. Stamp state, baseline, coherent groups and transaction
   subsets with that revision. Stage bounded future-revision data or request repair; never
   filter it against an older owner. Recompute newly permitted fields in full and clear
   obsolete mirror/presentation caches under the new authorized view.

An abort reopens only the proved prior authorization under a fresh validated gate attempt;
invalidated queued bytes are rebuilt, not revived. Timeout never opens a gate. Bytes sent
while access was valid cannot be recalled or made unknown to a recipient. Delivery-time
input/control validation remains independent and follows [Control](Control.md).

Retain committed exposure decisions/floors in control snapshots and recovery metadata.
An older ordinary cut cannot silently restore revoked privacy. Reconcile a complete cut
that satisfies the finalized decisions or park; do not patch unrelated fields from mixed
cuts. Gate/decision records are bounded but pinned until their safe recovery/retirement
floor advances. Storage pressure refuses new changes instead of erasing a live floor.
See [R037](RiskResolutionPlan.md#r037---ownership-audience-changes-need-exposure-freshness)
and [authority acceptance](ClusterMembership.md#message-acceptance-and-view-freshness).

## Full server-to-server replication

World/slot identities are not interchangeable (R038). A moved entity can retain a slot
allocated under an older world qualifier; routing/authorization use its current membership
revision. Retiring that original world preserves a bounded allocation-directory pin/
tombstone while any live entity, recovery history or obligation still names the slot.
It does not keep the retired world open or authorize its former clients. Release the
allocation only after the final identity/history barrier, not when the World object retires.

Every active **game server** receives a read-only replica of every live entity in every
world, including server-audience attributes, ownership, identity, world membership and
revision. Control-only witnesses are not game servers and do not hold entity data. Replica
placement is independent of client world and client interest filters. Managers alone run
authoritative systems; replicas are not client sessions and do not simulate the entity.
Arbitrary Lua fields, files, timers, operation execution, and external effects are not
automatically replicated.

New servers receive the world registry and a bounded, versioned baseline for every world, followed by ordered
membership/lifecycle changes and deltas from a known per-slot watermark. Join is not
reported as replication-ready until all baseline ranges and catch-up watermarks are
installed and validated. Continuous updates can keep a server catching up: expose
`syncing`, lag and admission timeout rather than claiming a globally simultaneous snapshot.
Use per-slot revisions and membership revisions to reject duplicates, stale updates and
old-world resurrection. Transfers propagate even to servers with no clients in either world.

Returning members use [quarantine and authoritative resynchronization](ClusterRecovery.md#synchronization-protocol),
not standalone-world import or bidirectional merging. Adopt committed world/root/retirement
directories without provisioning duplicate roots. A parked range requires an explicit
unavailable marker and validated complete frozen cut; unknown/partial ranges keep the
joiner syncing/degraded, not ready. Finalized loss requires its committed metadata.

Links can fail and replicas can lag: the contract is eventual complete coverage for every
healthy, replication-ready server, not instantaneous or durable delivery. Bound queues,
retain required lifecycle barriers, and rebaseline a lagging server when incremental history
expires. Mark it `syncing`/degraded until caught up; do not silently shrink its world/entity
coverage. If capacity cannot fit all replicas, reject admission or explicitly remove/fence
the server through cluster membership; never advertise an incomplete server as ready.

Designated backups use their stronger tick-atomic backup stream; only eligible complete
backups or strict data voters may be promoted under the failover rules. The all-server
mirror can share storage/transport with a backup but does not replace backup eligibility,
committed logs, control consensus, or request receipts.

For N game servers and E entities, full coverage costs approximately N copies of entity
state and N-1 remote deliveries per change (before compression/batching). It trades cluster
memory and network scalability for universal visibility. Measure baseline duration, bytes,
replica lag and backpressure; capacity planning must include all worlds on every server.

## Verification

- Create two worlds with entities referencing the same content; overlapping positions, ids and interest grids must not
  leak state or entity calls across worlds. Forge destination/world ids and stale epochs.
- Transfer between worlds on one server, during iteration, with parents and dependent
  children; validate stable handles, one scheduler, destination placement and abort behavior.
- Delay, reorder and duplicate old/new lifecycle, state, operations and baselines across a
  switch; reuse local net ids and ensure no old state reaches the new world.
- Fail before/after membership commit, client baseline, redirect, durable append, and
  cross-slot prepare/decision/apply; retry the same key and verify the stated guarantee.
- Join three servers with entities in unrelated worlds. Each ready server receives every
  entity including server-only attributes; client scopes remain world-isolated. Stall or
  disconnect one replica, exceed incremental retention, rebaseline and measure lag.
- Test insufficient capacity, destroyed destination, superseded switches, disconnect,
  reconnect, asset failure, failover, parent-group limits and old-owner fencing.
