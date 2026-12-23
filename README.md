# love-statesync

> **Status: implementation started.** Initial core primitives and the LÖVE/Busted harness
> exist; the state-sync runtime is not implemented. The documents under [docs/](docs/) state
> the target design; server/client examples are not runnable APIs yet.

love-statesync is a planned state-synchronization library for
[LÖVE](https://love2d.org/) 11.x games (Lua 5.1 / LuaJIT), built on LuaSocket UDP.

A server hosts one or more worlds of typed entities. Each client receives a compact,
continuously updated mirror of the part of its active world it is allowed to see. Either side
triggers behavior on the other by calling declared **operations**, which map directly onto Lua methods. The
server defines every byte format, and clients learn them when they connect.

The [100-risk resolution plan](docs/RiskResolutionPlan.md) fixes the initial support
boundaries and acceptance gates. The first target is a bounded standalone vertical slice;
strict binding and finite-only wire numerics are defaults, while protected remote,
durability, cluster and native integrations require qualified providers and real evidence.
These are design decisions, not implemented guarantees.

## What it will provide

- A **packet layer** on LuaSocket UDP: connect and disconnect, reliable and unreliable,
  ordered and unordered delivery, ordering streams, fragmentation, automatic keep-alive,
  round-trip measurement, and timeout. A fixed bootstrap negotiates a compact per-connection
  profile for packet headers, delivery fields and protocol references using schema-derived
  and configured capacities; resource and security limits remain explicit.
- **Compiled byte formats**: integers of 1 to 8 bytes, floats, quantized numbers, short and
  long strings, enums, and more, compiled into readers and writers at run time.
- A **server-defined schema** sent to each client on connect through a fixed bootstrap
  format, with compact ids for message types, entity classes, attributes, and operations.
- A **server and client layer** with sessions, baselines, reconnecting, fixed ticks, and
  clock synchronization. One session per connection is the default; a game-defined
  `GroupAuthenticator` can optionally authenticate multiple local sessions over one connection.
- Optional game-defined **session attributes** such as names or scores, independent of world
  entities, with server authority and explicit audience filtering.
- A small **entity component system** whose state is cheap to iterate, diff, and capture.
- **Composable entity behaviours**: fixed named class attachments with explicit authority
  or presentation roles, lifecycle-owned resources and direct local delegation. Components
  hold state and systems process bulk work; behaviours do not tick automatically, become
  RPCs, download code or store durable gameplay state in ordinary Lua fields.
- A **transform on every entity**: non-spatial entities expose an identifiable no-op;
  spatial entities use optional parent-relative transforms and physics bindings.
- **Entity control**: the server explicitly grants and revokes each session's permissions
  for declared operations and locally predicted attributes, across multiple entities.
- **Multiple isolated worlds** with entity transfers and one active world per client session. In a
  cluster, every game server receives entity replicas from every world. A swappable
  server-side join policy selects the initial world, defaulting to `server.world`. Headless
  transition policies default to clearing old mirrors and report progress to game listeners.
- **Entity-backed physical environments**: a `World` is a map-free simulation/isolation
  namespace containing zero, one or many game-defined environment roots. Doors, objects,
  items and mutable geometry use ordinary entity state and optional physics; shared
  immutable content never implies shared mutable state or a world-wide map replacement.
- **Construction-time provisioning**: register all game/mapped entity classes and configure
  worlds with their respective extensible `StiWorldEntity` classes before startup. Omitting
  world configuration provisions one default world with an empty `BasicStiWorldEntity`;
  no STI file or runtime is loaded implicitly. Games can override mapping and contribute
  world systems without replacing the base lifecycle.
- **Two system scopes**: world systems, including root-contributed systems, plus distinct
  server-wide `ServerSystem` instances that run once per fixed tick around all world ticks.
- **Operations**: declare a remote call once; call it like a method on one side and handle it
  as a method on the other.
- **Typed events and listeners** independent of entities: schema-defined event classes,
  immutable payload attributes, disposable listeners, authorized subscriptions, and
  optional retained replay. Associated cluster events can survive subject despawn in
  bounded in-memory queues; crash-safe retention is opt-in.
- Opt-in **atomic state changes**, **durable request outcomes**, and **recoverable cross-slot
  transactions** for critical state. Ordinary simulation keeps its low-latency path.
- **Replication** with interest management, priorities under a bandwidth budget,
  loss-tolerant deltas, interpolation, and lower attribute rates by default outside a
  client's known viewport when entity bounds are available, with per-attribute overrides.
- **Buffering and flow control** with a bound and a defined overflow policy for every queue.
- **Non-blocking runtime design**: bounded state machines and asynchronous adapters for
  startup, I/O and shutdown, with explicit failure when a required backend is unavailable.
- Optional **manual UDP hole punching** through an attachable controller and simple
  server/client calls; the game provides signaling, with no guaranteed connectivity.
- Optional **required assets** scoped to the server or selected world, with client-side
  safety policy, grouped approval for suspicious content and bounded verification.
- **DDoS and overload defenses**: bounded UDP admission, stateless address challenges,
  operation/work quotas, fair scheduling, and deployment guidance for upstream mitigation.
- **Telemetry**: metrics, traces, and logs, with OTLP export and an optional shared
  Prometheus endpoint for server/client uptime, health, traffic, latency and load.
  Per-connection detail is separately opt-in and bounded.
- **Structured logging**: registered safe log sites, interchangeable class-based adapters
  for memory, async streams/files and OTLP, with text, JSON Lines and logfmt formats.
  Every runtime component has its own scoped logger; the game selects one library-wide
  byte-output format, defaulting to text, never an object-level override. Independent
  bounded queues isolate failures; diagnostic logging is not a durable ledger.
- Optional modules, loaded only when used: **spatial transforms and parenting** (entities ride
  moving platforms, on server and client), **physics body bindings and relative physics
  spaces** (separate simulations with same-space collisions; body/shape preservation or
  reconstruction on transfer), **file
  transfer**, **client prediction and lag compensation**, **checkpoints and warm restart**,
  an **STI content importer for entity-backed environments**, and
  **clustering**: servers join a running cluster, share all worlds, and take over a failed
  server's entities. Configurable load-balancing modes distribute management slots while
  retaining all-world replicas and preferring controller locality where safe. Existing
  server-local entity handles survive healthy handoffs. Client UDP and private-by-default
  server-to-server UDP use separate endpoints and ports. An optional Kubernetes provider plans parent-resource discovery and
  ServiceAccount/JWK authentication without requiring Kubernetes for other deployments.
- **Resilience by design**: every foreseeable failure is detected, answered in a bounded and
  defined way, and reported.
- **Consensus-governed cluster recovery**: distinguish suspected link loss, committed member
  removal and safe whole-slot takeover. Park missing-data/capacity cases by default.
  Returning servers quarantine stale state and pull authoritative all-world snapshots and
  catch-up; they never overwrite survivors or automatically regain old assignments.

A single standalone server is the default and a complete deployment.

## A taste of the intended API

Objects use class constructors such as `sync.Server:new(options)`. Schema declarations
also support fluent builders; configuration setters and getters are available where
appropriate. See [Schema](docs/Schema.md#definitions-and-bindings) and
[Session](docs/Session.md#server-and-client).

`Player` below is demo code. The library defines no game classes.

```lua
local sync = require("statesync")
local T = sync.types

-- declared on the server; clients receive the formats when they connect
local Player = sync.EntityClass:new("Player")
    :attribute("x", T.fixed(0, 4096, 0.05), { interpolate = "linear" })
    :attribute("y", T.fixed(0, 4096, 0.05), { interpolate = "linear" })
    :attribute("name", T.string8, { send = "initial" })

sync.Operation:new(Player, "moveTo"):runsOn("clients"):param("x", T.int32):param("y", T.int32)
Player:operation("requestMove"):runsOn("server"):from("controller"):param("dx", T.int8):param("dy", T.int8)

-- server
function Player:requestMove(dx, dy, call)
    self.x, self.y = self.x + dx, self.y + dy
    self:moveTo(self.x, self.y)          -- runs Player.moveTo on every client that sees it
end

-- after spawning player and authorizing the peer, the server grants this control
local handle = server.controls:grant(peer, player, { operations = { "requestMove" } })
handle:onComplete(controlObserver) -- a CompletionObserver instance handles the result

-- client
function Player:moveTo(x, y)
    self.targetX, self.targetY = x, y
end
```

This is an API sketch, not a runnable program: `controlObserver` must be a
`CompletionObserver` subclass, and the grant's terminal result is asynchronous. The server
must register the declared handler, select its schema, spawn the entity, and grant control
before the client can send the operation. See [Entity control](docs/Control.md),
[Object model](docs/ObjectModel.md), and [Operations](docs/Operations.md) for the complete
contracts and failure results.

## Known limits

| Limit | Consequence and required boundary |
| --- | --- |
| No bundled encryption or account system | Supply a vetted `Sealer`/key-establishment provider and game authenticator when confidentiality or identity is required; a cookie proves return routability only. |
| No guaranteed DDoS availability | Library admission and work are bounded, but upstream link and kernel receive-queue saturation require UDP-capable host/provider mitigation. |
| No exactly-once arbitrary external effects | Durable mode protects managed state, results, receipts, and outbox intent only; external recipients must be idempotent or compensated. |
| Cluster availability depends on consensus and capacity | Loss of quorum fences protected ownership; all-world replicas consume memory and traffic on every game server. Do not enable clustering before the roadmap capacity and failure gates pass. |
| Planned features are not present yet | All interfaces and guarantees are proposals until their roadmap phase is implemented and verified. |

## Layers

```text
+-----------------------------------------------------------------------+
|                         game or demo code                             |
+-----------------------------------------------------------------------+
|  Cluster (optional)      zones, membership, replicas, takeover        |
+-----------------------------------------------------------------------+
|  Replication             scope, priority, deltas, baseline, interp.   |
|  Prediction (optional)   File transfer (optional)   Spatial (optional)|
|  Physics (optional)      body bindings and isolated spaces            |
+-----------------------------------+-----------------------------------+
|  Session                          |  Worlds (ECS)                     |
|  server, client, peers, ticks     |  registry, entities, transfers    |
+-----------------------------------+-----------------------------------+
|  Connection                       |  Schema                           |
|  reliability, ordering, ping      |  classes, operations, manifest    |
+-----------------------------------+-----------------------------------+
|  Transport                        |  Codec                            |
|  LuaSocket UDP, memory            |  wire types, compiled formats     |
+-----------------------------------+-----------------------------------+
|  Foundation              core utilities, telemetry API                |
+-----------------------------------------------------------------------+
   adapters (outside the stack): LOVE, STI (optional), telemetry exporters
```

## Documentation

The plan, in reading order:

| Document | Contents |
| --- | --- |
| [Overview](docs/Overview.md) | Goals, non-goals, principles, where each requested capability is designed, borrowed concepts, glossary |
| [200-item audit and closure map](IMPROVEMENT_AUDIT.md#review-item-closure-map) | Original review prompts, preserved design dispositions and implementation evidence requirements |
| [100-risk resolutions](docs/RiskResolutionPlan.md) | Detailed R001-R100 decisions, canonical contracts, support boundaries and implementation/evidence gates |
| [Library layers](docs/Layers.md) | Layer responsibilities, data flow, optional modules, and overload boundaries |
| [Architecture](docs/Architecture.md) | Layer stack, dependency rules, planned source layout, object graphs, data paths, extension points |
| [Object model](docs/ObjectModel.md) | Class inheritance, design patterns, extension contracts, and internal behavior |
| [Codec](docs/Codec.md) | Wire types, formats, compiled codec objects |
| [Packet layer](docs/PacketLayer.md) | LuaSocket UDP transport, packet format, handshake, delivery modes, fragmentation, ping, timeout, congestion |
| [Schema](docs/Schema.md) | Message types, bootstrap, manifest, binding, and cluster upgrade investigation |
| [Entities](docs/Entities.md) | Components, entity classes, attributes, storage, change tracking, world API, systems |
| [Entity behaviours](docs/Behaviours.md) | Named composition, authority/presentation roles, activation, event ownership, state reactions, timers, recovery and engine inspirations |
| [Systems](docs/Systems.md) | Server-wide versus world scheduling, STI-root contributions, ordering, ownership, errors and recovery |
| [Entity control](docs/Control.md) | Server-issued grants, multiple entities and controllers, revocation, prediction, worlds and failover |
| [Multiple worlds and transfers](docs/Worlds.md) | Constructor-fixed worlds/class registry, designated root provisioning, client isolation, transfers and full server replicas |
| [Operations](docs/Operations.md) | Declaring, calling, and handling remote calls; services; guarantees and validation |
| [Typed events and listeners](docs/Events.md) | Entity-independent event classes, typed payloads, activation-owned listeners, network subscriptions, delivery and replay |
| [Atomic state changes](docs/Transactions.md) | Opt-in staged handlers, rollback boundaries, commit gates, and buffered effects |
| [Durable operation outcomes](docs/DurableOperations.md) | Journaled state and receipts, crash-safe retries, data quorums, retention, and idempotent outbox delivery |
| [Recoverable cross-slot transactions](docs/ClusterTransactions.md) | Durable prepare/commit decisions, failover recovery, fencing, isolation, and presentation barriers |
| [Session](docs/Session.md) | Server and client, peers and sessions, reconnecting, redirect, ticks and time |
| [Multiple sessions per connection](docs/MultiSession.md) | Group authentication, per-session routing and isolation, shared transport, recovery and limits |
| [Game-defined session state](docs/SessionState.md) | Typed per-session attributes, replication, privacy, lifecycle and recovery boundaries |
| [Replication](docs/Replication.md) | Lifecycle and state traffic, deltas, baseline, interest, viewport-aware rates, interpolation, prediction |
| [Transforms and parenting](docs/Transforms.md) | Universal no-op/spatial transform contract, optional hierarchy, physics bindings and parent-relative replication |
| [Physics bodies and relative spaces](docs/Physics.md) | Optional: LÖVE body bindings, isolated entity-anchored simulations, transfers, authority and recovery |
| [Buffering and flow control](docs/Buffering.md) | Every queue, its bound, and its overflow policy; scheduling and backpressure |
| [Non-blocking execution](docs/NonBlocking.md) | Async lifecycle, backend requirements, state machines, safety and verification |
| [Manual UDP hole punching](docs/NatTraversal.md) | Optional game-coordinated server/client probes, socket ownership, security, limits and tests |
| [File transfer](docs/FileTransfer.md) | Optional: catalog, chunked and resumable transfers, storage, uploads, safety |
| [Required assets and client safety](docs/Assets.md) | Planned server/world bundles, join gating, local classification, approval and isolation |
| [Telemetry](docs/Telemetry.md) | Metrics, traces, logs, OTLP export, inspection tools |
| [Logging](docs/Logging.md) | Structured record API, adapters/formats, privacy, bounded queues, rotation, lifecycle and interoperability |
| [Prometheus metrics endpoint](docs/Prometheus.md) | Optional shared scrape host, server/client metrics, bounded per-connection detail, limits, and verification |
| [Resilience](docs/Resilience.md) | Failure catalog per layer; stall tolerance, error isolation, audit and resync, overload control, checkpoints, graceful shutdown, health |
| [Cluster](docs/Cluster.md) | Optional: zones, managed entities and replicas, slots and the partition map, handoff, moving clients |
| [Cluster membership](docs/ClusterMembership.md) | Optional: views, joining a running cluster and synchronizing with it, leaving, leases and fencing |
| [Cluster failover](docs/ClusterFailover.md) | Optional: backup replicas, taking over a failed zone's managed entities, distributing them over the running zones |
| [Cluster loss and recovery](docs/ClusterRecovery.md) | Consensus removal, fencing, whole-slot absorption, reconnect classification, authoritative synchronization and forty scenario contracts |
| [Entity load balancing](docs/LoadBalancing.md) | Optional cluster: selectable balancing modes/objectives, capacity estimates, slot handoffs and verification |
| [Kubernetes cluster provider](docs/KubernetesCluster.md) | Optional: parent-resource discovery, projected ServiceAccount tokens, JWK verification and secure cluster links |
| [Entity-backed environments and STI import](docs/Maps.md) | Map-free Worlds; environment/member entities, state and physics, staged content lifecycle, assets, replication, recovery and optional importer APIs |
| [Security](docs/Security.md) | Trust boundaries, threats and defenses, what is not provided |
| [DDoS protection](docs/DDoSProtection.md) | UDP anti-amplification, admission and work budgets, overload behavior, deployment limits, and load testing |
| [Performance](docs/Performance.md) | Cost model, performance targets, early baselines, and cluster capacity measurement |
| [Threading and workers](docs/Threading.md) | Ownership boundaries, worker lifecycle, phased implementation, and verification |
| [Testing](docs/Testing.md) | Planned Busted/LÖVE specs, deterministic network tools, isolated NAT/Prometheus/OTLP/Kubernetes integrations and CI gates |
| [Roadmap](docs/Roadmap.md) | Phases with exit criteria, decisions, open questions |
| [Contributor guide](docs/Contributing.md) | Project conventions, task-specific reading, documentation, and verification |

The compact assistant entry point is
[.github/copilot-instructions.md](.github/copilot-instructions.md).

## Start here

| Reader | Recommended path |
| --- | --- |
| Game developer | [Overview](docs/Overview.md) → [Session](docs/Session.md) → [World configuration](docs/Worlds.md#construction-time-world-configuration) → [Entities](docs/Entities.md) and [Behaviours](docs/Behaviours.md) → [Environments](docs/Maps.md) and [Systems](docs/Systems.md) → [Operations](docs/Operations.md) → [Replication](docs/Replication.md) |
| Protocol or library implementer | [Architecture](docs/Architecture.md) → [Codec](docs/Codec.md) → [Schema](docs/Schema.md) → [Packet layer](docs/PacketLayer.md) → the owning feature document |
| Operator | [Security](docs/Security.md) → [DDoS protection](docs/DDoSProtection.md) → [Resilience](docs/Resilience.md) → [Performance](docs/Performance.md) |
| Contributor | [Contributor guide](docs/Contributing.md) → [Roadmap](docs/Roadmap.md) → affected feature contracts |

The design is server-authoritative but is not a full security or availability product. It
does not bundle encryption, user/account authentication, cheat detection, protection from
upstream DDoS saturation, or exactly-once arbitrary external effects. Public UDP admission
requires the configured protected-admission capability; cluster operation requires durable
consensus and fencing. See [Security](docs/Security.md) and
[DDoS protection](docs/DDoSProtection.md) before deployment.

## Planned project structure

```text
src/statesync/          the library: require("statesync")
    core/               Result, Limits, Clock, EventEmitter, transform interface/no-op, pools, sequences
    codec/              wire types, formats, compiled codec objects, backends
    telemetry/          meter, tracer, logging pipeline/adapters/formatters, exporters
    transport/          UDP (LuaSocket), memory, network conditioner
    traversal/          optional: manually coordinated UDP punch attempts
    connection/         handshake, reliability, ordering, fragmentation, congestion
    schema/             definitions, compiler, manifest, binder
    session/            server and client sessions, negotiation, ticks, time
    world/              world registry, entity store, control grants, transfers, systems, change tracking
                        behaviour contexts/runtime and system-backed state dispatch;
                        optional mutation scopes and generic commit gates
    integration/sti/    class-only extensible STI root/default preset; no STI runtime dependency
    event/              typed EventHub, occurrences, listeners, subscriptions
    replication/        scope, priority, state codec, baseline, interpolation
    prediction/         optional: input buffer, reconciliation, lag compensation
    spatial/            optional: transforms, parenting, hierarchy
    physics/            optional: body bindings, physics spaces and backend interfaces
    transfer/           optional: file catalog and transfers
    persistence/        optional: checkpoints and warm restart
    durability/         optional: durable requests, journals, receipts, outbox
    cluster/            optional: zones, membership, replicas, handoff, takeover
    adapter/love/       LOVE integration
    adapter/sti/        optional: per-entity STI content import, not World map ownership
    adapter/kubernetes/ optional: Kubernetes cluster provider
spec/                   Busted/LÖVE specs, local fixtures and opt-in service integrations
bench/                  benchmarks
demo/                   playable example with its own entity classes
docs/                   the plan, later the guides and API reference
tools/                  documentation and schema tools
```

Only the initial core bootstrap and test/tooling directories exist. See
[Roadmap](docs/Roadmap.md) for the remaining implementation order.

## Testing plan

The initial `spec/` suite uses Busted inside LÖVE, following love-console and
love-theme-gui. The default local suite does not require Docker. Explicit integration
suites will use isolated services, including NAT-router fixtures, real Prometheus and
OpenTelemetry Collector instances and a disposable Kubernetes cluster. These external
suites do not exist yet. See [Testing](docs/Testing.md).

```powershell
python tools\check_docs.py
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File spec\verify-runner.ps1
```

The runner requires LÖVE 11.5 and an ABI-compatible Busted 2.3.0 tree, supplied with
`-RocksTree` or installed at `%LOCALAPPDATA%\LuaRocks-love`. `statesync.core.Class`
currently provides `define`, instance `type` and `typeOf`; it does not supply a server,
client or implicit constructor. The rockspec lists implemented modules only.
`statesync.core.Result` provides `Result.success(value?)` and `Result.failure(code)`;
envelope fields are read-only, while payload ownership remains with the producing API.
An admission result is not proof of terminal completion.
`statesync.core.Utf8.validate(value, maximumBytes)` validates bounded Unicode scalar
encoding without conversion and returns `valid, reason`.
`Utf8.validateSlice(bytes, offset, length, maximumBytes)` validates only the declared
range without copying it or borrowing a neighboring field's continuation bytes.
These primitives are not yet a network or schema implementation.
`statesync.codec.UnsignedLE` provides checked standalone little-endian integer bytes
for widths of one through six bytes. Encoding returns a new string; decoding reads from
an explicit offset and returns a next offset only on success. It is not the planned
hot-path packet writer or the complete codec.
`codec.Varint` provides canonical 32-bit LEB128/zigzag `encodeUnsigned`, `decodeUnsigned`,
`encodeSigned`, `decodeSigned` and validating `skip`. `codec.Ieee754` provides standalone
`encode32`/`decode32`, `encode64`/`decode64` and validating `skip32`/`skip64`.
Floating-point writers normalize signed zero; readers reject negative-zero and nonfinite
wire values. Binary32 narrowing uses nearest-even rounding and rejects overflow.
These dependency-free standalone helpers return one final string per encode; reusable
buffers and packing are described below. Primitive compiled formats are available;
composite types and schema/profile binding remain planned.
`codec.backend.PureBackend` and explicit optional `FfiBackend` now provide reusable
reserved byte storage. Construct with `{ budget = budget, capacity = byteCount }`,
then use checked `writeByte`/`readByte` and `finish(length)` for the final immutable
prefix. Capacity is fixed, at most 262,144 bytes (256 KiB); disposal drops owned storage and releases
accounting. The pure implementation imports no FFI or LÖVE. These are storage backends,
not a compiled format pipeline.
`codec.ByteReader:new({ budget = budget, maximumBytes = byteCount })` now provides a
reusable slice-enforced sticky reader. `reset(bytes, offset?, length?)` borrows a bounded
whole string; reads cover 8–48-bit signed/unsigned integers, canonical varints/IEEE,
0–48 packed bits, booleans and allocating raw byte fields. Invalid data never advances
a partial field or crosses into a neighboring message. `finish()` rejects nonzero bit
padding and trailing bytes; errors persist until reset. `finish()` returns a shared immutable
`Result`, not an allocating per-message envelope.
`readString(prefixBytes, maximumBytes)` and `skipString(prefixBytes, maximumBytes)`
validate complete length-prefixed UTF-8 before copying/advancing; prefixes are 1, 2 or
4 little-endian bytes and the explicit text bound is at most 65,535 bytes. Skip validates
the same bytes without creating a substring. Field limits do not override input capacity.
`codec.ByteWriter:new({ budget = budget, capacity = byteCount, backend = "pure" })`
owns one reusable selected backend (`"ffi"` is explicit/optional). Its matching
`writeUnsigned`, `writeSigned`, `writeVaruint`, `writeVarint`, `writeFloat32`,
`writeFloat64`, `writeBits`, `writeBool` and `writeBytes` methods validate a whole field
before advancing. `finish()` creates/caches its final zero-padded string; `reset()` reuses
storage and clears sticky errors. `writeString(text, prefixBytes, maximumBytes)` validates
the complete text, length prefix and alignment before modifying storage. Text is never
repaired/coerced; binary fields continue to use raw byte methods.
`checkCapacity(byteCount)` nonreservingly preflights an entire aligned extent, including
pending padding, without flushing bits or changing storage. Failure is sticky.
`readUnsigned64`/`writeUnsigned64` and `readSigned64`/`writeSigned64` now encode eight
bytes in numeric mode: unsigned 0 through 2^53 or signed -2^53 through 2^53, inclusive.
`codec.Integer64.split(value, signed?)` / `join(low, high, signed?)` validate exact
32-bit words before reconstruction. Out-of-domain wire values are rejected before they
can round to a valid Lua number.
`skipBytes(length)` skips an admitted raw field without copying.
`writeBlob(bytes, prefixBytes, maximumBytes)` / `readBlob(prefixBytes, maximumBytes)` /
`skipBlob(prefixBytes, maximumBytes)` add bounded 1/2/4-byte length-prefixed binary fields.
They preserve arbitrary bytes without UTF-8 interpretation. Limits, slice bounds and
prefix-plus-payload capacity are checked before copying or committing progress; skip
does not materialize a string. The current binary payload ceiling is 262,144 bytes, not a storage
grant: a 64 KiB buffer fits only 65,534 payload bytes with a two-byte prefix, or 65,532
with a four-byte prefix, before any other fields/alignment. At the 256 KiB ceiling,
a four-byte prefix leaves 262,140 payload bytes. The message ceiling includes all fields;
it never enlarges a caller's smaller buffer or changes network MTU/negotiation rules.
The pre-release `T.blob32` default maximum is now 262,144; use `T.blob(4, 65535)`
to preserve its earlier descriptor bound. Text remains capped at 65,535 bytes.
Typed validators can call `reader:reject()` / `writer:reject()` to latch the fixed
`invalid_value` failure without arbitrary error text, cursor movement or partial
finalization. Earlier failures and closed/finalized lifetimes remain authoritative;
rejection does not rewind previously admitted fields or implement typed codecs by itself.
`skipUnsigned64()` / `skipSigned64()` enforce the same selected integer domain as reads,
without allocating native scalar values; truncated fields preserve cursor/bit state.
Set `integer64 = "cdata"` explicitly when constructing a reader/writer to select full
`uint64_t`/`int64_t` values instead. This optional LuaJIT mode is independent of byte
storage and never selected as a fallback. Each owner admits an additional 8-byte/one-item
native workspace and logger. Native writes require the exact matching scalar type;
native reads intentionally allocate independent managed scalar snapshots. Default numeric
owners still import no FFI or LÖVE. See [Codec](docs/Codec.md) for lifecycle/retention bounds.
`codec.WireTypes` now exposes immutable wire declarations: booleans, signed/unsigned
1/2/4-byte integers, numeric-domain 64-bit integers, canonical varints, finite IEEE floats,
UTF-8 strings, binary fields, packed unsigned bits, finite enums, numeric flags, quantized
numbers, bounded recursive arrays/named structs and nullable values.
`T.uintBits(0..48)` packs an exact unsigned domain without a byte barrier; zero bits
requires explicit value zero. `T.enum(names)` copies 1–4,096 unique bounded UTF-8 names
into the smallest packed code, rejecting unused wire codes before cursor progress.
`T.bytes(n)`, `T.string(prefixBytes, maximumBytes)` and
`T.blob(prefixBytes, maximumBytes)` declare bounded fields. These types provide direct
read/write/validating-skip, domain validation, exact intrinsic bit measurement and
versioned descriptor bytes. Default typed 64-bit declarations require number-mode owners.
Explicit `T.nativeUint64()` / `T.nativeInt64()` declarations load native validation only
when selected and require cdata-mode byte owners. Their full-range scalar domains have
distinct signatures; mixing numeric/native requirements in one format is rejected.
Native decoded scalars intentionally allocate independent snapshots; validating skips do not.
Optional native fields preserve that representation requirement even when absent.
`codec.Format:new({ { "enabled", T.bool }, { "count", T.uint16 } })` snapshots up to
64 ordered qualified fields, calculates bit-aware size bounds and measures exact positional
values. Field names are diagnostic/schema labels, not bytes in its layout signature;
enum value names and their declaration order do participate.
`T.flags(names)` provides immutable named numeric masks with one packed bit per name
(1–48 names). `flags:getMask(name)` resolves exact powers of two without 32-bit narrowing;
tables are not accepted as values. Names/order participate in the descriptor.
Flag I/O uses the existing bounded bit reader/writer directly rather than redispatching
through a generic primitive kind; validation/measurement still share its qualified
numeric domain. Wire bytes, sticky errors, whole-field preflight and padding are unchanged.
`T.fixed(minimum, maximum, step, { clamp = true })` provides packed 0–48-bit numeric
quantization; omit the fourth argument for strict range rejection. Finite inputs select
the nearest normalized step, exact half ties toward the greater value. Clamping, when
explicitly selected, applies to endpoints before quantization; NaN/infinity always fail.
Construction requires exact binary64 endpoint reconstruction and conservative grid
separation: unsupported decimal endpoints or precision-limited grids fail explicitly,
not through epsilon adjustment. For example `fixed(0, 0.3, 0.1)` is rejected; use an
exactly reconstructed endpoint such as `3 * 0.1` if that is the intended domain.
The immutable 27-byte semantic descriptor includes endpoints, step and clamp policy.
`fixed:getRange()` and `fixed:isClamped()` inspect that declaration. Scalars compose
with compiled and nullable fields, including zero-bit singletons; see
[quantization contracts](docs/Codec.md#implemented-quantized-scalars) for support bounds.
`T.array(type, maximum)` declares a mandatory 0–65,535 element ceiling, canonical
byte-aligned varuint count and recursively qualified elements. Dense input tables may
omit `n`; nullable/holey inputs must provide an explicit `n`. Decoded arrays always
include `n`, preserving trailing nil and false. Arrays consume no terminal byte barrier;
following packed fields can use the remaining bits. Nesting is capped at 16 composite
layers and expansion at 65,536 logical decoded containers/value slots across a format,
even for zero-bit elements. `type:getMaximumDecodedItems()` and
`format:getMaximumDecodedItems()` expose planning bounds, not decoded-retention admission
or deep heap measurements. Array reads intentionally allocate caller-owned tables;
validating skips do not. See [array contracts](docs/Codec.md#implemented-bounded-arrays).
`T.struct({ { "x", T.int32 }, { "enabled", T.bool } })` snapshots ordered semantic
property names and recursively qualified fields. Values are exact plain maps: unknown
keys, metatables and missing required fields fail before output. Structs compose with
arrays/optionals and count their map container toward the same depth/item bounds.
They start byte-aligned without terminal padding; empty structs consume zero intrinsic
bits but retain the leading alignment rule. Decoded maps intentionally allocate and
omit nil optional fields. Names/order participate in the descriptor, unlike positional
Format diagnostic labels. See [named struct contracts](docs/Codec.md#implemented-named-structs).
`T.optional(type)` supports qualified scalar/enum/flag/array/struct children with a packed presence bit.
Nil, false and empty strings remain distinct, including leading/trailing nil positional
returns. Size planning accounts for the current bit offset and internal child alignment;
failed child reads restore the whole nullable cursor while keeping the error sticky.
Direct nested optionals and other not-yet-qualified composed children are rejected explicitly.
`writer:checkBitCapacity(count)` preflights packed extents without flushing;
`writer:getBitOffset()` is passive.
`codec.FormatCompiler:new({ budget = budget })` admits one compiler item.
`compiler:compile(format)` returns a `Result` carrying a caller-owned `FormatCodec`,
reserving one owner plus one logical plan item per field. Each plan has a dedicated logger;
compiler retirement does not retire transferred plans. Call `codec:dispose()` explicitly.
Compiled `write(writer, ...)` validates all values and complete capacity before mutation
and ends byte-aligned without finalizing a string. `read(reader)` publishes one positional
tuple only after every field and terminal padding pass; `skip(reader)` applies equivalent
checks without materializing fields. Both allow following instances in an enclosing packet.
Use `readExact` / `skipExact` when the remaining caller-provided slice must contain only
one instance; exact reads withhold all values on trailing-data failure too.
`validate(...)` reports `false, fieldIndex, reason` on failure.
These are real class-based plans, not generated Lua or a schema implementation.
Immutable field steps capture their qualified type's class-owned read/write/skip methods
once at compilation, avoiding repeated type-method lookup during field dispatch.
Writes walk those linked steps with fixed-result positional selection instead of
forwarding variadic suffixes, including compiled preflight and field dispatch in the
original incoming argument frame. Direct and compiled preflight reuse the same captured
type measurements and bit-admission primitive; no argument array, mutable plan scratch
or generated Lua is used.
Format definitions likewise capture measurement methods and byte-alignment requirements
during declaration. These are dispatch optimizations, not universal VM allocation guarantees.
The most recent accepted finite cross-host checkpoint passes 504 cases in each of three fresh Windows
LÖVE hosts, 504 in Linux LÖVE and 498 in standalone Linux LuaJIT, including the original
4 KiB ordinary-path heap guards. This does not establish universal zero allocation or
qualify arbitrary JIT churn. See the [qualification history](docs/Testing.md#composite-integration-qualification-blocker).
Signature caching, negotiated binding, remaining custom/composite types and the `statesync` facade
remain pending. See [implemented codec APIs](docs/Codec.md#implemented-primitive-types-and-format-plans).
Core `Logger` and `LogSite` roles now validate class-owned overrides.
`core.LogDeclaration` shares immutable copied site metadata and safe-name/level validation
with `NoopLogger`. Its bounded `measureValues`/`captureValues` methods validate declared
finite scalars and UTF-8 strings without coercing objects; capture produces a caller-owned
copy. Hard-excluded names use locale-independent ASCII case folding. This is not an
active record queue or automatic retention/native-memory admission.
Declaration construction snapshots header and field scalars before validating them,
then publishes those same observations rather than rereading changed caller metadata.
`core.LogPrivacy:new({ fields = { playerKey = true } })` captures up to 64 additional
reviewed field/context exclusions, with the same ASCII case/underscore normalization
as hard exclusions. `checkDeclaration` / `checkContext` reject incompatible immutable
definitions; optional fields and inherited context cannot bypass the rules.
Pass `privacy = policy` to direct `LogRecord` construction to enforce compatibility
before dynamic value capture. Required fields are never removed or replaced with
type-changing placeholders. The record retains no policy or caller configuration.
These explicit core checks do not implement automatic Telemetry/logger enforcement,
pattern redaction, output or proof that arbitrary application strings are safe.
`core.LogContext:new({ values = { zone = 1 } })` captures immutable flat scalar context.
`with(values)` copies inherited values and rejects collisions; field/string/aggregate
ceilings apply across the complete child. `get(index)` reads sorted pairs and `toTable()`
returns an independent mutable copy. Child snapshots retain no parent context object.
No-output handles reuse admission while still retaining names only, not unused values.
`telemetry.logging.LogRecord:new(options)` captures a complete immutable diagnostic
value from a declaration, context and explicitly supplied stream/sequence/time metadata.
It preserves exact optional decimal Unix nanoseconds, validates trace correlation and
rejects complete logical records above 8 KiB. Sorted indexed fields and `toTable()`
provide deterministic inspection and independent snapshots. It does not sample clocks,
issue sequence numbers, reserve queue capacity, apply extra game redaction or enable output.
Owned scalar/context/record copies are revalidated before publication, including
allocation-boundary source mutations; context copying visits admitted names only.
At that checkpoint, the 56-module package passed actual plain Lua 5.1 canonical/capture/context,
exact-limit, source-parity and ownership checks. An earlier declaration-only matrix
failed a Windows heap guard; this later finite checkpoint is not a VM-level fix.
The qualification history preserves that failure and the bounded native evidence.
`telemetry.logging.JsonLinesLogFormatter` now provides actual bounded JSONL encoding
over immutable records and an injected byte writer, including deterministic field order,
escaped controls/UTF-8 and locale-independent round-trip finite numbers. It appends one
complete LF-terminated frame without selecting a profile, finalizing a batch or doing I/O.
Capacity/state failures are explicit and incomplete output cannot be finalized.
`telemetry.logging.TextLogFormatter` implements the default escaped human line, with
supplied UTC displayed to milliseconds or an explicitly local `mono+...s` fallback.
`telemetry.logging.LogfmtLogFormatter` implements the typed `logfmt.v1` token profile.
Both reuse bounded scalar escaping, sorted context/fields and explicit partial-output
failure; neither chooses configuration, reads clocks, applies color or owns delivery.
The three encoders and profile selection pass 46 focused cases. Actual plain Lua 5.1
UTC conversion agrees with an independent calendar for all 213,504 admitted days,
including the exact uint64-nanosecond maximum.
The formatter checkpoint installed all 62 modules with exact source parity. Its finite matrix passes
Windows496x3, Linux standalone490/LÖVE496 and all five runner classifications, with
lint180/docs50/1161 clean. Actual installed plain Lua 5.1 checks all three encoders,
full-range UTC, explicit monotonic display and real comma-decimal rendering, preserving
the default library profile, lazy optional imports and zero resource/logger ownership.
The prior pre-text/logfmt Windows flags interval failed at 7.973 KiB versus 4 KiB.
This later legitimate-source checkpoint neither attributes nor proves a VM-level fix
for it or the earlier failures; all original guards and workload controls remain.
A subsequent metadata-snapshot correction reproduces and fixes two constructor-boundary
mutation cases; its 69 focused logging cases pass. Its full matrix passes Windows498x3
but fails standalone Linux's FFI flags heap guard at 5.234 KiB versus 4 KiB
(491 passing cases). The previous installed checkpoint remains unchanged. This newly
failed interval is not attributed by the earlier native trace evidence or a passing
instrumented diagnostic.
The subsequent privacy checkpoint includes the metadata correction and passes
Windows504x3, Linux standalone498/LÖVE504 and all five runner classifications, with
lint183/docs50/1161 clean. All 63 installed modules match that source exactly. Actual
plain Lua 5.1 verifies installed policy enforcement, 64/65 bounds, alias/optional/inherited
rules, policy reclamation, both metadata regressions and three real comma-locale encoders,
with unchanged default format and zero resource/logger ownership. This finite checkpoint
does not attribute or fix the preceding VM intervals.
A further human-display fix accepts admitted IEEE negative-zero observations as
`mono+0.000s` without changing the canonical observation or machine representations.
Both backends reproduce the failure before this fix; 78 focused cases now pass, and
the fresh full Windows504x3/Linux504/standalone498 matrix and all runner classifications
also pass. That 63-module installed snapshot's parity and actual plain Lua5.1 signed-zero/real
comma-locale checks confirm human normalization without changing the raw observation.
See the [qualification record](docs/Testing.md#logging-adapters-and-formats-acceptance).
`telemetry.logging.LogHistory:new({ budget = budget, streamId = "local-1" })`
now provides real structured retention, not an asynchronous `LogAdapter`: at most512
records/512 KiB logical bytes, oldest-history overwrite, strict per-generation sequence
ordering, explicit floor/overwrite status and independent pages capped at64 records/64 KiB.
Resume `readPage` with both the returned `streamId` and exclusive `nextSequence`;
foreign-generation cursors fail rather than silently skipping new history. Oversized/
unordered records refuse before eviction. Cleanup is retryable and releases owned
records/diagnostics/admission without closing the borrowed parent.
`telemetry.logging.LogRecordBatch:new(records)` independently captures1–64 immutable
records from a plain dense array, in one generation and strictly increasing sequence,
with at most65,536 total logical canonical bytes. The caller's array is not retained.
Read count/byte/maximum-record costs and individual immutable records through its getters;
metadata and the copied index reject ordinary writes. `history:appendBatch(batch)`
preflights the entire batch before any eviction, then retains it under one guard.
Its prefix can be overwritten by its suffix in a smaller completed-history ring; an
unexpected mid-commit fault fences the owner and reports failure, never invented rollback.
See [batch values and ownership](docs/Logging.md#implemented-immutable-record-batches).
See [history APIs and lifecycle boundaries](docs/Logging.md#implemented-structured-history).
The earlier history source checkpoint is64 modules. Its29 focused dependent cases, full lint186,
docs50/1163/allIDs and actual source plainLua5.1 bounds/cursor/reclamation checks pass.
The first full Windows host instead stops at513 successes/one existing pure compiled
flags heap failure:7.965 KiB against4 KiB. No further acceptance hosts or installation
are attempted; installed63 remains the previously qualified snapshot. A bounded
instrumented diagnostic passes but does not reproduce or attribute that failed interval.
The subsequent direct packed-flags source passes Windows514x3/Linux standalone508,
then fails Linux LÖVE's pure struct guard at4.137 KiB versus4 KiB (513 successes/one
failure); further runner classifications and installation are not reached. Three bounded
native diagnostic hosts pass without reproducing or attributing that interval.
Current batch source is65 modules; its qualification is recorded separately rather than
treating those historical failures as passing runs.
That batch-source cohort now passes Windows523x3, Linux standalone517/LÖVE523 and
all five runner classifications, with lint189/docs50/1164/rockspec checks clean.
All65 locally installed modules match source exactly; actual plainLua5.1 verifies
batch/history bounds and lifetimes,48 exact flag widths, privacy aliases, allthree real
comma-locale encoders, signed zero, default/lazy loading and zero resource/logger
ownership. This installed65 checkpoint supersedes installed63, not the historical
evidence or the remaining requirement for active asynchronous logging and telemetry.
Current source additionally implements a real standalone
`telemetry.logging.MemoryLogAdapter:new({ budget, clock, completions, streamId })`
and the class-owned `LogAdapter` role. It owns separate in-flight/history admission,
guarded time and diagnostics while borrowing the host clock/completion owner.
Start/write/flush/stop return pending handles; updates perform bounded retention without
dispatching host callbacks. Flush captures watermarks and cumulative failure-aware counts;
stop fences immediately, deadlines/cancellation prove known rejection, and interrupted
retention reports unknown rather than replaying. Failed completion publication retains
the charged job and retries publication only. Cleanup is explicit and retryable.
See [memory lifecycle, ownership and examples](docs/Logging.md#implemented-asynchronous-memory-destination).
`core.Result.failure(code, value?)` now supports explicit producer-owned failure evidence
without changing failure status or the existing nil-payload default. These changes do
not implement active logger/pipeline/Telemetry ownership or external output.
That67-module adapter source passes focused47, Windows539x3 and source
plainLua5.1 ownership/interoperability checks, but release qualification stops at
Linux standalone532 passing/one existing pure compiled-dispatch heap failure
(7.816 KiB versus4 KiB). Linux LÖVE/classifications and installation are not reached;
installed65 remains the qualified snapshot. The failure is not attributed to adapter
logic or silently converted into a passing release.
A bounded compiler journal identifies a separate concrete writer tail-return abort.
Compiled writes now finish alignment in their own dispatch frame, preserving bytes and
error/return contracts. A matched diagnostic removes the observed lower-frame aborts;
this is not attribution of the7.816-KiB interval. Fresh release qualification is separate.
The corrected-source matrix now passes Windows539x3, Linux standalone533/LÖVE539 and
all runner classifications, with lint194/docs50/1166/rockspec checks clean. Installed67
matches source byte-for-byte; actual plainLua5.1 verifies asynchronous ownership and
callbacks/barriers, all prior batch/privacy/flag/locale behavior, the mixed compiled
golden and unchanged write return contracts, with zero remaining resource/logger
ownership. This finite checkpoint supersedes installed65 without claiming the historical
heap failures are attributed or the full planned library is implemented.
Current source also provides `telemetry.logging.LogCapture` and concrete scoped
`CaptureLogger`/`LogSite` ports: immutable contexts, automatic declaration/context
privacy checks, interned aggregate site rates, fixed severity, guarded observations,
nonwrapping sequences and a non-evicting count/byte-bounded capture queue. Nonerror
traffic is limited to75% of each queue bound. Bounded immutable prefix batches remain
charged until explicit exact-prefix release; capture and release never imply delivery.
The host can already hand those batches to the real asynchronous memory destination.
Known canonical-record oversize refuses explicitly before construction; unexpected
constructor/storage interruption fences the owner with unknown outcome rather than
mislabeling an internal failure as malformed game data. Capture ceilings are bootstrap
limits, distinct from completed-history and immutable-batch bounds.
`TokenBucket` constructor rollback now preserves a fenced owner when cleanup fails,
so capture can retain and retry nested rate ownership rather than lose its admission.
See [active capture APIs and ownership](docs/Logging.md#implemented-active-capture).
This adds real active logging, not the remaining fan-out scheduler, captured route
flush/stop, root Telemetry facade, active metrics or external output. The final69-module
source passes focused63, Windows555x3, Linux standalone549/LÖVE555 and allfive runner
classifications, with lint199/docs50/1169/rockspec checks clean. Installed69 matches
every mapped source byte. Actual installed plainLua5.1 verifies shared rate/privacy,
context/record lifetimes, pending-versus-terminal memory handoff, exact-prefix release,
profile/default/lazy behavior and zero resource/logger ownership. Its earlier capture
cohort failed an existing Linux array guard; the finite accepted gate does not attribute
that5.602-KiB interval or any historical VM failure.
`core.ByteBuilder` is the nominal class-owned bounded-output port implemented by
`codec.ByteWriter`: `checkCapacity`, `getBitOffset`, `writeBytes`, `reject`, `getError`.
It lets telemetry borrow output without importing codec implementations or owning
storage/I/O. `ByteBuilder.validate` rejects abstract/structural/instance-callback
substitutions; actual resource and failure guarantees still require provider conformance.
`telemetry.logging.Logging` supplies library-copy format selection and immutable
`formatInfo()` snapshots: default text, explicit text/JSONL/logfmt, or a class-based
`LogFormatter` provider with captured bounded metadata. Its internal freeze hook rejects
later changes; the future Telemetry owner will call it during construction. This does
not automatically construct byte encoders, active record capture, routes or output.
`NoopLogger:new({ component = "Server" })` provides dedicated child/context handles,
static typed site registration, shared filtered admissions and explicit disposal.
It performs no output and does not implement the planned active logging pipeline or
library-wide formatter configuration.
`telemetry.Meter` / `MetricInstrument` define class-owned factory and bound recording
roles. `telemetry.NoopMeter:new({ budget = budget, name = "game.simulation" })`
owns one cold item and a dedicated logger. Cold `createCounter` / `createGauge` /
`createHistogram` declarations and `instrument:bind(attributes)` validate finite metadata
before returning shared immutable disabled instruments. Counter `add(value)` and
gauge/histogram `record(value)` return explicit `"filtered"` success or a finite validation
failure; they never aggregate, allocate signals, sample time or export.
No-op capabilities retain no owner/labels and remain disabled after factory retirement;
they cannot be enabled in place. Active aggregation, required `stats()` counters, tracing
and exporters remain planned. See [disabled metrics](docs/Telemetry.md#implemented-disabled-metric-api).
`core.Limits:new({ bytes = 1024, items = 16 })` creates a copied immutable integer-bound
profile. `get`, `has`, `toTable` and `with` provide checked access and independent
overrides. `Limits.bootstrap()` supplies the finite bootstrap logging/resource ceilings;
application-wide admission/reservation integration is still in progress.
`core.Budget:new({ limits = profile, parent = optionalBudget })` admits atomic
multidimensional reservations through every ancestor. `reserve(amounts)` returns a
`Result` carrying an immutable `Reservation`; release is explicit and idempotent.
Active children or reservations prevent disposal. These allocating accounting capabilities
do not free native resources or replace the planned allocation-qualified packet path.
`core.Sequence:new({ budget = budget, first = 0, maximum = maxId })` owns one cold counter
slot and a dedicated logger. `take()` / `takeRange(count)` issue values/ranges without
wrapping, reclaiming IDs or allocating per-value tokens. `peek` / `getRemaining` are
passive; failed range admission consumes nothing. This is a local namespace, not a
durable identity or cross-owner uniqueness provider; see [Buffering](docs/Buffering.md#non-reusing-local-sequences).
`core.Pool:new({ budget = budget, capacity = 16 })` reserves one owner and 16 cold
slot capabilities. `acquire()` returns a reusable slot plus a unique captured generation,
or `nil, nil, reason`. `release(slot, generation)` rejects foreign, stale and duplicate
loans without changing capacity. Use `slot:getIndex()` for separately owned records/SoA;
clear or reclaim their payloads before returning the slot. Neither payload allocation nor
automatic reset is provided. Outstanding loans prevent disposal; cleanup failure fences
admission and retains accounting for retry. See [slot pools](docs/Buffering.md#bounded-slot-pools).
`core.TokenBucket:new({ budget = budget, clock = clock, capacity = 1200, rate = 600 })`
owns one cold slot, a dedicated logger and a guarding wrapper around the borrowed clock.
Call `update()` from the owning update before consuming the initial burst; only that method
samples time and replenishes credit. `tryConsume(cost)` immediately admits the whole
positive integer cost or reports refusal, without waiting, sampling time or allocating
per-operation receipts. Fractional refill is preserved, credit never exceeds the burst,
and clock faults permanently stop this bucket generation. `getAvailable()` is passive.
No refund/reset, transport integration or physical-time/lease guarantee is implied.
See [bounded rate admission](docs/Buffering.md#bounded-rate-admission) for errors and cleanup.
`core.Clock` is a class-based source role. `core.GuardedClock:new({ source = clock })`
borrows a source, accepts finite nondecreasing seconds, and latches invalid/regressing
observations as explicit failures. Construction and cached inspection never sample time;
disposing the guard does not dispose its source. Explicit native source adapters are
`adapter.love.LoveClock` and `adapter.system.SystemClock`. The latter requires optional
LuaSystem (tested 0.7.1); neither loads implicitly through core modules. Native clock reads
are not a claim of suspend-safe leases or hard real-time work budgets.
`core.RingBuffer:new({ budget = budget, capacity = 16, maximumBytes = 1024 })`
reserves its `items`/`bytes` capacity once. `push(value, bytes)` rejects excess without
eviction; `peek`/`pop` preserve FIFO order, including false values. `peekAt(index)` inspects
one occupied one-based FIFO-relative slot without consuming/rotating it, including
across wraparound; invalid indices return `nil, nil, "invalid_queue_index"`.
Drain before disposal.
Reusable slots and shared admission results avoid a new token or receipt per item.
`core.CompletionQueue` reserves finite `handles`, `observers` and FIFO `items`/`bytes`
capacity from a Budget. `createHandle()` returns admission, not terminal completion.
Feature owners use `complete(handle, generation, terminalResult)` only after proving the
outcome; observers receive `onComplete(handle, result)` only from bounded `update()`.
Late registrations also wait for an update. Cancellation records intent, never implicit
rollback; `makeIrreversible` rejects intent already admitted. Queued cancellation retains
capacity until reclamation. Drain notifications and explicitly dispose terminal handles
before disposing the owner. See [completion APIs](docs/NonBlocking.md#implemented-completion-ownership).
`core.EventListener` supplies class-owned `onEvent(...)` listeners with dedicated loggers.
`core.EventEmitter:new({ budget = budget, events = { "changed" }, capacity = 8,
maximumListeners = 4 })` captures a finite local name registry and reserves its listener,
argument-record and FIFO capacity. `on` returns admission carrying an independently
disposable registration. `emit(name, ...)` borrows zero through four arguments without
calling listeners; bounded `update()` supplies the name and exact argument arity,
including nils. Dispatch preserves registration order, skips revocations, removes `once`
before invocation and defers recursively emitted occurrences to another update.
Listener/logging faults are isolated and explicitly reported; drain before disposal.
This is not the planned typed/network EventHub, immutable payload capture, owner-handle
integration or durable event delivery. See [local event APIs](docs/Events.md#implemented-local-lifecycle-emitter)
for limits, borrowed-payload accounting and failed-constructor cleanup ownership.
`connection.RoutingEnvelope` implements only the fixed routing prefix:
`inspect(bytes, offset?, length?)` returns classification and token/payload coordinates
without copying a token, parsing a profile or creating a connection. It recognizes
`0D` bootstrap and `1D`/`5D`/`9D`/`DD` connected prefixes, explicitly classifies inert
`2D` for silent drop, enforces slice boundaries and rejects bootstrap slices over 1200
bytes. `writeBootstrap`, `writeConnected` and `writeProbe` preflight complete prefixes
in fresh bounded byte writers. No networking, body validation, token generation, identity,
authentication or automatic response is provided. See [routing prefix APIs](docs/PacketLayer.md#implemented-routing-envelope-api).

## Requirements

- LÖVE 11.x (LuaJIT, LuaSocket 3.0). A dedicated server may also run on plain LuaJIT with
  LuaSocket, because only the adapters depend on `love`.
- Optional LÖVE physics bindings additionally require `love.physics`; standalone deployments
  that do not enable them need no physics runtime.
- A standalone, non-durable loopback server can run without further runtime dependencies in
  explicit unprotected development mode. STI is supplied only for an explicitly selected
  content/presentation integration; World construction and entity simulation do not need it.
- Durable profiles require a capability-checked stable-storage backend. All cluster control,
  including fixed membership, and strict data groups require a proven consensus backend
  adapter. Portable LÖVE save-file writes or an extra control witness alone do not provide
  data-quorum durability.
- Protected public admission requires a host-supplied vetted MAC and secure randomness;
  authenticated established-packet priority additionally needs secure session keys.
- The optional Kubernetes provider additionally requires vetted HTTPS/JWT and mutually
  authenticated encrypted datagram capabilities, plus its explicitly configured API/RBAC
  and workload certificates; LÖVE and LuaSocket do not supply these automatically.

## Known limits of the design

- No bundled encryption. LÖVE ships no cipher; packets can be sealed through a pluggable
  interface. See [Security](docs/Security.md#what-the-library-does-not-provide).
- No peer-to-peer mesh, automatic NAT discovery/traversal, matchmaking, or accounts.
- Server-authoritative replication only; no deterministic lockstep.
- Strict commits trade availability and latency for consistency. External effects need
  recipient idempotency or compensation; no exactly-once arbitrary Lua execution is claimed.
- In-process controls cannot prevent upstream bandwidth saturation or guarantee availability
  during arbitrary DDoS floods; use suitable network/host mitigation.
- Initial support excludes mixed-schema cluster rollout, grouped cross-server session
  recovery, cross-space collision coupling and native-physics durability. STI import starts
  with inert descriptors, not remote Lua/plugins; initial purpose-scoped uploads cap at
  64 KiB. See the [resolution plan](docs/RiskResolutionPlan.md) for admission/evidence gates.

## License

[MIT](LICENSE).
