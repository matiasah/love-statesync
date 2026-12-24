# Replication

> **Status: mostly planned.** `PendingChanges` provides bounded per-view dirty-slot and
> packet-outcome bookkeeping; `AttributeCodec` handles audience-checked value payloads.
> `ReplicaStore` holds isolated, generation- and exposure-fenced replica values.
> A separate [fixed-owner development runtime](FixedReplicaRuntime.md) now connects complete
> public snapshots, validated client proposals and fixed server links over loopback UDP.
> The general session, baseline/delta, scope and cluster runtime below remains planned.
> `Player` and other names in examples are demo code.

Replication keeps each client's mirror of the world close to the server's state, using as
little bandwidth as the link allows. It decides **what** each peer sees (scope), **which**
changes go into the next packet (priority and budget), **how** they are encoded (change masks
and compiled codec objects), and how the client turns irregular packets into smooth state
(interpolation, and optionally prediction).

## Two kinds of traffic

| Traffic | Delivery | Why |
| --- | --- | --- |
| **Lifecycle**: spawn, despawn, owner change | `ordered`, on the entity's stream | Must arrive, exactly once, before and after everything else about the entity |
| **State**: attribute updates | `unreliable`, with packet notifications | A lost update is replaced by the current value, never by a resend of old bytes |

Operations travel on the entity's ordered stream too, so spawn, calls, and despawn for one
entity are always seen in order; see [Operations](Operations.md#guarantees).

## World boundary

Optional physics bindings publish authoritative transforms through the existing replication
path. Physics-space membership/frame changes and their converted poses must be applied
coherently, with authorized same-world anchor dependencies and a new interpolation segment;
the client never treats an anchor as permission to observe another world. See
[Physics](Physics.md#replication-prediction-and-interest).

Each session's scope is the intersection of its one active world, interest, audience, and
authorization. Client entity inputs/operations are validated against that same
server-authoritative world at ingress and dispatch. A world-switch epoch tags all entity
traffic so delayed messages cannot affect a new world even if a net id is reused.

Cluster game-server replicas are different: every active game server receives every
world's entity state, independently of client scope. They remain read-only eventual
replicas, not automatically eligible backups or durable quorums. See
[Worlds](Worlds.md#full-server-to-server-replication).
Multiple sessions on one connection keep separate world mirrors, permissions and
connection-qualified slot namespaces; see [Multiple sessions](MultiSession.md).

Game-defined [session state](SessionState.md) is not entity replication: it belongs to
the session, stays available across world switches, and filters each field by its explicit
session audience. An `all` session field deliberately spans worlds; it never broadens
entity visibility or control.

### Environment entities, not map synchronization

Environment roots and their stateful parts use ordinary entity spawn/state/despawn and
audience rules. Replication has no current-map message, STI decoder or map-change phase.
Content identity/revision is declared entity data; a downloaded template must not cause
a client to spawn duplicate authoritative doors or items. Baselines adopt the current
members and their state, not their initial content defaults.

A root's point locator is not its complete terrain extent. Use authorized relevance
groups, an extent-aware game policy, or separately located section entities for large
environments. Dependencies can retain required roots only within the existing world,
audience and scope budgets; they cannot reveal hidden roots or pin unlimited assemblies.
Scope exit disposes local mirrors/resources, not authoritative server entities.

Replica readiness and local asset/presenter readiness are separate. State may arrive while
optional resources load; key pending resources by world epoch, entity generation and content
revision, and cancel stale work on replacement or scope exit. A same-world content change
does not reset the world-switch epoch. Ordinary cross-entity streams do not provide an atomic
visual assembly switch: a game requiring one supplies a bounded declared revision/readiness
barrier or uses independently presentable sections. See [environment lifecycle](Maps.md#lifecycle-and-failure-contract).

## Atomic changes and cross-slot visibility

Uncommitted mutation scopes never mark state dirty or emit lifecycle records. Local commit
publishes one revision after all managed changes apply; hooks run afterwards.

Ordinary cross-zone ghost replication remains eventual. Optional
[cross-slot transactions](ClusterTransactions.md#isolation-and-visible-state) add transaction
ids, authorized participant revision vectors, and completion markers. A client buffers its
visible subset and applies that subset as one presentation batch; incomplete batches request
a consistent baseline rather than exposing partial transactional state. Scope changes must
update the authorized subset without revealing hidden participants.

Strong server reads use the transaction decision/version barrier, not arbitrary ghosts.
There is no simultaneous global presentation promise across clients. Baseline/resync restores
state, not [event](Events.md) processing cursors, durable receipts, or external effects.

## Server pipeline

```text
   World tick
       |  attribute writes set dirty bits
       v
+----------------+     per tick      +-------------------------------------+
| ChangeTracker  +------------------>|  for each dirty entity:             |
| dirty entities |                   |    for each viewer (peer in scope): |
+----------------+                   |      view.pending |= entity.dirty   |
                                     +------------------+------------------+
                                                        |
                    at the send rate, for each peer     v
+---------------+    +---------------+    +---------------+    +---------------+
|    Scope      +--->|   Priority    +--->|  StateCodec   +--->|  Connection   |
| who is in view|    | rank pending  |    | write records |    | unreliable    |
| enter / leave |    | views, apply  |    | until budget  |    | packet + sent |
+-------+-------+    | bandwidth     |    | is spent      |    | record        |
        |            +---------------+    +---------------+    +-------+-------+
        | enter: spawn (ordered)                                       |
        | leave: despawn (ordered)                     onAcked / onLost|
        v                                                              v
+---------------+                                        +---------------------+
| lifecycle     |                                        | acked: forget record|
| messages      |                                        | lost: re-mark still-|
+---------------+                                        | current attributes  |
                                                         +---------------------+
```

## Entity views

For each peer, each entity in scope has a small **view** record.

```text
                  enters scope                  spawn acknowledged
  +-----------+              +-------------+                  +-----------+
  |  absent   +------------->|  spawning   +----------------->|   alive   |
  +-----^-----+              +------+------+                  +-----+-----+
        |                           | leaves scope                  |
        |                           v                               | leaves scope
        |                    +-------------+                        | or destroyed
        +--------------------+ despawning  |<-----------------------+
           despawn           +-------------+
           acknowledged
```

- **spawning.** The spawn record (class id, net id, generation, current attributes for this
  peer's audience) is on the ordered stream. No state updates are sent yet. Changes made
  meanwhile accumulate in the view's pending mask.
- **alive.** Pending attributes are eligible for state packets.
- **despawning.** The despawn is on the ordered stream. The net id cannot be reused for this
  peer until it is acknowledged.

## Loss-tolerant deltas

The standalone `statesync.replication.PendingChanges` primitive tracks selected attribute
slots for one view. Callers mark changes, reserve a packet record with `begin`, commit it
only after transport acceptance (or cancel it), and resolve authenticated packet outcomes.
It retains no entity values and does not implement scope, authorization, encoding, or
cluster authority. Callers must fence and retire it on visibility or identity changes.
`World:takeDirtyChanges()` drains coalesced entity-id/attribute-name sets, independently
of behaviour notifications. These records persist across world ticks, but do not include
lifecycle events; one future replication owner must fan them out to interested peers.
`AttributeCodec` encodes or decodes an ordered selection of schema slots with an explicit
owner/other/server audience and initial/change phase. It encodes values only: callers must
bind the slot selection, identity, exposure revision, and recipient authorization to their
authenticated framing before sending or applying a payload.
`ReplicaStore` accepts complete initial payloads and subsequent changes for one world
epoch, validates identities and installed exposure revisions, and orders changes per
attribute. It does not negotiate or change exposure; an exposure change requires a
separately coordinated rebaseline. It does not yet install a `client.world`.

State is not sent reliably. Instead the server remembers what each packet carried and reacts
to the connection's notifications (the Tribes and Unreal approach).

```text
  tick 100   health changes         view.pending = {health}
  send A     packet 41 carries {health}      sent[41] = {health}; pending = {}
  tick 103   x changes              view.pending = {x}
  send B     packet 42 carries {x}           sent[42] = {x};      pending = {}
  tick 105   health changes again   view.pending = {health}
  send C     packet 43 carries {health}      sent[43] = {health}; pending = {}

  packet 41 lost    -> health was sent again later (43): nothing to do
  packet 42 lost    -> x has not been sent since:  view.pending |= {x}
  packet 43 acked   -> forget sent[43]
```

Consequences:

- A resend always carries the **current** value, so the client never applies old state late.
- An unchanged entity costs no state-update bytes. Viewport classification can
  still require bounded work when a viewport or entity bounds change.
- The server keeps no per-peer copy of the world, only pending masks and short sent records.

Edge cases the bookkeeping must get right:

| Case | Handling |
| --- | --- |
| A packet is neither acknowledged nor reported lost for a long time | A packet that falls out of the acknowledgement window counts as lost. Every sent record is resolved exactly once, so records cannot accumulate. |
| An entity leaves scope while its spawn is still unacknowledged | The view goes to `despawning`. The despawn follows the spawn on the same ordered stream, so the client sees both, in order. |
| An entity's owner changes | Commit through the visibility-revision gate; only after coherent metadata installation do `owner` values become pending for the new owner and `others` values for the old one. |
| An entity's audience for a peer changes for any other reason | Revoke exposure before committing narrower authorization, invalidate unsent old data, and mark newly permitted values pending in full under the new exposure revision. |
| Encoding one entity fails | That entity is skipped for this send and reported; the packet is still sent. |
| The peer's budget is zero for many sends | Views keep accumulating urgency; the peer is reported as saturated and its scope may shrink. |

A state record on the wire:

```text
  netId + generation | exposureRevision | change mask | values in slot order
```

Each state packet starts with the server tick it describes. Attributes whose audience
excludes the peer are masked out before encoding.
Net-id and generation widths come from that connection's profile; do not reuse a complete
encoded state frame across peers with different profiles.
Exposure revision uses its negotiated width and binds values to installed ownership/
visibility metadata. Future-revision data is staged within limits or rejected for repair,
never filtered using an older owner; obsolete revisions are ignored. Baselines, coherent
groups, cached payloads and transaction envelopes obey the same rule. See
[visibility changes](Worlds.md#visibility-revisions-and-owner-audience-changes).

## Baseline

A baseline starts or restarts a peer's mirror: on join, on reconnect, and after a redirect.
For a new session the server first selects its initial world through the configured
`JoinWorldPolicy`. The baseline contains that world identity/epoch and only the entities
and attributes admitted by world, interest, audience and authorization; it is not the
entire server-side world. See [Initial join world](Worlds.md#initial-join-world).

1. The server computes the peer's initial scope at tick T.
2. Every entity in it is written with the spawn encoding into one block, which is compressed
   and sent on the control stream as fragments.
3. While the block is in flight, changes accumulate in pending masks from tick T.
4. The client applies the block atomically, reconciles existing mirrors if it is resuming,
   and acknowledges.
5. The server sends `Joined(T)`, marks the views alive, and regular state traffic begins.

Later scope changes use individual spawn and despawn messages. Both paths share the same
`StateCodec`, so there is one encoding of an entity's state to test.
For a committed world switch, old client mirrors are invalidated while the destination
baseline and catch-up through a bounded server-marked barrier are staged; a staging
acknowledgement does not expose them. Only the complete authorized result becomes
`client.world`. Headless transition listeners may report progress without exposing partial mirrors; see
[World transitions](Worlds.md#headless-transition-policies-and-progress).

A baseline larger than one block is split into several, each within the block limit, sent
nearest first. Initial join stages all blocks for the same world/epoch and revision and
acknowledges the completed baseline before `Joined`; later changes are caught up through
bounded pending work. If the required staging or catch-up capacity is exhausted, fail or
restart the baseline rather than report a complete join with missing state. A client can
ask for a new baseline at any time with a resync, and the server sends one when the state
audit finds a mirror that keeps differing; see
[Resilience](Resilience.md#state-audit-and-resync).

Before baseline admission reserve the complete peak: retained old mirrors, new coherent
staging, decode buffers, per-view metadata and catch-up work (R005/R033). Per-block limits
are not a total-memory bound. A baseline attempt owns a finite deadline/restart budget;
exhaustion reports capacity/history failure instead of an endless restart loop. View
retirement releases retained references only after reliability/reference barriers permit it.

A clustered server adds each entity's global id to spawn and baseline records, so a client
that moves to another zone can match the entities it already has; see
[Cluster](Cluster.md#identity-across-zones). A standalone server does not send it.

A baseline also carries the server's **world epoch**. If it differs from the epoch the
client's mirrors came from (the server restarted or restored a checkpoint), a mirror is kept
only when its net id, generation, class, and spawn tick all match the baseline; otherwise it
is despawned and spawned again. A reused net id is never mistaken for the old entity.

## Scope: interest management

A peer's scope is decided by an `InterestPolicy`. Policies see entities as ids, classes,
groups, owners, and optional coordinates. They do not know what a player or a room is.

| Policy | Rule | Suits |
| --- | --- | --- |
| `AllInterest` | Everything is in scope | Small matches |
| `GridInterest` | Entities within a radius of any authorized peer viewpoint, found through a spatial hash | Open maps |
| `GroupInterest` | Entities that share a group with the peer | Rooms, instances, teams |
| Composite | Union or intersection of policies | Rooms with large maps |

Supporting rules:

- A class says where its entities are with a **locator**. A class with the spatial
  transform component is located by its composed world position automatically; see
  [Transforms](Transforms.md). A no-op transform's zero coordinates mean **unknown**,
  not the origin. A class can explicitly supply another locator, including the simple
  attribute form `Player:locatedBy("x", "y")`, for game-specific indexing; it does not
  turn a no-op transform into a spatial transform or a physics body. Such an override is
  an indexing hint, not an authoritative entity pose or proof of a physical location.
  Without an eligible locator, its location is unknown. A grid policy must use its explicit
  unlocated policy rather than insert unknown/no-op entities at `(0, 0)`.
- An `entity` attribute marked `dependency` keeps its target in scope with its holder. This
  is how a parent stays visible to everyone who can see its children.
- A peer may have multiple independently supplied viewpoints, each an entity or explicit
  point. Policies combine them within configured limits and authorization; controlling an
  entity does not itself create a camera or viewpoint.
- `alwaysRelevant` classes are in every scope. An entity is always in its owner's scope.
- An authorized live control grant pins its entity in scope subject to the capacity and
  privacy rules in [Entity control](Control.md#worlds-scope-and-cameras).
- Enter and leave radii differ (hysteresis) so an entity on the edge does not flicker.
- Scope is recomputed on a slower cadence than sends and spread across frames.
- Each peer has a hard cap on entities in scope; the lowest-priority candidates wait.

Authorize and reserve the complete required dependency closure before exposing a holder
or committing its control pin (R031). An unsatisfied hidden/oversized dependency withholds
the dependent view, never broadens permission or leaves a required parent dangling.
Decorative environment membership is not a dependency by default. Report the blocking
closure through bounded authoring/admission diagnostics.

## Priority and budget

Each send, the peer has a byte budget from its connection. Views with pending work compete:

```text
   urgency = classPriority * relevance(distance, ownership) * timeSinceLastSend
```

Use positive-weight byte deficit round-robin across eligible coherent view units, with the
urgency expression ordering candidates within their service (R032). Retain credit across
sends, cap it at least high enough for one maximum admitted unit, and validate that the
connection's eventual burst can fit that unit. Use stable enqueue order to break ties;
dependency/coherent groups are not split to satisfy a turn.

Progress is conditional on continuing owner updates, positive service capacity and a
feasible admitted workload. Dormant/rate-suppressed work is not currently eligible. Zero
weights and impossible units fail configuration/admission; sustained overload reports
oldest eligible age and saturation and follows the existing scope/degradation policy.
Elapsed urgency alone is not unconditional starvation freedom.

| Control | Level | Effect |
| --- | --- | --- |
| `priority` | class | Base weight |
| dependency | attribute | A dependency target is sent at least as often as its most urgent holder in scope |
| `rate` | class or attribute | Maximum updates per second |
| viewport rate | peer and attribute | Defaults to half the normal rate off-screen; an attribute may override the policy |
| `dormant` | entity | No per-tick consideration until woken; changes while dormant are flushed on wake |
| `sendBudget` | connection | Bytes per second, adapted by congestion response |
| `maxEntitiesInScope` | peer | Hard cap |

## Viewport-aware attribute rates

> **Status: plan.** Viewport-aware scheduling is the default for every in-scope
> `onChange` attribute, without per-attribute opt-in. When an entity is known to be
> off-screen, its default maximum rate is **50% of its normal rate**. An attribute may
> explicitly choose another policy. This does not remove entities from scope.

The client reports its logical graphics dimensions **and** the world-space area drawn by
its camera. Dimensions alone cannot determine visibility: camera position, zoom, rotation,
viewport offsets and scaling also matter. The server compares the reported world-space
areas with conservative, game-supplied entity bounds. This is a geometric estimate, not
proof that a sprite is actually visible or unoccluded.

```text
  client game camera + LOVE display size
                |
       ViewportProvider instance
                |
       bounded, newest report ---------> server validates and stores per peer
                                                |
  authorized in-scope entity bounds ------------>+--> viewport rate policy
                                                |      inside/unknown: normal rate
                                                |      outside: 50% normal rate
                                                v
                                      existing priority, budget, state codec
```

### Interfaces and configuration

| Planned API | Contract |
| --- | --- |
| `ViewportProvider:sample(displayMetrics, report)` | A game-supplied subclass maps its cameras to bounded world-space view rectangles in a reusable report; it is not a function callback. |
| `LoveDisplayMetrics:getDimensions()` | The LÖVE adapter reads `love.graphics.getDimensions()` automatically when active. Headless or non-LÖVE clients may supply another `DisplayMetrics` subclass. |
| `VisibilityBoundsProvider:getBounds(entity)` | A subclass returns conservative server-computed world-space bounds for an entity, or an explicit failure. The default uses available registered bounds; unknown or invalid bounds receive normal scheduling. |
| `EntityClass:boundsBy(provider)` | Optionally associates an immutable `VisibilityBoundsProvider` instance with the class; it does not add a game-specific component. |
| `ViewportRatePolicy:new(options)` | The default strategy applies a 0.5 off-screen multiplier and supplies report limits, expiry, scheduling margins and bounded classification work. Server configuration can adjust it. |
| `AttributeRatePolicy:rate(context)` | An optional subclass chooses a different per-attribute rate from validated, read-only scheduling context. Its result is checked against the normal hard rate. |
| `peer:viewport()` | Returns the last accepted read-only snapshot and its status/age, or indicates that none is usable. It is an untrusted hint, not an authority or authorization value. |
| Attribute option `offscreenRate` | Optional override: positive finite updates per second, capped by the normal rate, or `"normal"` to disable the off-screen reduction for this attribute. Unset inherits the default policy. |
| Attribute option `ratePolicy` | Optional immutable `AttributeRatePolicy` subclass instance replacing the default policy for this attribute. Cannot be combined with `offscreenRate`. |

Both overrides apply only to `send = "onChange"` attributes. Invalid rates, policies, or
conflicting overrides fail at schema freeze. A custom policy cannot bypass authorization,
the normal hard rate or byte budgets, and must not expose hidden data through its
scheduling decisions. Its method cannot yield; failures or invalid results are reported
and fall back to normal scheduling.

Provider failures and invalid returned bounds are reported through the standard error
boundary and bounded telemetry; they do not silently masquerade as an off-screen result.

The LÖVE adapter polls dimensions through the ordinary update path and detects resize; it
does not replace the game's `love.resize` callback. A built-in client session reporter sends
available dimensions even when no camera provider is installed, without requiring
per-attribute configuration. The game provider also updates when its camera, zoom, viewport
or world changes. Use LÖVE logical graphics coordinates consistently,
not physical framebuffer pixels; an application using pixel dimensions must explicitly
convert them. For rotated cameras, report a conservative world-axis-aligned bounding
rectangle covering the complete camera view. Multiple views are represented by a bounded
list: an entity is potentially visible if its bounds intersect **any** view.

Each camera used for synchronized-world replication is explicitly associated with one
world instance. All views in a report must belong to the session's active world; different
cameras may view different areas of that same world. A camera may follow an entity or a
point, but it does not need to be an entity itself. This association does not authorize
access to a world or grant control of an entity.

The library cannot infer arbitrary game camera transforms from `love.graphics`. A provider
must map each graphics viewport into world coordinates; an identity mapping is valid only
when the game explicitly selects it. With dimensions but no known camera, the client can
report dimensions without a world viewport and the server uses normal rates. If the graphics
module or a valid provider is absent, the unavailability is observable.
Nothing about graphics or LÖVE is required on a dedicated server.

```lua
-- Illustrative game declarations; these APIs are planned, not implemented.
local sync = require("statesync")
local T = sync.types
local ActorBounds = sync.Class.define("ActorBounds", sync.replication.VisibilityBoundsProvider)

function ActorBounds:getBounds(entity)
    local x, y = entity.transform:getPosition()
    return x - 16, y - 16, x + 16, y + 16
end

local Spatial = sync.spatial.TransformComponent:new({ position = T.float32 })
local Actor = sync.EntityClass:new("Actor")
    :with(Spatial)
    :rate(20)
    :boundsBy(ActorBounds:new())
    :attribute("health", T.uint8, { offscreenRate = "normal" }) -- override

local server = sync.Server:new({ sendRate = 20 })
local client = sync.Client:new({ viewportProvider = gameViewportProvider })
```

The example's 20 Hz normal rate is illustrative, not a delivery guarantee. The provider is a
`ViewportProvider` subclass instance that maps this game's camera to world bounds. The
server-supplied bounds must enclose the entity's full visual extent, including attachments
or effects the game considers important; a point locator alone is not enough for a large
sprite near an edge. A class without reliable bounds keeps its normal rate: a locator
alone does not reveal the size of what the game draws. This is a safe fallback, not an
attribute opt-in; the default rate applies automatically once valid bounds and camera data
are available.

### Reports, classification and scheduling

- After join, the client sends the newest changed report over a versioned, bounded session
  message: logical display width/height, bounded viewport count and each viewport's
  world-space rectangle, with a connection-local monotonic report sequence, active world
  identity and switch epoch. The provider includes only cameras associated with that world;
  the server validates identity and epoch against the session rather than trusting the
  report. Reports are latest-value data, not game operations. Drop stale sequences;
  increment the sequence for each transmission and resend the latest periodically within
  configured rates so loss of the last report cannot leave a stale camera forever. Negotiate
  a heartbeat interval shorter than the server's report timeout and compatible with report
  rate limits; expire by server receipt time. Exact encoding and capability negotiation are
  specified before implementation. The off-screen rate declaration is frozen server-side
  scheduling configuration, not an instruction a client must obey or a client-visible
  attribute value.
- Validate finite positive dimensions, ordered finite coordinates, viewport count, per-view
  and aggregate area, world-coordinate range, message bytes and report rate **before**
  storing or doing classification. Zero view rectangles mean the camera is unknown, not
  that every entity is off-screen; a valid newer zero-view report immediately clears the
  previous camera classification. Apply per-peer and global admission/work budgets.
  Malformed or excess reports are rejected and counted. A previously accepted report can
  remain usable until its bounded expiry; when no valid current-world report is usable,
  including after a wrong-world report, use normal scheduling. Reports and dimensions are
  private to the serving session and are not sent to other clients, logged as payloads, or
  used as durable world state.
- Classify only after world, scope, audience and authorization checks. Expanded view
  margins and entry/exit hysteresis reduce edge flicker and provide a prefetch region.
  An entity is off-screen only if its server-computed bounds are valid and outside **all**
  expanded views. Unknown classification uses normal scheduling. A report is an
  optimization hint from a potentially malicious client: it cannot expand scope, reveal
  hidden attributes, grant permissions, or change server simulation.
- Classification is per peer and uses server-side world-space bounds, including parent
  transforms. A serving zone may use a permitted ghost's latest locally applied state; it
  must not pretend that replica is the current authoritative tick. Game-supplied bounds
  must not depend on information hidden from that recipient if their scheduling could leak
  it; otherwise use normal scheduling. Invalidate affected classifications when bounds,
  parent pose, camera reports, scope or world change. Use spatial indexing where available,
  bounded incremental work and explicit per-peer/global limits; do not perform an unbounded
  full scan per incoming report. If a classification is not current, fall back to normal
  scheduling until revalidated.
- For a changed `onChange` attribute classified off-screen, the default cap is
  `0.5 * normalRate` per peer. `normalRate` is the minimum of the connection send rate
  and the attribute's configured rate, or its inherited class rate when unset; if neither
  is configured, use the connection send rate. An explicit attribute override replaces the
  viewport policy but cannot exceed the normal rate. The cap uses the time a state record is
  accepted for sending, not the change or report time; packet arrivals may bunch under
  network delay. Failed send admission retains pending state and does not advance the cap.
  Scheduling remains subject to byte budgets, priority and congestion. Lifecycle messages,
  baselines, operations, events, transaction markers and durable/cluster traffic retain
  their own rules. The default also applies to owner/predicted and gameplay-critical
  attributes; explicitly select `"normal"` or another policy where needed.
- Keep deferred bits in the existing per-view pending mask. A send encodes the **latest**
  value, and loss re-dirties it under the same eligibility rules. An acknowledgement for an
  older in-flight send cannot erase a later change or refresh request. Unchanged attributes
  need no periodic state transmission; report expiry and eventual delivery remain separate.
- When a view becomes potentially visible **or unknown** after being off-screen, promptly
  mark its default-policy or `offscreenRate`-overridden attributes for a fresh current-value
  send, even if an old off-screen update is still in flight; remove the off-screen cap but
  retain the normal rate limit, priority and byte budget. A custom policy determines its own promotion
  behavior within those hard limits. Reclassification and network delivery can be delayed,
  so no hard on-screen freshness deadline is promised.
  Stale interpolation histories must not be extrapolated indefinitely: apply the existing
  bounded hold/teleport rules and start a fresh segment after a configured long gap,
  detected from received sample ticks without requiring the server to reveal its
  classification.
- Keep dependency targets and schema-declared coherent frame/pose groups consistent.
  A coherent group uses one common policy and the minimum normal hard rate of its members;
  conflicting per-attribute overrides within the group are rejected at schema freeze.
  Visibility of a dependent promotes required ancestors out of the **off-screen** cap;
  normal hard rates and privacy still apply. If the required dependency or a complete group
  cannot be sent consistently within those constraints, defer the dependent and report
  saturation rather than split a group or exceed a hard rate. The physics composite-frame
  contract remains unchanged.
- On world switch, resume, redirect or a new connection, discard the old report and
  classification state. The client sends a fresh report for the new active-world epoch;
  until it is accepted, use normal scheduling. A viewport report never travels as part of
  an all-world cluster replica or changes backup/durability guarantees.

Per-view last-send eligibility for scheduled attributes/groups and classification caches
must be bounded by configured peer, scope, schema and viewport limits. Allocate lazily,
release on view/session teardown, and measure their actual memory and CPU cost. State audit
must not mistake intentionally pending or in-flight throttled values for corruption; see
[Resilience](Resilience.md#state-audit-and-resync).

## Client pipeline

```text
                        Connection
                            |
        +-------------------+-----------------+
        |  lifecycle                  state   |
        |  (ordered)             (unreliable) |
        v                                     v
+----------------+                   +------------------+
| ReplicaApplier |<------------------+ apply attributes |
| spawn, despawn |                   | not superseded by|
| owner change   |                   | a newer packet   |
+-------+--------+                   +--------+---------+
        |                                     |
        v                                     v
+----------------+   non-interpolated  +---------------------+
|  World mirror  |<--------------------+ latest columns      |
|  presented     |                     +----------+----------+
|  columns       |   interpolated                 |
|                |<--------+           +----------v----------+
+-------+--------+         +-----------+ InterpolationBuffer |
        |                    sampled   | samples by tick     |
        v                    in update +---------------------+
  hooks: onSpawn, onAttributeChanged, onDespawn
```

### Applying state safely

After takeover, a recovery baseline identifies the committed ownership/recovery generation
and validated cut. It may intentionally replace newer-looking ordinary state with an older
eligible backup cut; this is not acceptance of an old owner's delayed delta. Reconcile at
the recovery barrier, clear incompatible interpolation/prediction samples and reject stale
epochs. Preserve finalized lifecycle/world barriers and invalidate retired handles rather
than aliasing them. Returning game servers use the same one-way
[authoritative synchronization](ClusterRecovery.md#synchronization-protocol), never a
timestamp merge or upload of stale rows.

| Rule | Reason |
| --- | --- |
| Staleness is judged per attribute, not per entity | Packets arrive out of order. A late packet may carry the newest value of one attribute and an old value of another. The applier keeps, per entity, which attributes newer packets have already set, applies the rest, and ignores the superseded ones. Dropping the whole late packet would lose values the server believes were delivered. Schema-declared coherent frame/pose groups are applied and versioned as a unit, never split by this rule. |
| A record that cannot be decoded ends that packet's state records | State records carry no length, so the remainder is unreadable. It is counted, and the affected entities are repaired by the audit; see [Resilience](Resilience.md#state-audit-and-resync). |
| A record for an unknown entity is ignored and counted | It may be a despawn race. A streak of them triggers a resync. |
| An entity whose values fail validation is skipped alone | One bad entity must not block the rest. |
| Hooks run after the whole packet is applied | A handler never sees half of an update. |

Named presentation [behaviours](Behaviours.md) bind only after authorized coherent state is
installed and use read-only entity/world views. Opted-in logical state changes coalesce
for their normal client `present` system slot; initial installation is read by activation
instead of replayed notifications. Use latest received values for logical reactions,
not interpolated samples. Scope exit/reset/world switch revokes activation owners before
cleanup; an old callback cannot reactivate a removed mirror. Authority behaviours are not
instantiated on clients as implicit prediction or on server ghosts.

### Interpolation

- Attributes declared with `interpolate` keep a short history of `(tick, value)` samples.
- In `client:update(dt)` the render tick advances and each interpolated attribute is sampled
  between the two samples around it. The result is stored in the presented column; reading
  `entity.x` returns it. Getters do not advance time.
- If the buffer runs dry, the value is extrapolated for a bounded time and then held.
- The render tick never moves backwards, and never runs ahead of the newest sample by more
  than the extrapolation limit.
- After a local stall or a resume, old samples are discarded and presentation snaps to the
  newest state instead of replaying the gap.
- A change larger than a class-defined threshold is treated as a teleport and snapped.
- An attribute may name a **frame** attribute. When the frame changes, interpolation starts
  a new segment instead of blending across the change. The transform component uses this so
  local coordinates are never blended between two parents.
- Phase 9b plans a generic composite frame key and coherent sample group for independently
  changing dependencies such as a transform parent and a physics-space revision. Complete
  group samples are versioned, acknowledged, and applied as a unit, including on baseline
  and retransmission. See [Physics](Physics.md#replication-prediction-and-interest). The
  single-frame form remains valid.
- The interpolation delay adapts to measured jitter and loss within configured bounds.
- `entity:latest("x")` returns the most recent received value without interpolation.

## Prediction and lag compensation (optional module)

These are planned after the core is stable, in `prediction/`, and are off by default.

```text
   CLIENT (controller)                             SERVER
   input n   -> apply locally, store (n, state)
   input n   -----------------------------------> queue in InputBuffer
                                                  tick: consume input n, simulate
   state(tick, lastInput = n) <------------------ replicate to owner
   compare with stored state for n
     equal    -> discard history up to n
     differs  -> reset to server state,
                 re-apply inputs n+1 .. latest
```

- **Inputs** are a `sequenced` server-run controller operation carrying the current grant
  revision, an entity-specific input sequence and the last few inputs for redundancy.
  The authority rechecks the grant before applying them; histories are isolated per entity
  and revision. See [Entity control](Control.md#prediction-and-client-attributes).
- **Shared step.** The game supplies a `PredictionStep` subclass instance whose method
  advances an entity for one input. Client and server use it; the library never embeds
  movement rules.
- **Input buffer.** The server holds a small, adaptive queue of inputs per peer so that late
  packets do not stall simulation, as in Overwatch.
- **Lag compensation.** `History` keeps selected attributes for recent ticks. A handler can
  evaluate a query against the world as the caller saw it:
  `world:rewind(call.tick, query)`, where `query` is a `RewindQuery` subclass instance.

## Options summary

```lua
local Player = sync.EntityClass:new("Player")      -- demo code
    :priority(2)
    :rate(20)
    :locatedBy("x", "y")
    :whenOwnerDetached("keep")

local server = sync.Server:new({
    interest = sync.interest.GridInterest:new({ cellSize = 256, enterRadius = 900, leaveRadius = 1100 }),
    maxEntitiesInScope = 512,
})
```

## Alternative considered

Quake 3 style full-snapshot delta compression (each packet is a delta against the last
snapshot the client acknowledged) is simple and robust, but it requires the server to keep
recent snapshots per peer and to diff whole snapshots every send. In Lua that means more
memory traffic and garbage than the per-attribute approach, and cost that grows with world
size rather than with change. The decision and its trade-offs are recorded in the
[Roadmap](Roadmap.md#decisions).
