# Overview

> **Status: implementation started; feature design remains the target.** Local runtime
> owners and a bounded fixed-owner loopback replica profile exist; the general session
> and replication runtime remains planned. See the [roadmap status](Roadmap.md#implementation-status)
> and [fixed-owner profile](FixedReplicaRuntime.md).

love-statesync is a planned state-synchronization library for [LÖVE](https://love2d.org/) 11.x
games (Lua 5.1 / LuaJIT). A server hosts worlds of typed entities. Clients receive a compact,
continuously updated mirror of the part of their active world they are allowed to see, and both sides
trigger behavior on the other through declared **operations** that map straight onto Lua
methods.

It is a library, not a game framework: it contains no game concepts. `Player`, `Health`,
`moveTo`, and every other game name used in these documents are examples that belong to a
game or to the `demo/` application, never to `src/statesync/`.

## Goals

The numbered goals are ordered by design priority. The complete implementation programme
includes the specified optional capabilities; the standalone server/client path in
Roadmap phases 0–8 is an earlier dependency checkpoint, not the programme's endpoint.
Optional capabilities must not become mandatory core dependencies or weaken its guarantees.
When goals conflict, authority and privacy win first, then boundedness and progress,
correctness under failure, responsiveness, measured performance, and finally feature breadth.

1. **Layered.** Each layer has one job, depends only on the layers below it, and can be tested
   and replaced on its own. See [Architecture](Architecture.md).
2. **Server-authoritative formats.** The server declares entity/event classes, attributes,
   and operations. Byte formats are generated from those declarations and sent to the client
   when it connects. Both validate a common wire layout or reject the binding; matching
   bytes do not prove compatible game-handler semantics.
3. **Easy to define.** An entity class is a few declarative lines. Calling an operation looks
   like calling a method. Handlers are ordinary Lua methods found by name.
4. **Abstract entities.** An entity is a network identity, typed state, and operations. It
   never touches sockets, packets, or the `love` API. Remote effects use declared attribute
   changes, operation calls, or typed-event intent through injected interfaces.
5. **Fast enough for LuaJIT.** No per-message garbage on hot paths, compiled codec objects,
   struct-of-arrays state, bit-level packing, and bandwidth spent by priority.
6. **Scalable simulation.** Client interest, budgets, and dormancy avoid sending irrelevant
   entities. Optional clustering distributes authoritative updates across servers. Every
   game server stores replicas of all worlds, so aggregate memory and replication traffic
   grow with server count; this explicitly limits cluster scaling.
7. **Resilient.** Every failure the design can foresee is detected, has a bounded and defined
   response, and is reported: lost packets, stalled frames, raising handlers, bad values,
   overload, a crashed server, a lost zone. See [Resilience](Resilience.md).
8. **Small by default.** One standalone server is a complete deployment. Clustering, file
   transfer, spatial transforms, prediction, checkpoints, map integration, and telemetry
   export are optional modules that are not loaded unless a game turns them on. Core
   lifetime checks, counters and dedicated no-op component logger handles still have
   measured baseline cost; disabled exports do not mean zero core overhead.
9. **Observable.** Metrics, traces, and logs are part of the design, with an OTLP exporter and
   in-process inspection for a net graph.
10. **Maintainable.** Small modules, complete LuaDoc, a layer-dependency test, deterministic
    network tests, and documents that are kept truthful.

## Support and evidence boundary

Implementation first proves a bounded standalone vertical slice, then completes the
specified optional capabilities in dependency order. The [risk resolution plan](RiskResolutionPlan.md) records R001-R100 decisions,
retained limits, owners and acceptance gates. A specified design is not an implementation;
an implementation is not qualified support until its selected runtime/providers and
cross-feature paths pass the required evidence.

Only explicit memory/loopback development may be unprotected. Protected remote operation,
durability, clustering, native import/transfer and external exporters require qualified
host capabilities and supported combinations. Unsupported combinations fail admission,
not partially start. No bundled provider is assumed to exist, and no new custom consensus
or cryptographic implementation is authorized merely to fill a missing platform capability.

## Non-goals

- **No rendering, UI, or input handling.** The demo owns its presentation.
- **No deterministic lockstep or rollback fighting-game netcode.** The model is
  server-authoritative state replication, with optional client prediction for owned entities.
- **No peer-to-peer mesh, automatic NAT discovery/traversal, matchmaking, lobbies, or
  account system.** Optional manual, game-coordinated UDP punching targets the ordinary
  client/server endpoint; see [Manual UDP hole punching](NatTraversal.md). The library offers
  extension objects (an authenticator and redirect tickets) for a game to plug in.
- **No bundled encryption.** LÖVE and LuaSocket ship no cipher. Packets can be sealed through a
  pluggable interface; see [Security](Security.md).
- **No general-purpose ECS framework.** The ECS is the minimum needed to store, iterate, and
  replicate typed state. Games with their own ECS can treat a synced entity as a component.
- **No transport other than UDP in the first releases.** The transport interface allows more
  later, but LuaSocket UDP is the supported path.

These non-goals may be revisited only through a recorded roadmap decision that explains the
use case, alternatives, affected contracts, security/performance costs, compatibility impact,
and new tests. A non-goal is not implicitly reopened by an optional adapter or a game-specific
workaround.

## Design principles

Resolve tradeoffs in this order: authority/privacy; boundedness and conditional progress;
correctness under failure; responsiveness; measured performance; optionality/API simplicity.
P1 review items gate their owning phase. P2 work cannot be postponed when safety,
correctness or a dependent contract requires it. Prose alone never closes runtime evidence.

| Principle | Consequence |
| --- | --- |
| One direction of dependency | A lower layer never requires a higher one. Higher layers observe lower ones through events and narrow interfaces. A spec enforces the `require` graph. |
| Definitions are immutable, bindings are per owner | Entity classes and operations are static declarations. Ids, compiled codecs, and callable stubs are created per world and per connection, so a listen server can host server and client in one Lua state. |
| Class constructors and composable APIs | Construct objects with `Class:new(...)`; use fluent declaration builders and explicit setters/getters where applicable, without hiding errors or bypassing lifecycle rules. |
| Class-based behavior | Behavior, including internal helpers, belongs to classes; extensions inherit documented base classes and override methods rather than supplying callbacks. See [Object model](ObjectModel.md). |
| The server's schema wins | The client never guesses a format. It binds names from the server's manifest to local classes and handlers, and reports what it could not bind. |
| Time advances only in `update` | Sockets are polled, ticks run, interpolation is sampled, and telemetry is collected from `server:update(dt)` / `client:update(dt)`. Getters never advance time. |
| Non-blocking throughout | Runtime calls, startup, shutdown, adapters and workers never wait synchronously; pending state machines use bounded async-capable backends. See [Non-blocking execution](NonBlocking.md). |
| Everything is bounded | Queues, buffers, fragment reassembly, string lengths, array counts, and per-peer rates have limits. Exceeding a limit is a defined outcome, not an out-of-memory. |
| Untrusted input never throws | Decoding returns a `Result`. Malformed data from the network is counted, traced, and may disconnect the peer; it does not raise a Lua error. |
| Only adapters touch the platform | `love` is required only in `adapter/love/`. `socket` is required only by the UDP transport, OTLP exporter and Prometheus HTTP adapter. `ffi` is required only by codec backends. |
| No game vocabulary in the library | Health, players, rooms, teams, and maps are game concepts. The library sees attributes, classes, groups, bounds, and scalar priorities. The one spatial concept it offers, a transform hierarchy, is generic and optional. |
| Optional means absent | An optional module is never required by a core layer. A game that does not use it runs exactly the code it would run if the module did not exist. |
| State guarantees are explicit | Local atomicity, process recovery, quorum durability, and cross-slot atomic outcomes are separate opt-in contracts. A packet acknowledgement is not an application commit. |
| World isolation is asymmetric | Each client session synchronizes entity state only in its one active world; multiple sessions may share a connection. Every cluster game server replicates all entities across every world. |
| Worlds and classes are constructor-declared | Capture all mapped entity definitions and each world's root class before start; no runtime content-driven registration or undeclared world creation. Omitted worlds use one empty basic STI root without importing content. |
| System scope is explicit | A `ServerSystem` runs once per local server tick; world/root-contributed `System` instances run for their own world and retain separate ownership. |
| Loss, removal and takeover are separate | A detector reports evidence; backend consensus removes an exact admission; fencing/data/capacity/grant gates activate successors. Rejoin pulls current state, never merges stale worlds. See [Cluster recovery](ClusterRecovery.md). |
| Data, behaviours and systems have separate jobs | Components hold declared state; named local `Behaviour` attachments own decisions/resources; systems batch continuous work. No implicit per-entity tick, RPC or durable Lua instance memory. |
| Separate client and cluster endpoints | Clients use the public UDP endpoint; server-to-server UDP uses a distinct private-by-default endpoint with independent admission and authentication. |

## Requested capabilities and where they are designed

The status below describes design maturity, not implementation availability. Everything in
this repository remains a plan until its roadmap phase is implemented and passes its exit
criteria.

| Design status | Meaning |
| --- | --- |
| **Specified** | The feature has a normative contract, dependency, limits, and a roadmap phase. |
| **Investigating** | Only a bounded research question exists; implementation and compatibility are not promised. |
| **Deferred** | Deliberately excluded from the supported design until a named prerequisite or decision is met. |
| **Unresolved** | A decision is open and blocks the affected phase; implementation must not guess. |

The core standalone request path, phases 0–8, is **Specified**. The optional module rows below
are specified only to the level stated in their linked document. Physics prediction (phase
9p), rolling cluster schema upgrades, and any unlisted interoperability promise are
**Investigating** or **Deferred**, not supported behavior. The [Roadmap open questions](Roadmap.md#open-questions)
are the authoritative list of **Unresolved** decisions; each must have a phase impact and
resolution condition before that phase begins.

| # | Request | Design | Document |
| --- | --- | --- | --- |
| 1 | Packet layer on LuaSocket with reliable/unreliable and ordered/unordered messages, connect/disconnect, automatic ping and timeout | Transport + Connection layers: four delivery modes, ordering streams, cookie handshake, keep-alives, RTT estimation, idle timeout | [Packet layer](PacketLayer.md) |
| 2 | Packet classes with identifiers and dynamically generated byte formats, synchronized on connect through a standard first format | `MessageType`s with compiled `Format`s; a fixed **bootstrap format** carries the server's **schema manifest** to the client | [Codec](Codec.md), [Schema](Schema.md) |
| 3 | Server/client layer with snapshots and reconnecting, holding entities and mapping packet types, operations, and attributes to compact identifiers | Session layer (peers, sessions that outlive connections, resume tokens) and the bound schema's id spaces | [Session](Session.md), [Schema](Schema.md), [Replication](Replication.md) |
| 3a | Game-specific client-associated attributes independent of worlds | Optional game-defined, server-authoritative session state with per-field audiences | [Session state](SessionState.md) |
| 3b | Multiple authenticated local players on one connection | Optional all-or-nothing group authentication and separately scoped session routing; one session remains the default | [Multiple sessions](MultiSession.md) |
| 4 | Entity component system with server-defined classes mapped on the client, typed attributes, snapshot-friendly state, declared operations | Components, entity classes, column storage, per-class change masks, state codec | [Entities](Entities.md) |
| 5 | Calling Lua methods on entities from the server through operation objects | `Operation` definitions bound per world: the sending side gets a callable stub, the receiving side runs the class method of the same name | [Operations](Operations.md) |
| 6 | Buffering and queueing of packets | Bounded queues at every stage: send queues, coalescing, resend, reorder, reassembly, jitter, and input buffers | [Buffering](Buffering.md) |
| 7 | LuaSocket UDP | `UdpTransport` over `socket.udp()`, non-blocking, behind the `Transport` interface | [Packet layer](PacketLayer.md) |
| 8 | Metering, tracing and adaptable structured logging | Dedicated scoped component loggers, one library-wide byte format (text by default, game-selectable JSONL/logfmt/custom), independent bounded adapters, trace context and native OTLP/HTTP | [Telemetry](Telemetry.md), [Logging](Logging.md) |
| 9 | Multi-zone servers that sync with each other or partition entities, as an optional capability; a server must also run alone | Optional cluster layer: zones, slots and a partition map, replicas between zones, handoff, client redirect. A standalone server never loads it. | [Cluster](Cluster.md) |
| 9a | A server can join a cluster and sync with the others | Views agreed by majority, a join protocol through any member, synchronization of views, replicas, and slots, and leaving without loss | [Cluster membership](ClusterMembership.md) |
| 9b | When a server goes down, its entities are safely absorbed and a returning server synchronizes with survivors | Consensus removal, separate per-slot recovery/grants, eligible cuts, capacity/parking, independently recovered sessions and one-way authoritative rejoin without automatic failback | [Cluster failover](ClusterFailover.md), [Cluster recovery](ClusterRecovery.md) |
| 10 | File transfers | Optional transfer module: scoped required assets, local safety and approval, bounded resumable transfers, opt-in uploads | [File transfer](FileTransfer.md), [Required assets](Assets.md) |
| 11 | Entity-backed physical environments and extensible STI world entities | Constructor-configured worlds select root subclasses; a basic empty STI root is the default. Mapping targets are pre-registered; import/presentation and native physics remain optional. | [Environments and STI import](Maps.md), [World configuration](Worlds.md#construction-time-world-configuration) |
| 11a | Server-wide and world/entity-contributed systems | Distinct bases, once-per-server fixed-tick scheduling, ordered world phases and root-owned contributions | [Systems](Systems.md) |
| 11b | Reusable entity behaviours | Fixed named class attachments, authority/presentation roles, bounded activation/resource ownership, explicit delegation and system-backed state reactions | [Entity behaviours](Behaviours.md) |
| 12 | Standard entity transforms with parenting on server and client | A universal interface with no-op non-spatial transforms; optional hierarchical spatial component, parent-relative replication and explicit physics bindings | [Transforms](Transforms.md) |
| 13 | Resilience and reliability throughout | A failure catalog per layer and the mechanisms behind it: stall tolerance, error isolation, value guards, state audit and resync, overload control, checkpoints and warm restart, graceful shutdown, health, fault-injection tests | [Resilience](Resilience.md) |
| 14 | Address partial handlers, lost critical calls, and cross-slot inconsistency | Atomic mutation scopes, journaled state and receipts, and durable two-phase commit with explicit availability limits and non-blocking APIs | [Atomic state changes](Transactions.md), [Durable operations](DurableOperations.md), [Cluster transactions](ClusterTransactions.md) |
| 15 | Events and listeners independent of entities, defined through classes and typed attributes | Immutable event occurrences, manifest-bound event classes, disposable listeners, authorized network subscriptions, and optional retained replay | [Events](Events.md) |
| 16 | Multiple worlds and transfer between them; client isolation but cross-world server sync | World registry, swappable initial join-world policy and transfer protocol; one client world, all-world replicas on every cluster game server | [Worlds](Worlds.md) |
| 17 | DDoS protection | Bounded UDP and application admission, authenticated address validation, fair scheduling, and explicit upstream mitigation boundaries | [DDoS protection](DDoSProtection.md) |
| 18 | Public client port and separate private server-to-server port | Independent UDP sockets, explicit private cluster bind/advertise addresses, link authentication, and deployment network policy | [Cluster](Cluster.md#public-and-private-endpoints) |
| 19 | Manually coordinated UDP hole punching for a server behind NAT | Optional bounded probes through the existing sockets; game supplies signaling and authorized candidates | [Manual UDP hole punching](NatTraversal.md) |
| — | Easy class definitions | Fluent declarations and name-bound handlers | [Entities](Entities.md), [Operations](Operations.md) |
| — | Example classes such as `Player` are not library code | No game vocabulary under `src/`; examples live in `demo/` and in these documents, and a spec enforces it | [Testing](Testing.md#architecture-checks) |

## Additions beyond the request

These come from how shipped high-performance games solve the same problems. Each is assigned
to a roadmap phase so the core stays small.

| Addition | Why | Document |
| --- | --- | --- |
| Interest management (scope) and per-entity priority under a bandwidth budget | Cost follows what a peer can see, not world size | [Replication](Replication.md) |
| Loss-tolerant delta state without reliable resends (ack-driven re-dirtying) | Lost updates are replaced by newer values instead of stale retransmits | [Replication](Replication.md) |
| Quantization, bit packing, varints, interned symbols | Smaller packets without hand-written serializers | [Codec](Codec.md) |
| Fixed-tick simulation, clock synchronization, interpolation buffer | Smooth presentation that is independent of packet arrival | [Session](Session.md), [Replication](Replication.md) |
| Client prediction, reconciliation, and server-side lag compensation (optional) | Responsive owned entities and fair hit checks | [Replication](Replication.md) |
| Stateless cookie handshake, anti-amplification, per-peer rate limits, validation | Bound application work from hostile traffic; upstream mitigation remains necessary for link saturation | [DDoS protection](DDoSProtection.md) |
| Manifest caching and strict binding | Fast reconnects with explicit compatibility; lenient mode is development-only | [Schema](Schema.md) |
| Congestion response and fragmentation | Large payloads and bad links degrade gracefully | [Packet layer](PacketLayer.md) |
| Network conditioner and in-memory transport | Deterministic tests of loss, delay, jitter, duplication, and reordering | [Testing](Testing.md) |
| Listen server and offline loopback | One code path for dedicated, hosted, and single-player games | [Operations](Operations.md), [Session](Session.md) |
| Record and replay of a session's inbound stream | Reproducible bug reports and demos | [Roadmap](Roadmap.md) |
| Layer-dependency and hot-path allocation checks | Architecture rules that cannot silently erode | [Testing](Testing.md), [Performance](Performance.md) |

## Borrowed concepts

The design borrows ideas, not compatibility, from the following systems.

| Source | Concepts used |
| --- | --- |
| Quake 3 / id Tech | Challenge handshake, unreliable state stream with acknowledgements, reliable commands alongside, fragmentation, demo recording |
| Source engine | Server-defined send tables transmitted at sign-on, tick rate versus update rate, interpolation delay, lag compensation, string tables, net graph |
| Unreal Engine | Replicated properties with conditions (owner only, skip owner, initial only), reliable and unreliable RPCs with server/client/multicast targets, roles, relevancy, priority, dormancy, push-model dirty marking, replication graph, based movement on moving platforms |
| love-theme-gui | The hierarchical `Transform` class: local pose, parent and children, world and local conversion, cycle rejection |
| Tribes networking model | Ghosting (per-connection scope), packet-notify delivery, data classes by delivery guarantee, priority-driven packet filling |
| Halo: Reach networking | Separate treatment of state, events, and control data; relevance and prioritization under a fixed budget |
| Overwatch | ECS with network-aware components, fixed command frames, prediction with reconciliation, adaptive input buffering |
| Gaffer on Games, yojimbo, netcode | Sequence/ack bitfield, message-level reliability, fragment reassembly, snapshot interpolation, priority accumulator, connect tokens, request padding |
| ENet, RakNet, GameNetworkingSockets, QUIC | Delivery modes, ordering streams without head-of-line blocking, RTT and RTO estimation, connection ids and address migration |
| Colyseus | Schema reflection sent in the join handshake, schema-driven delta state |
| BigWorld, SpatialOS, Star Citizen server meshing | Cells/zones, real versus ghost entities, authority handoff, separating replication from simulation |
| Redis Cluster, Viewstamped Replication, Chubby | Hash slots assigned to nodes, primary and backup replicas with ordered views, leases that fence an isolated node |
| OpenTelemetry | Meter, tracer, span, resource, and attribute model; OTLP/HTTP export; W3C trace context |

For entity logic, adopt reusable behaviour composition from Unreal Actor Components,
data/system separation from Unity Entities, focused dependency-injected parts from Godot,
and explicit scheduling/deferred work from Bevy. Do not adopt their full scene trees,
runtime component mutation, job systems or automatic discovery. Source references and
the precise adopted/deferred boundaries are in
[Entity behaviours](Behaviours.md#engine-concepts-adopted-and-deferred).

## Glossary

| Term | Meaning |
| --- | --- |
| Datagram | One UDP payload as given to or received from the socket. |
| Packet | The framed content of one datagram: a header (kind, connection id, sequence, acknowledgements) followed by messages. |
| Message | One application-level unit inside a packet. Several messages share a packet. |
| Message type | A "packet class": a compact id, a name, a delivery mode, and a compiled byte format. |
| Format | An ordered list of typed fields compiled into codec objects and a plan. |
| Schema | Every component, entity class, service, attribute, operation, and message type a server uses. |
| Manifest | The schema serialized in the fixed bootstrap format and sent to a connecting client. |
| Binding | The per-world or per-connection result of resolving a schema: ids, codecs, stubs, and handlers. |
| Entity class | A named archetype: a fixed set of components, attributes and operations, plus locally declared methods/behaviour attachments. |
| Component | A reusable, named group of attributes and operations shared by entity classes. |
| Behaviour | A named local class attachment for entity-scoped decisions/resources; durable gameplay state stays in declared attributes. |
| Behaviour activation | One role-eligible binding lifetime, identified by entity generation, attachment name and non-reused local activation generation; not a new network entity. |
| Attribute | A typed, replicated field of an entity. |
| Operation | A declared remote call with typed parameters, a direction, an audience, and a delivery mode. |
| Service | A named group of operations that is not attached to an entity instance. |
| Net id | The compact, zone-local identifier of a live entity. |
| Peer | A remote endpoint as seen by the session layer. |
| Session | A peer's identity and ownership that survives the loss of its connection for a grace period. |
| Scope | The set of entities a peer currently receives. |
| World instance | An isolated ECS namespace with a stable id, independent of map content and server assignment. |
| Environment root | A game-defined entity representing physical content and state; a world can contain zero, one or many. It is not a built-in map class. |
| Content revision | An immutable version of geometry/visual/spawn-template data, distinct from live entity state and world epoch. |
| Assembly membership | A game-declared association of member entities with a root; not implicitly transform parenting, physics affinity, authority or cascade lifetime. |
| Designated world root | The constructor-selected STI entity provisioned/adopted once for one configured World; replaceable class, ordinary entity state, pinned membership while that World lives. |
| Server-wide system | A `ServerSystem` invoked once per local Server fixed tick, not once per World or once globally across a cluster. |
| World transfer | A committed change of an entity's world membership, separate from a zone-management handoff. |
| Baseline | A full state capture used to start or restart a peer's mirror. |
| Tick | One fixed simulation step on the server; the canonical timeline. |
| Zone | One server process or thread that takes part in a cluster. |
| Manage | To run an entity's updates under an exclusive grant. At most one zone is authorized; an entity may temporarily have none. Managed entities are still replicated to other zones. |
| Replica | A read-only copy on a non-managing zone. Every game server holds all-world replicas; designated eligible backups additionally support takeover. |
| Slot | The unit of partitioning. Slots are assigned to zones by the partition map. |
| View | One agreed version of a cluster: its members and its partition map. |
| Takeover | Promotion of backup replicas to managed entities after their manager failed. |
| Member removal | A committed control decision closing one game-zone admission; not proof of process death, automatic voter removal or completion of slot recovery. |
| Parked slot | Unavailable management/data recovery with retained evidence and obligations; no inferred empty state or automatic deletion. |
| Recovery cut | One validated slot state at an ownership/recovery epoch and ordinary batch watermark or strict log index; not a timestamp-based merge. |
| Checkpoint | A full capture of a world written to storage, used to restart or restore. |
| Event class | A schema-defined payload type for independent immutable occurrences, not a live entity. |
| Subscription | An authorized network interest in an event stream, separate from a local listener object. |
| Mutation scope | An opt-in staged set of managed changes committed together or discarded before publication. |
| Durable receipt | A result committed with state and its request key; used to answer retries without repeating the committed mutation. |
| Outbox | Effect or event intent recorded with committed state and delivered afterwards using stable ids. |
| Transform | An entity's local position and rotation plus an optional parent, from which its world pose is derived. |
| Dependency | An entity reference whose target must be in scope, and spawned, before its holder. |
| Connection | The current transport-level relationship to a remote endpoint; it can be lost while its session is retained. |
| Controller | A session with a live server-issued grant for an entity; it is not the entity's owner or simulation authority. |
| World epoch | A monotonically advanced generation for a session's active-world assignment; traffic from an older generation is stale. |
| Authority | The server or cluster zone holding the current exclusive permission to mutate and simulate an entity. |
| Ordering stream | A named, per-connection sequence namespace; ordered delivery on one stream does not block a different stream. |
