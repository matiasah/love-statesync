# Architecture

> **Status: target architecture; implementation is partial.** The diagram includes
> both existing modules and planned components. See the
> [roadmap status](Roadmap.md#implementation-status) for current boundaries.

love-statesync is a stack of layers. Each layer exposes a small interface upward, observes
the layer below through events, and knows nothing about the layers above it.

## Supported profiles and composition admission

The [100-risk resolution plan](RiskResolutionPlan.md) adds explicit deployment/evidence
boundaries without introducing another engine layer (R001-R008). The first integration
checkpoint is the standalone vertical slice; the approved programme includes the later
specified optional features and their qualification. An explicitly unprotected development profile is limited
to memory/loopback use; remote protected, durable, cluster and native/observability
integrations require their qualified capabilities.

The composition root validates one finite supported-combination manifest before readiness:
schema/application compatibility, selected modules, provider implementation/version,
runtime/OS, operation-level asynchronous capabilities, authority/failure model and limits.
Module presence is not capability proof. An unsupported combination fails explicitly before
gameplay; no safety-bypass flag or silent downgrade is part of the production design.
In particular, grouped failover, mixed-schema rollout, native-physics durability and
cross-space collision coupling remain unsupported until their separate gates pass.

The initial provider policy is qualified host injection, not a bundled improvised
consensus/crypto protocol or a worker hiding synchronous storage. Evidence records are
versioned with the selected profile; test-only memory providers cannot qualify production
durability or authority.

## Layer stack

```text
+-----------------------------------------------------------------------------+
|                           GAME OR DEMO CODE                                 |
|     entity classes, components, operation handlers, systems, presentation   |
+-----------------------------------------------------------------------------+
|  COMPOSITION ROOTS        Server.lua      Client.lua      init.lua (facade) |
+-----------------------------------------------------------------------------+
|  L5  CLUSTER (optional)   Zone  Membership  PartitionMap  ZoneLink  Handoff |
|                           BackupReplicator  Takeover                        |
+-----------------------------------------------------------------------------+
|  L4  REPLICATION          Replicator  Scope  Priority  StateCodec  Baseline |
|                           ReplicaApplier  InterpolationBuffer  StateAudit   |
|      PREDICTION (opt.)    InputBuffer  Predictor  LagCompensation  History  |
|      TRANSFER (opt.)      FileCatalog  TransferManager  FileStore           |
|      SPATIAL (opt.)       Transform  EntityTransform  Hierarchy             |
|      PHYSICS (opt.)       PhysicsContext  PhysicsSpace  BodyBinding         |
|      PERSISTENCE (opt.)   Checkpointer  SnapshotStore                       |
+--------------------------------------+--------------------------------------+
|  L3  SESSION                         |  L3  WORLD (ECS)                     |
|      SessionServer  SessionClient    |      World  Entity  EntityStore      |
|      Peer  Session  Negotiation      |      Query  System  ChangeTracker    |
|      TickClock  TimeSync  Dispatcher |      OperationRouter                 |
|      LoadGovernor                    |                                      |
+--------------------------------------+--------------------------------------+
|  L2  CONNECTION ("packet layer")     |  L2  SCHEMA                          |
|      Endpoint  Connection  Handshake |      Schema  EntityClass  Component  |
|      AckTracker  Channels  Fragments |      Attribute  Operation  Service   |
|      SendQueue  Coalescer  Congestion|      MessageType  Manifest  Binder   |
+--------------------------------------+--------------------------------------+
|  L1  TRANSPORT                       |  L1  CODEC                           |
|      Transport (interface)           |      ByteWriter  ByteReader          |
|      UdpTransport (LuaSocket)        |      WireTypes  Format               |
|      MemoryTransport  Conditioner    |      FormatCompiler  backends        |
+--------------------------------------+--------------------------------------+
|  L0  FOUNDATION   Class  Result  Limits  Clock  EventEmitter  Handle        |
|                   Pool  RingBuffer  Sequence  TokenBucket                   |
|      TELEMETRY    Meter  Tracer  Logger   (no-op without signal consumers) |
+-----------------------------------------------------------------------------+

   ADAPTERS (outside the stack, may depend on any layer)
   adapter/system/       SystemClock (optional LuaSystem monotime source)
   adapter/love/         LoveAdapter, ThreadedTransport, Compressor, Hasher,
                         SchemaCache and FileStore storage
   adapter/sti/          StiAdapter (optional entity-backed content import)
   integration/sti/      StiWorldEntity, BasicStiWorldEntity (class-only preset)
   telemetry/exporter/   MemoryExporter, ConsoleExporter, OtlpHttpExporter,
                         PrometheusHost and its HTTP adapter
```

The left column moves bytes. The right column gives bytes meaning. They meet only at the
session and replication layers.

## Required and optional parts

An executable [fixed-owner replica development profile](FixedReplicaRuntime.md) is composed
by the top-level `ReplicaServer.lua` and `ReplicaClient.lua`. Its `SnapshotStream`,
`StaticTopology` and `ClientWritePolicy` primitives remain in `replication/`; the explicit
loopback-only borrowed-transport adapter is `session/DevelopmentEndpoint.lua`. Lower layers
do not import either composition root or cluster code. This bounded static profile does not
implement the general lifecycle or cluster ownership contracts shown in the target graph.

A standalone server with one default world is the baseline. Multiple worlds are a core
capability and do not require clustering or STI. Everything marked optional is a separate
module that the layers below it never require, and that is not loaded unless it is asked for.

The current `Server` and `Client` composition roots live at `src/statesync/Server.lua`
and `src/statesync/Client.lua`. The facade imports the class bootstrap directly from
`statesync.core.Class`.
The partial `require("statesync")` facade exposes these roots and the existing class,
budget, limits, schema and wire-type declarations. Network session negotiation,
automatic replication and the remaining facade APIs are still planned.

| Part | Loaded when | Document |
| --- | --- | --- |
| Foundation, codec, transport, connection, schema, session, world, replication | Always | this document |
| Multiple worlds and transfers | Constructor configuration declares additional worlds; default is one | [Worlds](Worlds.md) |
| Basic STI root declarations | The standard Server preset provisions its default root; custom configured worlds select registered subclasses | [STI world entities](Maps.md#extensible-sti-world-entity-classes) |
| Server-wide systems | Configured `ServerSystem` instances run around world ticks; root contributions use the world scheduler | [Systems](Systems.md) |
| Entity behaviours | A local class declares named attachments; no per-entity ticking or event/network module is required | [Entity behaviours](Behaviours.md) |
| Typed events | A local hub or server/client typed event facade is used | [Events](Events.md) |
| Atomic mutation scopes | A method/system opts in | [Atomic state changes](Transactions.md) |
| Durable request and event outcomes | A supported journal/data-quorum profile is configured | [Durable operations](DurableOperations.md) |
| Cross-slot transactions | Strict cluster participants and durable control agreement are configured | [Cluster transactions](ClusterTransactions.md) |
| Prediction and lag compensation | A class or server enables prediction | [Replication](Replication.md#prediction-and-lag-compensation-optional-module) |
| Common transform interface and no-op | Every entity; no physics or spatial-module dependency | [Transforms](Transforms.md#universal-transform-contract) |
| Spatial transforms and parenting | A class includes the transform component | [Transforms](Transforms.md) |
| Physics bodies and spaces | A game explicitly configures a physics backend | [Physics](Physics.md) |
| File transfer | A server offers a file or accepts uploads; clients explicitly enable a compatible store | [File transfer](FileTransfer.md), [Required assets](Assets.md) |
| Manual UDP punching | A game attaches a controller and explicitly supplies signaling and authorized candidates | [Manual UDP hole punching](NatTraversal.md) |
| Checkpoints and warm restart | A server is given a checkpoint store | [Resilience](Resilience.md#checkpoints-and-warm-restart) |
| Cluster | A server is created with a `cluster` option or calls `joinCluster` | [Cluster](Cluster.md), [Cluster membership](ClusterMembership.md), [Cluster failover](ClusterFailover.md), [Cluster recovery](ClusterRecovery.md) |
| Telemetry exporters | An exporter is configured | [Telemetry](Telemetry.md), [Prometheus](Prometheus.md) |
| LÖVE adapter | The game requires it | [Session](Session.md) |
| STI importer | The game explicitly imports content for an environment entity; never part of World construction | [Entity-backed environments](Maps.md) |

## Dependency graph

```text
                                  +-----------+
                                  |  Cluster  |  optional
                                  +-----+-----+
                                        |
                 +------------+   +-----v-------+              +------------+
                 | Prediction +-->| Replication |              |  Transfer  |  optional
                 +------------+   +--+-------+--+              +-----+------+
                   optional          |       |                       |
                          +----------+       +-----------+           |
                          |                              |           |
   +---------+      +-----v-----+                     +--v-----------v--+
   | Spatial +----->|   World   |                     |     Session     |
   +---------+      +-----+-----+                     +--+-----------+--+
    optional              |                              |           |
                          |        +---------------------+           |
                          |        |                                 |
                    +-----v--------v--+                       +------v-----+
                    |     Schema      |                       | Connection |
                    +--------+--------+                       +--+------+--+
                             |                                   |      |
                    +--------v--------+                          |  +---v-------+
                    |      Codec      |<-------------------------+  | Transport |
                    +--------+--------+                             +---+-------+
                             |                                          |
                    +--------v------------------------------------------v--------+
                    |             Foundation (core + telemetry API)              |
                    +------------------------------------------------------------+
```

The optional physics branch depends on spatial (`Physics -> Spatial -> World`) and uses
generic schema, world and telemetry interfaces; it is omitted from the compact graph above.
Its LÖVE backend is injected from the adapter rather than imported by core or `physics/`.

Rules, enforced by `spec/statesync/LayerDependencies_spec.lua` (see [Testing](Testing.md)):

| Module directory | May require |
| --- | --- |
| `core/` | nothing else in the library |
| `telemetry/` (API) | `core/` |
| `telemetry/logging/` | `core/`, `telemetry/` API only; sinks/exporter bridges are injected, never direct World/cluster/platform imports. |
| `codec/` | `core/`; `ffi` only inside `codec/backend/` |
| `transport/` | `core/`, `telemetry/`; `socket` only in `UdpTransport.lua` |
| `connection/` | `transport/`, `codec/`, `core/`, `telemetry/` |
| `traversal/` | `connection/`, `transport/`, `core/`, `telemetry/`; no direct socket or LÖVE imports |
| `schema/` | `codec/`, `core/` |
| `world/` | `schema/`, `codec/`, `core/`, `telemetry/` |
| `session/` | `connection/`, `transport/`, `schema/`, `codec/`, `core/`, `telemetry/` |
| `event/` | `session/`, `schema/`, `codec/`, `core/`, `telemetry/`; never `world/` |
| `replication/` | `session/`, `world/`, `schema/`, `codec/`, `core/`, `telemetry/` |
| `prediction/` | `replication/` and everything it may require |
| `spatial/` | `world/`, `schema/`, `codec/`, `core/` |
| `physics/` | `spatial/`, `world/`, `schema/`, `codec/`, `core/`, `telemetry/`; native backends are injected |
| `transfer/` | `session/` and everything it may require |
| `persistence/` | `world/`, `schema/`, `codec/`, `core/`, `telemetry/` |
| `durability/` | `world/`, `session/`, `schema/`, `codec/`, `core/`, `telemetry/`; storage and consensus are injected interfaces |
| `cluster/` | `replication/` and everything it may require. It is handed a checkpoint store by the composition root and never requires `persistence/`. |
| `adapter/kubernetes/` | Optional cluster-provider interfaces and injected HTTPS/JWT/secure-link clients; never imported by core or a standalone server. |
| `telemetry/exporter/` | `telemetry/`, `core/`; `socket` only in the OTLP exporter and Prometheus HTTP adapter |
| `adapter/love/` | anything, plus `love` |
| `adapter/system/` | `core/` and explicitly selected LuaSystem; not imported by core, no implicit wall-clock fallback |
| `adapter/sti/` | World/schema interfaces and injected optional resource backends; receives STI from the game instead of requiring it; never owns a World map or changes global spatial policy |
| `integration/sti/` | `world/`, `schema/`, `core/`; class-only root definitions and mapping/provisioning contracts, no platform imports or required parser/spatial/physics backend |
| `Server.lua`, `Client.lua`, `init.lua` | anything except `adapter/`; Server may select the class-only `integration/sti/` preset, while optional runtime modules are required lazily only when configured |

Notable consequences:

- Every runtime component owns a dedicated scoped logger handle. Core logger/site role
  bases and leaf no-op handles require no telemetry module; composition injects active
  implementations. Logging internals use bounded out-of-band diagnostic handles to avoid
  recursive failures. One library-level format, default text, governs all byte outputs;
  components/routes cannot override it. See [Logging](Logging.md).
- Byte encoders borrow the class-based `core.ByteBuilder` port, implemented by
  `codec.ByteWriter`. The role exposes bounded append/preflight, bit-state inspection
  and sticky rejection only; it owns no storage or I/O. Telemetry never imports codec
  implementations. Finalization, reset, disposal and storage admission remain with the
  concrete route/composition owner, preserving the original layer graph.
- No core layer requires `prediction/`, `spatial/`, `physics/`, `transfer/`, `traversal/`,
  `persistence/`, `durability/`, `cluster/`, or `adapter/`. Only the composition roots reach them, and only
  when the matching option is set or the game asks for them. A standalone server therefore
  runs the same code whether or not those directories exist. Public protected admission
  still requires injected cryptographic capabilities; see [DDoS protection](DDoSProtection.md).
- `replication/` does not know about transforms. The spatial module reaches it only through
  general mechanisms (dependency references, frame attributes, locators); see
  [Transforms](Transforms.md#neutral-hooks-in-the-core).
- `physics/` uses those generic state and frame mechanisms without importing replication or
  cluster internals. Only the LÖVE adapter accesses native physics objects.
- `world/` does not know that a network exists. An operation call reaches the network through
  an `OperationRouter` interface that a composition root installs. Without one, calls loop
  back locally, which is what makes offline and single-player worlds work.
- `world/` owns `Behaviour`, contexts, activation lifetime and system-backed state dispatch.
  Schema holds inert attachment descriptors without importing runtime classes. Context
  services are injected; event facades consume neutral core owner handles without either
  `world/` or `event/` importing the other. Presentation bindings receive read-only entity
  and world views, not authority handles borrowed from a listen server.
- The `Server` composition root coordinates `JoinWorldPolicy` with authenticated session
  progress and world lookup. The policy/request classes in `world/` do not require
  `session/`, and `session/` does not import world classes; see
  [Initial join world](Worlds.md#initial-join-world).
- `session/` does not know that entities exist. It moves typed messages between peers and runs
  service operations. Entity replication is added on top by `replication/`.
- `connection/` does not know what a schema is. The handshake carries an opaque payload that
  the session layer fills with the schema hash, resume token, and credentials.
- `world/` provides optional mutation scopes and a generic commit gate, not disk or network
  logic. `durability/` seals and journals requests; the composition root wires slot-data and
  control-log backends. `cluster/` never imports the durability implementation.
- `event/` binds schema-defined event payloads to listeners/subscriptions, independently of
  entities. A composed events facade preserves lifecycle `on` methods and adds typed
  `listen`/`publish`; no core lifecycle event becomes remotely publishable automatically.
- Cluster discovery and peer authentication are injected provider capabilities. The optional
  Kubernetes provider is an adapter, not a dependency of cluster membership or consensus;
  see [Kubernetes cluster provider](KubernetesCluster.md).

## Planned source layout

```text
src/statesync/
    init.lua                 public facade: require("statesync")
    Class.lua                class helper (same contract as the sibling libraries)
    Server.lua               composition root: session + world + replication (+ zone)
    Client.lua               composition root: session + world + replica applier
    core/                    Result, Limits, Clock, EventEmitter, TransformBase,
                             NoopTransform, Handle, Pool,
                             RingBuffer, Sequence, TokenBucket,
                             Logger, LogSite, NoopLogger
    codec/                   ByteWriter, ByteReader, WireTypes, Format, FormatCompiler
        backend/             FfiBackend, PureBackend
    telemetry/               Telemetry, Meter, Tracer, Logging, TraceContext
        logging/             BoundLogger, DiagnosticLogger, LogRecord, LogPipeline, LogAdapter,
                             LogFormatter, AsyncLogSink, memory/stream/file adapters,
                             text/JSONL/logfmt formatters
        exporter/            MemoryExporter, ConsoleExporter, OtlpHttpExporter,
                             ExporterLogAdapter, PrometheusHost, PrometheusHttpServer
    transport/               Transport, Address, UdpTransport, MemoryNetwork,
                             MemoryTransport, NetworkConditioner
    traversal/               optional ManualPunchController and handles; uses the existing endpoint
    connection/              Endpoint, Connection, Handshake, PacketHeader, AckTracker,
                             RttEstimator, Channel, OrderingStream, Fragmenter,
                             Reassembler, SendQueue, Coalescer, Congestion, Sealer
    schema/                  Schema, Component, EntityClass, Attribute, Operation,
                             Service, EventType, MessageType, SchemaCompiler, BoundSchema,
                             Manifest, Bootstrap, Binder, SymbolTable
    session/                 SessionServer, SessionClient, Peer, Session, Negotiation,
                             Dispatcher, TickClock, TimeSync, Reconnect, LoadGovernor
    world/                   WorldRegistry, World, Entity, EntityStore, Query, System,
                             ChangeTracker, WorldTransfer, OperationRouter, ControlRegistry,
                             JoinWorldPolicy, DefaultJoinWorldPolicy, JoinWorldRequest,
                             Behaviour, BehaviourContext, BehaviourRuntime,
                             BehaviourDispatchSystem, MutationScope, CommitGate
    event/                   EventHub, EventOccurrence, ListenerHandle, Subscription,
                             EventsFacade, EventStream
    replication/             Replicator, PeerReplication, Scope, interest/ (All, Grid,
                             Group), Priority, StateCodec, Baseline, ReplicaApplier,
                             InterpolationBuffer, StateAudit
    prediction/              InputBuffer, Predictor, LagCompensation, History   (optional)
    spatial/                 Transform, EntityTransform, Hierarchy,
                             TransformComponent                                 (optional)
    physics/                 PhysicsContext, PhysicsSpace, body bindings,
                             backend and rebuild interfaces                     (optional)
    transfer/                FileCatalog, TransferManager, FileStore,
                             MemoryFileStore                                    (optional)
    persistence/             Checkpointer, SnapshotStore, MemorySnapshotStore   (optional)
    durability/              DurableRequests, ReceiptLedger, JournalStore,
                             Outbox, PendingRequestStore                        (optional)
    cluster/                 Zone, ZoneLink, Membership, View, Coordinator, Lease,
                             PartitionMap, Partitioner, Rebalancer, Handoff,
                             FailureDetector, MemberRecovery, SlotRecovery,
                             AllWorldReplicator, BackupReplicator, Takeover, FailoverPolicy,
                             Redirect, ControlLog, SlotDataLog,
                             TransactionCoordinator, TransactionParticipant     (optional)
    adapter/love/            LoveAdapter, ThreadedTransport, LoveCompressor, LoveHasher,
                             LoveSchemaCache, LoveFileStore, LoveSnapshotStore,
                             optional LovePhysicsBackend and body adapters
    adapter/system/          SystemClock (optional LuaSystem monotime source)
    adapter/sti/             StiAdapter, staged per-entity content plans         (optional)
    integration/sti/         StiWorldEntity, BasicStiWorldEntity, root preset
    adapter/kubernetes/      KubernetesProvider, owner discovery, token verifier (optional)
spec/
    statesync/               one spec file per module or behavior
    love/                    specs that need the LOVE runtime or real UDP sockets
    support/                 fixtures: virtual clock, memory network, schema builders
    busted-love/             Busted launcher (same harness as the sibling libraries)
    run.ps1
bench/                       micro and scenario benchmarks, run inside LOVE
demo/                        playable example: its own entity classes, systems, drawing
docs/                        these documents, later the guides and API reference
tools/                       API documentation generator, schema dump
```

## Runtime object graph

Additional composition for stronger contracts:

```text
  Server / Client
        |
        +--> EventsFacade --> lifecycle EventEmitter
        |                 --> typed EventHub --> session messages
        |
        +--> WorldRegistry --> World[n] --> MutationScope --> generic CommitGate
        |                                    |
        |                         optional DurableRequests
        |                                    |
        |                         JournalStore + receipts + outbox
        |
        +--> optional cluster TransactionCoordinator
                       |
                       +--> ControlLog (views and decisions)
                       +--> participants --> SlotDataLog quorums
```

Only the selected composition loads the optional backend. A local EventHub needs no world
or sockets. Event outbox dispatch and mutation commit use injected interfaces, avoiding a
circular dependency between events, entities, and durability.

The composition root connects world transfers to session/replication through neutral
interfaces. `world/` manages membership and local tick-safe staging without importing
`session/`, `replication/`, or `cluster/`; cluster and client projections independently
enforce their respective [world replication contracts](Worlds.md).

Physical environments belong inside the ordinary entity stores, not beside them as a
`World.map` resource. An empty world and worlds with multiple independent environments use
the same core object graph. Game-owned composition may connect an environment entity to a
content importer, local presenter and optional physics bindings through injected contracts.
Those resources are per entity/generation/revision and do not become World constructor
requirements. Immutable content can be cached across instances; mutable state and lifetime
cannot. [Entity-backed environments](Maps.md) owns the full composition contract.

The Server facade captures entity definitions and ordered world configurations at
construction. Its provisioning owner, not `world/`, chooses registered root classes,
adopts/restores designated root identities and registers root-contributed systems.
The standard class-only STI preset creates an empty default root without loading
`adapter/sti/`, STI or any native resource. Core lower layers never import `integration/`.
Configured world/system topology is immutable for that server lifetime.

Named behaviour composition is captured with local class declarations. Each eligible
entity attachment binds a fresh local context/owner generation, never serialized runtime
memory. Optional borrowed `behaviourServices` provide game-owned class-instance
dependencies. Server/client and multi-session presentation views keep separate
activations; a shared provider is an explicit application choice. Attachment descriptors
belong to application/recovery compatibility, not downloaded executable manifest data.
See [Entity behaviours](Behaviours.md).

### Server

```text
Server (composition root)
  |
  +-- SessionServer
  |     +-- Endpoint ------------> Transport (UdpTransport | MemoryTransport)
  |     |     +-- Connection[n]    keyed by connection id, then address
  |     |           +-- AckTracker, RttEstimator, Congestion
  |     |           +-- Channel x4 (unreliable, sequenced, reliable, ordered)
  |     |           +-- SendQueue, Coalescer, Fragmenter, Reassembler
  |     +-- Session[n]             survives its Connection for a grace period
  |     |     +-- Peer             per-session identity, connection, optional state
  |     +-- Negotiation            hello payload, manifest transfer, ready
  |     +-- Dispatcher             message id -> decoder -> handler
  |     +-- TickClock
  |
  +-- BoundSchema                  ids, compiled codecs, manifest bytes, hash
  +-- Authenticator                single-session or game-defined group strategy
  +-- JoinWorldPolicy              default or game-selected initial-world strategy
  +-- ServerSystem[n]              beforeWorlds / afterWorlds, once per server tick
  +-- WorldRegistry               constructor-declared worlds + designated root handles
  +-- World
  |     +-- EntityStore[class]     attribute columns, change masks
  |     +-- ChangeTracker          entities dirtied this tick
  |     +-- BehaviourRuntime      eligible authority bindings and owned core handles
  |     +-- System[n]              ordered by phase
  |     |                          configured systems then root-owned contributions
  |     +-- Hierarchy (optional)   transforms and parenting for spatial classes
  |     +-- OperationRouter -----> installed by Server, feeds the Replicator
  |
  +-- Replicator
  |     +-- PeerReplication[n]     scope, entity views, pending masks, sent records
  |     +-- InterestPolicy         All | Grid | Group | composite
  |     +-- StateCodec[class]      spawn, update, and baseline encoders
  |
  +-- Zone (optional)              membership view, leases, zone links, replicas of
  |     +-- Cluster Endpoint ----> separate private UDP socket, queues, authentication
  |                                handoff and takeover; never multiplexed with clients
  +-- Checkpointer (optional)      periodic world captures to a SnapshotStore
  +-- FileTransfer (optional)      catalog, outgoing transfers, FileStore
  +-- Telemetry                    meter, tracer, logger, exporters
```

The client and cluster endpoints reuse transport/connection implementations, not a socket,
dispatcher, admission budget, or protocol domain. Thread-only zone links may instead use
in-process channels. See [Cluster endpoints](Cluster.md#public-and-private-endpoints).

### Client

```text
Client (composition root)
  |
  +-- SessionClient
  |     +-- Endpoint -> Transport
  |     |     +-- Connection (one, to the current zone)
  |     +-- Negotiation            cached schema hash, manifest download, binder
  |     +-- Reconnect              backoff, resume token, redirect tickets
  |     +-- LocalSession[n]       separate peer/world/authorization context
  |     |     +-- Session views   optional authorized records, independent of World
  |     +-- TimeSync               clock offset, render tick
  |     +-- Dispatcher
  |
  +-- BoundSchema                  built from the server's manifest
  +-- World (mirror)
  |     +-- EntityStore[class]     latest received and presented columns
  |     +-- BehaviourRuntime      local presentation bindings, read-only views
  |     +-- Hierarchy (optional)   same tree as the server, from replicated parents
  |     +-- OperationRouter -----> server-bound operations go to the Connection
  |
  +-- ReplicaApplier               spawn, update, despawn, baseline
  +-- InterpolationBuffer          timestamped samples per interpolated attribute
  +-- Predictor (optional)         owned entities only
  +-- FileTransfer (optional)      catalog, incoming transfers, FileStore cache
  +-- Telemetry
```

### Ownership and disposal

Hierarchical reservations account for owner-local and host/process-wide retained resources
(R011/R019). Include Lua/native overhead, encoded/staged copies, view/observer records,
mandatory logger handles, provider queues and quarantined work. Count shared backing once
and each reference's metadata separately. Cross-state hosts allocate bounded reservations/
carved-out budgets through a qualified bridge; independent Lua-state limits cannot each
spend the full process cap. Uncontrolled game allocations remain outside a library memory
guarantee and require configured host headroom and health monitoring.

One lifecycle owner and update driver are registered for each shared provider. Conflicting
ownership/driver registration is an error, not an instruction to pump twice. Partial
construction unwinds only its acquired reservations. Borrowed objects keep their owner;
unreclaimable operations retain accounted resources and cannot be reused after timeout.

The composition root creates each runtime resource and owns its final disposal. Borrowed
providers are not closed by the library unless their interface explicitly transfers
ownership. Disposing an owner is idempotent, stops new admission first, cancels or
terminally fails pending non-durable work, drains durable work only to its configured
deadline, and then closes owned transports/stores/exporters. A durable or prepared record is
never erased to make shutdown appear successful.

| Resource | Owner | Disposal responsibility |
| --- | --- | --- |
| Endpoint, connections, transport | `SessionServer` / `SessionClient` | Stop admission, send bounded disconnects when possible, close only owned transports, release connection state. |
| Session, peer and resume state | `SessionServer` | Retain only for the configured grace period; invalidate tokens and handles on final expiry. |
| World, entity store and systems | `Server` / `Client` composition root | Stop ticks, run bounded terminal hooks, invalidate handles, and release world-local indexes. |
| Behaviour instances and activation owners | World's `BehaviourRuntime` | Revoke eligibility before hooks, release activation-owned registrations even if cleanup fails, fence deferred completions and rebuild only local resources after recovery. |
| Injected shared telemetry/log routes | Host that constructed `Telemetry` | Start/pump once per host update; drain after producers and close only owned adapters/exporters. Servers/clients borrow it and never double-pump or close shared sinks. |
| Per-peer replication state | `Replicator` | Drop volatile pending masks on detach; preserve any separately durable receipt/outbox state. |
| Optional stores/providers | The module that receives the instance | Invoke the documented close/dispose contract only if the instance was transferred as owned. |
| Listeners, observers and async handles | The registering/requesting object | Return disposable handles; detach observers on disposal and deliver exactly one terminal result. |

Every extension documents whether its provider is borrowed or owned, whether disposal can
return `pending`, and how a failed close is reported. The composition root remains usable
after a child disposal failure only when that child's contract says the failure is isolated;
it never silently substitutes a weaker implementation.

## One server frame

```text
server:update(dt)
  |
  1. receive      Endpoint drains the transport (bounded per frame)
  |               Connection: validate header -> acks -> reassemble -> order
  2. dispatch     Dispatcher decodes released messages
  |               operations -> validation -> handler; control -> session
  3. tick xN      TickClock runs whole fixed steps (bounded catch-up)
  |               server beforeWorlds
  |               each configured world: input -> simulate (physics) -> postSimulate
  |               server afterWorlds
  4. collect      ChangeTracker folds dirty masks into each viewer's pending mask
  5. replicate    at the send rate: scope -> priority -> encode within budget
  6. flush        Coalescer packs messages into datagrams -> Sealer -> Transport
  7. observe      Telemetry gauges sampled; exporters run on their own interval
```

This order is normative for one `update` call. Socket reads and dispatch are bounded; a
message admitted after dispatch begins waits for the next update. Fixed simulation ticks
observe the state committed before that tick starts. Systems execute by declared phase and
registration order within a phase. A mutation committed during a tick becomes eligible for
change collection at that tick's boundary; a baseline pins one revision and cannot mix
partially applied work. Replication scheduling does not advance simulation time.

The receive/dispatch split includes an authority gate: control/recovery messages may be
processed while fenced, but queued application handlers cannot run before grant
revalidation after a pause/reconnect. Global member fencing skips gameplay world phases,
authoritative behaviour/root work and gameplay server-wide systems, while bounded recovery,
health and cleanup continue. [Cluster recovery](ClusterRecovery.md) owns the removal,
slot-recovery and one-way rejoin state machines; these belong to `cluster/`, not World.

The per-tick ordering and registration-lifetime rules in [Systems](Systems.md#ordering-and-time)
are normative: server-wide systems run once per local fixed tick, worlds visit constructor
order, and each world runs its full ordered phases. A server-wide system is not a
cluster-global singleton or a cross-world transaction. Startup runs none of these gameplay
systems until required world/root/system provisioning succeeds.

Behaviour lifecycle is a post-commit boundary, not a new tick phase. Coalesced opted-in
state reactions use a single normal world-system slot as specified in
[behaviour scheduling](Behaviours.md#scheduling-and-state-observations); direct operations
and typed events keep their own dispatch points. No behaviour advances its own clock.

The observe step records/samples instance instruments; an injected host-owned `Telemetry`
advances exporters/log adapters once through its separate `update`, after producers.
It is not pumped once per server/world using it. Logging captures safe bounded records;
formatting/I/O never executes inside handlers or authority/consensus commit paths.
See [Logging](Logging.md).

The client frame is the mirror image: receive, dispatch, apply replicated state, advance the
render clock, sample interpolation into presented values, run client systems, flush.

## Data path

### Sending an operation (server to clients)

```text
 game code            player:moveTo(10, 20)
     |
 World                bound stub -> OperationRouter:route(op, entity, audience, ...)
     |
 Replicator           audience -> peers that have the entity in scope
     |
 BoundSchema          op.codec:write(writer, netId, 10, 20)     (per compatible profile)
     |
 Connection[peer]     SendQueue[delivery, stream] <- message bytes
     |
 Coalescer            fills a packet up to the MTU and the bandwidth budget
     |
 Sealer               integrity tag (or user cipher)
     |
 Transport            socket:sendto(datagram, ip, port)
```

### Receiving that operation (client)

```text
 Transport            socket:receivefrom() -> datagram, address
     |
 Endpoint             envelope + token -> Connection -> profiled kind
     |
 Connection           unseal -> header -> AckTracker -> split into messages
     |                reliable: dedupe; ordered: hold until in sequence
 Dispatcher           message id -> op.codec:read(reader) -> netId, 10, 20
     |
 World (mirror)       netId -> entity (or hold until its spawn arrives)
     |
 game code            Player.moveTo(entity, 10, 20)
```

### Sending a server-run operation (client to server)

```text
game input            player:requestMove(dx, dy)
     |
client binding        validate local shape -> attach session/world/grant revisions
     |
OperationRouter       select the declared server-run type and stream
     |
codec                 encode bounded fields and entity identity for this connection profile
     |
Connection            queue under the operation's delivery and peer budget
     |
UDP                   authenticated packet, or explicitly configured unprotected mode
     |
server endpoint       validate address/session, packet and replay window before dispatch
     |
dispatcher            decode exact body -> resolve live entity -> validate world epoch,
                      entity scope, grant revision and rate/work budget
     |
handler               invoke only after every check succeeds; report a typed outcome
```

The client-provided entity id, session slot, tick, world epoch and grant revision are routing
claims, not authority. The server uses its current authenticated session, world and grant
records at execution time. A stale/unauthorized call is rejected before the handler and
cannot be made valid by a cached client binding.

## Extension points

Every extension point has a documented base class, a small method contract, and at least one
in-memory subclass for tests. Behavior is implemented as class methods, including internal
helpers; see [Object model](ObjectModel.md).

| Interface | Purpose | Bundled implementations |
| --- | --- | --- |
| `Transport` | Send and receive datagrams | `UdpTransport`, `MemoryTransport`, `ThreadedTransport` (LÖVE) |
| `Clock` | Monotonic source with `GuardedClock` validation | `SystemClock`, `LoveClock`, scripted test clocks; source/lease qualifications are distinct |
| `Sealer` | Integrity or encryption of whole packets | `ChecksumSealer`, `NullSealer` |
| `Hasher` | Digests and keyed digests | `LoveHasher`, `PureHasher` |
| `Compressor` | Compress large blocks (manifest, baseline) | `LoveCompressor`, `NullCompressor` |
| `Authenticator` | Accept, reject, or identify a connecting peer | accept-all single-session default; game subclass |
| `GroupAuthenticator` (`Authenticator` subclass) | Authenticate a bounded group atomically and bridge single-session requests | game-defined subclass; no accepting group default |
| `ClusterProvider` | Discover candidates and bind authorized peer identity to a secure cluster link | static seeds/host authenticator; optional Kubernetes adapter |
| `InterestPolicy` | Decide a peer's scope | `AllInterest`, `GridInterest`, `GroupInterest` |
| `JoinWorldPolicy` | Select a new authenticated session's initial world | `DefaultJoinWorldPolicy`; game-defined subclasses |
| `ControlPolicy` | Validate server-authorized entity control and explicit sharing | exclusive by default; game-defined subclass for shared policies |
| `RebalancePolicy`, `BalancingMode`, `LoadObjective` | Propose slot moves, choose automatic/advisory/manual handling and rank load | even proposals, automatic mode, tick-load objective by default |
| `ViewportProvider`, `DisplayMetrics`, `VisibilityBoundsProvider`, `AttributeRatePolicy` | Supply camera/display data, entity bounds and per-attribute scheduling strategies | LÖVE display metrics; game-supplied provider/bounds and policy subclasses |
| `Partitioner` | Decide which zone owns an entity | `StaticPartitioner`, `GridPartitioner`, `KeyPartitioner` |
| `Exporter` | Ship telemetry | `MemoryExporter`, `ConsoleExporter`, `OtlpHttpExporter` |
| `SchemaCache` | Persist manifests by hash | in-memory; `LoveSchemaCache` only with a compatible async storage adapter |
| `FileStore` | Read offered files and store downloads | `MemoryFileStore`; `LoveFileStore` only with a compatible async storage adapter |
| `SnapshotStore` | Store and load world checkpoints | `MemorySnapshotStore`; `LoveSnapshotStore` only with a compatible async storage adapter |
| `FailoverPolicy` | Decide eligible takeover placement after a failure | `"spread"`, user subclasses |

## Threading and process model

- The library is single-threaded per Lua state. All mutation happens inside `update`.
- Every runtime path, including startup, shutdown and workers, follows
  [Non-blocking execution](NonBlocking.md). Threads cannot wrap blocking calls; unsupported
  async capabilities fail explicitly.
- Under LÖVE, `ThreadedTransport` may move socket I/O to a `love.thread` and exchange datagram
  batches through bounded `love.thread` channels. Connection state and protocol processing
  remain in the owning Lua state; see [Threading and workers](Threading.md).
- Telemetry export may use a compatible worker or an update-driven async transport.
- Horizontal scale, when it is needed, comes from zones rather than threads sharing state:
  each zone is its own Lua state (a process, or a `love.thread`) and talks to other zones
  over the same connection layer. This is optional; see [Cluster](Cluster.md).
- A dedicated server needs no window. It runs under LÖVE with graphics and audio modules
  disabled, or under plain LuaJIT with LuaSocket, because nothing outside `adapter/love/`
  requires `love`.
