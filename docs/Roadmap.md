# Roadmap

> **Status: plan.** Phases are ordered by dependency. Each ends with something that runs and
> is tested. Nothing here is a schedule.

## Phase overview

The [100-risk resolutions](RiskResolutionPlan.md) are binding inputs to each phase, alongside
the original [200-item closure map](../IMPROVEMENT_AUDIT.md#review-item-closure-map). First establish the standalone
vertical slice and qualified support-profile evidence. Later modules do not bypass their
cross-feature, provider, physical-domain or resource gates merely because their own unit
tests pass.

```text
  0 Scaffolding
        |
  1 Foundation and codec
        |
        +----------------------+
        |                      |
  2 Packet layer         3 Schema
        |                      |
        +-----------+----------+
                    |
  4 Session and services -----------------+
                    |                     |
  5 World and operations           10 File transfer
                    |                     |
  6 Replication core               13 Entity-content import (optional)
                    |
  7 Replication quality
                    |
  8 Resilience
                    |
        +-----------+---------+---------------------+-------------------+
        |                     |                     |                   |
  9 Spatial hierarchy   11 Telemetry export   12 Prediction       14 Cluster core
                                                                        |
                                                                  15 Cluster membership
                                                                        |
                                                                  16 Cluster failover
                                                                        |
                                                                  17 Tooling
```

The following branches have explicit prerequisites; their suffixes avoid renumbering the
existing milestones:

```text
  3 Schema + 4 Session --------> 4a Typed events (no world required)
  2 Packet + 4 Session --------> 4b Manual UDP hole punching (optional)
  5 World --------------------> 5a Atomic mutation scopes
  5a Atomic + 6 Replication --> 6a Multiple worlds and safe transfers
  5 Control + 6 Replication ---> 6c Explicit shared-control policy
  6a Multiple worlds ----------> 6b All-world capacity model
  7 Replication quality -------> 7a Default viewport-aware attribute rates
  5a Atomic + 8 Resilience ----> 8a Durable local requests
  4a Events + 8a Durability ---> retained standalone event streams
  9 Spatial -------------------> 9a Optional body bindings
  9a Bodies + 6a Worlds -------> 9b Anchored spaces and space transfers
  9b Spaces + 14 Cluster -----> 9c Cluster physics affinity and handoff
  9a Bodies + 12 Prediction ---> 9p Optional physics prediction investigation
  5a Atomic + 9 Spatial + 10 Files -> 13 Optional entity-content import
  9a Bodies -------------------> 13 Physics-enabled import capability only
  14 Cluster core -------------> 14a Load-based slot balancing
  4a Events + 5 World + 14 ----> 14b Entity-associated cluster event retention
  14 Fixed-membership durable cluster control
              |
              v
  15 Dynamic durable cluster membership
              |
              v
  16 Failover + 8a Durability -> strict data quorums + quorum event streams
              |
              v
  16a Recoverable cross-slot transactions

  14 Cluster core + 15 Membership -> 15a Kubernetes provider (optional)
```

These are dependency branches; cluster features remain optional. Phase 14 requires a proven durable consensus backend even with a
fixed voter set; phase 15 adds dynamic membership and voter reconfiguration. Phase 16a cannot
ship on the earlier lightweight membership sketch or asynchronous backups alone.

The [improvement audit](../IMPROVEMENT_AUDIT.md#review-item-closure-map) already records
design dispositions for all 200 entries. Preserve complete contracts; implement their
missing code and focused evidence in dependency order. Runtime evidence is produced during
implementation, not a prerequisite for creating its harness. Each item needs its actual
evidence before implementation closure.

- A game can ship on phases 0 to 8: one standalone server, clients, entities, operations,
  replication, and recovery. Phases 9 to 17 are optional capabilities.
- The telemetry API (no-op instruments) exists from phase 1, so every layer is instrumented
  as it is written. Phase 11 adds the exporters.
- Resilience is not only phase 8. Defenses that belong to one layer (stall tolerance, socket
  recovery, value guards, error isolation) are built with that layer. Phase 8 adds the
  mechanisms that span layers.
- Phase 6 is the first end-to-end standalone vertical slice. Keep optional cluster, durable
  and prediction features out of that milestone and use its demo and measurements to guide
  later work.
- The approved programme covers every specified phase and branch, not only that first
  integration checkpoint. Optional features remain optional runtime dependencies; their
  implementation and qualified integrations are still part of the full deliverable.
- [Non-blocking execution](NonBlocking.md) is a requirement from phase 1, not a phase 17
  optimization. Each feature must demonstrate async-capable backends, bounded progress,
  explicit pending/failure and non-blocking lifecycle before it ships.

## Implementation status

This is a conservative snapshot of phase status, not a release certification. **In
progress** means some relevant code or fixtures exist, not that the phase's **Done when**
gate has passed. **Planned** means the phase as a whole is not implemented. **Provider
gated** means the remaining work requires a separately qualified provider or external
environment as well as implementation. **Deferred** means the described investigation
or capability has no initial support commitment. Evidence links identify existing code,
fixtures, or explicit support boundaries; they are not claims that tests were run.
Reconcile each phase against its actual acceptance criteria and record executed results
before marking it complete.

| Phase | Status | Current evidence and remaining boundary |
| --- | --- | --- |
| 0 Scaffolding | In progress | [Local runner](../spec/run.ps1) and [dependency spec](../spec/statesync/LayerDependencies_spec.lua) exist; the complete failure-probe and architecture gate needs current evidence. |
| 1 Foundation and codec | In progress | [Codec](Codec.md) describes implemented bounded types; complete wire-type/backend and measured allocation gates remain to be established. |
| 2 Packet layer | In progress | [Packet layer](PacketLayer.md) lists implemented primitives and explicitly excludes complete authenticated bootstrap and session composition. |
| 3 Schema | In progress | [Schema](Schema.md) documents local declarations and binding; the full manifest and hostile-input gate remain open. |
| 4 Session and services | In progress | [Server](../src/statesync/Server.lua) and [Client](../src/statesync/Client.lua) exist; full service/chat exchange and admission gates are not established. |
| 4a Typed events | In progress | [Events](Events.md) describes local dispatch; manifest-defined network exchange and its lifecycle gates remain. |
| 4b Manual UDP hole punching | Provider gated | [NAT traversal](NatTraversal.md) describes the deterministic controller; real isolated NAT/provider qualification remains. |
| 4c Session state | In progress | [Session state](SessionState.md) describes local state and views; network binding, reconnect and loss/reordering acceptance remain. |
| 4d Multiple sessions | In progress | [Multiple sessions](MultiSession.md) describes fixed-group local admission; connection multiplexing and isolated reconnect are not established. |
| 5 World and operations | In progress | [World](../src/statesync/world/World.lua) and [world specs](../spec/statesync/world/World_spec.lua) exist; full behaviour, lifecycle and integration gates need verification. |
| 5a Atomic mutation scopes | In progress | [AtomicScope](../src/statesync/world/AtomicScope.lua) exists; the full [atomic contract](Transactions.md) and acceptance gate remain open. |
| 6 Replication core | In progress | [Replication](Replication.md) describes bounded primitives and the narrower fixed-owner profile; general session baselines, deltas and convergence remain. |
| 6a Multiple worlds and transfers | In progress | [Worlds](Worlds.md) describes local world owners; networked world transfer, exposure barriers and client transitions remain. |
| 6b All-world capacity model | Planned | [Phase 6b](#phase-6b-all-world-capacity-model) requires reproducible modeled or measured fixtures and reported budgets. |
| 6c Shared entity control | In progress | [ControlRegistry](../src/statesync/world/ControlRegistry.lua) has a shared option; session/replication and independent-revocation acceptance still need evidence. |
| 7 Replication quality | Planned | [Replication](Replication.md) describes planned scope, scheduling, interpolation and general reconnection. |
| 7a Viewport-aware rates | Planned | [Viewport-aware rates](Replication.md#viewport-aware-attribute-rates) require the phase 7 runtime and measured scheduling evidence. |
| 8 Resilience | Planned | [Resilience](Resilience.md) specifies audits, recovery and lifecycle gates, not a completed standalone recovery path. |
| 8a Durable local requests | Provider gated | [Durable operations](DurableOperations.md) requires implementation plus qualified asynchronous storage and crash-boundary evidence. |
| 9 Spatial hierarchy | In progress | [Transforms](Transforms.md) describes standalone primitives; entity integration and replicated parent motion remain. |
| 9a Physics body bindings | Provider gated | [Physics](Physics.md) requires implementation and a qualified native LÖVE backend. |
| 9b Anchored physics spaces | Provider gated | [Physics](Physics.md) and [phase 9b](#phase-9b-anchored-physics-spaces-and-transfers) require qualified native transfer and replication integration. |
| 9c Cluster physics integration | Provider gated | [Phase 9c](#phase-9c-cluster-physics-integration) depends on native physics and cluster ownership/handoff. |
| 9p Physics prediction investigation | Planned | [Phase 9p](#phase-9p-physics-prediction-investigation) is an investigation, not a supported physics prediction contract. |
| 10 File transfer | Planned | [File transfer](FileTransfer.md) and [assets](Assets.md) specify future transfer, authorization and safety work. |
| 11 Telemetry export | Provider gated | [Logging](Logging.md) and [telemetry](Telemetry.md) describe partial local facilities; real exporter, collector and Prometheus gates remain. |
| 12 Prediction and lag compensation | Planned | [Phase 12](#phase-12-prediction-and-lag-compensation) requires input history, reconciliation and rewind integration. |
| 13 Entity-backed content import | Provider gated | [Environments](Maps.md) requires implementation; optional real parsers and native variants also need pinned provider qualification. |
| 14 Cluster core | Provider gated | [Cluster](Cluster.md) requires general runtime implementation and a proven, qualified durable consensus backend; fixed-owner loopback is not cluster core. |
| 14a Load-based balancing | Provider gated | [Load balancing](LoadBalancing.md) depends on fenced cluster handoff and real backend evidence. |
| 14b Cluster event retention | Provider gated | [Phase 14b](#phase-14b-entity-associated-cluster-event-retention) depends on cluster/event integration and the selected retention profile. |
| 15 Durable cluster membership | Provider gated | [Cluster membership](ClusterMembership.md) requires implemented dynamic membership and qualified durable agreement. |
| 15a Kubernetes provider | Provider gated | [Kubernetes](KubernetesCluster.md) requires implementation, qualified security providers and an authorized isolated integration environment. |
| 16 Cluster failover | Provider gated | [Cluster failover](ClusterFailover.md) requires safe recovery implementation, eligible data and qualified backend evidence. |
| 16a Cross-slot transactions | Provider gated | [Cluster transactions](ClusterTransactions.md) requires strict durable data groups, recovery and model-checking evidence. |
| 17 Tooling | Planned | [Phase 17](#phase-17-tooling) lists record/replay, threaded transport and related tooling not established by the current demo. |

As a limited current check, on 2026-12-25 the local
`spec\run.ps1 -Spec spec\statesync\replication` selector passed 23 tests on revision
`e5e8824`. This exercises replication primitives and the fixed-owner development
profile; it does not qualify phase 6 or any cluster phase.

## Phases

### Phase 0: Scaffolding

- Repository layout, `.gitattributes`, `Class.lua`, the Busted-in-LÖVE runner, an empty
  demo, the API documentation generator.
- `LayerDependencies_spec.lua`, passing on an empty tree.
- Plan and scaffold focused `spec/` selectors and CI following the sibling LÖVE/Busted
  runners. The default local suite needs no Docker or Kubernetes; explicitly selected
  future external suites report missing prerequisites and nonzero failures.

**Done when:** the suite runs and the architecture spec fails on a deliberately wrong
`require`. The class-ownership and inheritance checks in [Object model](ObjectModel.md)
reject standalone library functions and function-valued extensions. Busted assertion and
startup failures produce a failing runner/CI status; temporary runner state is cleaned up.

### Phase 1: Foundation and codec

- `core/`: Result, Limits, Clock with its jump guard, EventEmitter, Handle, Pool,
  RingBuffer, Sequence, TokenBucket.
- Establish bounded completion handles, async adapter contracts and non-blocking lifecycle
  checks, including explicit unsupported-capability outcomes.
- Core `Logger`/`LogSite` roles and dedicated per-component no-op handles; active bound
  loggers, one library-level format profile/default/freeze, safe typed record capture,
  bounded site/context registration, memory logging and `MemoryExporter` metric inspection.
  No per-object format overrides or upward imports from core.
- `codec/`: wire types, writer and reader, both backends, formats and class-based codec plans.
- Benchmark object-based codec dispatch and allocations against the documented fixture;
  record measurements without treating performance targets as results.

**Done when:** every wire type round-trips at its bounds on both backends, malformed input
never raises, and ordinary scalar encode/decode has no transient per-message allocations
after warm-up. Measure the permitted final datagram string separately; structured values,
cold construction and retained stronger-guarantee records follow [Performance](Performance.md).

### Phase 2: Packet layer

- Initial bounded `Transport`, `Address`, `UdpTransport`, `MemoryNetwork`,
  `MemoryTransport`, and seeded `NetworkConditioner` implementations.
- Handshake with version ranges and capability flags, connection state machine,
  acknowledgements, round-trip estimation, keep-alive, timeout, the four delivery modes,
  ordering streams, fragmentation, coalescing, send budget, disconnect.
- Versioned fixed bootstrap and routing envelope; negotiate, validate and compile complete
  per-connection header/delivery/reference profiles from schema and runtime requirements.
  Bind the transcript when authenticated, enforce lifetime id budgets and MTU feasibility,
  allocate stream state lazily and bound aggregate windows. Reserve inert `2D` probes for
  silent drop; optional sending and coordination are in phase 4b.
- Stall tolerance, socket error classification and reopen, datagram size step-down, the
  `Unknown` reply with handshake confirmation, progress counters in keep-alives, guarded
  socket options and injected asynchronous hostname resolution; numeric IPs require no DNS.
- Finite receive/egress budgets, bounded prefix limiter, MAC-cookie/secure-random capability
  interfaces and no-amplification responses; protected admission fails without its provider.

**Done when:** two endpoints exchange messages in all four modes over real UDP loopback, the
ordered-delivery property holds under seeded loss, duplication, and reordering, a simulated
ten-second local stall disconnects nobody, and a peer whose tick stops is dropped. Flood
tests enforce the pre-validation memory, work, and response-byte bounds. Profile field
boundaries, mixed peers and 4,000-stream cases use exact wire bytes and verify no aliasing,
unsafe counter reuse or silent downgrade.

### Phase 3: Schema

- Definitions, freeze and validation, compiler, id assignment, bound schema.
- Bootstrap format, manifest encode and decode, hash, binder and bind report.
- Deterministic named stream and entity-pool mapping, validated against the negotiated
  connection capacity and included in the manifest hash.
- Store inert local behaviour attachment descriptors on entity definitions without importing
  `world/` or serializing code/configuration into the client manifest. Runtime role validation
  belongs to Phase 5; client-local requirements bind in Phase 6. See [Behaviours](Behaviours.md).

**Done when:** a manifest produced by one schema rebuilds identical codecs on a side that
declared nothing, and a hostile manifest cannot raise, allocate past limits, or inject code.

### Phase 4: Session and services

- `SessionServer`, `SessionClient`, negotiation with manifest caching, peers and sessions,
  dispatcher with error isolation, tick clock, time synchronization.
- Stage deadlines, deferred authentication, session adoption by identity, retryable and
  final rejection reasons, admission rate.
- Service operations in both directions, with validation and rate limits.
- Hierarchical admission, fair bounded work scheduling, authentication/baseline concurrency
  caps, output fan-out accounting, and saturation telemetry; see [DDoS protection](DDoSProtection.md).
- Declared result schemas and application receipts for confirmed requests, needed by later
  durability; do not defer this prerequisite to tooling.
- `Server` and `Client` composition roots; listen server over `MemoryTransport`.

**Done when:** a demo chat built on a service works between a server and several clients,
including a client that declared only handlers, and a handler that raises affects only its
own call.

### Phase 4a: Typed events and listeners

**Prerequisites:** phases 3 and 4; no entity/world dependency.

- Event classes with typed attributes, schema manifest/binding, standalone EventHub, and
  composed server/client event facades that preserve existing lifecycle notifications.
- Immutable occurrences, disposable/once listeners, bounded queued dispatch, authorized
  subscriptions, direction checks, and explicit ordinary delivery/gap policies.
- Neutral core owner-handle validity/disposal checks, including invalidation during a
  listener snapshot; no world dependency is needed for later activation-owned listeners.

**Done when:** server and client exchange a manifest-defined event without creating any
entities; listener failure, reentrancy, disposal, reconnect, and authorization tests pass.
Durable stream/replay acceptance depends separately on phase 8a (local) or 16 (quorum).

### Phase 4b: Manual UDP hole punching

**Prerequisites:** phases 2 and 4. This optional branch does not block the standalone
vertical slice, and the game supplies signaling and authorizes targets.

- Add the optional attachable `ManualPunchController`, with `punch = true`,
  `server.punch:openFor(host, port)` and a punched `client:connect` option. Hide socket
  preparation behind the controller, use the actual client-facing UDP sockets, reserve
  the inert probe marker, and preserve the ordinary challenge/connection path.
- Add cancellation, limits, send/error reporting, same-socket and rebind behavior,
  low-cardinality telemetry, deterministic NAT models and loopback tests. Follow
  [Manual UDP hole punching](NatTraversal.md), including network and security limits.
- Add the explicitly selected isolated Linux-router `NatTraversal` integration suite.
  Its success and failure topologies use real UDP sockets; no production network or
  existing Docker network is touched.

**Done when:** deterministic and real isolated NAT fixtures prove successful coordinated
connection under the supported mapping/filtering behavior, prove the modeled incompatible
case fails explicitly, and verify socket reuse, bounded work, no unvalidated responses,
no authentication bypass, cancellation and rebind handling. Unavailable real fixtures
are reported as not run, not passing.

### Phase 4c: Game-defined session state

**Prerequisites:** phases 3 and 4. No entity or world dependency.

- Add optional game-defined `SessionStateClass`, one authoritative record per session,
  validated server setters, optional non-blocking initialization and read-only client views. Default fields to owner-only;
  explicit `all` crosses worlds. No class means no session-state allocation or traffic.
- Extend bootstrap, profile negotiation and binding; implement bounded filtered snapshots,
  lifecycle/change delivery, observer-local references, safe reconnect and progress under
  loss and reordering. See [Session state](SessionState.md).
- World-switch continuity is verified with phase 6a. Cluster migration or restart recovery
  requires compatible fenced session-record recovery; otherwise fail explicitly. Neither
  entity transactions nor ordinary checkpoints imply session-state durability.

**Done when:** Busted tests prove custom declarations, exact privacy and read-only
behavior, convergence under loss/reordering, bounded resource handling, reconnect and
explicit recovery failures without relying on an entity world.

### Phase 4d: Multiple sessions per connection

**Prerequisites:** phases 3, 4 and 4c. Per-session world switching additionally requires
phase 6a; optional asset handling follows phase 10. The default stays one session.

- Extend the existing `Authenticator` hierarchy with a game-subclassed
  `GroupAuthenticator`, including its single-request bridge; opt-in fixed groups
  authenticate and admit all-or-nothing. Bound
  group size, credentials, deferred jobs, capacity and deadlines. Do not support
  voluntary dynamic group changes without reconnecting.
- Negotiate versioned per-session routing, independent delivery/authorization namespaces,
  local-session handles and explicit errors for ambiguous legacy APIs. Preserve packet
  acknowledgements, fair per-session and aggregate budgets, non-blocking progress and
  connection-level metrics.
- Keep independent session state, controls, world/asset scopes and reconnect tokens;
  document that a shared client process sees all received bytes. Group cross-server
  redirects and failover remain unsupported until a separate fenced group protocol exists.

**Done when:** one-session behavior remains compatible, group authentication is atomic,
per-session visibility and actions remain isolated through loss/reconnect, and a revoked
session does not disconnect its siblings. Tests and measured overhead meet the bounds in
[Multiple sessions](MultiSession.md#verification).

### Phase 5: World and operations

- `World`, `EntityStore`, entity proxies, change tracking, systems with per-system error
  isolation, value guards at write, world limits.
- Capture Server's complete entity registry and default-world configuration at construction.
  Add single-base `EntityClass:extend`, class-only `StiWorldEntity`/`BasicStiWorldEntity`
  definitions, default empty-root provisioning and root-owned world-system contributions.
  No STI parser, asset load or native backend is needed for this baseline.
- Add distinct server-wide `ServerSystem` scheduling in `beforeWorlds`/`afterWorlds`,
  world constructor systems and safe registration/removal ownership. See [Systems](Systems.md).
- Named immutable `Behaviour` attachments, inherited explicit replacement, constructor
  capture, required components, authority activation/context services, lifecycle ownership,
  cached-handle rejection and one ordinary state-dispatch system when observations exist.
  No per-entity tick, implicit RPC, runtime composition change or persistent Lua timer.
  Validate read-only presentation capability boundaries before client integration.
- Every entity exposes a common transform interface. Non-spatial classes use a shared
  stateless no-op transform with zero pose, `isNoop() == true`, no parent and explicit
  failure on mutations; zero does not create a position or locator.
- Benchmark class-based system, operation-binding, and entity dispatch on a repeatable fixture.
- Entity lifetime rules: deferred despawn, checked handles, bounded hook depth, atomic
  restore.
- Entity operations: per-world binding, stubs, handlers, audiences, local worlds, coalescing
  and overflow policies, confirmed calls.
- Explicit server-run entity access declarations, exclusive per-entity control grants,
  member subsets, revision-checked dispatch, independent multi-entity grants and
  revocation/despawn boundaries; owner association alone never grants control.

**Done when:** the same demo entity code runs in a local world with no network and its
operations reach handlers, no-op transforms require no spatial module and cannot be
parented or misidentified as located at the origin, and despawning during iteration or
using a dead handle never corrupts another entity.
Default startup provisions exactly one basic root without STI/native imports; unknown
mapped classes fail registration/import, subclass overrides retain inherited behavior,
and server/world/contributed systems satisfy exact invocation/order and cleanup checks.
Behaviour composition/lifecycle/role/error cases in
[Testing](Testing.md#entity-behaviour-acceptance) pass without event/session/native imports;
idle declarations do not add per-entity tick calls or scan work.

### Phase 5a: Atomic mutation scopes

**Prerequisite:** phase 5.

- `world:atomic`, atomic operation/system options, staged attributes/lifecycle/ownership,
  read versions, deferred hooks and outbound intent, and a generic commit-gate interface.
- Track structured mutations and reject yielding, invalid graphs, over-budget scopes, or
  writes conflicting with prepared reservations.
- Preflight behaviour lifecycle/observer capacity; aborted spawns/enablement install no
  bindings/listeners, and commit revokes stale activation eligibility before post-commit
  hooks. Delegated actions share the caller's scope, not an implicit nested transaction.

**Done when:** error after the first write leaves all managed changes and effects
unpublished; ordinary handlers retain their existing immediate-write behavior.

### Phase 6: Replication core

- Views, lifecycle on ordered streams, state records with change masks, ack-driven
  re-dirtying, baseline, replica applier with per-attribute staleness, `AllInterest`.
- Server-owned `JoinWorldPolicy` and default-world strategy; select after authentication
  and install an authorized initial-world baseline before reporting join completion.
  The single-world baseline remains usable without custom configuration.
- Authorized control snapshots and scope pins, stale-grant input rejection and safe
  teardown; control access must not depend on prediction or graphics.
- Client-local presentation behaviour binding against the manifest, restricted read-only
  entity/world views, coherent coalesced state reactions and scope/rebaseline owner cleanup.
  Generic clients need no behaviour code; local required-dependency failures precede `Ready`.

**Done when:** the convergence property in [Testing](Testing.md#convergence-property) holds,
and a standalone demo server accepts two clients over UDP loopback, declares and spawns an
entity, sends its baseline and changing state, and executes a declared client-to-server
operation. The same slice runs with deterministic loss/reordering through `MemoryTransport`.
Record the fixture's frame time, allocation and bandwidth baseline. Use explicit unprotected
loopback development mode only for the local demo; do not silently weaken public admission.

### Phase 6a: Multiple worlds and transfers

**Prerequisites:** phases 5a and 6. The default one-world server remains supported.

- World registry, stable standalone identities, per-world stores/systems, local atomic
  membership transfers, session gate and one active world per client session.
- Provision the complete constructor-declared world set, each with its chosen registered
  STI root class and fresh systems. Validate world keys/default selection, all-or-failed
  startup admission and recovery adoption. Runtime undeclared world creation is unsupported.
- Allow the join-world strategy to select any eligible registered world; preserve the
  authoritative selected world on resume, identity adoption and redirect.
- World/switch epochs, destination baseline barrier, stale-input rejection, dependency
  group validation, bounded transition/reconnect handling, and game-owned placement.
- Headless client transition policy defaults to clearing old mirrors while the destination
  synchronizes; listeners receive bounded action/progress and terminal snapshots. Design
  freeze/crossfade intents without implementing graphics in the library.
- Explicitly requested session switches coordinate all affected grants and their epochs;
  transferring an entity alone does not silently switch a controlling session.
- World moves revoke/rebind behaviour contexts and injected view dependencies without
  changing entity identity or replaying gameplay creation; stale old-world completions fail.

**Done when:** a demo enters and leaves a second world without leaking any entity state or
calls between worlds under seeded loss/reordering; custom join selection and concurrent
baseline catch-up pass their focused tests; failed transfers leave one valid owner
and membership. Verify headless default, listener progress, interruption and supersession.
Cluster all-world replication follows in phase 14; durable cross-slot
group transfers require phases 8a and 16a.

### Phase 6b: All-world capacity model

**Prerequisite:** phase 6a. This is a bounded measurement model, not an implementation of
cluster handoff or a proof of production capacity. It does not change the requirement that
every game server receives every world.

- Use deterministic fixtures with 1, 2 and 4 modeled game servers and declared world,
  entity, state-size and change-rate profiles. Model all-world state copies and fan-out
  through the existing replication/transport test infrastructure; run only locally.
- Record per-server and aggregate memory estimates or measured memory, encoded and
  delivered bytes, update cost, and initial-copy/catch-up work as the profiles grow.
  State clearly which costs are modeled and which are measured; do not present modeled
  link or control overhead as actual cluster performance.
- Publish fixture configuration, runtime and hardware with results, then compare them
  against explicitly chosen deployment capacity budgets. A budget failure requires
  investigation and a decision before implementing phase 14, not silently dropping worlds.

**Done when:** the fixtures verify one full-world copy per modeled server and fan-out to
the other servers, report the costs and limitations above, and provide a reproducible
baseline for the real cluster benchmarks in phase 14.

### Phase 6c: Shared entity control

**Prerequisites:** phases 5 and 6. Exclusive control and multiple independently controlled
entities already exist in the baseline.

- Explicit shared-control policy with independently bounded session grants and declared
  member subsets; authoritative game logic resolves concurrent inputs. Per-person identity
  within a single client session is not implied.
- Exercise independent revocation, conflicts, scope/visibility, stale input and lifecycle
  boundaries. World and cluster variants require phases 6a and 14 respectively.

**Done when:** several sessions can control the same entity only under an explicitly
configured shared policy; revoking one grant cannot revoke or authorize another.

### Phase 7: Replication quality

- `GridInterest`, `GroupInterest`, priority and budget, rates, dormancy, audiences.
- Interpolation buffer, adaptive delay.
- Session resume and reconnect with mirror reconciliation; address migration.

**Done when:** bandwidth per peer stays within its budget as the world grows, and a client
that loses its link for a few seconds resumes without duplicate or missing entities.

### Phase 7a: Viewport-aware attribute rates

**Prerequisite:** phase 7. World-switch integration additionally requires phase 6a.

- Add negotiated, bounded per-session reports containing logical graphics dimensions and
  game-provided camera world bounds; use class-based providers and a LÖVE display adapter.
  A headless server does not depend on graphics.
- Apply half the normal rate to all off-screen `onChange` attributes by default, with
  explicit per-attribute overrides, without changing interest, privacy, operations or
  authoritative simulation. Preserve pending masks, dependency/group correctness and
  normal scheduling when reports or bounds are unusable.
- In deterministic tests, measure actual per-peer send counts and latest-value convergence
  under changing visibility, loss and reordering. Compare total bandwidth, classification
  cost, cache memory and entry refresh latency against the unoptimized baseline.

**Done when:** the focused cases in [Testing](Testing.md#viewport-aware-replication) pass;
the default and overrides work without per-attribute opt-in; and the benchmark reports
actual workload-specific results rather than a claimed universal saving.

### Phase 8: Resilience

- State audit and resync.
- Overload control with its levels; admission control for joins.
- Checkpoints pinned at one tick using bounded versioned staging, asynchronous
  `SnapshotStore`, world epochs, warm restart with
  signed resume tickets.
- Graceful shutdown with drain; `health()`; the event journal; last-gasp notification.
- A global bound on queued bytes across peers; worker-thread supervision.
- The fault-injection suite; see [Testing](Testing.md#fault-injection).
- Reconstruct behaviour resources from restored state without replaying gameplay hooks,
  operations or observations. Preserve declared remaining simulation ticks; reject
  incompatible application/attachment versions before readiness.

**Done when:** every row of the failure catalog in [Resilience](Resilience.md) that applies
to a standalone server has a spec that causes the failure and observes the documented
response, and a killed demo server restarts from a checkpoint with its clients resuming on
their own.

### Phase 8a: Durable local requests

**Prerequisites:** phases 5a and 8, including declared results/application receipts from 4.

- Capability-checked `JournalStore`, atomic state/result/dedup/outbox records, durable
  request ids and expiry floors, async storage barriers, and checkpoint-plus-log recovery.
- Client pending-key persistence, outcome queries, idempotent outbox consumers, and retained
  event streams/cursors when phase 4a is present.

**Done when:** crashing at every commit/reply boundary never repeats an acknowledged state
delta; replay never reruns gameplay handlers; incapable storage fails validation; event
replay duplicates are safe for a transactional consumer.

### Phase 9: Spatial hierarchy

- `Transform` (ported from love-theme-gui's model), `EntityTransform`, the transform
  component factory, the `Hierarchy` world extension, parenting with cycle and depth checks.
  Implement the baseline interface and preserve entity/transform handles across supported
  transfers; schema binding distinguishes spatial classes from no-op classes.
- The general mechanisms it needs: world extensions, dependency references, frame
  attributes, locators.

**Done when:** in the demo, an entity parented to a moving platform stays rigidly attached on
every client under simulated loss and jitter, sends no state while it stands still, and
changes parent without a visible jump. Non-spatial entities remain non-spatial; parent
composition alone does not impose a physics joint or a body's motion.

### Phase 9a: Optional physics body bindings

**Prerequisites:** phase 9 and a verified LÖVE 11.x physics backend. No physics module is
loaded in the baseline or plain-LuaJIT deployment.

- Class-based backend, body-binding and listener contracts; explicit owned/borrowed
  lifecycle and step responsibility. Every attached entity body requires a spatial
  transform and a validated single pose driver; reject no-op attachment.
- Fixed-tick pose conversion, angle/units checks, one-writer enforcement, safe-boundary
  contact delivery and bounded work. Cover stationary/sleeping, static, kinematic and
  dynamic cases and supported same-space collisions. Clients present authoritative
  transforms, not remote authoritative native bodies.

**Done when:** fake-backend tests and real LÖVE integration demonstrate correct parent-frame
tracking with moving parents even for sleeping bodies, same-space contacts, ownership,
locked-callback handling, no double-step and explicit failures. The disabled path still
runs without `love.physics`. Unsupported protected-state steps are rejected.

### Phase 9b: Anchored physics spaces and transfers

**Prerequisites:** phases 9a and 6a.

- Same-world entity anchors, bounded dependency graph, parent-before-child fixed-step
  snapshots and frame-local gravity. Separate spaces have separate native simulations;
  cross-space collision and automatic inertial coupling are not supplied.
- Tick-boundary transfers with coherent membership/frame revisions and world-pose/velocity
  policies, supported body/fixture/shape/joint reconstruction and joint-group validation.
  Preserve native handles in the same native world where safe, otherwise report rebuilt
  handles; support closed-space native preservation only when proven safe. Integrate with
  synchronized-world transfer barriers and explicit destination placement; reject
  unsupported reconstruction or borrowed-object cleanup before mutation.
- Extend the generic schema and replication frame contract with composite frame keys and
  coherently versioned pose/frame sample groups. Update the manifest/protocol and verify
  reordered and partial deltas without introducing a physics dependency in core.

**Done when:** moving and rotating nested frames, stationary local bodies and their
collisions, center-of-mass velocity, shape/fixture fidelity, native-handle preservation or
replacement, invalid cycles, bounded queues, failed transfers, replication ordering and
world privacy have focused tests. No native body or physics space is exposed as
successfully transferred after a partial failure.

### Phase 9c: Cluster physics integration

**Prerequisites:** phases 9b and 14; phase 16 additionally for takeover/failover.

- Co-locate each interacting space, its anchor and nested dependencies in one slot or reject
  the configuration. Validate reconstructibility and ownership before fenced handoff; avoid
  implying identical native solver state after reconstruction.
- Cross-slot transfers require phase 16a. Physics for durability-protected entities requires
  a separately designed physics-aware commit/recovery contract as well as the relevant
  durability phases; phase 9c does not itself provide one.

**Done when:** handoff, failed ownership grants and recovery are tested without duplicate
authorities, silent joint loss or cross-zone collision assumptions; unsupported cases fail
explicitly. Failover claims wait for phase 16 and its recovery tests.

### Phase 9p: Physics prediction investigation

**Prerequisites:** phases 9a and 12; anchored-space prediction also requires 9b.

Investigate client-local bodies, reconciliation, disclosure of collision geometry and
history-aware queries. A future implementation needs an explicit authority, frame and
correction contract and focused tests; no deterministic replay or delivery date is
promised. Cross-space collision bridges and non-inertial frame models remain separate
research, not a phase exit criterion.

### Phase 10: File transfer

- Catalog, chunked transfer, credit flow control, bandwidth share, SHA-256 verification,
  bounded resume, asynchronous `FileStore` implementations and opt-in uploads.
- Server-wide and world-scoped immutable required bundles selected after authentication and
  world selection; gate join and destination presentation without leaking other worlds.
- Client-owned classification, bounded quarantine and validation, grouped approval for
  suspicious content, revocation, quotas and non-blocking lifecycle. Apply the same policy
  to optional requests; see [Required assets](Assets.md).
- Optional `PreloadWorldTransitionPolicy`: explicitly authorized pre-commit asset preparation
  with provisional scope, progress, revalidation, bounded cancellation and no pre-commit
  destination entity exposure; see [World transitions](Worlds.md#optional-pre-commit-asset-preparation).

**Done when:** scoped assets are authorized, approved where needed, verified and available
before the corresponding baseline, with no cross-world leakage; interrupted transfers
resume safely, malformed content and stale approvals fail, and quotas bound all work.
Focused join, transition, resume, safety and non-blocking tests pass.

### Phase 11: Telemetry export

- Implement [Logging](Logging.md): the library-wide default text profile and game-selected
  JSONL/logfmt/custom format, async stream/file adapters, bounded size rotation, independent
  queues, shared-site rate limits, privacy, out-of-band failures and flush watermarks.
  Each runtime component owns its scoped handle; no component/route/Telemetry instance
  chooses a private format. Reject unsupported sinks rather than wrap blocking libraries.
- `ConsoleExporter` with an async sink, `OtlpHttpExporter` with a bounded non-blocking
  TCP/HTTP reactor or compatible async adapter, trace context on the wire, net graph data,
  `stats()` APIs. Any optional worker must also be non-blocking.
- Add the explicit `Otlp` Busted integration suite with a disposable real Collector and
  observable sink, including bounded outage/recovery tests.
- Add the opt-in application-level `PrometheusHost`: per-server/client instrument contexts,
  unique active names and instance generations, bounded snapshot/bridge/HTTP lifecycles,
  freshness, loopback security defaults and scoped uptime, health, traffic, latency and
  load instruments. Add separately opt-in bounded connection detail with coverage reporting.
  Preserve independent OTLP export and plain-LuaJIT nonblocking operation; see
  [Prometheus](Prometheus.md). Add optional physics/cluster measurements in their own
  phases when those capabilities exist; phase 11 does not require them.
- Add the explicit real `Prometheus` Busted integration and focused deterministic and
  loopback tests, including server/client instances, connection-detail limits and multiple
  Lua states.

**Done when:** the real Collector forwards verifiable metrics, logs, and a trace spanning
a server call and its client handler, and a stalled collector stays within the defined
measured frame-work budget; additionally, real Prometheus ingests and queries independently
labeled server/client and opted-in connection metrics while stale/slow scrapes, lifecycle
failures, detail caps and measured overhead meet their declared bounds. See
[Testing](Testing.md#otlp-collector-acceptance) and
[Prometheus acceptance](Testing.md#prometheus-acceptance).
All [L01-L20 logging acceptance cases](Testing.md#logging-adapters-and-formats-acceptance)
also pass with exact output/value checks, default/global configuration, distinct component
handles, actual provider capability tests and measured disabled/enabled overhead.

### Phase 12: Prediction and lag compensation

- Input operations and buffer, shared `PredictionStep` strategy, reconciliation, history ring,
  and class-based rewind queries.
- Prediction requires a current grant naming each predictable attribute; input histories are
  per entity and grant revision and are reset or reconciled on revocation and world changes.

**Done when:** an owned demo entity responds without visible delay at 150 ms of simulated
latency and reconciles without drift.

### Phase 13: Entity-backed content import (optional STI adapter)

**Prerequisites:** phases 5a (bounded atomic entity activation), 9 (spatial composition)
and 10 (verified asynchronous content/store path). Physics-enabled imports additionally
require phase 9a and supported native activation/cleanup capabilities. Networked presentation
uses the existing phase 6 replication path. None of these dependencies makes content
loading a World constructor requirement.

- Use the model in [Entity-backed environments](Maps.md): game-defined roots/members,
  immutable content separate from live state, no `World.map` or global map-change helper.
- Reuse the Phase 5 extensible STI root/default preset and pre-registered mapping targets;
  Phase 13 supplies descriptor readers/resources, not a second root class registry or
  system scheduler. Initial support consumes bounded inert descriptions from trusted game
  integration; remote Lua exports and STI plugins remain unsupported.
- Imported members inherit their registered class's fixed behaviour composition, never
  scripts from Tiled properties; reload preserves unchanged bindings and isolated instances.
- Stage one root/revision at a time through injected readers, `MapObjectFactory` plans
  and resource backends; validate final bounded activation before publishing members.
- Resolve content through existing server/world asset authorization and per-session safety.
  Keep local resource readiness distinct from `joined`; fence obsolete jobs by root
  generation/revision/world epoch and preserve existing required-bundle pinning.
- Separately qualify any later file parser with pinned STI/Tiled version/feature fixtures.
  Reject executable content, unqualified formats, blocking loaders, geometry or lifetime
  capabilities explicitly; a descriptor-first profile need not include a file parser.
- Exercise reload/retirement, detached items, persistence/tombstones, authority recovery
  and shared immutable caches without respawning template state.

**Done when:** focused [environment acceptance](Testing.md#entity-backed-environment-acceptance)
passes for zero/two environments in one world, same-content isolation across worlds,
independent door/item state, failed/cancelled preparation, exactly one activation per retained
request, safe replacement/cleanup, stale-completion fencing and measured resource/activation
bounds. Descriptor fixtures exercise trusted game conversion and authorized inert content.
Any real optional parser/STI demo pins its qualified versions and demonstrates its selected
downloaded/preinstalled data path. Physics variants pass native lifecycle tests separately;
unavailable integrations are not reported as passing.

### Phase 14: Cluster core (optional)

- **Prerequisites:** phases 6a and 6b, and a capability-checked proven durable consensus
  backend with a fixed voter set and stable storage. Zone links, cluster manifest,
  world-qualified slots and the partition map, partitioners, all-world replicas on every
  game server, handoff with epochs, global ids, redirect tickets, thread and process
  deployment.
- Commit fixed-membership views, exclusive ownership grants and handoff decisions through
  the backend. Apply lease/fencing and recoverable handoff barriers before a zone manages
  data; refuse startup or handoff without the required control or data capabilities.
- Fence source behaviour activations before successor authority starts; rebuild local
  resources from transferred state under matching application/attachment versions.
  Listener objects, service references and local clocks are not transferred gameplay state.
  Fixed membership does not substitute for agreement.
- Separate client/cluster sockets and ports, explicit bind/advertise configuration,
  authenticated cluster packets, private-deployment guidance and isolation/failure tests.
- Neutral cluster provider interfaces for candidate discovery and authenticated links;
  include a static-seed provider without depending on an orchestrator.
- Membership is a fixed list given to every zone at start.
- Prove exact-incarnation conditional removal and distinct unavailable slot records even
  with fixed control voters. Closing a game admission does not reconfigure a voter set or
  authorize a successor. Dynamic replacement/rejoin remains phase 15.

**Done when:** every game server receives every world's entity state, clients see only their
active world, client traffic cannot dispatch to the cluster endpoint or vice versa, a demo
entity crosses zones without a visible despawn, and a standalone server's behavior and
benchmarks are unchanged with cluster code present but unused. Existing handles on healthy
servers remain usable across handoff and live-entity rebaseline. Crash and partition tests
around each handoff boundary prove at most one authorized manager, explicit
unavailability without a safe grant, and recovery under the chosen data profile. Run
backend conformance and persistence tests against the selected real backend; deterministic
in-memory tests alone do not prove durable consensus. The explicit `Consensus` integration
suite reports backend and failure-model coverage. Measure real all-world replication
against the phase 6b fixtures, including link and control overhead.
The [removal/recovery safety cases](ClusterRecovery.md#implementation-and-verification-gates)
also gate phase 14: recover committed removals/grants after leader loss; stale health
reports, timeouts and uncommitted proposals never create authority.

### Phase 14a: Load-based slot balancing

**Prerequisites:** phase 14, including recoverable fenced handoff and all-world capacity
measurements. This phase extends that handoff to an atomic whole-slot cutover if needed.
Dynamic join/drain and failover integration additionally require phases 15
and 16 respectively; physics-dependent slots require phase 9c.

- Atomic fenced whole-slot cutover, bounded per-zone and per-slot estimates,
  capacity/affinity gates, reservations and deterministic proposals. Automatic, advisory
  and manual `BalancingMode` subclasses share the same gate; automatic is the default.
- Favor active controller locality without violating slot, capacity or authorization
  constraints; preserve existing local entity handles through healthy handoffs and
  reconcile live handles by global id during rebaseline.
- Selectable `LoadObjective` subclasses: tick load is the default with memory/network
  hard limits; multi-resource ranking is available explicitly. Support safe cluster-wide
  mode/objective replacement without abandoning accepted handoffs.
- Never split a slot, silently weaken all-world replication or claim a management grant
  from a proposal. Report hot slots, stale estimates, capacity shortfalls and unresolved
  handoffs; apply cooldown and bounded planning.

**Done when:** the deterministic scenarios and measured workload comparisons in
[Load balancing](LoadBalancing.md#observability-and-verification) pass, including actual
handoff and policy-switch behavior. Backend durability and fencing still need real backend
conformance tests.

### Phase 14b: Entity-associated cluster event retention

**Prerequisites:** phases 4a, 5 and 14. Durable local storage requires phase 8a;
quorum-backed retention and failover integration require phase 16.

- Negotiate a historical subject-identity codec and cluster event subscription/publishing
  facade; keep event delivery independent of entity lifetime. Retain bounded tombstones,
  in-memory outboxes and deduplication state for admitted associated cluster events by
  default, with explicit capacity reservation, publisher seal/watermark barriers and
  backpressure. An explicitly weaker delivery mode opts out.
- Retry selected authorized recipients across temporary disconnection and healthy
  handoff; accept delayed admitted events after despawn without reviving an entity or
  executing stale commands. Report cancellation, lost volatile state and failed
  authorization; make crash-safe outbox/receipt handling an explicit durable opt-in.
- Preserve publisher ordering without claiming global cross-zone order, permanent
  reachability or exactly-once arbitrary listener side effects.

**Done when:** the delayed, reordered, duplicated, saturated, cancelled, handoff and
crash-profile cases in [Typed events](Events.md#entity-associated-events-after-despawn)
pass, with no silent loss or success-shaped fallback for accepted work.

### Phase 15: Durable cluster membership (optional)

- Extend the phase 14 proven backend integration with learner catch-up, snapshots where
  required, and joint voter reconfiguration.
- Dynamic views, ownership grants, conservative exclusive leases, receiver-side fencing
  tokens, and witnesses that store control metadata but do not count as data replicas;
  fixed-membership grants and fencing already exist in phase 14.
- Bounded main-loop progress evidence, direct/relayed rechecks and exact-admission removal;
  no-progress/socket-worker distinction, abdication, failure domains and explicitly fenced
  new-incarnation disaster recovery.
- Joining through seeds, current committed control reads, all-world catch-up and matching
  fixed simulation tick duration. Rejoin classifies retained/removed/restarted admissions,
  quarantines stale state and never uses standalone-world import to recover an old member.
- Bounded jittered rejoin retries/stability, stale-owner queue/handle invalidation and
  control-voter recovery that never wipes backend identity/logs to obtain a new game id.
- Slot transfer, rebalance-policy integration with joining/draining, leaving; use phase 14a
  when load-based planning is enabled.

**Done when:** a third zone joins a running two-zone demo cluster under simulated loss and
ends up managing its share without a visible despawn on any client; a zone leaves without
losing an entity; and a zone cut off from the majority stops managing before anyone else
could take over.
Run the applicable C01-C10/C23-C36 cases from [Cluster recovery](ClusterRecovery.md)
and [acceptance criteria](Testing.md#cluster-removal-and-reconnection-acceptance), including
fresh relayed health, leader replacement, stale boot/removal requests and partial joins.
No new admission receives work before complete current-range readiness.

### Phase 15a: Kubernetes cluster provider (optional)

**Prerequisites:** phases 2, 14 and 15, with host-supplied vetted HTTPS/JWT verification,
mutually authenticated encrypted datagram links, workload certificates and durable control.

- Parent-owner candidate discovery with direct UID matching and opt-in Deployment scope;
  bounded list/watch/reconciliation, identity binding and explicit RBAC requirements.
- Pod-bound projected ServiceAccount tokens, issuer/JWKS verification, optional TokenReview,
  rotation and fail-closed authorization; no JWT in plaintext or bootstrap messages.
- Workload-agnostic provider integration, readiness/drain hooks, separate private cluster
  ports and documented deployment/storage/security limitations.

**Done when:** deterministic Busted contract tests and the explicit isolated `Kubernetes`
integration suite against an authorized disposable Kubernetes cluster
exercise ReplicaSet/StatefulSet owners, Deployment rollout, peer-auth failure, rotation,
watch gaps and successful authenticated joins with complete all-world catch-up. Standalone
and static-provider tests still pass without the Kubernetes adapter. Phase 16 adds the
corresponding takeover/fencing integration tests; Kubernetes does not replace consensus.

### Phase 16: Cluster failover (optional)

- Backup replicas with ordered tick-atomic batches, slot digests, slow-backup replacement.
- Per-slot fence/source/capacity/staging/grant/activation recovery after committed removal;
  the `"spread"` failover policy, shared transfer budgets, frozen donors, explicit blockers,
  parked slots, backup repair and recoverable handoff.
- Client fallback endpoints, cluster-signed resume tickets, session locations, mirror
  matching by global id.
- Restoring an ordinary slot from a compatible authorized checkpoint; missing data parks
  by default. Explicit conditional loss admission cannot erase strict/prepared obligations.
- One-way authoritative all-world rejoin with cut vectors and concurrent catch-up; restart
  superseded slot stages boundedly, reject incomplete readiness, and never merge stale tails
  or automatically fail back assignments. A returning unique copy is only a quarantined
  candidate for a still-parked compatible slot.
- Reconstruct behaviour activations only after recovered authority/state is installed;
  test stale completions, declared timer progress and no replayed gameplay effects under
  both ordinary and strict recovery profiles.
- Optional strict slot data groups, requiring phase 8a: durably replicated requests,
  receipts, results, outbox, snapshot/log catch-up, and no downgrade to async recovery.
  With phase 4a, these also enable quorum-backed retained event streams.

**Done when:** in a declared three-zone fixture with eligible data and sufficient capacity,
killing one zone recovers complete slots on feasible survivors without intervention and
clients resume through authorized serving zones. Report actual/unknown ordinary rollback,
placement/work and recovery stage costs, not an unconditional equal-distribution promise.
All [C01-C40 acceptance cases](Testing.md#cluster-removal-and-reconnection-acceptance)
pass, including missing-source/capacity parking, late sources, concurrent reassignment,
full authoritative return synchronization and no accepted stale-owner commits. Strict
profiles retain every acknowledged outcome within their storage/quorum failure model;
prepared cross-slot cases additionally gate phase 16a.

### Phase 16a: Recoverable cross-slot transactions

**Prerequisites:** phases 5a, 8a, 15, and strict data groups from 16.

- Durable begin/prepare/decision/apply, participant reservations, idempotent recovery,
  payload-bound request keys, strong-read barriers, and client-visible transaction batches.
- Persist prepared records through failover/handoff; remain unavailable or pending on
  missing decisions instead of aborting on timeout. Cross-slot event publication uses the
  same durable decision/outbox; callers and workers never wait synchronously.
- Model-check reconfiguration/transaction state machines before implementation acceptance.

**Done when:** cross-slot demo transfers conserve totals through every coordinator,
participant, and quorum failure point; no partial terminal success or duplicate committed
request occurs; event delivery can repeat without repeating committed consumer effects.

### Phase 17: Tooling

- Record and replay of a session's inbound stream.
- `ThreadedTransport`.
- Bounded socket-worker supervision and transport-equivalence tests; see
  [Threading and workers](Threading.md). Async DNS, telemetry and storage capabilities
  follow their earlier feature phases; workers must themselves remain non-blocking.
- Optional bridge so love-console can use a service as its transport, plus network debug
  commands (`net_graph`, conditioner controls) in the demo.
- General reply conveniences, state-aligned operation delivery, group audiences. The basic
  result/receipt contract already exists in phase 4, before durable requests.

## Decisions

Recorded so they are not reopened without new information.

Every decision is normative for its named scope until superseded. A decision change must
record its affected contracts, implementation phase, owner role, migration/version effect,
and objective reconsideration trigger alongside the rationale. "New information" means a
failed acceptance test, measured target miss, changed host capability, or a new supported
game requirement; preference alone does not reopen a safety invariant.

| # | Decision | Alternatives considered | Reason |
| --- | --- | --- | --- |
| 1 | Server-defined schema sent as a manifest; clients bind by name | Shared schema files required on both sides; hand-assigned ids | The wire can never disagree; data-only server changes need no client patch; ids stay compact |
| 2 | Definitions are shared and immutable; bindings are per world and per connection | Operations stored as fields of the class table | A listen server and tests need server and client views of one class in one Lua state |
| 3 | Handlers are methods found by name; senders are per-world callable binding objects | Explicit handler registration; string-keyed `call("name", ...)` | Preserve method-call syntax and per-world binding without standalone generated functions |
| 3a | Public objects use `Class:new(...)`, with fluent declarations and documented setters/getters | `sync.newThing(...)` factory naming | Consistent construction without giving up schema sharing, validation, lifecycle or explicit action results |
| 3b | Cluster providers supply discovery and authenticated links; Kubernetes is optional | Embed Kubernetes in membership or treat Pod ownership as authority | Supports other deployments while preserving durable consensus, fencing and workload isolation |
| 4 | Per-attribute change masks with ack-driven re-dirtying | Full-snapshot delta compression against the last acknowledged snapshot | Cost follows change, not world size; far less allocation in Lua |
| 5 | Lifecycle is ordered and reliable; state is unreliable | Everything through one notify stream; everything reliable | Spawn, operations, and despawn stay ordered per entity without stalling state |
| 6 | Reliability per message with ordering streams | Per-packet reliability; one ordered channel | Unrelated traffic does not block; resends carry only what is still needed |
| 6a | Negotiate a complete bounded per-connection wire profile from schema and runtime requirements | Fixed packet fields; independently switching formats mid-connection | Small configurations stay compact, larger ones use wider fields, and safety/resource limits remain explicit |
| 7 | Fixed class composition (no adding or removing components at run time) | Dynamic component sets | The class id fully describes layout; masks and codecs stay simple |
| 8 | Flat attribute names on entities | Namespacing by component | Shorter game code; collisions are caught at freeze |
| 9 | Compact routing net ids plus a stable global id even in standalone mode | Allocating global identity only after joining a cluster | Preserve entity identity across worlds and cluster adoption without widening every message |
| 10 | Clients move between zones by redirect first | Gateway from the start | Reuses the reconnect path; no extra component for small clusters |
| 11 | Cluster, file transfer, spatial hierarchy, prediction, checkpoints, and the STI adapter are optional modules that core layers never require; the common transform interface/no-op is baseline | Building optional implementations into core | A standalone server stays small, and non-spatial entities still expose the common interface |
| 12 | No bundled encryption; a `Sealer` interface instead | Pure-Lua cipher | LÖVE ships none; a slow or home-made cipher is worse than a clear statement |
| 13 | OTLP over HTTP with JSON and a non-blocking HTTP backend | Protobuf encoding; gRPC; blocking HTTP workers | Bounded async transport and explicit unsupported-capability failures |
| 14 | LuaSocket UDP is the supported transport | lua-enet, which LÖVE also bundles | Requested; and owning the protocol is what makes notifications, budgets, and tracing possible |
| 15 | Little-endian wire | Network byte order | Matches every platform LÖVE targets; cheaper with FFI |
| 16 | Spatial positions are parent-relative; world pose is derived on each side | Replicating world positions for every entity | Transform-only or explicitly driven children can follow parents without redundant position traffic; physics remains a separate simulation |
| 17 | The spatial module reaches replication only through general mechanisms (dependency references, frame attributes, locators, world extensions) | Transform-specific code in the replicator | Core layers stay free of spatial concepts; other components can reuse the mechanisms |
| 18 | The transform keeps love-theme-gui's model (position, depth, rotation in degrees, parent) without scale | A full affine transform | Same mental model as the sibling library; nothing requires scale |
| 19 | World-qualified slots are assigned to zones; transfers retain a slot until separately handed off | One fixed region per zone | World membership changes need not change the simulation manager |
| 20 | Membership uses a proven durable consensus-log adapter with joint voter changes | Earlier ad-hoc majority view sketch | Crash recovery, prepared decisions, and reconfiguration require more than collecting acknowledgements |
| 21 | Exclusive ownership grants plus persistent fencing tokens gate management and effects | Heartbeat contact and a timeout inequality alone | Failure suspicion does not prove the old manager stopped; stale writes must be rejected |
| 22 | Zone ids are assigned on join and never reused | Configured ids; reusing ids of departed zones | Global ids stay unique after their creator is gone |
| 23 | Ordinary slots use asynchronous backups; strict slots use explicit durable data quorums | Treating all backups as durable | Send cadence is not a bound on applied lag, and critical acknowledged state must not roll back |
| 24 | Backup replication uses ordered batches applied atomically per tick | Reusing the unreliable per-attribute deltas | A promoted replica must be the state of one tick, not a mixture |
| 25 | Backups of one zone's slots are placed on different zones; a takeover promotes in place and rebalances afterwards | Moving a failed zone's entities to one chosen zone | No state moves during the emergency, and the load spreads over the survivors |
| 26 | Clustered servers give clients fallback endpoints, cluster-signed resume tickets, and global ids in spawn records | Requiring a gateway for failover | Clients recover from a lost zone without extra infrastructure |
| 27 | Game errors are contained at fixed boundaries (handler, system, hook, listener) and always reported | Letting errors stop the tick; catching silently | One bad call must not stop a server, and must not be hidden |
| 28 | Local stalls compensate ordinary connection deadlines, never ownership leases; drain sockets before judging timeouts and revalidate grants before application dispatch | Treating every frame alike or extending authoritative ownership through a pause | Forgive ordinary LÖVE stalls without allowing a replaced manager to resume stale authority |
| 29 | Overload sheds work while preserving validation and durable safety; control and backup budgets are finite | Unlimited exempt traffic or silent guarantee downgrade | Bounds prevent control floods; saturation still may delay or drop packets |
| 30 | Mirrors and backups are audited by digest and repaired by resync | Trusting convergence alone | A bug or corruption is found and healed instead of persisting for a session |
| 31 | Checkpoints are optional; warm restart uses signed tickets and retains session world/epoch metadata at the checkpoint boundary | Trusting client-supplied world on restart | Reconnect must restore authoritative isolation and not revive a stale world |
| 32 | Mirrors judge staleness per attribute | Dropping any state packet older than the last one applied | Packets arrive out of order, and the server already counts a received packet as delivered |
| 33 | Audit and backup digests are computed over encoded values, and every codec is canonical | Hashing Lua numbers | A server holds full precision and a mirror holds decoded values; only the encoding is common to both |
| 34 | Text is validated as UTF-8 when decoded | Trusting strings | LÖVE raises when it draws invalid UTF-8, so one bad name could crash every client |
| 35 | Liveness is tick progress, carried in keep-alives | Treating any arriving packet as proof of life | Queued traffic and socket activity do not prove that the main loop is progressing |
| 36 | Confirmed requests deduplicate only while their ledger survives; durable requests journal state and receipt together | Unqualified exactly-once execution claims | Reconnect receipts alone cannot survive receiver crash or make arbitrary effects transactional |
| 37 | A full reliable queue resyncs the receiving peer by default | Disconnecting it | A peer is not at fault for being sent a burst |
| 38 | A checkpoint pins one tick revision and captures it incrementally using bounded versioning | Unversioned incremental capture; unbounded one-tick copy | Preserve one revision without an unbounded copy or mixed-tick state |
| 39 | A new coordinator recovers the committed prefix under the consensus backend's rules | Completing any individually acknowledged view | An acknowledgement alone does not establish log eligibility or commit |
| 40 | A takeover never promotes onto a zone without capacity; the slot is parked on its backup | Always promoting immediately | One failure must not overload the survivors into failing too |
| 41 | Despawns are deferred and entity handles are checked | Immediate swap-removal; raw row access | Game code iterates while it changes the world and keeps references to entities |
| 42 | A process that knows it is going down tells its peers and zones | Letting timeouts discover it | Seconds of freeze are avoided in the common case |
| 43 | Local atomic scopes stage managed writes and effects before publication | Keeping half a failed handler's writes | Opt-in rollback without forcing transaction costs onto ordinary movement |
| 44 | One durable record contains state, result, request receipt, and outbox | Saving deduplication separately from state | No crash window between the mutation and its retry protection |
| 45 | Cross-slot critical work uses recoverable two-phase commit with a durable decision log | Co-location only; compensating arbitrary state rollback | Preserve atomic outcomes while making availability limits explicit without blocking callers |
| 46 | Event classes are immutable payload schemas independent of entities | Requiring event entities or one operation handler | Typed publish/subscribe works in local and network runtimes with no world |
| 47 | Durable events use at-least-once outbox delivery plus transactional consumer cursors | Exactly-once callback claims | Delivery, durable publication, and consumer effects are different acknowledgement boundaries |
| 48 | Each client session has one active world; world transfer preserves entity identity | A session observes every world | Isolation for interiors and instances while keeping the entity continuous |
| 49 | Every game server replicates all entities in all worlds | Interest-filtered server replicas | Cross-world server visibility is always available, at explicit N-fold memory/network cost |
| 50 | World movement retains the current management slot; repartition is a separate handoff | Implicit simultaneous management change | Simple moves avoid distributed atomicity while cross-slot groups require strict coordination |
| 51 | Library behavior and extension points use inherited class methods and established patterns; codecs use compiled object plans | Function callbacks, closure-based helpers, generated Lua functions | A consistent object model applies to public and internal behavior; measure the codec performance tradeoff |
| 52 | Entity methods resolve first on the class, then on components in declaration order, then on the entity base | Multiple inheritance; ambiguous component method order | Preserve class overrides and deterministic component composition under single inheritance |
| 53 | Fixed-membership cluster handoff requires durable consensus and fencing from phase 14 | Deferring control agreement until dynamic membership | A fixed member list cannot establish a durable exclusive ownership grant after failures |
| 54 | Model all-world replication capacity before building the cluster | Assuming more zones reduce replication cost | Full replicas grow per-server state and aggregate traffic; preserve the requirement and measure it explicitly |
| 55 | Make physics bodies and entity-anchored spaces optional; start with separate simulations and validated transfers | Cross-space collision or one native world for every entity | Preserve standalone use and explicit frame, authority and lifecycle boundaries |
| 56 | Simulate authoritative bodies on the server or owning zone; clients present state or optionally predict later | Client-authoritative bodies or assumed deterministic simulation | Keep authority and correction explicit across replication and failover |
| 57 | Default off-screen `onChange` attributes to 50% of their normal rate, with explicit overrides and safe unknown-camera fallback | Per-attribute opt-in; treating graphics dimensions as a camera; filtering entities from scope | Reduce state traffic without weakening privacy, authority or lifecycle delivery |
| 58 | Server grants revocable, member-specific control independently of owner associations, exclusive per entity by default | Implicit control by owner or camera; client-authoritative entity writes | Support multiple controlled entities while preserving server authority, privacy and revocation |
| 59 | Balance whole slots with selectable mode and objective classes; default to automatic tick-load balancing under hard capacity limits | Entity-count balancing; unconditional or unsafe moves | Reflect actual work, allow future policy replacement and preserve fencing and all-world replicas |
| 60 | Every entity exposes a transform; non-spatial classes use an identifiable no-op | Missing transforms; treating no-op zero as a world position | Give scripts one interface without manufacturing position or loading spatial/physics machinery |
| 61 | Physics bindings synchronize spatial transforms; preserve native bodies and fixtures when safe, otherwise rebuild faithfully or refuse | Implicit body motion from parenting; discarding physics on transfer | Preserve stationary and moving colliders, ownership and cross-world correctness |
| 62 | All library-controlled runtime work, including startup, shutdown and workers, is non-blocking | Blocking startup or workers; silent fallback | Protect responsiveness while preserving explicit async failures and durable safety |
| 63 | A swappable server-side `JoinWorldPolicy` selects the initial world; the default uses `server.world` | Client-selected worlds; hardcoded default for every new session | Allow game-controlled placement without bypassing authority or changing a resumed session's world |
| 64 | Required assets use server/world scopes and client-owned safety policy with grouped approval for suspicious content | Automatically trust server types or require per-file prompts | Preserve world privacy and a simple user experience while treating remote content as untrusted data |
| 65 | World transitions default to headless clearing of old mirrors, with game-owned presentation and bounded progress events | Library-owned loading screens or live old-world mirrors | Keep the library non-graphical and preserve world isolation while games choose their own UI |
| 66 | Game-defined session state is server-authoritative, world-independent and owner-only by default | Inheriting `Client`, using world-bound entities for all player data, or default-public fields | Support arbitrary game schemas and world changes without exposing private state by default |
| 67 | An opt-in fixed group authenticates all-or-nothing and uses independent sessions over one connection; the default remains one session | One socket per local player; combining their permissions | Share packet overhead without merging session identity, world scope or authorization |
| 68 | Physical environments are ordinary game entity compositions; World has no map/content owner or map-derived dimensions | One current map per World; global map-replacement helper | Support independent environments, doors/items, physics and lifetimes without coupling logical isolation to content loading; supersedes the earlier STI world-setup sketch |
| 69 | Capture all mapped entity classes and worlds/root classes at Server construction; omitted worlds use one empty `BasicStiWorldEntity` | Runtime type discovery from content; undeclared world creation; mandatory map loading | Deterministic schema/provisioning and extensible per-world mapping without STI runtime dependence in the default server |
| 70 | Separate server-wide `ServerSystem` from world `System`; STI roots contribute owned world systems | Invoke one scheduler once per world for every scope; install systems from mirror spawn hooks | Exact once-per-local-tick server coordination and safe root/world lifecycle without duplicate authority or hidden global systems |
| 71 | Fixed named `Behaviour` composition separates entity decisions/resources from state components and bulk systems; explicit authority/presentation roles | Flat method injection, implicit RPCs, per-entity update loops, another scheduler or runtime component mutation | Reuse engine composition ideas while preserving bounded execution, explicit ownership, read-only presentation and existing method compatibility; see [Behaviours](Behaviours.md) |
| 72 | Behaviour instances are reconstructible; persistent timers initially use declared remaining simulation ticks and pause outside active simulation | Serialize runtime objects, restart gameplay on activation, or compare independent zone/process clocks | Recovery/handoff preserves managed progress under its actual durability profile without duplicated effects or an invented global clock |
| 73 | Separate suspicion, quorum-committed exact-admission removal, effective fencing and per-slot recovered grants | Heartbeat voting, removal-as-promotion or silently shrinking voter sets | Safely absorb complete entity/physics groups under real control/data quorums, with independent capacity/data blockers |
| 74 | Rejoin quarantines stale state and pulls current all-world cuts/catch-up; no automatic failback or missing-source empty recovery | Bidirectional timestamp merges, stale-world import, immediate cache deletion or timeout-declared loss | Preserve survivor authority, retained obligations and explicit unknown outcomes; allow a late unique copy only through validated parked-slot recovery |
| 75 | Canonical safe diagnostic records fan out through independent bounded class-based adapters; encoding is separate from destination and authoritative durability | Inline JSON/print, one blocking sink, arbitrary object dumps or treating files/Collector acceptance as durable audit | Support memory/async stream/file/OTLP without coupling gameplay progress or secret exposure to output failures |
| 76 | Every runtime component owns a scoped logger; the game selects one library-wide byte-output format, automatically text when omitted | One mutable component-shared logger or object/route-specific formats with no default | Preserve attribution and uniform presentation; core no-op role bases and out-of-band internal diagnostics avoid dependency/recursion cycles |
| 77 | Publish finite supported profiles and qualify host-injected asynchronous/protection/storage/consensus capabilities | Infer support from module presence or bundle an improvised missing backend | R001-R020: preserve a small deliverable, explicit ownership and a compositional resource envelope |
| 78 | Retain acknowledged fragments until complete-message admission or connection failure; parent completes only after all fragment ACKs | Expire acknowledged fragments inside a live connection | R021-R025: deterministic negotiation and reliable retention without unfillable ordered gaps |
| 79 | Strict binding defaults in every build; finite-only canonical numeric wire types | Automatic lenient build detection or non-finite attribute opt-ins | R026-R030: explicit semantics, reference-bound caches and qualified custom codecs |
| 80 | Revision-bound exposure gates cover ownership/read-policy changes as well as world moves | Filter new private values against an eventual ghost's stale owner | R031-R040: preserve privacy through staging, abort, committed decisions and recovery floors |
| 81 | Positive-weight byte deficit service provides conditional progress; urgency is secondary ordering | Unconditional starvation freedom from elapsed urgency alone | R013/R032: validate maximum indivisible units and expose infeasible overload |
| 82 | Protect end-to-end request identities and joint retention floors; isolate volatile/native state | Assume server deduplication, checkpoint age or handler isolation covers all effects | R041-R050: explicit atomic/durable boundaries and recipient idempotency |
| 83 | Apply authority checks by message family, admission, slot epoch and decision proof | Blanket rejection of all older global views or view-id-only authorization | R051-R060: current work and historical obligations survive unrelated view changes safely |
| 84 | Qualify physical domains/recovery peaks; preflight compatible rollout and separate session/disaster recovery | Count thread zones as independent or infer session authority from absorbed entities | R061-R070: safe capacity, exact compatibility and operational recovery |
| 85 | Initial STI import is inert-descriptor-first; native/group/coherence capabilities remain explicitly gated | Execute remote Lua/plugins or imply solver-history/distributed-collision/native durability support | R071-R090: bounded game integration and truthful unsupported profiles |
| 86 | Preserve one global log format and bounded site suppression; qualify encoded output, historical metric churn and combined evidence | Private formatting, recursive fallback or release based on scenario counts/mocks | R091-R100: operational observability without coupling it to gameplay safety |
| 87 | Byte builders own fixed preflight-reserved capacity; both storage choices initially share portable numeric logic and reader finish reuses code-only Results | Implicit buffer growth, unsafe raw IEEE casts, or allocating one result per decoded packet | Preserve admission bounds, canonical finite values and the ordinary-scalar allocation contract; full codec/profile gates remain pending |
| 88 | Text primitives validate the complete prefixed UTF-8 slice before copying or committing; validating skip shares the read path | Copy-then-validate, repairing malformed text, or skipping unvalidated bytes | Preserve canonical text and enclosing-message boundaries; explicit field limits remain separate from storage/decoded-retention admission |
| 89 | Numeric-mode eight-byte integers validate word magnitudes before joining and permit only the inclusive 2^53 contiguous range | Join arbitrary uint64 bytes as a Lua number then test its rounded result | Reject unsafe neighbors without cursor progress; keep full native-cdata mode and the protocol's narrower 48-bit profile cap distinct |
| 90 | Full-range native integers are an explicit construction-frozen representation with owned scratch, strict scalar types and allocating decode snapshots | Auto-promote rounded doubles, select native behavior from arguments, or return mutable scratch aliases | Preserve exact 64-bit data independently of byte storage; keep default owners FFI-free and account for decoded retention separately |
| 91 | Admit explicit codec storage/message and binary-content ceilings of 256 KiB with measured full-size copy/retention fixtures | Implicit buffer growth or assuming payload maximum includes its prefix/headers | Preserve smaller budgets and MTU rules. Pre-release `blob32` default metadata changes; explicit `blob(4, 65535)` retains the earlier bound. Host/profile negotiation remains separately gated. |
| 92 | Give explicit native64 typed fields distinct semantic descriptors and require cdata-mode owners; reject mixed numeric/native requirements at declaration | Infer representation from values, waive it for absence or silently narrow full-range native data | Preserve exact domains and lazy FFI selection while qualifying actual compiled write/skip and retained native snapshots through owner retirement. Negotiated host binding remains separate. |
| 93 | Local lifecycle events use captured names, reserved argument/FIFO/listener capacity and bounded deferred snapshot dispatch; borrowed local arguments stay distinct from typed immutable occurrences | Inline/reentrant dispatch, removal-time capacity reuse, stale-handle record recycling or silently dropped publications | Preserve exact nil arity, once/revocation ordering, safe listener/diagnostic failure reporting and drain-first retryable cleanup. Failed constructor rollback explicitly hands back its fenced owner rather than orphaning charged resources. Typed/network/activation-owner integration remains gated. |
| 94 | Isolate warmed allocation microbenchmarks with interpreted sampler bookkeeping and one test trace-cache reset before collection/warm-up, never afterward | Assert a universal heap bound under unrelated suite cache churn, disable library/operation JIT, reset between warm/measured work, retry until passing or relax the guard | Nonrecursive sampler-only flags preserve operation/library JIT, the protected-call site, 100-by-300 warm-up, stopped GC, 10000 measured operations and 4KiB ceiling. Exclude whole-frame cache churn/compilation; neither incomplete isolation control qualified by itself. |
| 95 | Foundation Pool admits cold reusable slot capabilities and fences each loan by exact owner identity plus a captured nonwrapping scalar generation | Allocate one lease per checkout, infer authority from a reused index, auto-reset arbitrary game objects or release capacity while asynchronous users retain payloads | Separately owned record/SoA storage remains the feature's responsibility. Return payload ownership before the slot; outstanding loans block disposal, failed cleanup retains accounting, and retired capabilities no longer retain their owner. No message/snapshot integration or maximum-capacity cold-frame guarantee is implied. |
| 96 | Disabled metric factories own admitted diagnostic lifetimes while sharing immutable kind-wide no-op instruments with bounded cold metadata and explicit filtered outcomes | Claim filtered observations are stored/exported zeros, retain historical label graphs, enable old disabled capabilities in place or orphan logging on failed role validation | Validate class-owned roles before ownership, keep recording allocation-free in the qualified warmed loop, reject malformed observations/identity labels, and retain failed cleanup for retry. Required local stats, active aggregation, tracing and exporters remain separate implementation gates. |
| 97 | Fixed routing inspection returns enclosing-slice coordinates without token copies/connection allocation; canonical prefix writes preflight complete fresh-writer output | Parse profiled fields before lookup/verification, accept truncated tokens from neighboring bytes, answer inert probes or treat routing tokens as credentials | Qualify all 256 prefix bytes, exact token lengths, bootstrap1200-byte bounds and atomic writes on both backends. Stateless prefix helpers implement no transport, bootstrap body, token generation, authentication or response/admission policy; these remain endpoint gates. |
| 98 | Immutable codec field steps capture qualified class-owned read/write/skip entry points during cold compilation | Resolve each type method repeatedly on the hot path, create per-field-operation closures or tune warm-up until a guard passes | Preserve byte/domain/nil-arity/lifecycle behavior under the original fixed sampler. A matched-count warm redistribution failed Linux and was reverted; bound dispatch passes the finite cross-host matrix without raising guards, disabling operation JIT or claiming an established cause for intermittent VM growth. |
| 99 | Quantized scalars admit finite exact-endpoint binary64 grids with conservative precision headroom, minimal 0–48-bit codes and explicit signed range/step/clamp metadata | Silently epsilon-correct decimal endpoints, merge indistinguishable grid points, round below-half neighbors upward through plus-one-half addition, accept nonfinite clamping or claim arbitrary real arithmetic | Reuse packed precommit ports and qualified nullable/compiled plans. Qualify independent descriptors/codewords, exhaustive representative decimal grids and actual warmed compiled paths on both backends. Conservative declaration rejection is deliberate; custom/composite/manifest/profile binding remains separate work. |
| 100 | Bounded arrays use canonical aligned counts and explicit-n decoded tables under recursive height and whole-format logical expansion ceilings | Infer nullable length from Lua #/ipairs, trust sparse/metatable inputs, allow zero-bit children to amplify without a bound, infer native mode from empty contents or claim array reads allocate nothing | Qualify exact builtin recursive classes, full values/capacity before output, whole-field failed-reader rollback, 16-layer/65536-item boundaries, maximum zero-width arrays and actual compiled write/skip. Decoded tables/snapshots are caller-owned; feature retention admission, deep/native memory and maximum-unit latency remain separate gates. |
| 101 | Named structs reuse ordered Format qualification but include property names in semantic descriptors, with exact plain-map domains and recursive container-inclusive bounds | Treat named properties as diagnostic labels, infer wire order from map traversal, invoke getters/conversions, ignore empty-map alignment or omit container expansion cost | Qualify complete preflight/failed-reader rollback, nested arrays/optionals, all64 fields, exact metadata/depth/item boundaries and actual native snapshots/compiled write-skip. Reads intentionally allocate caller-owned maps; decoded retention admission and remaining schema/profile/stateful types stay separate gates. |
| 102 | Cold-capture Format measurements/alignment and migrate legacy storage sampling to the existing shared isolated probe; keep composite integration explicitly unqualified until the full matrix passes | Treat two passing hosts as a completed three-host matrix, hide storage warm-up changes, raise guards, disable operation JIT or infer a unique VM cause from moving failures | Storage changes from2000 warm iterations to the shared30000/10000 schedule; existing shared schedules and4KiB/8MiB ceilings stay fixed. Earlier Windows compiled7.453KiB/Linux struct4.066KiB failures and inconclusive native diagnostics remain historical evidence, not accepted runs. Decision103 records the subsequent writer change and successful uninstrumented matrix. |
| 103 | Walk immutable writer steps with single-result positional selection rather than recursively forwarding variadic suffixes | Allocate argument arrays, introduce shared mutable scratch, generate Lua at runtime, disable JIT or claim diagnostic passes establish acceptance | Addresses the verified Field VARG abort using Format's existing selection idiom. Focused24 and fresh full Windows419x3/Linux LOVE419/standalone413 pass under unchanged guards and schedules; five Linux runner classifications and full lint149 pass. No unique causal attribution of every prior heap failure or universal VM-layout independence is claimed. |
| 104 | Capture one library-copy logging format profile transactionally, defaulting to text, with immutable metadata and an irreversible construction freeze hook | Per-component formatters, mutable metadata aliases, structural/factory substitutions, reentrant partial configuration or a hidden default output device | Named text/JSONL/logfmt profiles and class-owned custom describe/format roles have bounded copied metadata. Configuration executes no formatting/I/O and does not qualify provider behavior. The scoped Telemetry host freezes the selection before publication; active logging pipeline composition remains a separate implementation gate. |
| 105 | Share immutable copied log-site declarations and bounded scalar measurement/capture between no-output and future active logging | Duplicate privacy/type rules, retain caller metadata/value tables, invoke object conversions or equate logical scalar bytes with record/native admission | Preserve no-output filtering, scoped ownership and descriptor quotas. Validate finite typed values and UTF-8 before copying; reject unknown/metatable/missing fields explicitly. Captured maps remain caller-owned mutable data until an admitted canonical record owns them; pipeline admission, extra redaction, clocks/trace metadata and routes remain separate gates. |
| 106 | Capture immutable flattened scalar contexts with complete inherited field/string/byte admission and shared no-output validation | Retain parent context chains or caller maps, silently overwrite inherited values, reset quotas per child or make disabled handles retain unused scalar values | Preserve exact false/zero/empty values and deterministic indexed inspection; export only independent maps. Reject unsafe names, objects, invalid UTF-8 and nonfinite numbers explicitly. Context bytes remain logical accounting, not canonical-record admission. The finite cross-host checkpoint is not a VM stability correction; preserve historical failures and native attribution evidence. |
| 107 | Capture immutable version-one canonical diagnostic values with exact optional UTC/trace metadata and complete 8 KiB logical admission | Infer UTC from a float epoch, retain source owners/maps, let allocation-time mutation bypass scalar checks, admit based only on field bytes or equate a value constructor with pipeline delivery | Match existing 48-bit local Sequence and guarded-clock ceilings; validate nonzero lowercase trace/span identities and byte flags without authority claims. Revalidate owned snapshots and bound copy loops to admitted names. Expose deterministic indexed fields and independent exported maps. Runtime ordering, extra redaction, retention/native/encoding admission, queues and output remain separately required. |
| 108 | Encode canonical values with a real immutable JSONL provider, fixed key order, sorted maps, escaped controls and locale-independent round-trip decimals | Treat profile selection as output, import a production JSON serializer, cross telemetry's codec boundary, change host locale, truncate partial records or claim formatting success means delivery | Reuse bounded ByteWriter through the neutral class-owned core.ByteBuilder port and shared stateless scalar helpers; keep the original architecture guard. Parse independent exact goldens with test-only pinned dkjson 2.11 on both backends; qualify extreme finite numbers, framing, capacity/reset and worst-control 8 KiB records. Hard exclusions fold ASCII explicitly rather than trusting locale-specific lowercase. Active pipeline, text/logfmt and adapters remain separately required. |
| 109 | Keep compiled write preflight and linked-step output in the incoming positional frame with fixed-result selection and reused captured measurement/bit-admission primitives | Forward variadic suffixes through the two observed unsupported-VARG call sites, allocate argument arrays, introduce shared scratch or equate compiler diagnostics with release qualification | Preserve exact arity/nil/false, alignment, domain errors, whole-message limits, representation and pre-output capacity checks. Keep direct Format measurement unchanged after a new helper frame regressed its Linux guard; only the necessary positional iteration is frame-local. A bounded before/after diagnostic verifies the observed writer aborts disappear; fresh full unchanged-guard acceptance is still required. Other compiler aborts and historical allocation attribution remain separate risks. |
| 110 | Implement real default text and typed logfmt.v1 over the same immutable record and neutral bounded builder used by JSONL | Treat named profiles as working output, invent UTC from local time, round uint64 nanoseconds through floating point, mutate host locale, allow controls to inject lines or silently finalize partial output | Keep format policy library-wide and constructors stateless/no-option; share scalar escaping and sorted namespaces. Render only supplied Gregorian UTC with truncated milliseconds, otherwise explicit monotonic seconds with three-digit stdio rounding. Independently parse logfmt scalar values, use calendar century/max goldens and exhaust the admitted UTC days in actual Lua5.1. Functional encoders do not fulfill active privacy/capture/queues/Telemetry construction, adapters or the unresolved cross-host heap gate. |
| 111 | Construct immutable log declarations from captured scalar header/field observations and validate exactly what will be published | Validate caller metadata then reread changed headers or field kinds while constructing a supposedly safe definition | Two deterministic constructor-boundary regressions reproduce invalid severity and table-kind publication before the fix. Snapshot scalars, retain all existing domains/limits/privacy rules and qualify actual record/encoder callers. This closes a metadata correctness gap, not historical VM allocation attribution or the remaining active logging pipeline. |
| 112 | Treat constructor-configured additional privacy names as immutable bounded deny rules and check complete declarations/context before values | Strip required fields, change declared scalar types to redaction placeholders, let optional/inherited names bypass policy, accept structural callbacks or imply names prove arbitrary strings safe | Copy at most64 otherwise-safe names, sharing hard-rule ASCII/underscore normalization; reject aliases/collisions/invalid flags and attempts to redact required metadata or override hard exclusions. Explicit direct LogRecord capture can borrow a policy without retaining it or changing schema/accounting. Future Telemetry must own one constructor-fixed policy and consistently check registrations/captures; active integration/output remains gated. |
| 113 | Implement a real fixed-generation bounded structured LogHistory engine before composing asynchronous MemoryLogAdapter | Evict pending deliveries, expose raw records/internal storage, use stale bare cursors across generations, infer exact loss from sequence holes, silently wrap counters or label a synchronous helper as a complete adapter | Reuse nonconsuming indexed RingBuffer reads; qualify512-record/512-KiB retention and64-record/64-KiB logical pages, strict increasing sequences, dual-bound eviction, independent copies, explicit gaps/saturated overwrite accounting, reentrancy refusal and retryable/quarantined cleanup. Match documented declaration defaults to implemented16 fields/64-byte site names rather than duplicate larger provisional defaults. Active pipeline, memory adapter lifecycle and native metric inspection remain separately required. |
| 114 | Capture bounded immutable LogRecordBatch values and preflight whole-batch history compatibility before retaining in order | Retain caller arrays, mix generations, silently reorder, validate while evicting, conflate completed-history overwrite with pending-delivery loss or invent rollback after unexpected commit failure | Copy1–64 records, enforce65,536 aggregate logical bytes and strict sequence order, expose immutable metadata and individual immutable values. Validate every destination fit before mutation; smaller completed history may overwrite its own batch prefix. Unexpected failure fences the owner with explicit partial/unknown semantics. Actual asynchronous adapter admission, operation retention and completion remain separate work. |
| 115 | Implement actual asynchronous MemoryLogAdapter ownership over the proven history and borrowed completion primitives | Commit inline on write admission, pump a shared completion owner per adapter, forget selected earlier failures, extend flush with later writes, reopen cancelled stop or replay after a failed terminal-publication stage | Own separate pending/history reservations and guarded diagnostics; bound one write plus one captured control barrier. Seal before retention and stop fencing, preserve known/unknown outcomes and saturating captured counts, retain charged input until publication, retry only already-proved completion and quarantine unreclaimable jobs. Class-owned LogAdapter roles and optional explicit Result failure evidence do not imply active pipeline/Telemetry or external-sink implementation. |
| 116 | Complete compiled-writer final alignment with a checked ordinary call rather than tail-returning out of the hot dispatch frame | Infer heap allocation causes from compiler aborts, map reason codes with assumed indexes or replace source correctness with another unchanged-source acceptance run | Actual runtime bytecode/journal identifies15 lower-frame return aborts at the terminal CALLT; a matched frame-local correction removes all15 with unchanged bytes/error/arity. Preserve raw evidence, correct the diagnostic's zero-indexed labels, and run fresh unchanged-control release qualification. Other aborts and historical heap intervals remain separate evidence. |
| 117 | Implement actual scoped LogCapture before composing route fan-out | Keep active ports as no-output aliases, multiply rates by entity scope, retain mutable game maps, evict pending records or confuse queue release with delivery acknowledgment | Share admitted immutable declarations/privacy and one site rate owner, cold-reserve metadata/ports/queue, enforce count/byte error reserve and nonwrapping sequences, hand off bounded immutable exact prefixes and preserve unknown interruption semantics. Constructor rollback keeps fenced nested rate ownership for explicit cleanup. Actual capture-to-MemoryLogAdapter interoperability does not implement route barriers, external output or root Telemetry. |
| 118 | Add independent fixed inbound/outbound size-loss thresholds to the deterministic conditioner | Treat simulated loss as a datagram validation error, consume random decisions for already-dropped packets, or retain dropped packets and charge queue capacity | Bound thresholds by the configured datagram maximum, apply partition rules first and size loss before seeded outcomes, and count size drops separately. Scripted faults and authenticated peer identities remain separate work. |
| 119 | Allow a fenced all-route pump stop to drain without stopping borrowed adapters | Force ownership of borrowed adapter lifecycles, treat a producer fence as a completed drain, or report adapter stop when none occurred | Keep adapter stopping as the default. Explicit `stopAdapters = false` preserves fences, watermarks, deadline and handle ownership, reports `not_started`, and leaves adapters running for their owner. Decision 120 integrates this mode without duplicating completion handles. |
| 120 | Let the telemetry host claim a routed capture and pump and return the pump's own completion handles | Duplicate completion handles, stop borrowed adapters, drive the pump without exclusive ownership, or claim a general cross-signal/export barrier | Validate all-route ownership, shared budget/completion/clock domains and healthy destinations before and after claims. Retain the exact admitted handle across interrupted operations; a nonclosing stop fences producers and drains routes. The host cannot release its driver while pump work remains. Separate local metric/log flushes cover one or all selected borrowed meters and the selected routes using ordered cuts; general trace/export barriers, external sinks and distributed tracing remain separate work. |
| 121 | Default a service's ordered/sequenced operations to its exact named service stream | Use an entity-pool stream without an entity, invent an implicit separate stream per operation, or silently reinterpret the reserved `entity` selector | Operations on the same service share ordering by direction and delivery mode. Explicitly matching named streams also share it; a service named `entity` must select another stream for streamed delivery. Runtime service binding, authorization, message generation and the complete manifest remain separate work. |
| 122 | Default each typed event's ordered/sequenced delivery to its exact named event stream | Use an entity-pool selector for an independent occurrence or silently allocate undeclared per-publisher streams | Matching named declarations share the selected stream by direction and delivery mode; an event named `entity` must select another stream. Runtime per-publisher semantics, event admission, occurrence ownership and manifest binding remain separate work. |
| 123 | Emit version-two standalone message catalogs containing the complete canonical stream-name list | Infer the stream map only from messages while omitting event, service or explicitly declared streams | Preserve named and entity-pool IDs across remote message-only reconstruction, reject missing, repeated or unsorted names, and retain version-one read compatibility with its documented limitation. This catalog is not the full schema manifest. |

Decision 68 affects [Worlds](Worlds.md), [Entities](Entities.md), [environments/import](Maps.md),
[Physics](Physics.md), [Transforms](Transforms.md), [Replication](Replication.md),
[Assets](Assets.md), [Architecture](Architecture.md) and their linked safety/test contracts.
The maintainer owns its phase gates: the entity/world separation applies from Phase 5;
Phase 13 adds only the optional importer. Migration is documentation-only today: retire
`maps:gridOptions(map)`, world-wide map identity and map-change helpers before implementation;
do not add compatibility shims for an API that never shipped. Reconsider only if measured
requirements cannot be represented through bounded entity composition and neutral adapters,
not merely because a demo uses one map.

Decisions 69–70 are owned by the maintainer and extend the same documentation-only
redesign. [World configuration](Worlds.md#construction-time-world-configuration),
[STI root extension](Maps.md#extensible-sti-world-entity-classes), [Systems](Systems.md),
[Schema](Schema.md), [Session](Session.md) and [Architecture](Architecture.md) define their
affected contracts. Phase 5 proves the default class-only path and both schedulers;
Phase 6a proves multiple configured worlds; Phase 13 proves real content import.
They supersede dynamic `worlds:create` and function-only object-mapping sketches.
No shipped API/wire migration exists today; future changes to root fields, mappings or
system/world configuration require explicit schema/recovery compatibility review.
Reconsider runtime world factories only for a demonstrated workload with a complete
bounded template, identity, admission and restart design; never discover arbitrary
classes from files. Scheduling scope changes require exact-count/order tests.

Decisions 71–72 extend the design only; no implementation or shipped API is migrated.
The maintainer owns their gates in [Behaviours](Behaviours.md#implementation-sequence-and-verification):
Phase 3 descriptor storage, Phase 5 local bindings, Phase 5a atomic integration, Phase 6
mirrors, Phase 6a transfers, Phase 8/8a recovery and Phase 14/16 authority fencing/takeover.
[Events](Events.md#behaviour-owned-listeners), [Systems](Systems.md),
[Schema](Schema.md) and [Testing](Testing.md#entity-behaviour-acceptance) define dependent
contracts. Attachment configuration participates in application/recovery compatibility,
not a new wire id or downloaded execution format. Retain decision 52's component method
precedence. Reconsider runtime composition, general ability/state-machine/behaviour-tree
frameworks or parallel scheduling only for measured use cases with explicit lifecycle,
compatibility, limits and failure tests; no imported engine compatibility is promised.

Decisions 73-74 are documentation-only. The maintainer owns their phase 14 fixed-voter
safety, phase 15 dynamic admission and phase 16 absorption/synchronization gates; phase
16a additionally proves prepared cross-slot recovery. [Cluster recovery](ClusterRecovery.md)
is canonical, with dependent membership, failover, world/control/session/event/resource
contracts and [acceptance tests](Testing.md#cluster-removal-and-reconnection-acceptance).
No shipped API/wire migration exists. Future recovery envelope or compatibility changes
require explicit versioning and stale-peer rejection; mixed-version upgrades stay deferred.
Reconsider timings from measurements, not quorum/fencing safety. Reconsider merge/failback
only with a separately proved application conflict model and complete lifecycle/obligation
rules; no such feature is implied by reconnection.

Decisions 75-76 are documentation-only. [Logging](Logging.md) owns the component logger,
library-default format/configuration, adapter/provider, privacy and lifecycle contracts;
[Telemetry](Telemetry.md), [Architecture](Architecture.md) and
[acceptance cases](Testing.md#logging-adapters-and-formats-acceptance) are dependent.
The maintainer owns phase 1 role/capture/default-profile gates, phase 8 journal integration
and phase 11 output/conformance gates. No shipped API/wire migration exists. Future format
schema changes version independently of entity/cluster protocols; runtime format changes,
vendor protocols and durable audit logging require a separate bounded design. Reconsider
limits from measurements, never by silently enabling blocking output or private formats.

Decisions 77-86 resolve the 100-risk review at design level. The maintainer owns their
phase gates and per-risk evidence links in [Risk resolutions](RiskResolutionPlan.md);
[combined acceptance](Testing.md#integration-risk-resolution-acceptance) checks interactions.
No shipped API/wire migration exists. Future changes require canonical-contract and
support-profile review, not renumbering earlier audits/scenarios. Measured capacity values
may change with evidence; privacy, reliable retention and authority proofs cannot be
silently weakened.

## Open questions

Rows with a decided initial policy below are no longer requests for a user choice.
Remaining gates concern qualification of actual providers/platforms or explicitly deferred
future capabilities; they cannot be treated as implemented support.

| # | Question | Initial decision / qualification policy | Decision gate / blocks | Owner |
| --- | --- | --- | --- | --- |
| 1 | Should 8-byte integers default to Lua numbers (exact to 2^53) or FFI cdata? | Decided: Lua numbers in the exactly representable declared range; full-range cdata is explicit per attribute | Phase 1 cross-backend/range conformance | Maintainer |
| 2 | Is a 16-byte integer type needed, or is `bytes(16)` enough? | Decided: `bytes(16)`; no initial 128-bit arithmetic type | Phase 1 wire-type conformance | Maintainer |
| 3 | Should dynamic component sets ever be supported? | Decided: no; constructor-fixed component/behaviour composition initially | Schema freeze; future runtime composition needs a separate design | Maintainer |
| 4 | Should a strict bind be the default? | Decided: strict in every build; lenient is explicit development-only | Phase 3 default/negative binding tests, R027 | Maintainer |
| 5 | Is a gateway needed? | Decided: no bundled initial gateway or implicit relay | Future separate design after Phase 7 reconnect/connectivity evidence | Maintainer |
| 6 | Which reviewed packet authenticator and key-establishment adapter should ship first? | Decided: qualified established host/native providers only; no bundled custom protocol. Unprotected mode is explicit memory/loopback development | Phase 2 actual provider/platform conformance blocks protected remote support, R081 | Maintainer |
| 7 | Which STI and Tiled versions/features can the entity-content importer safely and incrementally support? | Decided: initial inert descriptors from trusted game integration; no remote Lua exports/plugins. File formats need pinned qualified feature fixtures | Phase 13 descriptor and actual parser qualification, R071 | Maintainer |
| 8 | Should uploads support resumable large files or only small blobs? | Decided: purpose-scoped blobs up to 64 KiB initially; arbitrary resumable large uploads unsupported | Phase 10 exact/over-limit upload acceptance | Maintainer |
| 9 | Should IPv6 and dual-stack sockets be first-class from phase 2? | Decided: IPv4 first; address type supports both, while IPv6/dual-stack is explicit and qualification-gated | Phase 2 family/platform conformance blocks dual-stack support, not IPv4 | Maintainer |
| 10 | Should the `Transform` class be shared with love-theme-gui as one module? | Decided: independent implementations with neutral conformance vectors; no initial extraction | Phase 9 adapter conformance, R009 | Maintainer |
| 11 | Should a child be allowed to stay in scope when its parent cannot be? | Decided: no; admit the audience-permitted dependency closure within capacity or withhold/refuse the holder | Phase 6 dependency closure/privacy acceptance, R031 | Maintainer |
| 12 | Which proven consensus backend and stable-store adapters should ship first? | Decided: qualified host-supplied proven backend only; no bundled voting fallback. Record selected implementation/version and capabilities per support profile | Phase 14 real backend qualification blocks ownership; later capabilities require separate evidence, R051 | Maintainer |
| 13 | Should a fenced zone continue the same world as standalone? | Decided: no; fence/stop. Only an explicit operator-fenced disaster fork creates a new incarnation | Phase 14 fencing and disaster-runbook gates | Maintainer |
| 14 | How can a schema change be rolled through a running cluster? | Decided: drain/restart initially; mixed schemas unsupported. See [Schema](Schema.md#cluster-schema-upgrade-investigation) | Phase 14 schema/application compatibility preflight, R066 | Maintainer |
| 15 | Should a game be able to add unreplicated per-entity state to backup batches? | Decided: use managed `server`-audience attributes plus required protocol/provisioning metadata; no automatic arbitrary Lua backup hooks | Phase 14/16 complete-cut/compatibility contract | Maintainer |
| 16 | Should state audits run in release builds? | Decided: yes, at a finite low rate under measured repair/work budgets; cost is a hypothesis until measured | Phase 8 idle-corruption repair and overhead evidence, R025 | Maintainer |
| 17 | How many backups should the default be? | Decided: one ordinary backup; report missing independent eligible placement and never infer a recovery point from cadence | Phase 14/16 physical-domain/data eligibility/capacity evidence, R055/R056/R061 | Maintainer |
| 18 | Which host storage backend can prove the required durable barriers on every supported platform? | Decided: qualify operation/failure-model coverage per actual host backend; unsupported platforms have no stronger durability profile or blocking fallback | Phase 8a real barrier/restart qualification, R003/R046 | Maintainer |
| 19 | Which event streams need retained replay? | Decided: application replay is opt-in per class with finite byte/count/time limits; required committed/lifecycle obligations are separate | Phase 4a/8a replay and obligation-retention acceptance | Maintainer |
| 20 | Which LÖVE 11.x native bodies, fixtures and joint graphs can be safely reconstructed and transferred? | Decided: only the pinned adapter's qualified feature matrix; unsupported graphs/edits/borrowed lifetimes reject or use an explicit supported replacement | Phases 9a–9b actual native maximum-unit/migration evidence, R073-R076/R080 | Maintainer |
| 21 | How should moving-frame acceleration, gravity, prediction and cross-space contacts behave? | Decided: frame-local gravity and isolated spaces initially; reciprocal/cross-space coupling unsupported | Phase 9b supported conversion/prediction qualification, R076 | Maintainer |
| 22 | Can physics-protected state be committed and restored without native solver snapshots? | Decided: native-physics durability unsupported initially; a future dedicated participant requires separate design and evidence | Phase 9c/16 future capability only, R044/R075 | Maintainer |

No phase begins with one of its listed blocking decisions unresolved. A decision owner is a
role, not an invented contributor identity; the maintainer records the actual decision and
evidence when the project starts implementation.
