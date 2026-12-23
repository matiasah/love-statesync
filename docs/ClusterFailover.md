# Cluster failover

> **Status: plan.** This document depends on [Cluster](Cluster.md) and
> [Cluster membership](ClusterMembership.md). `Player` and similar names are demo code.

A zone **manages** an entity when it runs that entity's updates. Managed does not mean
unreplicated: other zones hold replicas of it. This document answers two questions:

1. When a zone goes down, what happens to the entities it managed?
2. How are those entities distributed over the zones that are still running?

The short answer: configured, healthy backup zones hold a consistent replica of each
eligible slot. After a manager is declared down, control may grant ownership to an eligible
backup and spread the load across survivors. If no safe grant or recoverable copy is
available, the slot remains unavailable. Backups can be disabled or lag, and ordinary
asynchronous state can lose changes newer than the last recoverable copy.

The full canonical protocol and C01-C40 scenarios are in
[Cluster loss, absorption and reconnection](ClusterRecovery.md). In particular, committed
removal is not safe successor activation, and a returning process pulls current state
rather than uploading its stale world.

Each failover/recovery component owns a scoped logger. Log bounded phase/blocker changes,
source-cut/grant references and outcomes through the [Logging plan](Logging.md), not one
record per entity or heartbeat. All byte outputs use the game-selected library format
(text by default), never a failover-object format. Diagnostic delivery/loss cannot decide
membership, prove a grant, acknowledge client success or replace retained recovery records.

## Three kinds of copies

| Copy | Runs updates | Contents | Kept by |
| --- | --- | --- | --- |
| Managed entity | Yes | Everything, including unreplicated Lua fields | The slot's manager |
| Backup replica | No | Every attribute including `server` audience, the owner, the parent | The slot's backup zones |
| All-world replica | No | Every entity's replicated attributes and world membership | Every game server, regardless of its clients' worlds |

Only a validated eligible complete recovery source can establish a successor's state:
normally a designated backup, or the separately supported checkpoint/strict-log recovery
path. An all-world replica may lack tick-atomic state, session records or required durable
history and is not automatically eligible. A different destination must finish validated
staging/eligibility before it can receive a grant.

## Backup replication

```text
   Manager of slot S                                   Backup of slot S
        |                                                    |
        |== baseline of slot S (when the backup is chosen) =>|  replica of every entity
        |                                                    |
   tick 500..501  collect changes in S                       |
        |-- Batch(tick 501, spawns, changes, despawns) ----->|  applied as a whole
   tick 502..503                                             |
        |-- Batch(tick 503, ...) --------------------------->|  applied as a whole
        |                                                    |
        |<-- BatchAck(tick 503) -----------------------------|
        |                                                    |
        |-- Digest(tick 503, slot checksum) ---------------->|  compare; mismatch ->
        |<== re-baseline of S if the digest differs =========|  request a new baseline
```

| Property | Design |
| --- | --- |
| Consistency | Batches are sent `ordered` and each is applied atomically. A backup's copy always equals the manager's state at one recent tick. It is never a mixture of ticks. |
| Lag | `backupInterval` (default 2 ticks) is a send cadence, not a loss bound. Actual loss is the measured last-applied backup lag, including transit and backlog. No healthy backup means the slot is explicitly unprotected. |
| Contents | Every attribute regardless of audience, ownership, parent links, and the session records of owners. |
| Not included | Plain Lua fields on entities, timers, queued operations. State that must survive a takeover belongs in attributes; `server`-audience attributes exist for this. |
| Opt out | A class can declare `:backup(false)` for entities that are cheap to lose, such as short-lived effects. They vanish in a takeover. |
| Self-check | The manager periodically sends a checksum of the slot. A backup whose checksum differs asks for a new baseline. |
| Slow backup | Replace/rebaseline a lagging ordinary async backup without blocking simulation. Strict commits retain their declared data-quorum/backpressure requirements; dropping a backup does not shrink a data voter set. |
| Cost | All-world replication stores each entity on every game server and sends changes to N-1 servers; designated backups add their ordered metadata/stream and may share replica storage. |

### Strict durability for critical state

The table above describes fast, asynchronous simulation replication. Critical state opts
into [durable operation outcomes](DurableOperations.md) instead: a slot data quorum commits
its mutation, result, deduplication receipt, and outbox before success is exposed.

Promotion of a strict slot recovers its data log through the committed index, including
prepared transactions and request rejection floors. A plain backup baseline or an older
checkpoint is not a substitute. When the data quorum cannot recover those records, park the
slot and report `consistency_unavailable`; never silently lower its guarantee.

Control witnesses cannot replace data voters. Ordinary `backups = 1` is asynchronous
redundancy, not automatically a quorum profile. Strict data configurations use explicit
voter sets (three for one-unavailable-voter tolerance), durable stores, joint reconfiguration,
and non-voting learners until catch-up completes.

## From failure to takeover

```text
   missing main-loop progress
       -> local suspicion + bounded coordinator recheck
       -> control quorum commits exact-incarnation MemberRemoved
       -> affected slots unavailable; no successor runs yet
       -> per slot: fence -> select eligible cut/target -> reserve/stage
       -> commit new ownership grant -> activate coherent whole slot
       -> repair backups/all-world replicas; sessions recover separately
```

1. **Detect/recheck.** Missing progress and one failed link are evidence, not agreement.
   The coordinator checks available current paths; backend consensus commits removal.
2. **Separate loss from placement.** Removal closes that admission and orphans assignments.
   It need not wait for all data/capacity, and it does not grant management.
3. **Fence/select/stage.** Prove old authority is safely excluded, select a complete eligible
   cut, reserve capacity and stage whole slots. Park blocked slots without deleting them.
4. **Grant/activate.** Commit a higher per-slot ownership epoch, install coherent state,
   recover prepared records and enable runtime authority only after readiness. A local
   failure after grant requires recovery, not an invented rollback of that grant.
5. **Repair/reconnect.** Repair backups and all-world replicas. Clients resume on authorized
   serving zones independently of slot placement; managers revalidate command authority.

Exact ordering, idempotency, ordinary versus strict source checks and late-return behavior
are specified in [slot recovery](ClusterRecovery.md#absorbing-the-lost-members-entities).

## Distributing the entities

The coordinator's **failover policy** proposes destinations for orphaned slots. It cannot
commit grants or bypass the shared fencing/data/capacity gate. The default, `"spread"`,
feeds this recovery sequence:

```text
   for each orphaned slot, heaviest first:
       sources = eligible complete recovery copies under the selected profile
       candidates = ready destinations satisfying affinity and hard capacity constraints
       if a safely fenced eligible source and feasible candidate exist:
           prefer eligible in-place promotion with capacity
           otherwise rank by projected normalized load, then affinity/transfer cost,
                          then stable zone id
           reserve shared capacity/staging; stage and validate the whole selected cut
           revalidate eligibility; commit the higher ownership grant; activate safely
       else:
           park with an explicit data/fencing/capacity blocker; never infer empty state

   for each slot with fewer backups than configured:
       stage an eligible backup on a ready distinct zone within repair capacity
```

Use bounded fresh load reports and conservative reservations: tick work, client/link load,
all-world/backup/staging memory, native reconstruction peaks and configured hard capacity.
Unknown cost is not zero; a claimed entity count is not a capacity proof.

Two things make a failure spread instead of landing on one zone:

- **Backups are placed apart.** When backups are assigned, the slots a zone manages are
  backed up on different zones as evenly as possible. A zone's failure then promotes replicas
  on several zones at once, with no state to move.
- **Promotion first, balancing after.** Prefer promotion where an eligible backup already
  has capacity. Otherwise verified staged recovery may move the complete copy to another
  eligible target; it never promotes an arbitrary ghost. If uneven, the configured balancing
  mode may propose later handoffs once recovery is safe. Healthy completed handoffs preserve
  their sealed state; crashes still follow the selected recovery profile. See
  [Load balancing](LoadBalancing.md).

```text
   before: zone 2 manages slots c and d

      slot      a      b      c      d      e      f
      manager   1      1      2      2      3      3
      backup   [2]    [3]    [1]    [3]    [1]    [2]

   after zone 2's removal, safe grants and activation (eligible data/capacity assumed)

      slot      a      b      c      d      e      f
      manager   1      1      1      3      3      3
      backup   [3]    [3]    [3]    [1]    [1]    [1]

      a, f   lost their backup: zone 3 and zone 1 receive baselines
      c, d   promoted in place on zones 1 and 3: nothing transferred
```

The failed zone's load ends up split between zones 1 and 3. A game can replace the policy
with a `FailoverPolicy` subclass instance that receives the view, member loads, and the
orphaned slots through its policy method.

### Keeping one failure from becoming several

The most dangerous moment for a cluster is right after a failure, when the survivors
suddenly carry more. Two rules keep a takeover from overloading them into failing too.

| Rule | Behavior |
| --- | --- |
| Capacity guard | Never activate beyond reserved projected capacity. Retain eligible sources frozen while parked; retry promotion or validated staging when a ready destination fits. New capacity alone does not bypass fencing/data/grant gates. Parked entities are unavailable, not declared lost. |
| Slow is not dead | A zone that is overloaded reports it in its heartbeats. The failure detector uses tick progress and not response time alone, and an overloaded zone sheds load through overload control before it risks its lease; see [Resilience](Resilience.md#overload-control). |

Backups are also kept out of their manager's failure domain where possible, so one host
going down does not take a slot's manager and backup together; see
[Cluster membership](ClusterMembership.md#operating-a-cluster).

## Clients of the failed zone

The steps below describe a single-session connection. Multi-session cross-server failover
is explicitly unsupported until a group-capable fenced recovery protocol is specified;
see [Multiple sessions](MultiSession.md#protocol-and-lifecycle).

| Step | Design |
| --- | --- |
| Finding a zone | A clustered server gives each client the client-facing addresses of the other zones and updates the list with every view. When its zone stops answering, the client tries them, with backoff. |
| Proving identity | In a cluster, the resume token is signed by a separately provisioned cluster ticket signer, so any zone can verify it without having met the client. Session records travel in the backup stream. Configured game-defined session state also requires compatible fenced record recovery, including sessions without owned entities; otherwise resume fails explicitly. See [Session state](SessionState.md#lifetime-and-persistence). |
| Finding its entities | Zones track manager assignments. The serving zone forwards operations to the relevant managers; a redirect, if selected separately, is not inferred from any single owned or controlled entity. |
| Resuming | The client receives a baseline. Mirrors are matched by global id, so entities it already had are updated in place. |
| What the player sees | A recovery pause, then rollback by the actual applied-backup lag for ordinary state. Strictly acknowledged durable state is replayed without that rollback, within its declared failure model. |

Clients of unaffected zones can stay connected. Failed slots remain explicitly stale/
unavailable through detection, fencing and recovery, or indefinitely while parked. They
continue only after safe activation, not automatically when a detection timer expires.

## What survives a takeover

| Survives | Lost |
| --- | --- |
| Every included attribute at the validated complete recovery cut | Ordinary changes newer than that cut |
| Ownership, parent links, global ids | Plain Lua fields on entities |
| Session identity/state when a compatible fenced recovery source exists, including sessions with no owned entities | Missing memory-only records and ordinary queued/in-flight operations; a timeout/ticket is not a recovery guarantee |
| Entities of classes with backup enabled | Entities of classes declared `:backup(false)` |
| Consistency within an ordinary slot: its entities are all from one tick | Ordinary cross-slot simulation consistency: slots may be promoted from different ticks |
| Entities that were handed off moments before the failure | Non-durable `:confirmed()` calls and their remembered ids |
| Durable request state, receipt, result, and outbox through the committed data-log index | Uncommitted attempts, which may be retried under the same request key |
| Prepared cross-slot state and its unique durable decision | Immediate availability while a required data or decision quorum is unavailable |

A game that moves something between two entities, such as an item from one inventory to
another, should co-locate them when practical. If they must remain in different slots,
use [recoverable cross-slot transactions](ClusterTransactions.md). A durable decision plus
prepared write sets prevents a half-committed terminal outcome without rolling unrelated
entities back. Ordinary ghosts remain eventual; strong reads use transaction barriers.

A game rebuilds reconstructible local resources in takeover hooks or
[behaviour activation](Behaviours.md#lifecycle-and-post-commit-ordering). Behaviour instances,
listeners and service objects are never restored from backup memory; current declared
state is installed before successor authority activates. Persistent timers use declared
remaining simulation ticks or an explicitly supported timeline mapping, not a plain Lua
timer restarted on promotion. Reconstruction must not replay one-time gameplay effects.

An entity-hook example for a local cache (not persistent gameplay progress):

```lua
-- demo code
function Player:onRoleChanged(role, previous)
    if role == "authority" and previous == "ghost" then
        self.cachedTarget = nil            -- rebuild a disposable local cache
    end
end

-- promotionListener is an EventListener subclass instance.
server.cluster.events:on("promoted", promotionListener)
```

## When no backup exists

A slot can lose its manager and all its backups at once, or run with `backups = 0`.

| Configuration | Result |
| --- | --- |
| A profile-authorized compatible checkpoint exists | Restore its validated complete cut only if retained lifecycle/world barriers permit it, then grant/activate safely; otherwise park. Newer ordinary state may be lost. See [Resilience](Resilience.md#checkpoints-and-warm-restart). |
| Neither eligible backups nor checkpoints | Park with `recovery_source_unavailable`. Keep read-only evidence and seek an eligible returning source; no automatic empty assignment or blanket ghost despawn. |

These fallbacks apply to rollback-tolerant slots only. A strict slot with missing committed
or prepared records is unavailable, not restored empty or from an inconsistent checkpoint.
Permanent ordinary loss requires an explicit conditional `declareSlotLost` decision and
reconciliation of identities/tombstones/events/exposure obligations. It is not a timeout
fallback and cannot erase a strict history. See
[data cuts and loss](ClusterRecovery.md#data-cuts-loss-and-partial-recovery).

## The zone that failed

- A short same-admission reconnect first reads current control history and reconciles
  missed state. It may retain only still-valid current grants; reassigned slots synchronize
  as read-only replicas.
- A removed or restarted game instance quarantines stale application state and joins with
  a new zone/admission id. Do not wipe backend voter/strict records or upload stale worlds.
- Rebuild every world's required replica ranges from authoritative baselines/catch-up,
  fenced by source ownership/recovery generations. Survivors keep running during this work.
- Only after full readiness may it receive new grants/handoffs. There is no automatic
  failback. A unique old copy can be offered as a validated recovery source for a parked
  slot, not used to overwrite an already recovered successor.

The [reconnection synchronization protocol](ClusterRecovery.md#synchronization-protocol)
details classification, quarantine, control snapshots, all-world baselines, catch-up,
handle invalidation, resource rebuilding and safe cleanup.

## Defaults (initial values)

These are provisional deployment inputs, not recovery-point/time guarantees (R054-R056).
The one-backup default requires an independent eligible failure domain and measured peak
capacity. Status exposes control quorum, data quorum/source eligibility and actual applied
watermark/age separately; a control witness cannot supply data or make a stale batch current.

| Option | Default |
| --- | --- |
| `backups` | 1 |
| `backupInterval` | 2 ticks |
| `backupMaxLag` | 2 s |
| `digestInterval` | 5 s |
| `failover` | `"spread"` |

## Limits

Measure complete time from detection through effective fencing, source validation, staging,
grant and activation. Backup send cadence and `backupMaxLag` do not establish maximum data
loss when an eligible source is delayed/unavailable. Recovery may park rather than meet
an availability target, and unknown rollback lag remains unknown.

- A takeover needs the control backend's valid quorum (including joint configurations).
  Losing it stops ownership changes; survivors cannot invent grants.
- A two-zone deployment needs another control voter to retain a control majority after one
  zone fails. A witness supplies no strict data durability; data groups need their own quorum.
- `failureTimeout` bounds configured suspicion delay, not complete recovery. Grant expiry,
  quorum recovery, storage replay, and client reconnection add time. Clients mark state stale
  while management is unavailable.
- Ordinary state newer than the last applied backup batch is lost; report its measured age
  rather than promising a rollback of at most the batch-send interval.
- Strict operations preserve acknowledged outcomes within their storage/quorum assumptions,
  at the cost of availability when those prerequisites are unavailable; callers remain
  non-blocking. All-copy loss or an
  operator-forced history fork is outside that guarantee.
- Full replicas cost memory on every game server and N-1 remote deliveries per change.
  Designated backup metadata and strict data logs add cost beyond general replicas.
