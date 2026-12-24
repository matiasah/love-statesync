# Library layers

> **Status: partially implemented.** Foundation primitives, parts of telemetry and
> codecs, standalone spatial transforms, an initial in-memory/UDP transport, and a
> routing-envelope, connected-header, message/fragment headers, fragment-envelope framing,
> numeric bootstrap offers and profile-width/vector/fragment selection,
> packet-outcome and message-association,
> round-trip estimation, adaptive send-budget, per-view replication change bookkeeping,
> audience-checked attribute payloads and bounded per-attribute-ordered replica storage,
> and a [fixed-owner loopback replication runtime](FixedReplicaRuntime.md) with validated
> client proposals, atomic complete snapshots and separate server links,
> explicit liveness tracking, receive-side
> acknowledgement-window, reliable sender/block retention, transactional ordered/unordered receive retention,
> bounded four-mode established delivery, optional fragment admission with bounded completion dispatch and terminal receive cleanup,
> bounded routing of pre-established connections,
> bounded fragment reassembly and sequenced filtering,
> local message declarations and bindings, opt-in service-operation and event payload bindings, named types, component attributes with defaults, entity composition and client-visible projections, services, operations and events,
> bounded type-descriptor reconstruction, standalone message-catalog transfer,
> provider-backed hash verification and remote binding
> and canonical named-stream mapping primitives exist.
> Bounded handshake, connection-state, and established-endpoint runtime owners exist around
> the packet primitives; authenticated bootstrap wire negotiation and session composition remain
> separate responsibilities.
> Initial bounded Session/Server/Client and World/EntityStore runtime owners exist for the
> standalone vertical slice, including systems, behaviours, control, atomic mutation, typed
> events, session state and fixed groups. World replication, multi-world cluster authority,
> real NAT provider fixtures and external authentication/handshake providers remain separate support-profile integrations.
> The stack below describes the target architecture, not an end-to-end runtime.
> See [README](../README.md#what-exists-today) and [Testing](Testing.md) for current
> implementation and evidence; unimplemented responsibilities remain plans.

love-statesync separates byte transport, protocol handling, game state, and replication so
each part has a clear responsibility. A standalone server and client use the core layers;
clustering and other specialized capabilities are optional. The
[Architecture](Architecture.md) document is the detailed source of truth for dependencies,
composition, and planned modules.

## Layer graph

```text
+------------------------------------------------------------------------+
| GAME / DEMO: definitions, systems, handlers, input, and presentation   |
+------------------------------------------------------------------------+
| COMPOSITION: server and client assemble the selected parts             |
+------------------------------------------------------------------------+
| L5  CLUSTER (optional): membership, replicas, handoff, takeover        |
+------------------------------------------------------------------------+
| L4  REPLICATION: scope, priority, baselines, deltas, interpolation     |
|     Optional: prediction, spatial, physics, file transfer, persistence |
+-----------------------------------+------------------------------------+
| L3  SESSION                       | L3  WORLD                          |
|     peers, sessions, ticks        |     entities, systems, changes     |
+-----------------------------------+------------------------------------+
| L2  CONNECTION                    | L2  SCHEMA                         |
|     handshake, delivery, packets  |     types, manifest, bindings      |
+-----------------------------------+------------------------------------+
| L1  TRANSPORT                     | L1  CODEC                          |
|     UDP or in-memory datagrams    |     typed values <-> bytes         |
+-----------------------------------+------------------------------------+
| L0  FOUNDATION: utilities, limits, clock, telemetry interfaces         |
+------------------------------------------------------------------------+

Adapters and exporters sit outside the stack and integrate platform services.
```

Errors follow the same ownership boundaries as state. A layer converts its failures into a
stable `Result`/reason code, releases only state it owns, and reports the event through the
owning composition root. Higher layers may add context but must not reinterpret a lower
layer's packet acknowledgement as handler completion or commit.

| Failure origin | Owner of the decision | Observable result |
| --- | --- | --- |
| Malformed bytes or packet authentication | Codec/connection | Reject the message or connection, increment a bounded reason counter, and never invoke application handlers. |
| Session identity/admission or world epoch | Session | Reject before world dispatch; do not allocate a world entity or reveal hidden state. |
| Handler/system/listener exception | Owning dispatcher/world/event hub | Isolate at the documented boundary, report local diagnostics, and continue unrelated bounded work. |
| Queue or work budget exhaustion | Queue/scheduler owner | Apply its declared overflow policy and return `busy`, `rate_limited`, `resync`, or terminal failure; never report success for dropped work. |
| Durable commit or cluster quorum failure | Commit gate/durability/cluster owner | Keep the outcome pending or unavailable; never acknowledge an uncommitted state transition. |

The columns are a way to group responsibilities, not two isolated pipelines. For example,
connection uses both transport and codec, and replication uses both session and world.
The [dependency table](Architecture.md#dependency-graph) specifies the allowed imports.
Arrows in the example below show data flow; they do not imply that lower layers import
higher layers.

## Layer responsibilities

| Layer | Planned responsibilities | Boundary |
| --- | --- | --- |
| **L0: Foundation** | Results, clocks, limits, events, sequences, pools, buffers, token buckets, and telemetry interfaces. | General utilities; no game, network, or replication policy. |
| **L1: Transport** | Send and receive bounded datagrams through `Transport`, `MemoryNetwork`/`MemoryTransport`, or nonblocking IPv4 `UdpTransport`. | Moves opaque datagrams; does not frame packets, negotiate peers, retry delivery, or interpret application messages. |
| **L1: Codec** | Define wire types and generate readers and writers for typed values and formats. | Converts values and bytes; does not own connections or game state. |
| **L2: Connection** | Handshake, packet framing, acknowledgements, reliable and unreliable delivery, ordering, fragmentation, congestion, keep-alive, and timeout. | Moves protocol messages; does not understand the application schema. |
| **L2: Schema** | Declare entity classes, attributes, operations, services, events, and message types; compile and bind the server's manifest. | Defines what data means and how it is encoded; does not host live entities. |
| **L3: Session** | Manage peers, sessions, negotiation, dispatch, ticks, time synchronization, and reconnecting. | Moves typed messages and service operations; does not depend on entities. |
| **L3: World** | Store worlds/entities, bind local behaviours, run systems, track changes, and manage transfers/operation routing. | Owns state and simulation, not sockets, event subscriptions or replication policy. |
| **L4: Replication** | Select what each peer receives, prioritize within budgets, send baselines and changes, apply replicas, and support interpolation. | Connects session traffic to world state; keeps game-specific rules in supplied policies and handlers. |
| **L5: Cluster** | Optionally coordinate servers, membership, partition ownership, replicas, handoff, and failover. | Adds distributed management; it is not required for a standalone server. |

### Connection versus session

A **connection** handles packet delivery to a remote endpoint. A **session** represents a
peer's longer-lived relationship with the server and can survive a lost connection for a
configured grace period. A packet acknowledgement indicates packet receipt, not that an
operation was committed or durably stored.

For example, when a connection drops, the connection's packet windows and key epoch are
retired immediately; the session remains detached only for its configured resume grace
period, and accepted operation receipts follow their own retention contract. A reconnect
must prove the session's resume credential and establish a fresh connection epoch before
replay or world traffic resumes. With opt-in multi-session transport, losing the shared
connection detaches every attached session, but each session's identity, quotas, resume
decision and eventual expiry remain independent.

### World versus replication

A **world** holds entities and their state. **Replication** decides which state a peer
receives and communicates it through the session. A client synchronizes only its active
world; in a cluster, each game server maintains replicas of all worlds. A world transfer
and a cluster management handoff are distinct operations. See [Worlds](Worlds.md) and
[Cluster](Cluster.md).

A physical map/environment is itself a game entity/composition within that namespace.

Audience ownership/read-policy changes use the
[revision-bound exposure contract](Worlds.md#visibility-revisions-and-owner-audience-changes),
not independent filtering against stale replica state. Cluster message authority follows
the [message-family matrix](ClusterMembership.md#message-acceptance-and-view-freshness),
not a blanket comparison to the newest global view. Composition admission and inherited
resource/workflow bounds apply across these layers; optional presence does not establish
support for every combination.
It is not a World resource or replication mode. Content replacement, doors and item state
follow ordinary entity lifecycles; only an actual namespace change uses world switching.
Optional import/presentation adapters remain outside both layers; see [Environments](Maps.md).
The Server composition root captures configured worlds/classes at construction and separately
provisions their designated extensible STI entities. The default class-only preset creates
an empty root without loading STI. Server-wide systems surround the ordered world ticks;
root-contributed systems remain world-scoped. See [Systems](Systems.md).

Named [behaviours](Behaviours.md) combine entity-scoped rules/resources with that scheduler,
not a second engine loop. State remains in declared components; presentation uses
read-only views, and injected event services depend only on neutral core lifetime handles.
Behaviour code is never downloaded with the manifest.

Cluster control owns evidence, committed member removal, fencing and slot recovery;
replication stages current authoritative baselines/catch-up. A removed server cannot
import stale worlds through ordinary join, and no world merge or local system can confer
ownership. See [Cluster recovery](ClusterRecovery.md); lower layers do not import it.

The world/session authority boundary owns membership, world epoch and permission checks;
replication applies the resulting audience and scope filters before encoding. Interest can
reduce traffic but cannot grant access, and replication cannot widen a world or audience
that the authoritative layers reject.

## Example: a state change reaches a client

```text
Server                                                  Client
------                                                  ------
game system changes entity state
        |
        v
world tracks the change
        |
        v
replication selects interested peers and encodes an update
        |
        v
session dispatch -> connection framing -> UDP transport
                                            |
                                            v
                           UDP transport -> connection -> session dispatch
                                                          |
                                                          v
                                               replication applies update
                                                          |
                                                          v
                                               client world holds the state
                                                          |
                                                          v
                                               game presents the result
```

The schema and codec supply the agreed types and byte formats; they are used by the
relevant steps rather than appearing as separate stops on every message's path. Initial
synchronization uses a baseline, while subsequent updates can use deltas. The server
defines the schema, and the client binds its manifest during connection setup. Actual
delivery, scope, and recovery depend on the message and configured policy; see
[Schema](Schema.md) and [Replication](Replication.md).

## Optional and cross-cutting parts

| Part | Role |
| --- | --- |
| Typed events | Schema-defined occurrences and listeners independent of entities; network subscriptions use sessions. See [Events](Events.md). |
| Prediction and spatial | Client prediction and lag compensation, or optional spatial transforms and parenting. The common transform/no-op interface is baseline. See [Replication](Replication.md#prediction-and-lag-compensation-optional-module) and [Transforms](Transforms.md). |
| Physics | Optional body bindings and isolated, entity-anchored simulation spaces, behind an injected backend. See [Physics](Physics.md). |
| File transfer and persistence | Optional file delivery, or checkpoints and warm restart. See [File transfer](FileTransfer.md) and [Resilience](Resilience.md#checkpoints-and-warm-restart). |
| Atomicity and durability | Optional mutation scopes, durable request outcomes, and recoverable cross-slot transactions have separate guarantees and prerequisites. See [Transactions](Transactions.md), [Durable operations](DurableOperations.md), and [Cluster transactions](ClusterTransactions.md). |
| Adapters | Integrate LÖVE, optional per-entity STI content import, or an optional Kubernetes cluster provider without making them core dependencies. See [Architecture](Architecture.md#dependency-graph). |
| Telemetry | Shared meter/tracer/pipeline, dedicated scoped logger per runtime component, optional destinations and one library-wide byte-output formatter (text by default). Log routes never import gameplay/cluster or provide durability. See [Telemetry](Telemetry.md) and [Logging](Logging.md). |

The server and client composition roots connect these pieces using narrow interfaces.
Optional modules are loaded only when selected; lower layers must not require them.
Declarations are shared immutable definitions, while IDs, codecs, stubs, and handlers are
bound per world or connection. The planned clock advances through update calls, not getters.

## Overload and DDoS boundaries

Protection is not a single layer, and a separate thread per client is not the planned
defense. The design calls for bounded work and queues throughout the stack:

| Boundary | Planned protection | Limit |
| --- | --- | --- |
| Upstream and host | UDP mitigation, firewall and operating-system controls. | Outside the Lua library; needed when traffic saturates the link or host. |
| Transport and connection | Bounded reads, cheap validation, global budgets, and stateless address challenges before allocating connection state. | Traffic can already fill a shared OS receive queue before Lua sees it. Protected admission requires a host-supplied vetted provider. |
| Session and operations | Bounded joins, authentication and baseline work; per-peer and global quotas; fair scheduling after admission. | A reachable or authenticated client can still be abusive; fairness is not guaranteed under arbitrary floods. |
| Game and optional services | Bounded handlers, queues, fan-out, storage and external-service work. | The host game remains responsible for its own business rules and blocking work. |

These are planned safeguards, not an availability guarantee. See
[DDoS protection](DDoSProtection.md) and [Security](Security.md) for the full contracts,
provider requirements, and deployment limits.
