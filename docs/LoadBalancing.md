# Balancing entity management across servers

> **Status: plan.** The library, balancer and APIs described here do not exist yet.
> Clustering is optional; a standalone server does not load or require this machinery.

The cluster distributes **authoritative simulation**, not entity storage: every game
server still holds replicas of every world's entities. Each entity belongs to a
world-qualified management slot, and each slot has at most one authorized manager.
The balancer proposes moving whole slots from busy zones to eligible zones; it never
reassigns authority by itself.

By default, an automatic mode acts on safe proposals and a tick-load objective prioritizes
simulation capacity. Advisory and manual modes, and a multi-resource objective, implement
the same respective interfaces and can be substituted later. Even automatic balancing is
constrained by capacity, safety, hysteresis and bounded work; it does not promise a
perfectly even distribution.

```text
  zone metrics + slot estimates + committed cluster view
                           |
                           v
                  LoadObjective instance
                           |
                           v
                  RebalancePolicy instance
                           |
                           v
                 BalancingMode instance
             automatic / advisory / manual
                           |
                           v
             shared eligibility + capacity gate
                           |
                           v
        existing fenced slot-handoff / consensus protocol
```

## What moves and what does not

| Item | Contract |
| --- | --- |
| Management slot | The initial balancing unit, including every currently live member and reservations for the slot. The partition map moves the slot as one authority unit. |
| Entity | Keeps its stable identity, logical world, declared state and membership revision. Existing local handles remain usable for the same live entity while their role changes. Balancing is not an entity world transfer. |
| Parent hierarchy | A transform root and its dependents remain in their required common slot; a proposal cannot split them. |
| Physics | A supported interacting physics space, its anchor and nested dependencies remain in one slot. If they cannot be rebuilt safely at the destination, the move is ineligible. |
| Client session | Remains on its current serving zone unless an independently authorized redirect is requested. One session can control entities managed by different zones; controller commands are forwarded and rechecked by the new manager. |
| Full-world replicas | Every game server continues receiving every world's entities, independently of slot assignments. A slot move does not reduce this baseline by deleting replicas. |
| Native objects and local Lua state | Not automatically transferable. The game and adapters rebuild only declared, reconstructible state using the existing handoff contracts. |

### Controller locality

The default automatic planner treats a live, server-authorized controller's serving zone
as a **soft placement preference** for its entity's whole slot. Tick-load improvement
remains the primary objective; among moves with equal projected tick benefit, prefer a
measurable reduction in controller forwarding cost before transfer cost and the existing
heavier-slot/adjacency/stable-id tie-breakers. When tick load does not improve, allow a
locality-only move if it does not worsen worst projected tick pressure, meets the configured
minimum locality improvement and all the usual safety, capacity and cooldown gates.
Configurable objective subclasses may rank locality differently, but cannot override
safety. Do not claim a particular ping improvement without measurement.

Use current committed grant and session-location revisions, never ownership or camera
reports as control authority. Ignore revoked, suspended or stale grants. One session can
control several slots, and shared-control sessions or unrelated entities in a slot may
prefer different zones. Score bounded aggregate demand instead of promising all requests
can be local; count conflicting preferences and retain stable-id tie-breaking. Never
split a slot, break physics/parent affinity, redirect a client automatically, grant
control, or exceed capacity simply to satisfy locality. Remote control continues through
forwarding and manager-side revalidation. Cooldowns, minimum improvement and move limits
also prevent control churn from causing migrations on every grant, revoke or reconnect.
Revalidate grant/session revisions before admitting a move and discard stale advice.
Observe locality and measured input latency with low-cardinality metrics, not identity
labels; compare against forwarding under realistic placements.

Slot membership and affinity can change while a proposal is being evaluated. The executor
must revalidate the slot revision, member closure and constraints immediately before
sealing a move. A slot with unresolved parent or physics affinity, an in-flight world
transfer, a prepared transaction or untransferable reservation waits or is refused. No
handoff is allowed to break the relevant [world](Worlds.md),
[physics](Physics.md#clustering-recovery-and-transactions),
[control](Control.md#cluster-durability-and-failure-boundaries) or
[transaction](ClusterTransactions.md) rules.

An overloaded slot is indivisible in the first version. If one slot cannot fit any
eligible destination, report `hot_slot`/`capacity_unavailable`; do not move individual
entities secretly. Slot splitting, remapping roots and cross-slot affinity changes need a
separate versioned partition-map and migration protocol, including crash recovery,
transactions and all-world replicas. They are future investigation, not an automatic
fallback.

## Interchangeable classes

These are planned class interfaces, not function callbacks. The composition root supplies
instances; all implementation and game-defined strategies subclass the appropriate base.

| Base / method | Responsibility |
| --- | --- |
| `RebalancePolicy:propose(snapshot, objective, limits)` | Strategy: inspect an immutable bounded snapshot and return bounded slot/destination proposals, or an explicit failure. It does not commit moves. |
| `LoadObjective:rank(snapshot, proposal)` | Strategy: estimate projected source and destination load and relative benefit. Return bounded estimates and confidence; the shared executor performs its own safety checks. |
| `BalancingMode:submit(plan, context)` | Strategy: decide whether proposals are automatically submitted, retained as advice, or not generated from automatic triggers. It cannot grant ownership or bypass the gate. |
| `Rebalancer` | Coordinator-owned mediator: collect versioned samples, invoke policies within a work budget, validate proposals, track reservations, and request the existing handoff. |
| `RebalanceListener` | Observer for bounded plan and move outcomes. Listener errors are reported and cannot undo a commit. |

| Planned cluster API | Contract |
| --- | --- |
| `server.cluster:configureBalancing(options)` | Submit a trusted request to install registered mode, objective and proposal-policy implementations/configuration; return a completion handle. Terminal success means the new revision committed and became active, not merely that the request was accepted. |
| `server.cluster:rebalancePlan()` | Return a bounded, read-only snapshot of current advisory recommendations, freshness and revisions, or an explicit unavailable result. |
| `server.cluster:approveRebalance(planId)` | Request execution of a still-current advisory recommendation through the standard gate; return a completion handle with the actual outcome. |
| `server.cluster:assign(slots, zoneId)` | Request an explicit assignment through the same gate; return a completion handle rather than claiming success at submission. |

| Built-in mode subclass | Behavior |
| --- | --- |
| `AutomaticBalancingMode` **(default)** | Submit eligible beneficial proposals without further approval, subject to all limits and the committed control authority. |
| `AdvisoryBalancingMode` | Expose bounded, expiring recommendations and their reasons. Execute only an explicitly approved recommendation after full revalidation. |
| `ManualBalancingMode` | Do not automatically create or execute moves. Accept explicit operator/game slot assignments through the same gate. |

| Built-in objective subclass | Behavior |
| --- | --- |
| `TickLoadObjective` **(default)** | Reduce the worst projected normalized tick load, using CPU/tick pressure as the objective and treating memory, network and other declared limits as hard eligibility gates. |
| `MultiResourceLoadObjective` | Rank feasible moves across normalized tick, memory and networking pressure. Explicit bounded weights and scoring parameters are configuration, not hardcoded universal truths. |

The existing `"even"` built-in is the default **proposal policy**, not a mode or objective:
it seeks a beneficial projected balance, optionally preferring a neighboring slot only as
a tie-breaker. Rank default candidates by tick benefit, then controller locality gain,
then transfer cost. If those are equal, prefer the heavier movable slot, then an adjacent
destination, then stable slot and zone ids. Keep
`RebalancePolicy` and `server.cluster:assign(...)` as the established interfaces. A
custom policy, objective or mode is never trusted to satisfy safety limits.
Configuration uses subclass **instances**, not bare function callbacks.

```lua
-- Illustrative planned game configuration; dependencies omitted for brevity.
local cluster = {
    rebalance = sync.cluster.EvenRebalancePolicy:new(),
    balancingMode = sync.cluster.AutomaticBalancingMode:new(),
    loadObjective = sync.cluster.TickLoadObjective:new(),
}
local server = sync.Server:new({ cluster = cluster })
```

If `balancingMode` or `loadObjective` is omitted, the composition root constructs the
corresponding default instance. The snippet illustrates balancing options only: real
cluster startup still requires its configured provider, endpoints, authentication and
durable consensus backend. Construction/registration rejects invalid subclasses, invalid
configuration or missing required overrides explicitly. Policies do not access sockets or
modify entities; exceptions, invalid plans, unavailable estimates and budget overruns
are reported and result in no new automated move.
Work budgets bound library-managed candidates and outputs; arbitrary Lua strategy methods
cannot be assumed preemptible. Treat custom strategies as trusted code, measure/report
overruns and require an isolation mechanism before claiming a hard execution-time bound.

### Changing policy while running

The control-plane coordinator alone activates a cluster-wide configuration revision;
operators or trusted game code submit a request to it. Validate compatibility and
versioned configuration against the committed view and authorized members first. Only
members that may become coordinator need the same registered implementation/version and
validated configuration; arbitrary Lua code or remote class instances are never sent on
the wire. If a replacement cannot be resolved consistently, reject it and retain the
current configuration. Existing failover-policy and consensus settings are separate.

Before activation, stop accepting new automatic plans from the old revision, invalidate
its unsubmitted recommendations, and serialize the switch with plan admission. Cancel
only proposals not yet handed to the handoff protocol. Already accepted/prepared or
committed handoffs finish or recover under their original protocol and keep their
reservations; they cannot be rolled back merely by switching mode. Activate the new
revision only at a committed coordinator boundary after the old planner is quiesced.
On leader change, recover the active revision and outstanding handoffs before planning.
No quorum, unsupported version, unavailable handoff decision or failed activation means
no new automated execution, not a local uncommitted policy change.

`server.cluster:assign(slots, zoneId)` remains an explicit request in any mode; advisory
approval and manual assignment are not a bypass for authority, capacity, cooldown,
reservations or the handoff protocol. Explicitly report `busy`, stale plan, or the relevant
failure instead of promising the requested assignment succeeded.

## Measuring load

Balance measured **work**, not merely counts. A zone reports bounded samples with its
zone incarnation, view/assignment revision, sequence and sample age. Measure with the
existing injected clock and owner-state instrumentation; a restarted zone cannot reuse
the old incarnation's samples. Coordinator receipt time supplies freshness: reject
stale, invalid, non-finite, negative, inconsistent or out-of-range data. Require fresh
capacity and samples for both source and destination. Estimates are hints from trusted
cluster members, not evidence of authorization or spare capacity by themselves.

| Input | Use and limits |
| --- | --- |
| Tick and simulation work | Tick duration distribution and utilization against the configured tick deadline; measure system and attributable slot work where practical. CPU samples supplement, not replace, tick pressure. |
| Slot estimate | Rolling bounded estimate of movable simulation work, entity count, managed-memory increment, replication/input activity and transfer cost. Entities and systems can have very different costs. |
| Zone memory | Total actual memory against configured hard capacity, including all-world replicas, queues, backups, native objects, migration staging and headroom. |
| Network and queues | Link/client traffic, actual queue occupancy, configured bandwidth and work budgets; separate existing all-world traffic from changed manager/backup/forwarding costs. |
| Other pressure | Active client count, forwarding load, pending reservations, backup/data quorum eligibility and configured per-zone limits. A slot move does not automatically move client sessions. |

Slot accounting must not claim exact additivity: shared systems, physics, garbage collection,
all-world replication and cross-slot activity are not necessarily attributable to one
slot. Estimate **marginal** source reduction and destination increase separately, retain
unattributed zone load and confidence, and reserve uncertainty/headroom. Do not double
subtract all-world replica memory or assume all network traffic disappears from a source.
Unattributed or missing slot cost is unknown, not zero. Without sufficiently fresh,
credible estimates, postpone automatic moves and report the reason; manual and advisory
approval still cannot bypass hard gates. The system may use configured conservative
estimates for newly created slots, but they must be explicit, bounded and measurable.

Configured usable capacities reflect heterogeneous zones, host/container CPU quotas and
shared failure domains. Never infer one process's dedicated capacity from host totals.
Different zones may have different tick budgets. If thread zones share a process, their
memory/CPU budgets share the actual host/process cap and they do not supply independent
failure domains. Revalidate physical/shared-domain headroom when reserving multiple moves.

## Planning and execution

1. **Collect.** The active coordinator samples a bounded immutable snapshot of the
   committed membership and partition-map revision, zone incarnations, loads, slot
   estimates, reservations and capacity. Discard out-of-order or expired reports.
2. **Propose.** At a configured cadence, the proposal policy and objective consider bounded
   candidates and estimate tick and locality benefit, transfer cost and uncertainty.
   Require a sustained overload, configured minimum tick improvement or the qualifying
   locality-only improvement above; avoid continuously moving a slot for negligible gains.
   `ManualBalancingMode` does not run automatic planning.
3. **Filter and reserve.** The shared executor independently checks current committed
   view, source manager/grant epoch, slot and membership revisions, target readiness,
   adapter capabilities, restrictions, backup placement and all hard capacities. Reserve
   destination transient and steady-state resources, transfer work and per-slot
   exclusivity. Account for all outstanding reservations before admitting another move.
   Reservation failure produces a visible rejection; the old manager keeps authority.
4. **Handoff.** Stage the complete slot state in bounded batches without letting a partial
   slot simulate on the target. Recheck affinity, revisions, reservations and safe
   transferability at the seal boundary. Extend the phase 14 handoff contract if necessary
   to provide a single slot-wide ownership cutover: after the slot is sealed, its members
   cannot change or run on either manager until the slot grant resolves. No batch grants
   partial ownership. Use the existing recoverable handoff barrier, committed management
   grant and fencing; activate the target slot only after the committed decision. A
   proposal, reservation or all-world replica is never a grant.
5. **Observe and reconcile.** A proved precommit abort leaves the old assignment unchanged;
   the old manager resumes only if it still has a valid grant and unfencing proof.
   After an ambiguous or committed decision, query/recover that decision; never grant a
   second manager or assume timeout means rollback. Release reservations only after a
   terminal handoff/recovery result. Record actual load change, handoff duration and
   replica impact, then apply cooldown before reconsidering the slot.

Preallocate or bound snapshots, candidate evaluations, recommendations, reservation
records, simultaneous moves, bytes staged and per-tick control work. Rate-limit changes
globally and per source/destination, restrict concurrent moves per slot, and enforce
cooldown and separate enter/exit thresholds. Reservations have a prepare deadline only
**before** the handoff becomes prepared/ambiguous; a timer cannot free state needed to
resolve a committed or uncertain decision.

Admission uses multidimensional limits with explicit headroom. Its conservative projection
includes existing full-world replicas, all other accepted moves, required backup/data
replicas, client and forwarding work, recovery and temporary peak overlap. If the
destination cannot prove capacity and required data/consensus capabilities, reject before
commit. If capacity vanishes after commit, fence/report and recover under the selected
profile; do not pretend to reverse the decision.

## Joining, failures and operations

- **Join:** a candidate becomes eligible only after the normal membership grant and
  all-world replica catch-up/readiness checks. Capacity for the full dataset is required
  before considering its share of management. Dynamic join requires phase 15; fixed
  membership with phase 14 can still use safe handoffs among ready members.
- **Leave/drain:** stop assigning new slots to a draining member; schedule moves through
  the same gate. If any slot is pinned or lacks capacity, show why and keep the member
  draining rather than claim a successful safe leave.
- **Failure:** the separate `FailoverPolicy` chooses eligible backup promotions under
  fencing and capacity guards. The balancing mode is not a substitute for failover, and
  `manual` or `advisory` balancing does not disable configured safe failover. Recovery and
  repair take priority over elective moves; pause elective planning on stale membership,
  unsafe quorum or unresolved handoffs. A missing eligible backup can leave a slot parked
  or unavailable. Ordinary asynchronous failover can lose state since its last applied
  backup; a healthy completed handoff and a crash recovery are different guarantees.
- **Recovery/rejoin:** follow [Cluster recovery](ClusterRecovery.md). Removal does not
  assign successors; prefer eligible in-place promotion, or stage a complete validated
  source onto a capacity-reserved ready target. Missing data/capacity parks by default.
  A returning node first replaces stale all-world state and proves readiness; it never
  automatically reclaims old slots. Recovery/repair share aggregate staging budgets.
- **Durable transactions and control:** do not drop prepared state, durable outboxes,
  receipts or reservations. Move only through their documented handoff/recovery contracts.
  Control associations and grant revisions follow [Entity control](Control.md#cluster-durability-and-failure-boundaries);
  client-camera and owner associations are not authority.
- **Session placement:** forwarding and client traffic remain with the serving zone until a
  separate redirect decision. A session can control several entities in different slots,
  so there is no single correct destination inferred from one moved entity.
- **Capacity exhaustion:** when no safe move helps, report overloaded/degraded and reasons;
  enforce existing admission and load shedding. Do not add a zone automatically or claim
  that adding one fixes a full-replica memory/network bottleneck.

## Observability and verification

Automatic elective execution is confidence-gated (R061-R064). Keep predicted and actual
marginal source/destination changes, unattributed cost and uncertainty; stale or unknown
estimates postpone elective work with an observable reason, not a zero-cost assumption.
This does not suppress independent failure detection or required recovery.

Reserve actual shared-domain headroom, including frozen/staged/native/backup overlap and
all accepted reservations. A measured steady-state fit is insufficient for recovery fit.
Report simulation load separately from session-serving/forwarding pressure; moving every
slot can leave a source's client serialization hotspot unchanged. Session placement uses
an independent supported redirect, never an implicit group split or authority change.

Publish estimated-versus-observed improvement and largest indivisible group size. Test
nonlinear GC/shared-system costs, recovery at peak capacity and moves that do not reduce
serving load, in addition to the existing deterministic assignment fixtures.

Expose low-cardinality counters and histograms for proposal/approval/rejection reasons,
snapshot age, tick pressure, projected versus measured change, reservations, move duration,
handoff outcomes, cooldowns and parked/hot slots. Aggregate per-zone where allowed; never
label metrics with entity, session or slot ids. Authorized inspection may return bounded
plan details and their freshness, revisions and reasons. A recommendation is not a promise
of successful execution. Never log client data, credentials or application payloads.

Deterministic tests with virtual clocks, simulated capacities and a seeded network must
cover:

- With two equal-capacity zones and two independent slots costing 60 and 20 tick units,
  initially both on A, an empty B, equal transfer costs, ample capacity, fresh estimates and
  satisfied configured thresholds/cooldowns, automatic default mode proposes and safely
  commits moving the 60-unit slot, reducing worst projected load from 80 to 60. The 20-unit
  slot stays on A; all-world replicas remain on both. No timer or scheduling assumption
  makes a proposal itself authoritative.
- The same snapshot in advisory mode produces advice but **no** handoff before approval;
  manual mode produces no automatic handoff, while an explicit valid assignment proceeds.
  A stale approval and unsafe manual request fail the same gates.
- Default `TickLoadObjective` chooses the CPU-beneficial feasible move; network/memory
  saturation vetoes an otherwise attractive move. `MultiResourceLoadObjective` with
  declared weights chooses a different feasible candidate in a fixture designed for that
  outcome. Invalid objective/policy results, stale samples, missing capacity, target
  reservations and capacity changes never become zero-cost success.
- Equal-benefit candidates prefer current controller locality before later tie-breakers.
  Exercise multiple entities, conflicting shared controllers, stale/revoked grants,
  reconnects, and an overloaded local target; no hard constraint is bypassed and a
  remaining remote controller keeps working through forwarding. Verify references held
  on both managers and an uninvolved replica survive role changes and rebaseline.
- Unequal capacities, shared CPU budgets, full-world replica baseline, high forwarding
  cost, expensive physics and low-count/high-cost slots. An oversized indivisible slot is
  reported and no affinity group is split.
- Loss/reordering, coordinator replacement, partition/no quorum and crashes at every
  reservation, handoff seal, grant and activation boundary. Assert at most one authorized
  manager, recovery of the committed decision, no premature reservation release and no
  implicit durability downgrade.
- Concurrent transactions, world transfers, despawn/spawn and control revocation; class
  policy changes and auto/advisory/manual switches during pending moves. Confirm stale
  proposals are rejected, accepted moves complete or recover, and ownership/world/control
  privacy are preserved.
- Rapid load oscillation, minimum-improvement threshold, cooldown and rate limits; joining,
  draining, no safe target, repair priority and parked-slot recovery. Test predictions
  against actual measured results without assuming estimates are exact.

Benchmarks compare automatic, advisory and explicit static assignments under identical
recorded workloads. Report tick p50/p95/p99, CPU, all-world and total network bytes,
memory peaks, queue depths, migration count, pause/latency, objective-estimation error and
time to recover. Include workload, host/container quotas, cluster size and limitations.
Keep results local or explicitly authorized; no scalability or savings claim is made until
the implementation is measured.
