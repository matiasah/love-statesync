# Contributor guide

> **Status: contributor guidance.** Library modules, the local test runner and demos
> exist, while many capabilities remain planned. See the
> [roadmap status](Roadmap.md#implementation-status); check the repository and execution
> results before claiming a feature or test is complete.

This guide collects project-wide implementation and documentation rules. The architecture
and feature plans are the source of truth for layer-specific contracts.

## Before changing the project

1. Read [Overview](Overview.md), [Architecture](Architecture.md), and the relevant feature
   documents below. Consult [Roadmap](Roadmap.md) for phase dependencies and verify that
   prerequisites exist before implementing a later phase.
   Read [Object model](ObjectModel.md) for all behavior and extension points.
2. Keep the plan and code aligned. If implementation changes a planned contract, update
   its document and record the reason in the roadmap's decisions in the same change.
   When implementing a feature, update its status and describe only behavior that exists.
3. Keep library code in `src/statesync/`, tests in `spec/`, benchmarks in `bench/`, demo
   code in `demo/`, and documentation in `docs/`.
4. The library remains game-agnostic: names such as `Player`, `Platform`, `Health`,
   `Chat`, `moveTo`, maps, teams, and rooms belong in labeled demo/test examples, never
   under `src/`. The universal transform interface and no-op are generic; the optional
   spatial transform component is not a game class.
5. One standalone server is a complete deployment. Optional modules are loaded only when
   requested and must not become core dependencies. Do not add the non-goals listed in the
   overview. Borrow concepts from other games and libraries, not their compatibility claims.
6. Keep the root README a concise introduction and documentation index, including a basic
   entity/server/client flow. Put detailed API contracts, qualification history, and
   implementation evidence in the owning feature and testing documents. Mark planned
   examples clearly and update them when the corresponding APIs become runnable.

When closing an audit or cross-cutting design review, do not implement every suggestion as
a new mechanism. For each item, record whether the existing contract is retained, tightened,
added, or deferred; cite the owning section, the decision rationale, affected docs, and
acceptance evidence in [the audit register](../IMPROVEMENT_AUDIT.md). A retained item needs
evidence that its current contract covers the requested behavior; a deferred item names its
prerequisite and cannot be described as supported behavior in the README.

The [100-risk register](RiskResolutionPlan.md) complements, rather than replaces, the
original audit. Update each affected R entry and canonical feature contract together.
Preserve audit/closure ids 1-200, ordered R001-R100, recovery C01-C40 and logging L01-L20.
Run Markdown link/anchor/table/fence and coverage checks for documentation changes.
Implementation closure additionally requires per-risk evidence and applicable
[combined acceptance](Testing.md#integration-risk-resolution-acceptance); provider
declarations, mock results and target budgets are not real-backend qualification.

## Find the relevant contracts

Read all applicable rows; cross-layer changes commonly need more than one.

| Area | Read before changing |
| --- | --- |
| Layer dependencies, platform APIs, bindings and clocks | [Architecture](Architecture.md), [Schema](Schema.md) |
| UDP, connection handling, wire formats and congestion | [Packet layer](PacketLayer.md), [Codec](Codec.md), [Buffering](Buffering.md) |
| Manual UDP hole punching and candidate signaling boundaries | [Manual UDP hole punching](NatTraversal.md), [Packet layer](PacketLayer.md), [DDoS protection](DDoSProtection.md) |
| ECS, lifetime, remote calls and state | [Entities](Entities.md), [Operations](Operations.md), [Replication](Replication.md) |
| Entity behaviours, composition, activation and local resources | [Behaviours](Behaviours.md), [Entities](Entities.md), [Systems](Systems.md), [Events](Events.md#behaviour-owned-listeners), [Transactions](Transactions.md) |
| Constructor registries, world provisioning and STI entity extension | [World configuration](Worlds.md#construction-time-world-configuration), [STI world entities](Maps.md#extensible-sti-world-entity-classes), [Schema](Schema.md) |
| Server-wide, world and root-contributed systems | [Systems](Systems.md), [Architecture](Architecture.md#one-server-frame), [Entities](Entities.md#systems) |
| Entity control, predicted writes and revocation | [Control](Control.md), [Worlds](Worlds.md), [Operations](Operations.md), [Transactions](Transactions.md) |
| Worlds, transfers, visibility and sessions | [Worlds](Worlds.md), [Session](Session.md), [Session state](SessionState.md), [Multiple sessions](MultiSession.md) |
| Client viewport reports and off-screen attribute rates | [Replication](Replication.md#viewport-aware-attribute-rates), [Operations](Operations.md), [Security](Security.md), [Performance](Performance.md) |
| Parenting and parent-relative transforms | [Transforms](Transforms.md) |
| Bodies, anchored physics spaces, native ownership and simulation | [Physics](Physics.md), [Transforms](Transforms.md), [Threading](Threading.md) |
| Cluster replication, joining, fencing and failover | [Cluster](Cluster.md), [Cluster membership](ClusterMembership.md), [Cluster failover](ClusterFailover.md), [Cluster recovery](ClusterRecovery.md) |
| Entity-load measurement and rebalancing | [Load balancing](LoadBalancing.md), [Cluster](Cluster.md), [Performance](Performance.md) |
| Cluster provider contracts and Kubernetes | [Cluster providers](Cluster.md#cluster-provider-interface), [Kubernetes cluster provider](KubernetesCluster.md) |
| Atomic handlers, crash-safe requests and cross-slot work | [Transactions](Transactions.md), [Durable operations](DurableOperations.md), [Cluster transactions](ClusterTransactions.md) |
| Independent events and listeners | [Events](Events.md) |
| Untrusted input, traffic abuse, quotas and overload | [Security](Security.md), [DDoS protection](DDoSProtection.md), [Resilience](Resilience.md) |
| Files, optional maps and telemetry | [File transfer](FileTransfer.md), [Required assets](Assets.md), [Maps](Maps.md), [Telemetry](Telemetry.md), [Prometheus](Prometheus.md) |
| Logging sites, formats, destinations and diagnostics | [Logging](Logging.md), [Telemetry](Telemetry.md), [Non-blocking execution](NonBlocking.md), [Security](Security.md), [Buffering](Buffering.md) |
| Runtime cost and checks | [Performance](Performance.md), [Testing](Testing.md) |
| All runtime work, adapters and lifecycle | [Non-blocking execution](NonBlocking.md), [Threading](Threading.md) |

These are contracts, not merely background reading. In particular: do not infer availability
from an unimplemented feature; do not weaken privacy, authority, durability, or optional
module boundaries to simplify a change. Stronger transaction guarantees are opt-in. Event
classes are independent of entities. `managed` means a zone runs updates, not that an entity
is unreplicated. A world transfer is distinct from a zone-management handoff.

The [world transfer exposure barrier](Worlds.md#replica-exposure-barrier),
[cluster endpoints](Cluster.md#public-and-private-endpoints),
[durable agreement](ClusterMembership.md#durable-agreement), and
[DDoS admission](DDoSProtection.md#endpoint-admission-and-anti-amplification) are important
cross-layer safety boundaries. Read them for changes touching those paths.

## Implementation conventions

- Follow the `Class.define` pattern, constructors, naming and `require` style of the sibling
  love-console and love-theme-gui libraries. Public object construction uses
  `Class:new(...)`, not `sync.newThing(...)`; methods use `object:method(...)`.
  Support fluent declaration builders and explicit setters/getters where appropriate without
  weakening freeze, validation or runtime failure contracts. Use four-space indentation,
  CRLF line endings and UTF-8 without a BOM.
- Place `--- @diagnostic disable-next-line: assign-type-mismatch` immediately above every
  new class declaration using `Class.define`, after its LuaDoc class and field annotations.
- Implement public and private behavior as methods on classes. Require extension instances
  to inherit the relevant documented base; do not introduce standalone helpers, callback
  functions, closure-based iterators, or generated functions. Host-required adapter entry
  points are the narrow platform boundary described in [Object model](ObjectModel.md).
- Target Lua 5.1/LuaJIT; do not use Lua 5.2+ syntax. Feature-detect LuaJIT extensions such
  as `ffi` and `string.buffer`; the pure-Lua codec path must produce identical bytes.
- Follow the [dependency table](Architecture.md#dependency-graph). Fix the dependency,
  not the architecture spec's allowlist, unless the architecture document changes first.
  Keep platform APIs behind their specified adapters and supply in-memory interfaces for tests.
- Definitions are immutable after schema freeze; ids, codecs, stubs and handlers are
  per-world or per-connection bindings, never mutable fields on shared class definitions.
  The server manifest defines dynamic formats; only versioned bootstrap formats are fixed.
- Capture entity-class and world configuration registries at Server construction. Content
  mapping must resolve to registered classes, never register code/types from STI data.
  Keep the class-only `integration/sti/` preset separate from optional parser/native adapters;
  root contributions are world systems, not implicit server-global systems.
- Capture named behaviour composition before Server construction or client binding.
  Preserve explicit roles/delegation, read-only presentation views, neutral activation-owner
  handles and system-backed state reactions. Keep persistent gameplay/timer progress in
  declared state; never replay creation on activation/recovery or load behaviour code from
  a manifest/STI property. Follow [Entity behaviours](Behaviours.md).
- Route time through the injected `Clock` and advance it only from update. Do not call
  `os.time`, `os.clock`, `socket.gettime`, or `love.timer` directly outside clock
  implementations; getters, measurement and encoding must not advance time.
- Use a structured `Result` for runtime failures. Declaration errors such as duplicate
  names, unknown types and edits after freeze raise precise programmer-facing errors.
  Never swallow errors or return success-shaped fallbacks.
- Follow [Non-blocking execution](NonBlocking.md) throughout library-controlled runtime
  work, including startup, shutdown and workers. Use bounded state machines and explicit
  asynchronous handles; reject unavailable async backends rather than moving blocking
  calls to a worker or startup. Require the same contract of injected providers.
- Catch game-code failures only at the documented handler, system, lifecycle-hook and
  listener boundaries; report safe origin/stage/type/reason through the appropriate error
  event, component logger and telemetry. Stack locations are bounded/sanitized; arbitrary
  exception objects/text are not automatically exported. Behaviour boundaries obey the same rule;
  delegated actions use the enclosing boundary. A post-commit hook failure cannot undo the
  committed change.
- Bound every queue, buffer, window, concurrency level and count through `core/Limits.lua`;
  define its overflow policy and add it to [Buffering](Buffering.md). Apply the separate
  rules for durable receipts, prepared state, event cursors and outboxes: they cannot be
  silently discarded or downgraded under pressure.
- Wire changes are protocol changes. Update the documented layout, bump the protocol or
  bootstrap version when compatibility breaks, and add round-trip and malformed-input tests.
- Keep error recovery appropriate to the store: a bad disposable cache entry may be
  discarded and refetched; corruption of committed durable history must fail recovery
  explicitly or be repaired from a valid replica. Do not silently restore an older history.
- Document one canonical contract per behavior. Other documents link to it and may summarize
  the boundary, but must not define a competing timeout, error code, limit, or delivery
  guarantee. When a contract changes, search and update all direct dependants in the same
  change, then run link/anchor and audit-coverage checks.
- Maintain the documented hot-path allocation rules and low-cardinality telemetry. Report
  targets as targets until measured; see [Performance](Performance.md) and
  [Telemetry](Telemetry.md).

## LuaDoc and documentation

- Fully document every created or modified Lua file, not just changed lines. Begin with a
  `---` module summary.
- Declare every class as `--- @class SyncName:Parent`, omitting the parent when there is
  none. Use the `Sync` prefix for library class names. Annotate every field, including
  inherited overrides, constructor-assigned fields and private state.
- Document every method, including constructors, private helpers, binding methods and event
  handlers. Give a description, precise `@param` annotations for
  every parameter, and `@return` annotations for every returned value. Mark optional
  parameters and state defaults; use precise unions and nullable types.
- Update [README](../README.md) when a document is added, renamed or removed, or when
  `src/` changes a public capability. Keep its feature list, structure and index accurate.
- Major features get a dedicated file in `docs/`; minor ones extend the relevant document.
  Include an overview, API section and examples where applicable. Label game/demo names.
- Use fenced `text` blocks for diagrams. Keep diagrams plain ASCII with aligned edges.
  Write plainly and use tables for facts that benefit from comparison.

## Testing and verification

The initial local runner and bootstrap specs exist. Most feature specs, the demo and
external integrations remain planned; never claim absent or unrun checks passed.

- Add focused Lua Busted specs in the matching `spec/statesync/<layer>/`, one behavior per
  file. Keep real-socket, LÖVE and STI cases in `spec/love/`, and service-backed Busted
  cases in `spec/integration/`; reuse fixtures from `spec/support/`.
- Exercise protocol behavior deterministically with `VirtualClock`, `MemoryNetwork` and a
  seeded `NetworkConditioner`; do not use real time, sleeps or unseeded randomness in those
  deterministic specs. Real integration tests use bounded readiness and I/O deadlines.
  Add malformed-input fuzz cases for parsers and loss/reorder cases for delivery/replication.
  Cluster faults must check [documented invariants](Testing.md#fault-injection), including
  single-manager fencing, actual recovery lag and the selected durability profile.
- Develop with the smallest relevant selector, then run the full local suite before
  finishing a runtime change. The runner executes Busted inside LÖVE; the separate
  plain-LuaJIT compatibility suite supplements it, never substitutes system Lua for it.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Spec spec\statesync\codec\Format_spec.lua
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1
```

- Explicitly run the affected NAT traversal, Prometheus, OTLP, Kubernetes or real consensus suite when its feature
  requires it. Follow the isolated resource/credential/cleanup rules in
  [Testing](Testing.md#external-integration-environments); report unrun suites rather than
  treating absent Docker or services as a pass. These suites are not prerequisites for
  unrelated local work.
- For hot-path changes also run `HotPathAllocation_spec.lua` and the affected `bench/`
  benchmark. Keep the demos current for public behavior/API changes and run
  `powershell -NoProfile -ExecutionPolicy Bypass -File spec\demo-smoke.ps1`.
- Documentation-only changes need local link/anchor checks and diagram alignment checks,
  not a runtime suite. Stress tests remain subject to the authorization and loopback rules
  in [DDoS protection](DDoSProtection.md#verification-and-rollout).
