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

`statesync.replication.EntityViews` implements this local identity and lifecycle table
for one caller-authorized session. Construct it with `{ budget, capacity,
generationMaximum, exposureMaximum, orderedMaximum }`; the explicit bounds must match
the selected profile. `reserve(entity, exposure)` returns an ID and generation for a
live authorized entity. Record an admitted spawn with `queueSpawn(id, generation,
messageId)`, then pass the **same ordered sender's contiguous acknowledgement horizon**
to `acknowledge(id, generation, horizon)`. Only a horizon beyond the spawn changes a
spawning view to alive.
For a view included in a baseline rather than an entity-stream spawn, the caller may
instead call `activateBaseline` **only after validating the client's application-level
baseline acknowledgement**. A transport acknowledgement alone is not sufficient.

Call `leave` when scope ends, including before spawn acknowledgement, and record a later
message on that same stream with `queueDespawn`. The ID is released only when the
contiguous horizon passes that despawn. A reserved view whose spawn was definitely never
issued can instead use `cancelUnissued`. Each assignment consumes a generation, including
canceled assignments; a slot is retired rather than wrapping at `generationMaximum`.
The stream's acknowledgement horizon remains monotonic across ID reuse. `get` reads an
exact active generation, and `getCounts` reports active and reusable IDs.

`dispose` refuses active views. After permanently fencing the delivery path, `abandon`
explicitly drops its views so cleanup can proceed; it neither cancels queued frames nor
settles pending change trackers. The caller owns authorization, ordered message encoding,
the reliable sender, acknowledgement provenance, lifecycle routing, and tracker cleanup.
This table does not itself send lifecycle messages or implement scope selection.

## Loss-tolerant deltas

The standalone `statesync.replication.PendingChanges` primitive tracks selected attribute
slots for one view. Callers mark changes, reserve a packet record with `begin`, commit it
only after transport acceptance (or cancel it), and resolve authenticated packet outcomes.
An entity with no attributes may use a zero-slot tracker; it never has pending changes
and cannot reserve an empty packet. Tracker disposal refuses while a packet reservation
or an unresolved packet outcome remains.
`cancelUnissued` also permits reusing a candidate when the caller has verified that no
connection send issued it. `EstablishedConnection` can optionally retain bounded
unreliable-packet outcomes for this bookkeeping; the application must reserve before
encoding, correlate outcomes and drive both owners as described in
[the packet layer](PacketLayer.md#implemented-established-message-coordinator).
It retains no entity values and does not implement scope, authorization, encoding, or
cluster authority. Callers must fence and retire it on visibility or identity changes.
`World:takeDirtyChanges()` drains coalesced entity-id/attribute-name sets, independently
of behaviour notifications. These records persist across world ticks, but do not include
lifecycle events. The optional `ReplicationFanout` system can exclusively claim and
distribute those changes to explicitly registered views, as described below.
`AttributeCodec` encodes or decodes an ordered selection of schema slots with an explicit
owner/other/server audience and initial/change phase. It encodes values only: callers must
bind the slot selection, identity, exposure revision, and recipient authorization to their
authenticated framing before sending or applying a payload.
`ReplicaStore` accepts complete initial payloads and subsequent changes for one world
epoch, validates identities and installed exposure revisions, and orders changes per
attribute. It does not negotiate or change exposure; an exposure change requires a
separately coordinated rebaseline.
`StateRecord` composes those primitives for one exact client state record: a
profile-width id, generation and exposure revision, one mask bit per client-projected attribute
(excluding server-only attributes),
zero padding to the next byte, and the selected encoded values. The tick and world epoch
are supplied separately by the caller. The caller must authenticate and authorize the
sender and recipient, agree on the schema and profile, delimit each complete record, and
provide distinct bounded record and value buffers. The codec is not a packet protocol,
does not select pending changes or handle lifecycle, and is not connected to the general
session runtime.

### Bounded world fan-out

Construct `statesync.replication.ReplicationFanout` with a `budget`, `world`,
`maximumViews`, and optional `workPerUpdate` (default 32). Register each authorized
entity view with `add(entity, tracker, audience)`, where the tracker is a distinct
`PendingChanges` instance sized to the entity's resolved attribute count and the
audience is `"owner"` or `"other"`. A registered tracker is exclusively claimed by its
fan-out and cannot be registered elsewhere or disposed until removed. Register the
fan-out using `world:addSystem(fanout)`
to advance it in the post-simulation phase, or explicitly call `step(maximumWork)`.
Each pass processes at most the specified number of view/attribute inspections.

The fan-out exclusively owns the world's replication dirty queue: other dirty drains and
world disposal refuse while it is claimed. It selects only `onChange` attributes visible
to the supplied audience. Changes made while a snapshot is being processed remain in the
world for a subsequent pass; an unsuccessful mark retains the snapshot and cursor for
retry. New views cannot be registered while a snapshot is in progress. A system failure
causes `World:update` to fail; `fanout:getFailure()` reports the underlying refusal.

The caller must authorize and maintain views, remove a view before retiring its tracker,
send pending records and settle packet outcomes. Fan-out does not select scope, authenticate
peers, transfer lifecycle or construct a consistent baseline. On shutdown, finish any
captured snapshot, remove its world-system registration, and dispose the fan-out before
the world. Uncaptured changes remain in the world after the claim is released.

### Established connection state sender

`statesync.adapter.ReplicationStateSender` connects already authorized per-view
`PendingChanges` and `StateRecord` owners to a pre-established connection. Construct it
with a `budget`, `connection`, unreliable `typeId`, and three distinct borrowed
`recordWriter`, `valueWriter`, and `bodyWriter` buffers. The selected message's compiled
codec must accept exactly an authoritative tick and a binary state record. The peers must
agree on that message format, schema, profile, world epoch and recipient authority
separately. The connection must enable observed packet outcomes; the sender exclusively
claims that channel until disposal.

`send(entity, codec, tracker, slots, id, generation, exposure, audience, tick, now)`
reserves a candidate and the pending-change snapshot before encoding. It emits one
record in one unreliable datagram and returns `true, sequence`, or
`false, reason, uncertainSequence?`. An uncertain sequence remains tracked. Call
`poll()` after advancing the connection to route each observed result to the original
tracker; loss re-dirties the current values, not the old encoded payload. A failed
tracker settlement is retained for retry. `recover()` retries an active settlement
after a sender failure; it does not reopen the sender for new sends.

Keep all borrowed entities, trackers, codecs, buffers and the connection valid as needed.
After a connection failure, drive its `fail()` cleanup, route all outcomes, then dispose
the sender before retiring the borrowed connection or trackers. Disposal refuses
outstanding work and failed accounting cleanup remains retryable. The sender does not
perform session authentication, select scope or slots, fan out world changes, construct
a baseline, or automatically receive and apply state.

`statesync.adapter.ReplicationStateReceiver` decodes the matching complete unreliable
message frame and applies its tick and record to a client with an installed baseline.
Construct it with `budget`, `client`, `header`, `typeId`, the tick-and-record message
`codec`, a `stateCodec`, and distinct `bodyReader`, `recordReader`, and `valueReader`.
`receive(frame)` returns a `Result` containing the number of newer attributes applied;
malformed or unexpected frames are rejected before state changes. The receiver is bound
to the exact installed baseline view and refuses frames after that view is replaced or
disconnected. The caller must pass only frames from the authenticated, authorized session;
successful parsing does not authenticate a sender or authorize a world. Dispose the
receiver before retiring its borrowed codecs and readers; failed accounting cleanup is
retryable.

### Staging a client baseline

`statesync.replication.BaselineSnapshot` captures caller-selected entities at a single
world boundary using copy-on-write and bounded record-at-a-time encoding. Construct it
with a `budget`, authoritative `world`, matching `BaselineRecord` `codec`, distinct
`writer` and `valueWriter`, entity `capacity`, `maximumBytes`, optional
`maximumValueItems`, and boundary `tick`. The default item limit is the entity capacity
times the schema's maximum field count; set a larger bound for composite values.
Call `add(entity, id, generation, exposure, audience)` for each authorized entity,
register catch-up tracking, and call `begin()` at that tick's boundary. Only one
snapshot can pin a world at once. Call `step(maximumWork)` until it returns `ready`;
only then does `get(index)` expose a complete immutable record. The selected entities
may change or despawn during capture. A selected entity that died before `begin`,
insufficient capacity, or any encoding failure rejects the snapshot.

Selecting an entity detaches its validated value trees from prior input/read aliases and
reserves value ownership in the world's budget until that entity is retired. Thereafter
its composite reads and writes copy values, including after the snapshot is disposed.
The snapshot holds the world claim from the first selection through capture or disposal.
Native values require writers configured for their selected integer representation.
The snapshot does not choose scope or authority, establish the tick, or coordinate
lifecycle and catch-up traffic. The caller
must register per-view change tracking before `begin` and deliver later state and
lifecycle updates with appropriate ticks. Dispose the snapshot to release its reservation.
`ReplicationBaselineSender:sendSnapshot(snapshot, index, now, deadline)` enqueues one
captured record only when it uses the sender's exact codec. `send` still reads a live
entity and requires separately coordinated consistency.

`BaselineCoordinator:new({ budget, session, snapshot, fanout, trackers })` captures the
selected snapshot entries and one distinct, fresh `PendingChanges` tracker per entry. For a
caller-authorized open session in the same world, `begin()` registers all catch-up
views before pinning the snapshot; a registration failure rolls back prior registrations.
`step(maximumWork)` advances capture and checks the session even after capture is ready;
it fences further progress if the session closes, detaches, resumes, or changes worlds,
even when detach and resume happen between checks. Registrations remain
active after capture for later state delivery, so the caller must keep checking session
lifecycle and stop delivery before cleanup. `dispose()` removes the registrations and
releases its accounting, with retryable cleanup. It borrows
all supplied owners: dispose the snapshot separately, including after interrupted
capture. The caller still establishes authorization, the tick, lifecycle messages and
network delivery; the coordinator does not authenticate sessions or route packets.

For an already admitted local session, `BaselineCoordinatorSystem:new({ budget, server,
coordinator, workPerTick?, sender?, clock?, deliveryTimeout?, applicationTimeout?,
views?, stateSender?, stateCodec? })`
exclusively borrows a preparing coordinator. Register its
fan-out as a world system and the adapter as a server system. At the snapshot's declared
tick, the adapter checks server membership and the fan-out registration, begins the
boundary after world systems, and processes up to `workPerTick` capture or enqueue
operations or state-slot inspections per server tick (default 32). With an optional caller-authorized
`ReplicationBaselineSender`, a `GuardedClock` and a positive `deliveryTimeout` are
also required. The adapter exclusively borrows the sender and enqueues the completed
snapshot in order. It retries bounded reliable-window, byte and payload-capacity
backpressure until the transfer deadline; the same deadline also bounds waiting for
acknowledgement. Other failures stop the system.
`getTransferStatus()` returns the status, queued count, total and any backpressure
reason. `queued` means admitted locally, **not** received or acknowledged. After the
reliable sender's contiguous acknowledgement horizon passes the last baseline record,
the next server tick reports `acknowledged`. This confirms transport acknowledgement,
not client-side application or catch-up completion; earlier unrelated records on the
same sender can delay it. The caller must drive the established connection with the
same clock, either directly or through `EstablishedEndpointSystem` before world ticks,
handle delivery outcomes,
and ensure that its authorized peer matches the session. A missed boundary, inactive
session, removed fan-out, delivery timeout, or capture failure fails the server-system
update; `getFailure()` exposes the reason. Remove the server registration before
disposing the adapter, then dispose the coordinator and snapshot. If the session becomes
inactive or the transfer fails, stop and retire the affected delivery path before driving
the connection again: already queued records are not automatically canceled.

Set `applicationTimeout` to a positive number of active-time seconds to require an
application-confirmation barrier. After the complete baseline has been queued, the
caller may invoke `confirmBaselineApplied()` only after validating an application-level
acknowledgement for this exact session attachment and baseline; the adapter does not
authenticate, receive or correlate that acknowledgement. State scheduling waits until
both this confirmation and the reliable acknowledgement horizon are satisfied.
`getConfirmationStatus()` returns `disabled`, `waiting`, or `confirmed`. The confirmation
deadline starts when the scheduler observes transport acknowledgement; a missing or
late confirmation fails the system. Delivery acknowledgement first observed at or after
the delivery deadline also fails, even if the underlying horizon has advanced. With no
`applicationTimeout`, the existing transport-only scheduling behavior remains available.
Optionally supply `views`, an `EntityViews` table with a matching unissued reservation for
each selected entity. The adapter activates those exact views only when confirmation is
validated. It checks that a view remains alive before and after callback-driven state
sends and fails rather than sending further state when a view is revoked or replaced.
This does not schedule lifecycle messages: the caller must fence the affected delivery
path and perform ordered despawn and cleanup when a view leaves or an entity dies.

Optionally supply a caller-authorized `ReplicationStateSender` on the same connection and
a matching-schema `StateRecord` codec. Both are required together with the baseline sender,
and `workPerTick` must be at least two. Once the baseline's contiguous acknowledgement
horizon passes, the adapter round-robins selected views and their attribute slots, sends
one pending attribute per state record, and routes observed acknowledgements and losses
back to the tracker. `getStateStatus()` reports `waiting`, `active`, `blocked` with its
capacity reason, or `disabled`. State sends can fail explicitly if a single attribute
does not fit the selected message profile. A despawned selected entity fails the system;
this is not lifecycle replication. Before disposing the coordinator or trackers, remove
and dispose the system, then settle any outstanding state outcomes through the released
state sender. The caller remains responsible for authorization, network admission,
authentication, lifecycle and client-side baseline completion signaling.

`statesync.replication.BaselineRecord` encodes one complete entity using selected
id, generation, exposure and class-id widths, followed by canonical zero padding and
the initial values visible to the caller-selected audience. Its class id is the
one-based class position in the agreed schema projection; `EntityCatalogReader`
preserves the catalog's class order. Construct the encoder and decoder with their
respective frozen schemas and the same profile. `encode(entity, id, generation,
exposure, audience, writer, valueWriter)` returns one complete record;
`stage(receiver, audience, bytes, reader, valueReader)` stages it in a receiver using
the receiver's schema. Each pair of borrowed buffers must be distinct.

The caller authenticates and authorizes the source, recipient audience, schema,
profile and baseline boundary, delimits records, and establishes the world epoch and
baseline tick. The audience is not carried by the record. A malformed record fences
the receiver rather than allowing a partial baseline to publish. The catalog and
record are local primitives, not a handshake, transport protocol or proof that
the full entity contract was negotiated.

`statesync.replication.BaselineReceiver` stages a fixed number of authorized entities in
an isolated `ReplicaStore`. Construct it with `tryNew({ budget, schema, capacity,
worldEpoch, tick, expectedEntities })`. The schema must be frozen; `capacity` bounds the
network id, and `expectedEntities` is the exact baseline count. Before accepting any
entity, the receiver reserves conservative item, decoded-value byte and reservation-handle
capacity for the complete store. `maximumLiveEntities` defaults to `expectedEntities` and
may be increased up to `capacity` to admit entities spawned during catch-up. The charge
includes one item per possible network id for lifecycle tick history and twice the largest
client-visible encoded class size per admitted live entity for retained and replacement decoded values. Existing
mirrors, transport buffers, the borrowed decoder and catch-up work require separate
admission. These are logical bounds, not heap measurements.

Call `add(id, generation, exposure, entityClass, audience, slots, reader, bytes)` once
per entity. `audience` is `"owner"` or `"other"`; the caller must authorize the
identity, class, visibility revision and audience. Each payload must contain every
visible initial attribute. A malformed record, duplicate id or excess entity fences the
whole baseline; no partial store is exposed.

To retain concurrent attribute changes, set `maximumCatchupChanges` (up to 1,024) and
`maximumCatchupBytes` (up to 262,144); both default to zero. Construction reserves
`maximumCatchupChanges * (11 + maximumFields)` additional items and
`maximumCatchupBytes` bytes before accepting any change. Call `enqueueChange(epoch,
id, generation, exposure, tick, slots, bytes)` only after authorizing the sender,
identity, epoch and exposure. It copies the slot list and retains the immutable payload.
Invalid input or an exhausted limit fails the whole baseline rather than silently
discarding a change. The same record and byte limits apply to `enqueueSpawn(epoch, id,
generation, exposure, tick, entityClass, audience, slots, bytes)` and
`enqueueDespawn(epoch, id, generation, exposure, tick)`. Lifecycle ticks must be later
than the baseline tick and nondecreasing for each id; a reused id requires a newer
generation. The caller must authorize every record and preserve lifecycle ordering relative
to its changes. A change delivered before its spawn or after its despawn fails the attempt,
so the caller must reorder or restart rather than publish an incomplete result. Exposure
changes for the same generation are not buffered.
`enqueueStateRecord(codec, epoch, tick, bytes)` instead buffers one complete encoded
state record under the same limits; retain its codec through catch-up. Supply a second,
distinct reader as `step(reader, maximumWork, valueReader)` while such records remain.
An absent or aliased second reader is rejected before the batch advances.

After publication, `BaselineReceiver:applySpawn(epoch, id, generation, exposure, tick,
entityClass, audience, slots, reader, bytes)` and `applyDespawn(epoch, id, generation,
exposure, tick)` apply authorized ordered lifecycle changes to the same bounded store.
`maximumLiveEntities` also limits these live replicas. The caller must authenticate and
authorize every record and preserve ordering; malformed or refused records are reported
to the caller, which must not silently skip an authoritative lifecycle event. An
unexpected partial failure fences the receiver. A client with a joined baseline can
instead call `Client:applyReplicaSpawn(id, generation, exposure, tick, entityClass,
audience, slots, reader, bytes)` and `Client:applyReplicaDespawn(id, generation,
exposure, tick)` without accessing its mutable store. These local methods provide
neither message framing nor transport authentication.
`BaselineRecord:applySpawn(receiver, tick, audience, bytes, reader, valueReader)`
decodes the existing profile-bound entity record for a published receiver.
`BaselineRecord:encodeDespawn(id, generation, exposure, writer)` and
`BaselineRecord:applyDespawn(receiver, tick, bytes, reader)` encode and apply the exact
profile-bound despawn identity. A malformed or refused ordered lifecycle record fences
the receiver so the event cannot be silently skipped; the caller still authenticates,
orders and routes that record.

`ReplicationBaselineSender` encodes caller-selected authorized entities and enqueues them
on an established ordered connection; the connection retains delivery obligations.
An unexpected sender failure fences further sends because admission may be uncertain.
`ReplicationBaselineReceiver` stages complete baseline records from an already-authorized
ordered established-message stream. Configure the exact message type, stream, first
message ID, single-record message codec and authorized audience. Pass frames delivered
in order by the connection to `receive(frame)`, then release their delivery leases. The
receiver verifies the selected framing and consecutive IDs and fences the baseline on
malformed or unexpected frames. Its audience is fixed: callers must separately coordinate
recipient authorization and records with different audiences. These adapters do not
negotiate a schema, authenticate a peer, select entities or create the baseline boundary.
The sender reads each entity when `send` is called; the caller must supply a consistent
baseline snapshot and coordinate concurrent state and lifecycle updates.

`finish()` returns `baseline_incomplete` until the exact entity count is staged. The
caller must establish its lifecycle catch-up boundary before calling it: `finish()` seals
lifecycle and decoded-change admission and returns `baseline_catchup_pending` if records
or unused pre-admitted handles remain. Encoded state records can still be queued while
catch-up is pending; processed queue slots are reused within the same finite limits.
Process at most 32 records or unused handles per call with `step(reader, maximumWork)`
until it returns `"ready"`; the borrowed reader
must remain independently budgeted. Identity, exposure, visibility, payload and
per-attribute tick checks occur during application. A malformed or mismatched change
fails the baseline; no staged store is exposed. The caller must separately retain or
handle lifecycle and decoded-change messages arriving after the boundary.

Once ready, `getStore()` borrows the complete store. It can hold at most
`maximumLiveEntities` live records; a larger scope requires a new admission. Subsequent
spawns remain subject to the budget's global reservation limits. Dispose the
receiver, not the borrowed store, to retire its records and release the schema and
budget reservations. Cleanup fences reentrant disposal; if it reports a failure, retry
`dispose()` after resolving the underlying release error.

For local integration, `client:joinBaseline(identity, receiver)` installs a completed
baseline as a single-session `client.world`. The client and receiver must share the same
schema object; the caller retains the receiver and must keep it open until disconnect.
The view provides `get(id, generation, name)` and `getEpoch()` but no mutation methods.
Disconnect and client disposal fence the view, including retained references. If the view's
accounting or owned-transport cleanup fails, retry disconnect before reconnecting. A
successful disconnect closes and clears the old sessions; a subsequent connection can
install another completed baseline as a fresh view. Borrowed transports remain open and
already-bound transports are not rebound. This path does not support group admission or
in-place rebaseline.
After installation, `client:applyStateRecord(codec, tick, bytes, reader, valueReader)`
applies one complete caller-authenticated `StateRecord` to that view without exposing
the mutable store. It returns a result containing the number of newer attributes applied.
The caller still validates the sender, packet tick, framing, audience and session.

For an already established, caller-authorized message path,
`ReplicationStateReceiver:new` also accepts `baseline = receiver` while the client is
connecting. Complete state frames are then queued in that baseline's configured catch-up
capacity and return `"queued"`, including while catch-up is being drained. A full buffer
or an invalid frame fails the baseline instead of silently losing an accepted frame. Once catch-up is complete,
the adapter applies newer frames to the ready baseline even before installation. After
`joinBaseline`, it automatically switches to the exact installed view; `activate()` can
also make that switch explicitly. A disconnect or different connection attempt fences
the staging receiver. This adapter does not transport baseline or lifecycle records;
the caller must still coordinate their ordering and handle bounded-capacity failures.

```lua
-- The caller has already authorized, staged and finished this receiver.
local joined = client:joinBaseline(nil, receiver)
assert(joined.ok, joined.error)
local value, reason = client.world:get(networkId, generation, "position")
assert(not reason, reason)
-- Keep receiver open while the client uses the view; disconnect before retiring it.
assert(client:disconnect().ok)
assert(receiver:dispose())
```

This is a local staging and installation path, **not** a network baseline protocol. It
does not authenticate records, assemble fragments, establish a catch-up boundary or
authorize later updates. The eventual replication owner must perform those steps and keep
the receiver alive for as long as its store is in use.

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
