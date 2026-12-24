# Typed events and listeners

> **Status: local lifecycle core and local typed-event declarations implemented.**
> `core.EventListener` and `core.EventEmitter` provide the explicitly described local API
> below; [Schema](Schema.md#implemented-local-typed-event-declarations) documents typed
> declarations and opt-in local payload binding. EventHub, schema-bound occurrences and
> network/durable delivery remain plans.
> Event names in examples are game/demo definitions, not bundled types.

An event announces that something happened. Unlike an entity it has no live net id, owner,
update loop, or mutable replicated state. Unlike an operation it does not target one method:
zero or more listeners independently receive an immutable occurrence.

Event classes are defined with typed attributes, travel in the server's schema manifest, and
bind by stable name on clients. An event may carry an entity reference as ordinary data,
but never needs an entity in order to exist or be delivered.

## Components and separation

```text
  EventType definition
  name + typed attributes + direction + delivery policy
                 |
                 v
  SchemaCompiler / Manifest / Binder
                 |
                 v
  +-------------------+
  | bound EventHub    |  server, client, or local runtime
  +--------+----------+
           |
           v
  validate -> audience/subscriptions -> encode -> session messages
                                                   |
                                                   v
                                          receiving EventHub
                                                   |
                                                   v
                                        immutable occurrence
                                                   |
                                                   v
                                       disposable listeners
```

`core/EventEmitter` handles local lifecycle notifications such as disconnects.
`EventHub` is a higher-level typed publish/subscribe facility, not a way for arbitrary
internal events to become remotely accessible. Its implementation depends on schema/session
and core utilities, never on `world/`.

Entity [behaviours](Behaviours.md) may use injected event facades, but events do not require
behaviours. Behaviour lifecycle and coalesced state reactions are local world mechanisms,
not automatically published typed events or network subscriptions.

## Implemented local lifecycle emitter

This foundation API is available by full module path, without a `statesync` facade,
World, sockets, FFI, clocks or telemetry exporters. It is not the typed EventHub described
in the rest of this document. Local arguments are borrowed references, **not immutable
occurrences**; do not use this API to bypass peer-input validation or payload admission.

### Construction, registration and publication

`EventEmitter:new({ budget, events, capacity?, maximumListeners?, eventsPerUpdate?,
logger? })` accepts a Budget and a dense list of 1–64 unique ASCII identifier names,
each at most 64 bytes. Names are copied; caller edits cannot change the registry.
Unknown options, malformed declarations, unavailable construction capacity and invalid
listener roles are named programmer errors. No callback runs during construction.

| API | Implemented local contract |
| --- | --- |
| `EventListener:new({ logger = parent }?)` | Initialize a subclass with a class-owned `onEvent` override and dedicated logger; registration borrows it. |
| `emitter:on(name, listener, { once = true }?)` | Return an admission Result carrying an immutable, independently disposable registration. Each call registers independently, even for the same listener. Only `once` is currently supported. |
| `emitter:emit(name, ...)` | Return shared admission for zero through four borrowed arguments. Supply the captured name and **exact** positional arity to `listener:onEvent(name, ...)` later. Nil, false and absent arguments remain distinct. |
| `emitter:update()` | Dispatch at most the initial `eventsPerUpdate` occurrences. Return `event_listener_failed` if any callback failed; other eligible attempts still run. |
| `registration:isDisposed()` / `:dispose()` | Inspect eligibility or idempotently revoke just this registration, without closing the listener or siblings. |
| `listener:dispose()` | Revoke future invocations and retire its logger. An emitter skips/reclaims its registration when that event is next dispatched; retained registrations can also be explicitly disposed. |
| `emitter:getPendingCount()` / `:getListenerCount()` | Inspect pending/borrowed records and retained registration slots without progressing anything. |
| `emitter:getCallbackFailures()` / `:getDiagnosticFailures()` | Return a saturating count and saturation flag, separately for callbacks and failed diagnostic-port emissions. |
| `emitter:getFault()` | Read the latched construction/cleanup code, or nil; never returns the caught exception. |
| `emitter:dispose()` | Refuse while queued/in-flight work remains; otherwise revoke registrations and retire owned resources. Borrowed listeners, Budget and parent logger remain open. |

Subclass constructors call `EventListener.new(self, options?)`. Bare functions, unrelated
objects, inherited abstract methods, per-instance `onEvent` fields and disposed listeners
are rejected. Dispatch captures the class-owned method at registration, not a mutable
instance callback field. Registrations are immutable value capabilities, not independent
runtime logger owners. Their unique records are never recycled into another capability;
old disposed handles cannot revoke later registrations.

### Bounds, borrowing and ordering

Bootstrap ceilings in `Limits` are `localEventNames = 64`, `localEventNameBytes = 64`,
`localEventQueue = 1024`, `localEventListeners = 1024`, `localEventDispatch = 128`.
Queue/listener defaults equal their ceilings; the update default is min(128, capacity).
Explicit positive integer overrides may reduce those limits. No global mutable profile
or negotiated setting is introduced.

An emitter reserves `maximumListeners` units in the Budget's `listeners` dimension and
`2 * capacity + 1` units in `items`: one owner, reusable argument records, and the owned
RingBuffer's slots. The FIFO reserves zero bytes because it stores internal references,
not encoded/copied payloads. These are logical capacity units, not measured Lua/native
heap sizes. Every publisher must separately own/admit referenced strings, tables or
native resources for their retained lifetime; unknown deep payload cost is not zero.
Mutable arguments expose their state at dispatch, not a publication-time snapshot.
Never recycle a transient receive buffer while a notification borrows it.

Full queues fail `event_queue_full`; full retained registration capacity fails
`event_listener_capacity`. Unknown names fail `unknown_local_event` and more than four
arguments fail `event_argument_limit`. These failures change neither queue contents nor
registration order. Accepted no-listener occurrences still consume capacity until update.
Registration origin numbers never wrap; exhaustion fails `event_registration_exhausted`.
They are owner-local diagnostics, not durable/global identities.

The ordered listener cohort is captured when an occurrence **begins dispatch**. A listener
installed after publication but before dispatch is eligible; one installed during its
callback begins with the next occurrence. Immediate revocation skips future attempts,
including an original next/tail listener. Removed records retain their snapshot links and
capacity until the current occurrence finishes. Thus remove/re-register churn cannot
over-admit borrowed listener capacity or break traversal. `once` is revoked before invocation.

The current FIFO head remains charged through every callback; a recursively emitted
occurrence cannot overwrite it. Update captures its initial occurrence count, so recursive
emissions wait for another update even when the configured slice has spare room.
The library attempts at most `eventsPerUpdate * maximumListeners` callbacks per update,
plus bounded list/queue bookkeeping. Game callbacks are cooperative/non-yielding and must
bound their own work; this is not elapsed-time preemption. Nested update fails
`reentrant_update`; disposal during dispatch fails `event_emitter_in_use`.

### Errors and cleanup ownership

Each listener failure, including `error(nil)`, is isolated. The owner emits only the
declared event name, owner-local registration number and Lua exception type at
`local_event.listener_failed`. It never converts, stores or exports arbitrary exception
objects/text or event arguments. Raising/rejected/invalid logging-port outcomes increment
separate diagnostic failure accounting, with no recursive fallback. Both counts saturate
at 2^48−1 rather than wrapping. Enabled logging has its separate pipeline budgets;
the default no-output port performs no formatting or I/O.

Pending publications prevent disposal without changing eligibility or dropping work.
Revoke registrations and drain bounded updates if callbacks are no longer wanted.
Cleanup failure returns `event_disposal_failed`, fences further registration/emission/
updates and retains unreleased accounting for `dispose()` retry. No resources are reported
reclaimed until their owned ports retire.

Ordinary construction failure rolls back capacity and raises
`event_emitter_initialization_failed`. If that rollback itself fails, `new` instead throws
the **fenced emitter instance** as an ownership handoff, never returns it as successful
construction. Catch with `pcall`, test `Class.isInstance(errorValue, EventEmitter)`,
inspect `getFault()` and retain/retry `dispose()` until successful. Do not stringify or
discard that owner while its Budget remains charged. This covers partially acquired
resources; injected providers remain responsible for any resource they fail to return.

### Local example

```lua
local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local EventEmitter = require("statesync.core.EventEmitter")
local EventListener = require("statesync.core.EventListener")

local Observed = Class.define("Observed", EventListener)
function Observed:onEvent(name, ...)
    self.name, self.argumentCount, self.first = name, select("#", ...), ...
end

local budget = Budget:new({ limits = Limits:new({ items = 17, listeners = 4, bytes = 0 }) })
local emitter = EventEmitter:new({
    budget = budget, events = { "changed" }, capacity = 8, maximumListeners = 4,
})
local listener = Observed:new()
local registered = emitter:on("changed", listener, { once = true })
assert(registered.ok)
assert(emitter:emit("changed", false, nil).ok)
assert(listener.name == nil)
assert(emitter:update().ok)
assert(listener.name == "changed" and listener.argumentCount == 2 and listener.first == false)
assert(registered.value:isDisposed())
assert(emitter:dispose().ok)
listener:dispose()
assert(budget:dispose().ok)
```

Typed capture, filters, activation-owner handles, transactions, remote subscriptions and
durable delivery below remain separate unimplemented layers. A local emitter does not
silently provide any of those guarantees.

## Definitions and API

```lua
-- Demo: server declaration. This is not an entity or a service.
local RoundFinished = sync.EventType:new("RoundFinished")
    :attribute("round", T.uint32)
    :attribute("winningGroup", T.string8)
    :attribute("score", T.int32)
    :publishedBy("server")
    :delivery("ordered")

-- Client files may declare just the name; its field layout comes from the manifest.
local RoundFinishedClient = sync.EventType:new("RoundFinished")

local RoundListener = sync.Class.define("RoundListener", sync.EventListener)

function RoundListener:onEvent(event, context)
    self.presenter:showRoundResult(event.winningGroup, event.score)
end

local subscription = client.events:listen(RoundFinishedClient, RoundListener:new({ presenter = presenter }))
local networkSubscription = client.events:subscribe(RoundFinishedClient)

-- Server game logic: no entity instance is involved.
server.events:publish(RoundFinished, {
    round = 7, winningGroup = "blue", score = 42,
})

subscription:dispose()
networkSubscription:dispose()
```

The lifecycle `server.events:on("peerJoined", listener)` API accepts an `EventListener`
instance, not a bare function.
`listen` and `publish` are typed-hub methods on the composed facade; string lifecycle names
cannot be passed as network event classes. A local `sync.EventHub:new({ schema = schema })` supports
the same typed definitions/listener API without sockets or a world.

| API | Contract |
| --- | --- |
| `Schema:event(name)` / `sync.EventType:new(name, options?)` | Declare or retrieve an event class in an explicit/default schema; definitions freeze with the schema. |
| `EventType:attribute(name, type, options?)` | Ordered payload field; options initially allow a validated default, not mutable state or interpolation. |
| `EventType:publishedBy("server" or "client")` | Required network direction. A local hub accepts local publishing without implying remote authority. |
| `EventType:delivery(mode)` | One of the four existing delivery modes; default `ordered`. |
| `EventType:entityAssociation(field)` | Declare a stable entity-identity payload field as this occurrence's subject. Associated cluster events use the retention contract below by default; this does not grant access to the entity. |
| `EventType:durable(options)` | Optional server-published retained stream backed by an outbox and capable store. |
| `hub:listen(eventType, listener, options?)` | Register an `EventListener` instance and return a disposable handle; options include `once`, owner handle, and an optional `EventFilter` instance. |
| `hub:subscribe(eventType, options?)` | Request a server-authorized network subscription, optionally with a replay cursor; return a handle and async acceptance result. |
| `hub:publish(eventType, values, options?)` | Validate and publish once; return admission `Result`, not proof every subscriber processed it. |
| `hub:status(eventId)` | Query a durable publisher receipt where retention and authorization permit. |

`listen` installs a listener object, not a remote permission; call `subscribe` explicitly for network
delivery. One authorized subscription can feed multiple local listeners. Listeners can be
registered before connect, but network subscriptions activate only after schema binding and
authorization.

On a shared multi-session connection, network subscriptions, publisher identity, replay
cursors and audience checks belong to the explicitly selected session, not the socket.
A sibling session's subscription does not grant delivery; see [Multiple sessions](MultiSession.md).

## Occurrences and field behavior

- Each occurrence has a type and validated immutable payload, plus context: event id,
  publisher principal, optional tick, stream sequence, and optional trace context.
- Payload fields use the same codecs, limits, defaults, and manifest composition as other
  typed messages. No functions or metatables are downloaded. Field names cannot collide
  with reserved occurrence members.
- A listener cannot mutate an occurrence or retain a pointer into reused decode storage.
  Published values are copied/frozen into an owned representation; retaining an occurrence
  is safe. A later measured borrowed-view API would need a separate explicit lifetime.
- Structured values require read-only containers or defensive copies; an `__newindex`
  metatable alone does not make an already populated Lua table immutable.
- Clients may bind only a name and a listener. Strict binding requires declared required
  event contracts, not one handler per event class. An event with no listeners is valid.
- Unknown event types never shift the message parser; reject during negotiation or skip a
  bounded event envelope. Field shape changes participate in the schema hash.

## Entity-associated events after despawn

An event can describe a historical occurrence concerning an entity without requiring a
live entity at delivery. An explicit `entityAssociation(field)` declaration identifies
the subject field; it carries a stable global entity id and world-instance identity, not
a recyclable local net id or a live object reference. Multiple entity references may be
payload data, but the declared subject supplies this contract. The event also carries
the publisher incarnation, unique event id, schema version and sequence, with any values
listeners need captured in the immutable payload at publication. A historical reference
resolves to an identity/tombstone, not an automatically resurrected entity or its mutable
attributes.

The field uses the planned historical-identity wire type described in
[Codec](Codec.md#wire-types); the existing `entity` type resolves a live, connection-local
handle and cannot supply this contract. The association, type and delivery policy are
schema/cluster-manifest data, validated at binding and version negotiation.

```lua
-- Planned game declaration; this event remains meaningful after its subject is gone.
local ContactRecorded = sync.EventType:new("ContactRecorded")
    :attribute("subject", T.entityIdentity)
    :attribute("amount", T.int32)
    :entityAssociation("subject")
    :publishedBy("server")
```

`entity:identity()` returns an immutable identity value capturing the global id and
current world-instance id while the entity is live. It can be copied into an event payload
and retained after despawn. The world component describes publication context; it does not
change the global identity or grant access to either world or entity.

| Planned cluster event API | Contract |
| --- | --- |
| `server.cluster.events:subscribe(eventType, options?)` | Request a bounded, authorized server-zone subscription; return a handle and asynchronous admission result. Unsubscription must resolve or explicitly cancel previously accepted deliveries. |
| `server.cluster.events:publish(eventType, values, options?)` | Validate a server-published event and bounded destination selection (`options.recipients` contains zone ids); return an admission result and event id. Admission is not recipient acknowledgement or listener completion. |
| `server.cluster.events:status(eventId)` | Return bounded per-event delivery/cancellation status to an authorized caller while retained, or an explicit unavailable/expired result. |

These are methods on the optional cluster facade, not callbacks or client-side authority.
The sender snapshots authenticated, authorized destination zones and their membership
incarnations at admission. New subscriptions do not join an already admitted recipient
set; membership changes reconcile existing obligations and cannot silently acknowledge
them. Admitted incoming cluster events dispatch through the receiving server's local
typed hub; subscriptions and listeners remain separate. Ordinary local and client event
APIs keep their separate contracts.

For entity-associated **cluster** events, the default is reliable, in-memory delivery to
the bounded, authorized server recipients selected when publication is admitted. A live
publisher retains the event and retries across link loss, reconnect and handoff until each
selected recipient acknowledges safe admission to its own bounded dispatch queue. An
acknowledgement means queue admission, not successful listener side effects; listener
failures are reported under the existing dispatch contract. Receivers deduplicate by event
id and, with the default ordered mode, preserve per-publisher stream order including
across a despawn. A subscriber added later is not retroactively included. This contract does not
silently convert all ordinary non-associated events or client subscriptions into retained
streams. An explicitly declared weaker delivery mode is an opt-out and has its stated
loss behavior.

Publication admission reserves local event bytes and bounded recipient tracking before
reporting success; an offline recipient need not reserve space until it receives the
event. A receiver reserves queue and deduplication capacity before acknowledging it;
otherwise the publisher keeps retrying. A bounded tombstone records the dead subject's
identity, lifetime/epoch and relevant pending delivery state; it is not an entity and
need not retain all attributes. Reserve the tombstone/barrier capacity required by an
accepted despawn before its commit; if unavailable, fail despawn before mutation and
report backpressure. Once committed, despawn invalidates live handles and control
immediately under existing rules; it does not discard admitted occurrences. Delayed
admitted events from a remote server can arrive
after the local despawn and still reach authorized listeners. Do not compare clocks to
decide whether an event existed before a despawn: validate its source and publication
record/sequence, and treat independent publishers as concurrent unless a documented
causal barrier orders them. New publication against a subject already known dead at the
publisher is rejected unless a separately authorized event type explicitly permits a
historical subject. Such a new historical occurrence uses its own publication epoch; it
does not reopen the sealed live-subject epoch or resurrect the entity.

Despawn seals the subject's publication epoch against a bounded committed membership and
publisher set. Each eligible publisher observes the seal, stops accepting ordinary events
for that epoch, and sends a per-recipient end watermark after all its earlier admitted
occurrences. A recipient retains the tombstone until it has applied the relevant watermarks,
pending occurrences and deduplication acknowledgements, including for publishers whose
events were delayed before the recipient saw any event. Membership changes fence old
publisher incarnations and reconcile outstanding work; a newly joined publisher cannot
publish under the sealed epoch. If a publisher cannot provide a watermark, keep the
barrier unresolved or report an explicit terminal cancellation/loss under the chosen
failure profile; timeout alone is not proof of completion. This is a causal admission
boundary, not a claim that independent servers agree on the wall-clock order of death and
publication.

State updates, inputs and entity-method commands are not historical events: late stale
updates cannot revive the entity, and commands still require a live target, current
authority and authorization at dispatch. Never turn arbitrary delayed traffic into a
valid event. Listeners receive an immutable occurrence rather than a live dead-entity
handle; authorization is rechecked at delivery and denied recipients are explicitly
reported rather than leaked data. Cross-publisher ordering and exactly-once arbitrary
listener effects are not promised.

Retain pending occurrences until selected recipients acknowledge or an explicit terminal
cancellation is recorded; retain tombstones and deduplication state until the applicable
watermarks and retry-exclusion proof also permit cleanup. A disconnect, timeout, baseline
reset or queue pressure cannot silently mark delivery successful.
The receiver keeps deduplication state until a sender-confirmed acknowledgement watermark
or equivalent proof excludes retries, not merely until its local dispatch runs. If that
proof is unavailable, retain the bounded state and apply backpressure.
Bound recipient count, pending bytes, tombstones and retry work per update, not the number
of attempts before an automatic discard. If capacity is unavailable, reject publication
before acceptance or backpressure the producer. Permanently unreachable
recipients require an explicit operator/game cancellation with a reported failure; delivery
cannot be guaranteed after cancellation. A server crash can lose in-memory work: opt in to
the existing capable durable outbox and recipient cursor/receipt contract when survival
across process loss is required. The durable profile must persist both pending sender
records and recipient admission/deduplication before their respective acknowledgements;
required entries stay pinned until acknowledgement or explicit cancellation, rather than
being silently evicted by ordinary replay retention. No quorum or storage capability means
no durable success.
Recovery and membership changes must not reinterpret a lost volatile event as delivered.
Handoff preserves pending records before acknowledging transfer. After an unrecoverable
volatile publisher failure, a caller querying an event it knows about gets unknown or
unavailable, not fabricated completion; the system may not know about events that existed
only in the lost process.

This default applies to the cluster event route, not automatically to clients, which retain
their declared scope, subscription and replay contracts. The standalone hub remains usable
without entity/world or cluster dependencies: the association is declared schema metadata;
an optional world/cluster adapter supplies identity and retention.

## Publishing, direction, and authorization

The server controls allowed publishers, subscribers, topics, and audiences. Audience is
explicit peers, all authorized subscribers, or a server-defined group; entity scope and
ownership are not prerequisites.

Client-published events terminate at server listeners only after publisher authorization,
rate and byte limits, schema validation, and subscription policy checks. They are untrusted
input, not authoritative facts. A server handler may publish a separate server event; the
hub never blindly rebroadcasts client payloads or publisher identities.

Subscription churn, replay, and client-published fan-out consume bounded per-peer,
principal (when authenticated), and global work/output budgets. Admission occurs before
expensive fan-out; retained durable entries cannot be silently discarded under overload.
See [DDoS protection](DDoSProtection.md#fairness-and-bounded-work).

Subscriptions accept only bounded declarative filters on allowlisted fields/topics, never
remote Lua predicates. Local listener filters are `EventFilter` objects executed only locally.
Recheck audience permissions when sending live or replayed events. Do not send sensitive
fields to an unauthorized subscriber and rely on a local filter to hide them.

## Listener dispatch and lifecycle

1. Queue accepted occurrences and dispatch them in `update`, after a local atomic scope
   commits. `publish` inside a scope captures intent; an abort emits nothing.
2. Snapshot the ordered listener-handle list for an occurrence. New registrations begin with
   the next occurrence. Disposed listeners are skipped even if they were in the snapshot.
3. Remove a `once` listener before invoking it, preventing recursive double invocation.
4. Catch and report each listener error with its origin; continue other listeners. Failure
   does not roll back an already committed event or another listener's state.
5. Reentrant publication queues a later occurrence rather than recursively invoking it.
   Bound queued bytes, listeners, dispatch work, and publications per update.

Handles may belong to a module/resource owner and dispose together. Disconnect cancels
session subscriptions and pending replay work, but local listener handles survive until
disposed, allowing reconnect. Reconnect reauthorizes subscriptions; it never duplicates
the local listener list. Hub disposal releases everything.

### Behaviour-owned listeners

A `Behaviour` is not an `EventListener`. Compose a game-defined listener subclass that
explicitly delegates to an eligible behaviour; do not flatten listener methods into the
entity or infer subscriptions from method names. It must handle `getBehaviour` failure and
recheck the exact activation before an action, not retain a stale instance as permission.

An activation exposes a neutral core lifetime handle as `context.owner`. Passing it through
`listen`'s existing `owner` option binds that local listener to that activation:

```lua
-- Illustrative game code inside a behaviour; all named objects are class instances.
self.listenerHandle = events:listen(InteractionRecorded, listener, {
    owner = self.context.owner,
})
```

`events` is an injected compatible facade, `InteractionRecorded` a game-declared event, and
`listener` an `EventListener` subclass instance. Before each invocation, the hub checks
owner validity as well as handle disposal; revoked owners are skipped even from an existing
snapshot. The hub releases their registrations without relying on successful game cleanup.
It uses the core handle contract and never imports `world/` or knows an entity's class.

Binding/activation occurs only after coherent installed state, not for staged/aborted
spawns. Deactivation revokes the owner before teardown callbacks, preventing listener
reentrancy from running stale work. Scope exit, semantic disable, transfer, authority loss
and recovery each end the applicable activation; a new one gets a fresh owner.

Local listeners still do not request network delivery. Network subscriptions are explicitly
acquired, authorized and released by their actual owner; disposing one behaviour must not
close a borrowed shared subscription. Re-entry/reconnect must not multiply listeners,
republish an old occurrence or reset a durable cursor. A historical entity-associated event
may reach independent listeners after behaviour teardown; it does not recreate a behaviour.

Disposal or an inactive delegate is not proof of durable gameplay processing. Consumers
requiring effects preserve their own receipt/cursor and managed-state commit contract;
ordinary queue-admission acknowledgements remain distinct. Behaviour listeners get no
stronger ordering with state replication or physics than any other listener.

## Delivery, replay, and slow subscribers

Retained occurrence/watermark/tombstone capacity participates in lifecycle preflight
(R040/R060). A game may commit logical death before physical retirement when cleanup is
backpressured; it may not discard an admitted occurrence to make room. Authorized explicit
cancellation records failed delivery and cannot erase unrelated prepared/durable state.
Expose the exact pinned obligation and recipient/publisher incarnation through bounded
authorized status, not payload-bearing logs.

Queue ACK is not listener success. Ordinary listener failure is reported without an
automatic business retry; process-loss-safe processing requires cursor/event-id receipt
and managed mutation committed together. Test crash after queue ACK separately from crash
after durable processing, and keep both guarantees visible in API examples.

[Cluster recovery](ClusterRecovery.md) quarantines stale application caches separately from
admitted event/outbox/tombstone/cursor state. Removed behaviour owners and old publication
epochs stay fenced, but their disposal is not a recipient acknowledgement. A replacement
entity baseline does not replay gameplay handlers or prove historical listener effects;
retained occurrences still follow the explicit ordinary/durable contract below.

| Mode | Guarantee |
| --- | --- |
| Local occurrence | Dispatch once to eligible local handles while the hub runs; no persistence. |
| Ordinary network event | Existing connection delivery mode. Ordered events are ordered within their declared stream, not globally across publishers. Offline subscribers miss events. |
| Durable event stream | Publish through a durable outbox, assign a stable event id and per-stream sequence, retain a bounded log, and replay from a subscriber cursor. Delivery is at least once. |

The publisher's durable receipt proves the event was committed to its stream/outbox, not
that every subscriber processed it. Auto-acknowledgement records delivery, not arbitrary
listener effects. Consumers needing one durable effect commit their cursor/event-id receipt
and managed-state mutation together using [durable operations](DurableOperations.md).
An external sink must deduplicate the same event id.

Retention limits are advertised. A replay cursor behind the retention floor yields
`replay_gap`; the subscriber must choose resync from authoritative state, application-level
recovery, or failure. Never silently resume at the newest event. A baseline does not replay
events and cannot replace a durable processing cursor.

Each subscription has bounded pending bytes and credit. Ordinary overflow drops only if
the event contract explicitly permits it and reports the gap; otherwise pause/refuse work
or disconnect the slow subscription, not unrelated peers. Durable subscribers lag within
retention or get an explicit gap. Publisher admission fails when retained outbox capacity
is exhausted; it cannot erase committed events to claim success.

Durable scope publication shares the state/receipt/outbox commit, so a failed handler cannot
publish a success event. Cross-slot publication waits for the transaction's durable commit
decision and uses a deterministic event id for retries; see
[Cluster transactions](ClusterTransactions.md). Local listener execution is never itself
part of a distributed atomic commit.

## Tests and operational visibility

Test a hub with no entities loaded; manifest-only client binding; zero/multiple listeners;
disposal during dispatch; once plus reentrant publishing; immutable retained payloads;
listener failure isolation; module cleanup; authorization/filter changes; bounded overflow;
reconnect without duplicate listeners; replay duplicates and retention gaps; and a crash
between durable publish and subscriber acknowledgement. For associated cluster events,
delay and duplicate a valid admitted event until after despawn, including a handoff and a
temporary link outage; assert delivery once to the live receiver queue and a dead subject
identity without revival. Exercise conflicting publisher order, stale commands, missing
recipients, authorization changes, saturation/backpressure, explicit cancellation,
process loss under both profiles, and tombstone/deduplication cleanup.
Also test activation-owned listener revocation during a dispatch snapshot, failing cleanup,
scope re-entry, disabled/failed delegates, stale completion and recovery without duplicate
subscriptions or automatic durable cursor acknowledgement; see
[behaviour acceptance](Testing.md#entity-behaviour-acceptance).

Measure events published/delivered/rejected, listener failures, active subscriptions,
queued bytes, replay gaps, and cursor lag using low-cardinality type/direction/reason labels.
Treat payloads and private topic values like operation arguments: never log them by default.
