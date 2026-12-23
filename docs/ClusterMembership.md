# Cluster membership

> **Status: plan.** Timeouts are initial values. This document depends on
> [Cluster](Cluster.md) for the shared model.

Membership is how zones agree on who is in the cluster and who manages what. It lets a server
join a running cluster and synchronize with the others, coordinate a healthy departure,
and converge on a committed view when a member disappears. During failures a slot may have
no authorized manager until control and data recovery are safe; ordinary asynchronous
state may lose changes newer than its last recoverable backup.

[Cluster loss and recovery](ClusterRecovery.md) owns the detailed removal, slot absorption
and reconnection protocol and its C01-C40 scenario matrix. Link loss is local evidence;
only a committed control decision removes a game admission, and only separate fencing/
data/grant barriers allow a successor to run.

## Views

All agreement is expressed as **views**.

```text
   View
   +-- viewId          increases by one with every change
   +-- members[]       zone id, link address, client address, state, capacity
   +-- partitionMap    slot -> owner or unavailable, ownership epoch, backups, recovery ref
```

| Rule | Reason |
| --- | --- |
| A change to membership or to the partition map is a new view | There is one history, and every zone can tell old from new |
| The elected control-log leader, the **coordinator**, proposes views | One durable consensus history orders changes |
| Leader selection follows the control backend's election protocol | Lowest zone id may break preferences, but cannot confer leadership without an election |
| View changes commit under the log's voter configuration; membership changes use joint old/new majorities | Disjoint successive configurations cannot each authorize a different history |
| A zone acts only on proved committed authority, using the message-specific checks below | An unrelated newer view does not erase a still-valid slot grant or historical obligation |
| Management messages carry view/decision references and their exact admission/slot authority | A view id alone neither grants authority nor proves the sender stale |

A cluster of exactly two control voters cannot form a majority once one is gone. Add a
third **witness** that durably stores control metadata. This makes control-plane failover
possible, but supplies no entity data and cannot count toward a strict slot's data quorum.
Game-member removal and control/data voter reconfiguration are distinct operations. A dead
game process does not remove a voter from the denominator; only the backend's valid
configuration-change protocol can do that. Recovery projections may name a candidate/donor
without making it the slot's owner.

### Message acceptance and view freshness

Apply the following matrix after authenticating the link and cluster incarnation (R058).
The local directory is not sufficient proof if the backend requires a fresh protected
check or its lease/clock assumptions are uncertain. Unknown future authority triggers
bounded safe control synchronization; it cannot execute gameplay while being resolved.

| Message family | Required acceptance proof | Older unrelated global view |
| --- | --- | --- |
| Control proposal/view/configuration | Backend-valid term/configuration/committed index and conditional expected revision | Never apply a stale control snapshot over newer committed history. |
| New authoritative mutation/input/result | Current authenticated admission, valid slot grant/ownership epoch, session/world/control checks and applicable exposure/recovery revisions | Accept only if those specific proofs remain valid; a matching old view alone is insufficient. |
| State/backup/handoff range | Correct source admission, slot epoch, range/recovery generation, continuity and membership/exposure revisions | May remain valid for an unchanged slot; never accept an obsolete manager because a view is numerically newer. |
| Prepared transaction/receipt/status | Exact request/transaction/decision proof and compatible retained ledger authorization | Resolve the recorded outcome idempotently; do not rerun it as new work. |
| Admitted historical event/outbox | Authenticated retained publication/intent proof, destination incarnation and applicable delivery authorization | Old origin authority does not erase a valid obligation or authorize a new publication. |
| Discovery/probe/load hint | Incarnation, sequence/freshness and configured bounded hint rules | Hints cannot alter authority or replace safe control history. |

Reserve bounded retention before ACKing reliable input even when application validation
waits. If that capacity is unavailable, do not ACK then discard the message. An obsolete
message receives its documented stale/unknown outcome, not fabricated execution success.
Test unrelated view churn, actual owner replacement and future-view catch-up independently.

## Durable agreement

The earlier lightweight "majority acknowledgement" sketch is superseded. Terms plus an
arbitrary acknowledged view are insufficient for crash recovery and changing voter sets.
Membership, ownership grants, and cross-slot decisions share a durable consensus log with
Raft-equivalent safety:

- Persist term, vote, and log changes before acknowledging them. Commit only entries proved
  committed by the backend's election/log rules, not any proposal one voter remembers.
- Catch up joiners as non-voting learners. Change voter sets using joint configuration, then
  finalize the new configuration. Zone roles and consensus-voter roles are distinct.
- Restore the committed control snapshot plus log on restart. The boot id of a game process
  does not erase a control voter's durable identity or permit it to forget a vote.
- Use a host-supplied proven backend adapter first. A bundled implementation would be a
  separate, model-checked and reviewed milestone, not an improvised UDP voting helper.
- Validate backend and stable-store capabilities at cluster start. Missing support fails
  explicitly; a memory adapter is only for deterministic tests.

The fixed-membership cluster in roadmap phase 14 already requires the proven backend,
durable fixed-voter agreement, exclusive ownership grants, handoff barriers and fencing.
Phase 15 adds dynamic joins, leaves and joint voter reconfiguration; it does not introduce
the first safe ownership protocol.

An explicitly unprotected loopback standalone server keeps its no-extra-runtime-dependency
path. Durable cluster control
and strict data groups require the corresponding optional host/storage capabilities; they
cannot be claimed using only portable LÖVE save-file writes.

## Member states

```text
  standalone --> connecting --> syncing --> active --> leaving --> standalone
                     |             |          |
                     | rejected    | timeout  | removed from the view
                     v             v          v
                 standalone    standalone   fenced --> recovery/rejoin or stopped
```

| State | Meaning |
| --- | --- |
| `standalone` | Not in a cluster. The default. |
| `connecting` | Trying provider-discovered candidates, authenticating the link, waiting to be accepted. |
| `syncing` | Joining or reconciling after a fenced reconnect. Receives current control/state and manages nothing until its applicable readiness/grant gates pass. |
| `active` | Manages its slots, backs up others, takes part in views. |
| `leaving` | Handing off everything it manages. |
| `fenced` | Has lost contact with the majority, or learned it was removed. It no longer manages anything; see [Leases](#leases-and-fencing). |

A fenced process cannot resume the same managed identities as a standalone world. It must
recover/rejoin under valid grants, stop, or enter an explicit operator-fenced new incarnation.
Remote suspicions, committed member-directory state and this local runtime state are
different. A directory entry can still be active while its process is locally fenced or
syncing; that entry alone does not permit execution.

## Joining

A server joins through any member it can reach (a **seed**). Explicit `bootstrap = true`
permits initialization only under the deployment's configured initial voter set and the
backend's real quorum rules. Only an explicitly configured one-voter deployment can
commit view 1 by itself. A zone never creates a replacement history because seeds did
not answer or discovery returned an empty set.

```text
   Joining zone                          Coordinator                     Members
     |                                        |                              |
     |-- link handshake to a seed ----------->|                              |
     |   provider auth, versions, schema hash |                              |
     |                                        |                              |
     |-- JoinRequest(addresses, capacity) --->|                              |
     |                                        |  validate, assign zone id    |
     |                                        |-- propose view N+1 --------->|
     |                                        |   new member: joining        |
     |                                        |<-- acknowledge (majority) ---|
     |<-- JoinAccept(zone id, view N+1) ------|                              |
     |                                        |                              |
     |== zone links ========================================================>|
     |<= sync: all-world baselines, catch-up watermarks and tick offsets ====|
     |                                        |                              |
     |-- JoinReady -------------------------->|                              |
     |                                        |-- propose view N+2 --------->|
     |                                        |   member: active;            |
     |                                        |   slot moves scheduled       |
     |<-- view N+2 ---------------------------|<-- acknowledge (majority) ---|
     |                                        |                              |
     |<= whole-slot handoffs for approved moves =============================|
     |   client sessions remain unless separately redirected                |
     |                                        |                              |
   active: manages its slots
```

A seed that is not the coordinator forwards the request, so a joining zone needs to know only
one live member. A provider may discover seeds, but discovery is not membership or authority.
Seeds and membership link addresses refer only to the private cluster UDP
endpoint, not a zone's public client endpoint. Joining validates and advertises distinct
bind and reachable cluster addresses; client redirects carry only configured client
addresses. See [Cluster endpoints](Cluster.md#public-and-private-endpoints).

### What must match

A join is refused, with a reason, unless all of these agree with the cluster:

| Check | Why |
| --- | --- |
| Provider-selected mutual authentication and authorization | Only intended servers join; static mode uses a keyed proof, Kubernetes mode validates workload identity. |
| Authenticated link and fresh connection epoch | Packets and admission principal are bound to the session; no replay or checksum downgrade. |
| Library protocol and cluster protocol versions | The zones must understand each other |
| Schema hash | Zones run handlers, so they must run the same declarations |
| Partitioner definition | Every zone must map an entity to the same slot |
| Lease and failure timeouts | The guarantee that an isolated zone stops before others take over depends on every zone using the same values |
| Application/recovery contract | Compatible game build, world/root/mapping/system/behaviour descriptors, data profile and fixed simulation tick duration |

Initial support requires the same fixed simulation tick duration on potential managers.
Tick counter origins and send/render/export rates may differ; link time synchronization
does not create a global simulation tick. Changing the fixed duration requires explicit
state/timer migration, not merely translating counters by an offset.

### What is synchronized

| What | From | How |
| --- | --- | --- |
| The view: members and partition map | Coordinator | `JoinAccept`, then every later view |
| Tick offsets | Each linked member | Time synchronization on the zone link |
| All-world replicas | Managers of every slot in every world | Bounded baselines plus per-slot catch-up; joining game server is not replication-ready until all ranges are installed |
| Backup replicas | Managers of the slots it is asked to back up | A baseline over the link, then ordered tick-atomic batches; may share storage with all-world replicas |
| Managed entities | Previous managers of the slots it is given | Slot transfer: batched handoffs preserve sealed state on healthy completion; failure recovery follows the selected data profile. |
| Clients | Previous serving zones | Stay connected unless a separate authorized redirect is selected; ownership/control of a moved entity does not by itself choose a destination. |
| Offered files | Any member | Optional: a joining zone that lacks a file in the cluster's catalog fetches it through [File transfer](FileTransfer.md) over the link |
| Session locations | Session authority/directory | Current serving-zone and compatible fenced session-record routing, independent of which slots contain owned/controlled entities |
| Game-level shared state | The game | The `memberJoined` event and cluster services |

`link address` remains private membership/control data; only explicit client addresses are
eligible for redirection or fallback lists. For any zone without a configured reachable
client address, omit that zone as a client fallback and fail a redirect explicitly rather
than substituting its cluster endpoint.

Join must check capacity for all worlds and all entities, not only assigned slots. A server
that cannot catch up stays syncing/degraded or is rejected; it never becomes a supposedly
ready partial replica. See [Worlds](Worlds.md#full-server-to-server-replication).

### Joining with an existing world

A server that already has entities and clients can join. Existing stable ids are preserved
after collision/incarnation validation, and its entities become visible to the cluster as
replicas. The partition map then
applies to them like to any others: entities in slots the zone is not given are handed off.
Sessions stay on their serving zone unless separately redirected. Joining does not itself
despawn entities.

This is an explicit first-time standalone import, not the recovery path of a former member.
A removed/restarted member must quarantine its stale world and pull current authoritative
snapshots; it cannot reintroduce old entities through this import capability. See
[reconnection synchronization](ClusterRecovery.md#reconnection-and-synchronization-after-takeover).

### Giving a new zone work

Which slots a joining zone receives is decided by the coordinator's **rebalance policy**,
subject to its selected balancing mode and load objective:

| Policy | Behavior |
| --- | --- |
| `"even"` (default proposal policy) | Proposes eligible beneficial slot moves using the selected objective and capacity checks. |
| `RebalancePolicy` subclass instance | Proposes moves from a bounded snapshot; cannot commit or bypass validation. |

`AutomaticBalancingMode` is the default mode; `AdvisoryBalancingMode` and
`ManualBalancingMode` share its base interface. `TickLoadObjective` is the default
objective; `MultiResourceLoadObjective` is an alternative. All use the same eligibility
and fenced-handoff gate. See [Load balancing](LoadBalancing.md) for mode changes,
measurement, limits and failure handling.

Slot transfers are paced: a bounded number of slots move at a time. Scheduling a move does
not yet grant management: the old owner remains current until the transfer barrier and
ownership grant commit. Prepared transactions must complete or transfer their durable
reservations first; see [Cluster transactions](ClusterTransactions.md).

## Leaving

```text
   Leaving zone                          Coordinator                     Members
     |-- LeaveRequest ----------------------->|                              |
     |                                        |-- view N+1: member leaving,->|
     |                                        |   drain moves scheduled      |
     |== fenced whole-slot handoffs ========================================>|
     |== separately redirect or close remaining sessions ==================>|
     |-- LeaveReady ------------------------->|                              |
     |                                        |-- view N+2: member removed ->|
     |   standalone, or stops                 |                              |
```

A healthy completed drain preserves sealed handoff state. Failures still follow the
configured recovery profile. If a slot cannot move safely, the member stays draining
and reports the blocker; it does not claim a successful safe leave. `server:stop()` on a
clustered server initiates leaving first unless it is told not to; it returns a lifecycle
handle without waiting, and the host must keep driving updates.

## Leases and fencing

Two zones must never hold competing valid management authority. Committed exclusive grants
and backend-proved leases/protected-commit fencing enforce that across partitions; merely
knowing the same view cannot stop a frozen or isolated process.

- A committed ownership grant names a slot, owner, ownership epoch, and cluster incarnation.
  Mere contact with a majority is not a grant or an exclusive lease renewal.
- Owners check their grant and lease before running updates, applying pending work, and
  emitting results. A resumed process revalidates before any such action.
- Successors require a backend-proved safe release/effective revocation or safe expiry of an exclusive grant.
  The backend must specify its lease algorithm, bounded clock drift, suspend behavior, and
  conservative expiry margin. `failureTimeout` is only a suspicion threshold.
- Data logs and external-effect recipients persist fencing tokens and reject older epochs.
  Packet headers alone cannot fence an isolated process or an external database writer.

```text
   exclusive grant   + conservative expiry       successor grant
        |                  |                           |
        |                  |                           |
   owner manages     owner stops; receivers       control log may grant
                     reject stale epochs         a new ownership epoch

   required:  leaseTimeout + margin  <  failureTimeout
```

The timeout inequality is an operational sanity check, not a proof of exclusive ownership.
If lease-clock assumptions cannot be met, disable timed grants and require every protected
commit through a quorum that checks current ownership. Logical fencing prevents stale
commits; it cannot physically stop arbitrary user code executing on a disconnected machine.

A fenced zone freezes its managed entities, tells its clients to move to their fallback
endpoints, and keeps trying to reach the majority:

| It finds that | It does |
| --- | --- |
| It is still a member of the current view | Reconciles missed decisions/state and revalidates retained current grants before resuming; reassigned slots become read-only. Membership/link reconnection alone is insufficient. |
| It was removed | Quarantines stale application state, reconciles retained obligations and rejoins with a new zone/admission identity. It never imports its old world or erases backend voter/strict records to rejoin. |

A zone that resumes after a local stall longer than `leaseTimeout` treats itself as fenced
until it has revalidated its ownership grants, not merely its membership.
Do not extend ownership leases using ordinary stall compensation. Before dispatching
buffered application work, flushing authority results or reactivating systems/behaviours,
run the current-grant gate. The full quarantine, baseline/catch-up, readiness and optional
new-work sequence is in [Cluster recovery](ClusterRecovery.md).

## Failure of a member

A member is **suspected** by an observer when authenticated main-loop progress is missing.
The coordinator rechecks through available paths; a fresh relayed progress proof can
clear a one-link false suspicion. Suspicions are not votes. **Down/removed** means the
backend committed conditional removal of that exact admission under its current control
voter configuration, not that enough peers sent a `Suspect` message.

The removal view makes its affected slots unavailable; it does not automatically grant
them all to successors. Per-slot recovery proves fencing, source eligibility, capacity,
coherent state and a new ownership grant. Some slots can resume while others remain parked.
See [detection](ClusterRecovery.md#detection-and-a-committed-declaration-of-loss) and
[absorption](ClusterRecovery.md#absorbing-the-lost-members-entities).

If the coordinator fails, the consensus backend elects a log-eligible leader and recovers
the committed prefix. An uncommitted proposal may be completed or discarded according to
that protocol; it is not automatically committed because one member acknowledged it.
Prepared transaction participants recover by querying that same durable decision history.
An unavailable quorum leaves decisions unresolved, not implicitly aborted.

A link that flaps is damped by bounded retry and re-admission/placement stability periods.
Hold-down never suppresses a new failure, lease expiry or fencing. Evidence from a former
leader is revalidated; local timestamps cannot be copied into a new leader's clock.

## What counts as alive

Being reachable is not the same as working. Heartbeats on zone links carry two values in
addition to the view id.

| Value | Rule | Failure it catches |
| --- | --- | --- |
| Last completed tick | Lack of advancing progress for `failureTimeout` permits suspicion/recheck, not unilateral removal or promotion. Socket-worker traffic is insufficient. | A main loop that is stuck while a socket thread still answers |
| Boot id (random, chosen when the process starts) | A changed boot cannot inherit the old admission/grants. Commit exact-incarnation removal/recovery and join the new process separately; lease/fencing gates still precede takeover. | A restart before detection, including a process restoring an old local checkpoint |

A zone that knows it is going down abnormally says so. Under LÖVE the adapter hooks the
error handler and the quit event and sends `Abdicate` on every zone link before the process
ends. Abdication stops local admission and updates first. It can accelerate takeover once
the release is committed and recovery state is ready; delivery of a best-effort last-gasp
packet alone does not grant management to someone else.

## Operating a cluster

| Concern | Design |
| --- | --- |
| Failure domains | A member declares a `domain` label (a host, a rack, a process). Backups are placed in a different domain from their manager whenever one exists. Zones running as threads of one process share a domain, because they fail together. |
| Timing parameters | `leaseTimeout`, `failureTimeout`, and the margin are checked at start (`leaseTimeout + margin < failureTimeout`) and must be identical on every zone; a join with different values is refused. |
| Rotating peer credentials | Static mode accepts overlapping secrets within a bounded rotation window; other providers use their own validated rotation contract. Client ticket-signing keys rotate separately. |
| Losing the majority for good | `forceBootstrap` requires operator fencing of the old deployment and creates a new cluster incarnation. It reports unresolved requests/transactions for reconciliation, invalidates the old retry namespace, and never claims continuity of unknown durable outcomes. |
| Rebalancing too eagerly | Slot moves are paced, and a slot that just moved is not moved again for a minimum time. |

## Defaults (initial values)

| Option | Default |
| --- | --- |
| Link keep-alive | 0.25 s |
| `leaseTimeout` | 2 s |
| `failureTimeout` | 4 s |
| `failureProbeTimeout`, `failureReportMaxAge` | 1 s / 4 s on the coordinator's clock; see [Cluster recovery](ClusterRecovery.md#apis-defaults-and-operational-visibility) |
| `joinTimeout` | 15 s |
| `maxConcurrentSlotTransfers` | 2 |
| `rebalance` | `"even"` proposal policy; default automatic mode and tick-load objective |
| `rejoinStableTime` | 5 s plus full catch-up before new work; never a failure-detection suppression period |
| `whenRemoved` | Default `"rejoin"` through quarantine and authoritative resynchronization as a new admission, or `"stop"` |
| `whenFenced` | Default `"freeze"` or `"stop"`; same-identity standalone continuation is not supported |

## Limits

- Durable agreement is required even for a small cluster. Trusted peers remove Byzantine
  threats, not crashes, partitions, or the need for safe voter reconfiguration.
- Without a majority nothing changes: no joins, no removals, no takeovers, and zones that
  cannot reach a majority fence themselves. The design gives up availability in that case
  so that an entity never has two managers.
- Schema changes cannot be rolled through a running cluster; see [Cluster](Cluster.md#limits).
