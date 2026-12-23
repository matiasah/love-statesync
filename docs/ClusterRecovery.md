# Cluster loss, absorption and reconnection

> **Status: design, not implementation.** This is the canonical lifecycle for detecting
> loss, committing a game-member removal, absorbing its slots and synchronizing a returning
> server. It uses the proven consensus backend required by
> [Membership](ClusterMembership.md#durable-agreement), not a new voting algorithm.

The existing design already requires durable consensus. The missing distinction is that
**a disconnected link, a removed member, a safely fenced former owner, and a recovered slot
are four different facts**. No timeout or heartbeat proves all four.

## Safety decisions

1. A failure detector produces evidence, never authority. Only the current control leader
   can propose removal, and only the backend's committed history makes it effective.
2. Consensus means the current control-voter quorum, including joint configurations where
   applicable. It does not mean a majority of game servers independently said "down."
3. Removal and absorption are separate commits. Remove the exact member incarnation,
   make its slots unavailable, and recover them independently. Do not wait for all slots
   to recover before recording removal or claim they all recovered with that record.
4. A successor needs both exclusive authority and an eligible complete recovery source.
   Control agreement is not entity-data durability; a witness contains no entity data.
5. Absorb whole management slots, including mandatory transform/physics affinity and
   reservations, not arbitrary entities selected for a better-looking balance.
6. A returning server synchronizes **from the current committed cluster**, never merges
   its stale world into survivors or automatically gets its former entities back.
7. Default to parking unavailable state. No eligible backup/checkpoint is not permission
   to empty a slot, delete every ghost, or invent successful durable outcomes.
8. Every stage is bounded/non-blocking and observable. Safety may keep a slot unavailable
   indefinitely; responsiveness does not imply a recovery-time guarantee.

## Identities, authority and records

| Identity / record | Meaning |
| --- | --- |
| Cluster incarnation | One deployment history. A disaster-recovery fork uses a new incarnation; histories never auto-merge. |
| Zone id and admission incarnation | One admitted game member. A removed member's admission is never reused, even by the same live process. |
| Process boot id | One process lifetime; generate afresh on restart/image restore, never restore it from an application checkpoint. An address/Pod name is not that identity. |
| Link epoch | One authenticated transport session; reconnecting it does not renew membership or ownership. |
| Control-voter identity | The backend's durable participant identity, distinct from game admission and boot id. Never erase votes/logs to make a game member rejoin. |
| Slot ownership epoch | Monotonic fencing generation for a slot. View number, local tick and socket freshness are not substitutes. |
| Recovery id/generation | Identifies one recovery attempt/cut; superseded staging cannot activate. |
| `MemberRemoved` | Committed decision binding request id, exact zone/admission/boot identity, reason and control index. It records unavailable/orphaned slot assignments without granting successors. |
| `GrantSlot` | Committed assignment of a specific slot/epoch to a ready candidate, referencing the validated recovery cut and fencing prerequisites. |
| `SlotLossDeclared` | Explicit authorized ordinary-profile loss decision after reconciliation; not a timeout or a substitute for missing strict data. |

Record names are logical protocol contracts, not serialized layouts or available APIs.
Membership/assignment revisions and request ids make proposals conditional/idempotent.
Duplicate removal returns the existing outcome; a delayed request for an old admission
cannot remove its replacement. All mutation requests use structured admission results and
completion handles; success is never fabricated from submission or a lost reply.

An application-member removal does **not** silently remove a control or data voter.
Those configurations change only through the backend's supported joint reconfiguration
under its current quorum. A missing voter still counts until that change commits. Never
shrink a voter set locally to manufacture a majority. The game process and its control
backend may fail independently.

## Detection and a committed declaration of loss

### Evidence, not votes

The cluster-owned `FailureDetector` is a class-based bounded observer of authenticated
main-loop progress, link status and provider/admission results. It does not edit views or
run a second consensus election. Socket-worker responses, client traffic, discovery
entries and Kubernetes readiness are not proof of game-loop progress.

For each active member, retain a bounded latest observation: member/admission/boot identity,
source and observation sequence, last advancing completed simulation tick, local receipt
time and link/probe result. Boot changes, silence, and no-progress are different reasons.
Never compare absolute monotonic times from different processes. Invalid/stale/replayed
reports do not refresh health.

The default automatic sequence is:

1. Authenticated zone heartbeats report completed main-loop progress every 0.25 seconds.
   An active empty world still advances its fixed simulation tick. Joining/syncing members
   use their bounded join progress/deadlines instead of being mistaken for stalled active
   simulation.
2. After `failureTimeout` (initially 4 seconds) without valid advancing progress, mark a
   **local suspicion**, not a new committed view. Notify diagnostics with its exact reason.
   A failed individual zone link alone need not make the game member unreachable.
3. The coordinator performs a bounded recheck, directly and through available authenticated
   peers, using a fresh incarnation-bound probe id. An answering socket worker is
   insufficient: a valid progress response is produced by the main loop, tied to that
   recheck, and demonstrates current progress. Forwarders do not invent target responses.
4. `failureProbeTimeout` (initially 1 second) bounds this recheck. Fresh valid progress
   clears automatic suspicion; it does not grant management. Failure permits a proposal
   supported by the coordinator's current evidence. Do not wait for every member to report,
   or count failure reports as a separate majority vote.
5. The control leader submits conditional removal under the expected member identity and
   membership revision. The backend persists/commits it using its actual voter rules.
   A leader without a quorum cannot declare removal or promote successors.
6. Applying the committed record closes that admission, prevents new routing/admission to
   it, and marks its formerly assigned slots unavailable for independent recovery.
   Committed removal does not prove that the old CPU stopped or that backups are usable.

Orphan only assignments still owned by that exact admission at the removal's committed
position. A handoff already committed to another owner remains its assignment; removal
cannot erase that successor or resolve an unfinished handoff by guesswork.

On leader replacement, recover committed decisions first. Evidence ages are local:
revalidate or re-probe uncommitted suspicions rather than translating another leader's
wall clock. A fresh coordinator waits its configured observation/recheck interval unless
it has a committed removal or backend-valid release; it cannot treat an old timeout report
as an already committed failure.

Observers can disagree and a healthy but isolated member may be removed. This is a
crash/partition-tolerant design, not a perfect failure oracle. Fresh positive progress
defeats automatic stale evidence; an authorized operator may still deliberately evict a
healthy member through the same removal/fencing path.

Backoff and stability hold-down prevent repeated admission/placement churn; they never
suppress detection, lease expiry or fencing after a second real failure. Unknown health
is not healthy, and a timeout does not release prepared work.

### Exclusive ownership after removal

Before any successor runs a slot, the backend must prove one of:

- The old owner completed a safe release/handoff and the corresponding release/barrier
  committed.
- Its exclusive lease has safely expired under the backend's stated drift/suspend/margin
  assumptions, with no later renewal possible under the committed history.
- The backend supplies effective revocation with every protected commit/effect target
  enforcing the new fence; revocation acknowledgement/barriers satisfy that contract.

A removal record alone is not the last case. A log update cannot physically stop arbitrary
Lua/native code or make an unfenced external database reject an old writer. A backend
without safe timed leases must require quorum-checked protected commits. Unsupported
effects cannot be described as failover-safe.

Lease renewal and removal/grant changes are ordered by the backend, not an ordinary
heartbeat acknowledgement. A stale renewal response cannot extend a removed grant.
Local pause compensation must never extend an ownership lease. After a stall or uncertain
clock interval, revalidate before dispatching queued work, ticking, flushing authoritative
results or enabling behaviour/native resources. Merely receiving packets first is safe;
executing their application work before this gate is not.

Fencing is per slot. Failure of one slot's grant/resource does not declare its whole member
dead. Global member fencing, however, disables all its gameplay world phases, authoritative
behaviours/root contributions and gameplay `ServerSystem` invocations. Bounded networking,
control recovery, clock observation, health and cleanup continue in `update`. Existing
client sessions receive no fresh authoritative success while fenced; stale views cannot
authorize new baselines, inputs or world access.

Historical admitted event/outbox obligations retain their separate recovery/retention
contract. Closing an obsolete connection or invalidating new gameplay work is not proof
that a retained occurrence was delivered or that a durable request aborted.

## Absorbing the lost member's entities

### Slot recovery state machine

```text
orphaned -> fencing -> selecting -> staging -> grant committed -> activating -> active
                         |             |                              |
                         +-> parked <--+------------------------------+
                              |
                              +-> eligible retry, or explicit ordinary loss decision
```

These are recovery phases, not extra cluster-member states or independent ownership grants.
Every pending step references the member-removal decision, slot identity, old/new epochs,
recovery generation and chosen data profile. Parking never enables a successor; it does
not prove an unreachable old CPU physically stopped. A candidate/donor is not secretly
the owner. After a grant commits, its named owner can still
be recovering/unavailable until activation succeeds.

1. **Inventory.** Recover the committed assignment directory, in-flight handoffs, world/
   session exposure barriers, strict decisions and known retention obligations. Reserve
   recovery bookkeeping before proposing changes. Unrelated live slots keep running.
2. **Fence.** Establish the exclusive-ownership proof above. No optimistic early simulation
   while waiting for the old lease to expire.
3. **Select a source.** Ordinary slots require a designated eligible tick-atomic backup,
   or a profile-authorized compatible checkpoint. Strict slots require their certified
   committed data-log prefix, receipts, floors, outbox and prepared reservations. An
   all-world ghost or a numerically larger local tick is not a replacement.
4. **Select/reserve a destination.** Prefer in-place promotion on an eligible backup with
   capacity. Order orphaned slots by conservative estimated work, heaviest first. Rank
   feasible targets by projected normalized load, then affinity/transfer cost and stable
   slot/zone ids. Count all accepted reservations, native/resource rebuild peaks and the
   existing all-world dataset. Unknown cost is not zero.
5. **Stage a complete cut.** Validate schema/application/content/tick-duration compatibility,
   state and tombstones, authority dependencies and reservations. Prepare descriptions and
   adapter-supported inert resources; native activation follows the grant and no partial
   slot simulates. If the safe data source lacks capacity,
   retain it frozen and stage a verified complete copy on another eligible ready member.
   That destination must pass the same recovery-source eligibility checks before grant.
6. **Grant.** Revalidate candidate identity, readiness, reservations, source cut and fencing,
   then commit `GrantSlot` with a higher ownership epoch. Competing attempts cannot commit
   two current grants. Lost replies recover the decision, not a second assignment.
7. **Activate.** Install coherent recovered state, current world/control fences and resources
   at the safe boundary. Only then change the runtime role to authority and enable gameplay.
   Failure after grant leaves the slot unavailable under that grant; it is not rolled back
   by a local timer. Reassignment needs another proved revocation/grant.
8. **Repair.** Re-establish required backups/data learners, reconcile all-world replicas,
   emit bounded recovery status and refresh routing. Pace this work before elective
   balancing. A member can recover some slots while others remain parked.

The default `FailoverPolicy` is `"spread"` and executes independently of manual/advisory
elective balancing. Exact equality is not promised: one backup, affinity, heterogeneous
capacity and missing data can make the distribution uneven. Promotion on an already
eligible backup avoids unnecessary transfer; later balancing may improve placement.

### Data cuts, loss and partial recovery

Each recovery cut identifies its slot, source ownership/recovery epoch, schema/application
revision and ordinary batch watermark or strict committed log index. Never blend selected
fields from different ghost/checkpoint revisions into an apparently complete slot.
Independent ordinary slots can recover at different cuts; this is not a global atomic tick.
Prepared cross-slot work instead retains its actual durable decision/reservation barriers.

Ordinary asynchronous recovery may lose newer unbacked attributes, spawns and despawns.
Publish the recovered watermark and measured lag when known; otherwise report lag unknown,
not zero or a guaranteed two-tick rollback. A recovery baseline is an explicit new
authority/recovery revision, not acceptance of delayed old deltas. Already invalidated
local handles stay invalid, compact ids/generations are never reused under old lifetimes,
and sealed event-publication epochs do not reopen. Any lifecycle reconciliation must
respect retained tombstones and finalized durable/world-exposure barriers; if it cannot,
park rather than silently resurrect finalized state. Irreversible economy/effects require
the strict receipt/outbox profile, not an ordinary backup's best-effort rollback.

| Condition | Default outcome |
| --- | --- |
| Complete eligible source and target capacity | Recover/activate the whole slot after the fencing/grant barriers. |
| Eligible source, no candidate fits | `parked`, `capacity_unavailable`; retain frozen data/reservations and retry fairly when capacity changes. |
| Missing source but a possibly returning holder/history exists | `parked`, `recovery_source_unavailable`; no destructive empty assignment. |
| Only an authorized ordinary checkpoint exists | Recover its validated cut under the declared ordinary loss policy; expose rollback, not strict success. |
| Strict data quorum/history cannot be proved | `consistency_unavailable`; retain records and seek backend repair. No ordinary fallback. |
| `backup(false)` entity in an otherwise recovered ordinary slot | Apply its declared loss policy; do not turn an optional effect into a durable guarantee. |
| Permanent ordinary loss explicitly accepted | Commit `SlotLossDeclared`, reconcile known identities/tombstones/obligations, then grant an empty/new recovery revision. Report unknown inventory when necessary. |

`SlotLossDeclared` is a trusted explicit operation, never the default consequence of a
deadline. It rejects strict slots and unresolved prepared/durable/exposure/event obligations
that cannot be safely reconciled. It cannot erase an acknowledged strict history. Surviving
ghosts are not removed just to make a parked slot appear empty; they remain read-only/stale
and cannot authorize new interaction. A later old copy cannot undo a committed loss decision
or recreate retired identities.

## Reconnection and synchronization after takeover

### Reconnect classification

Every new link first authenticates against the cluster incarnation, admission and boot
identity, then obtains the current committed directory through the backend's safe read/
recovery mechanism. A reachable seed's remembered view is not sufficient. During
classification allow bounded control/recovery traffic only, not ordinary stale replication
or a fresh gameplay join that imports old entities.

| Returning instance | Path |
| --- | --- |
| Same live process/admission, still a current member, no superseding grant | Revalidate grants, reconcile missed control/state/barriers and enter a safe update boundary before resuming eligible slots. Membership alone never resumes them. |
| Same process still a member, but some slots were reassigned | Keep only grants the current history still authorizes. Former slots become read-only and synchronize from current owners; do not demand them back. |
| Same process whose admission was removed | Quarantine its old world, invalidate old handles/activations and rejoin with a new zone/admission identity. The boot id may be unchanged; its old authority is still permanently dead. |
| Restarted process, even before failure detection | Fence the old boot/admission; join as a new game member after its stale grants are handled. Do not inherit authority from a restored process image or address. |
| Different cluster incarnation or incompatible build/configuration | Refuse normal rejoin; require compatible deployment or explicit isolated disaster-recovery migration. |

Local cluster state remains `fenced` while authority is unknown, then `syncing` while
reconciling/rejoining; it becomes `active` only after the applicable readiness/grant gates.
This local readiness is distinct from a member directory entry that was already active.
Authentication/reconnection alone is never the transition.

### Synchronization protocol

Use the following default rather than bidirectional conflict resolution:

Full replacement applies to removed/restarted admissions. A still-admitted live process
reconciles changed/non-owned ranges; a retained current grant can seal/reuse its own valid
authoritative cut after revalidation and supply bounded catch-up to lagging replicas.
Do not roll that still-current authority back to an older ghost merely because its link
reconnected. This exception requires proof that no superseding grant/barrier exists; it
does not merge former-owner tails or bypass the complete readiness/obligation checks.

1. **Quarantine and identify.** Stop admission/gameplay and revoke old activation owners.
   Retain old application state as a non-serving recovery candidate until obligations are
   reconciled. Do not delete backend consensus logs, strict receipts, prepared records,
   admitted event state or evidence needed for recovery. Separate these stores from
   disposable world caches.
2. **Install control history.** Learn committed membership/configuration, assignment/epoch
   directory, recovery/loss decisions, retired world keys and stable root associations.
   The backend recovers its own durable voter identity/log by its normal protocol; a new
   game-zone id is not a request to reset that identity.
3. **Invalidate stale runtime state.** Fence former manager paths, queued input/control
   revisions, sessions, behaviours, native stepping and obsolete outbound application
   connections. Recover each queued request by its real contract: ordinary work may be
   lost/unconfirmed; durable keys query the surviving ledger; prepared work stays reserved.
   No arbitrary handler is replayed to reconstruct state.
4. **Stage authoritative all-world state.** The returning game server receives a validated
   baseline for every live world and slot, plus required directory/tombstone metadata.
   The default is replacement by authoritative snapshots, not uploading its local rows.
   A snapshot manifest records the source slot/ownership/recovery epoch, source batch/log
   cut, schema/application revision, world membership barriers and pinned content revisions.
5. **Catch up while the cluster runs.** Owners retain bounded history after each staged cut.
   Apply ordered changes through a declared catch-up watermark. Strict certified log state
   and generic all-world replicas retain different eligibility. Slot watermarks form a
   vector, not one global snapshot tick; world transfers/transactions retain their own
   coherent barriers. A slot already parked is represented explicitly as unavailable with
   its selected/unknown cut, never fabricated current state.
6. **Handle concurrent reassignment.** If the source ownership/recovery generation changes
   mid-sync, validate a supported continuity barrier or cancel that staged slot and request
   its new owner's baseline. Never install a delayed former-owner snapshot after a newer
   assignment/loss record. If catch-up history expires or capacity cannot keep up, restart
   that bounded stage or fail admission explicitly; do not spin forever or declare partial
   replicas complete.
7. **Install the reconciled view.** Swap validated staged state at supported safe boundaries,
   preserving complete world/membership barriers. Same-admission reconnection may retain
   handles for entities still live under the existing reconciliation contract. A removed/
   restarted member's full rejoin invalidates old world/entity/behaviour/control handles;
   new ones adopt stable global identities, never alias old references to unrelated rows.
   Do not provision duplicate default worlds/roots or revive retired configuration keys.
8. **Prove readiness.** The coordinator validates bounded all-range acknowledgements and
   catch-up watermarks against current source/assignment generations. The member must
   hold every required replica range at its validated declared cut. A parked range can
   use a complete frozen cut plus its authoritative unavailable marker; an unknown/partial
   cut keeps the joiner syncing/degraded, not replication-ready. Finalized lost ranges
   require their committed loss/tombstone metadata. "I received my former entities" is
   insufficient. New admissions also satisfy a short stability period and all normal
   capacity/configuration checks.
9. **Grant new work separately.** First become a ready replica/member. Management arrives
   only through a new committed slot grant and eligible recovery/whole-slot handoff.
   There is no automatic failback to the old distribution. Rebuild authority behaviours/
   root systems/native resources for newly granted slots without replaying gameplay
   creation. A retained current grant on a still-admitted process needs revalidation,
   not an invented second grant.
10. **Release stale caches safely.** Only after authoritative installation and reconciliation
    of retained obligations may the old application cache be discarded. Shared immutable
    bytes can be reused after exact revision verification; they confer no authority.

Snapshot hashes alone do not prove a strict log prefix, current membership or completeness.
An optimization may reuse a validated matching cut, but must produce the same result and
barrier checks as authoritative replacement. Stale locally newer values never win by
timestamp, larger tick or object count.

### Worked example: A returns after B took over

Assume three game/control participants A, B and C, sufficient survivor capacity, and an
ordinary slot S in world `arena`. B is S's eligible backup; A manages it at epoch 17.
The values below are illustrative state, not a global tick timeline.

| Point | Authority / cut | Health, door, ammunition |
| --- | --- | --- |
| Last complete backup on B | A / `(17, batch 120)` | `80`, `closed`, `5` |
| A's unbacked local tail before isolation | A / `(17, batch 123)` | `70`, `open`, `4` |
| Later current state after takeover | B / `(18, batch 30)` | `55`, `open`, `2` |

1. A becomes isolated. B/C's control quorum commits removal of A's exact admission.
   S is unavailable until old authority is safely fenced; removal alone does not let B run.
2. B validates batch 120, reserves capacity and obtains committed epoch 18, then activates.
   The ordinary rollback loses A's unbacked batches 121-123. It does not claim that a
   confirmed ordinary effect survived; a strict profile would instead require its
   certified committed log.
3. B simulates to its own batch 30. A returns holding batch 123 and perhaps a numerically
   larger local tick. Neither number beats the current epoch/history. A quarantines that
   tail, invalidates the removed admission and enters new-member synchronization.
4. A stages B's current epoch-18 cut, while receiving every other required world/slot and
   committed root/directory metadata. B continues to batch 31, changing health to `50`;
   A catches up through that declared watermark. It installs `50`, `open`, `2`, not its
   local `70`, `open`, `4`, and never mixes the ammunition from one cut with another.
5. After complete range/readiness checks, A is a read-only replica of S. B still owns
   epoch 18. Later elective placement may grant A work through a normal fenced handoff;
   nothing in reconnection automatically gives S back or respawns its entities.

If B changes ownership during step 4, A validates continuity or restarts S from its new
source. If S instead remained parked without an eligible source, A may offer its old
records for the validation below; mere possession never enables its old manager again.

### Can the returning server recover data the survivors lacked?

Yes, as a **quarantined recovery source**, not a manager or an ordinary existing-world
join. Offer bounded metadata for the exact old slot/epoch/profile and retained log/cut.
The current recovery owner/backend decides eligibility before reading/validating a complete
candidate. A strict backend may reconcile valid durable records through its own recovery
rules; this is not permission to promote an arbitrary longer log.

If a slot is still parked and no conflicting recovery/loss committed, a validated complete
source can unblock recovery. If a successor already recovered it, the old uncommitted tail
is not merged or replayed. If a loss/fork or incompatible history committed, keep evidence
for explicit application/operator reconciliation, never overwrite current state. Unknown
durable outcomes remain unknown until their backend can prove them.

The existing first-time "join with an existing standalone world" capability is a different,
explicit import path. A recovering former member cannot select it to bypass quarantine,
duplicate entities or restore old authority.

## Clients, controls, events and local resources

Entity absorption does not assign a new serving zone to each client. A single-session
client may resume on any authorized ready serving zone, which routes commands to current
managers. Recover the fenced session identity/world gate and configured session record
separately, including sessions with no owned entities. A valid ticket alone does not
reconstruct missing session state. Issue/revalidate fresh control revisions after crash;
old input queues and prediction histories cannot authorize execution.

Clients of unaffected zones may retain read-only last-known mirrors while a slot is parked.
Inputs fail/pending explicitly; do not call the view fresh or silently accept gameplay.
After recovery, an ordered recovery baseline reconciles state under the new authority cut.
Multi-session cross-server recovery remains unsupported until its separate group protocol
exists. Never split the group automatically or advertise private cluster addresses.

Logical state, verified assets, native resources and gameplay readiness remain distinct.
Rebuild exact supported physics/content descriptions; keep complete interacting groups in
one slot. A missing joint rebuilder/content revision parks the group, not partial simulation.
Root authority does not grant all members' authority; server-wide systems are not global
singletons. The returning process's old behaviour owners/completions stay invalid even if
the same content/entity appears again.

Only declared replicated/persistent state and separately contracted session/backend records
are synchronized. Plain Lua fields in entities, behaviours or `ServerSystem` objects are
not another recoverable server state store; rebuild caches or move persistent gameplay
progress into its explicit state/ownership contract.

Retained events/outboxes/cursors and tombstones follow [Events](Events.md), not ordinary
cache cleanup. Recovery does not acknowledge lost volatile publications, reset consumer
cursors, resend arbitrary operations as events or claim exactly-once external effects.

## APIs, defaults and operational visibility

| Planned API | Meaning |
| --- | --- |
| `server.cluster:removeMember(zoneId, options)` | Trusted conditional removal request; require expected admission/boot identity, reason and bounded request id. Return admission `Result` with completion handle. Terminal success means removal committed, not physical termination or complete absorption. No force flag bypasses quorum/fencing. |
| `server.cluster:recoveryStatus(options?)` | Authorized bounded paged snapshot, filterable by removal/recovery id or slot. Include control revision, source/cut, owner/epoch, stage/blocker, parked/active counts, known lag and next cursor. Bind cursors to a bounded retained inspection revision; report expiry/staleness rather than mix pages as one snapshot. Read-only; no progress from getters. |
| `server.cluster:declareSlotLost(slot, options)` | Trusted ordinary-profile operation requiring expected recovery/ownership revision, reason and request id. Commit only after explicit loss admission and obligation checks; return an admission `Result` with completion handle, never erase strict records. |
| `server:joinCluster(options)` | Existing first-join or validated recovery/rejoin entry, never implicit import of a removed member's stale world. Default `whenRemoved` may initiate the latter automatically. |

These operations are not client-service calls. Cluster internal records/messages require
versioned envelopes, bounded validation and codec tests before implementation; unsupported
peers are rejected, not silently mapped to older failure semantics.

| Setting | Initial decision |
| --- | --- |
| Heartbeat / `failureTimeout` | 0.25 seconds / 4 seconds; suspicion/progress inputs, not ownership proofs. |
| `failureProbeTimeout` / `failureReportMaxAge` | 1 second / 4 seconds, measured on the current coordinator's injected clock. |
| `leaseTimeout` | Existing 2-second initial value plus backend-defined conservative margin; validate lease assumptions and `leaseTimeout + margin < failureTimeout`. This inequality is not a proof or recovery SLA. |
| `joinTimeout` | Existing 15-second attempt deadline; report stage and retry with bounded backoff instead of silently exceeding it. |
| `rejoinStableTime` | 5 seconds of valid main-loop progress for a new admission before it receives work, in addition to complete catch-up. Syncing reports bounded main-loop recovery/service iterations, not simulation it is forbidden to run or socket-worker traffic. Never delays fencing after a new failure. |
| Rejoin retry | One attempt per process at a time; exponential jittered backoff, initially 0.5 seconds, capped at 30 seconds; each attempt has the join deadline and cancellation. |
| Transfer concurrency | Existing initial limit 2, sharing aggregate staging/work caps with repair/handoff; not 2 per producer without a global cap. |
| Missing ordinary recovery data | Park by default. Explicit `declareSlotLost` is required for irreversible empty recovery. |
| `whenRemoved` / `whenFenced` | Default `"rejoin"` / `"freeze"`; `"stop"` supported. No same-identity standalone continuation. |
| Simulation tick duration | Must match across potential managers for the initial design; local tick counters, send/export/render rates can differ. |

All numerical values are provisional implementation targets, not measured production
recommendations. Safety checks remain mandatory when tuning them.

Expose local `memberSuspected`/`suspicionCleared`, committed `memberDown` or graceful
`memberLeft`, and `slotParked`/`slotRecovered`/`slotLost` through the lifecycle event facade.
These are local notifications, not network typed events or durable consumer receipts.
Use removal/recovery/control indexes for caller deduplication; log replay reconstructs
state without replaying gameplay effects. Listener failure cannot undo decisions.

Metrics use bounded reason/stage/profile labels, never entity/slot/session ids: suspicion
and removal counts, last progress/report age, quorum/fence status, slots by recovery phase,
source lag known/unknown, reserved/staged bytes, catch-up backlog, rejoin attempts and
phase duration. Authorized inspection can show bounded identities and proof references,
but no credentials/private payloads. Distinguish readiness from liveness.

Every detector/coordinator/recovery component has a dedicated scoped logger under
[Logging](Logging.md). Emit transition summaries with safe committed references and
captured old/new context; rejoin cannot relabel queued records with the new admission.
The library-wide formatter (default text) is not configurable per recovery object.
Diagnostic record order/delivery is never consensus evidence or a recovery prerequisite.

## Qualification and operator recovery procedure

R051-R070 in the [resolution plan](RiskResolutionPlan.md#cluster-safety-and-recovery)
retain safety while making availability costs explicit. Before phase 14 qualify the exact
proven host control backend, storage and grant/fencing mode. No test-memory provider,
heartbeat majority, unqualified timed lease or silently weakened effect target qualifies.
Game admissions, control voters, strict-data voters and physical failure domains are
separate dimensions in the support record.

For each failure/rejoin workflow:

1. Inspect committed removal/grant/decision references and per-slot/session blockers.
   Report control quorum, data source, capacity, content/native support and retained
   obligations separately. A candidate with the largest tick is not automatically eligible.
2. Reserve frozen-source, destination staging, native rebuild, catch-up and backup-repair
   overlap across the actual shared failure domain. Unknown cost is not zero. Pace
   recovery ahead of elective balancing; park work that cannot fit.
3. Keep ordinary per-slot cuts independent and report actual/unknown rollback. Cross-slot
   invariants requiring joint survival use their durable decision, not a fictional global
   recovered tick or stale-field merge.
4. Recover serving-session authority separately, including no-entity sessions. Missing
   compatible state fails resume; grouped cross-server recovery stays unsupported.
5. Unknown/partial parked ranges block all-world readiness. A complete validated frozen cut
   plus its committed unavailable marker may satisfy coverage under the existing rule;
   never relabel partial replication as ready to admit spare capacity.
6. For parking, expose eligible donors, reserved resources, next permitted repair and
   required authority. Add capacity, restore a validated source or request the narrowly
   permitted ordinary loss decision; timeout does not choose loss or erase strict records.
7. Prefer backend-supported history-preserving disaster repair. A fork requires independent
   old-deployment fencing, a new cluster incarnation, recorded source cut and treatment of
   unknown receipts/outbox obligations. Reject old tokens/stores and never automatically
   merge the old deployment afterward.

Local fencing blocks new work; external/native effects need their recipient-enforced
authority contract. Previously committed event/outbox obligations remain valid only under
their retained decision/intent proof and idempotency, not renewed permission to publish
new effects. Cleanup is not acknowledgement (R053/R060).

Qualify initial detector timings using pause/network distributions. Publish false
suspicion/removal counts, complete recovery percentiles and recovery resource peaks. Long
pauses or uncertain clocks require revalidation before dispatch, ticking, success or native
activation. Safety failure remains fenced/unavailable even if an availability objective
is missed. Rehearse all steps in an isolated deployment before claiming support.

## Scenario matrix

The scenario ids below are new verification labels, not additions to the 200-item audit.
Every case must assert no competing valid owner and no false success under its data profile.

### Detection and agreement

| Case | Scenario | Required outcome |
| --- | --- | --- |
| C01 | One game process is killed | Suspect/recheck, commit exact-incarnation removal with control quorum, then fence and recover slots independently. |
| C02 | One pairwise link fails but peers can relay fresh target progress | Repair/reconnect that link; no automatic removal based on the one observer alone. |
| C03 | Main loop freezes while a socket worker responds | Worker traffic does not clear no-progress suspicion or renew authority. Fence and follow consensus removal. |
| C04 | Overload slows but still advances valid progress | Apply overload controls; no death merely from high latency. Lease/actual no-progress expiry still fences safely. |
| C05 | Only the public client endpoint fails | Clients may reconnect elsewhere; cluster health/ownership is not automatically removed. Session recovery remains separately fenced. |
| C06 | A majority/minority network partition occurs | Only a valid control quorum commits new decisions; minority grants expire/fence. Survivor data availability is checked independently. |
| C07 | Two control voters lose one voter | No majority, no removal/takeover. A control witness can fix that deployment's control availability, not supply entity data. |
| C08 | Coordinator dies before/after removal commit | New leader recovers committed history; an uncommitted suspicion/proposal is not promoted into a decision. |
| C09 | Discovery/Kubernetes API is unavailable or a Pod name/IP is reused | Discovery is a hint, not removal/authority. Bind decisions to authenticated admission/boot identity, never an address. |
| C10 | Long pause, clock anomaly or old renewal reply | Revalidate before application dispatch; do not extend an ownership lease by stall compensation or stale renewal. |

### Absorption and data

| Case | Scenario | Required outcome |
| --- | --- | --- |
| C11 | Fresh eligible backups have sufficient capacity | Promote complete slots, spread feasible work with reservations, preserve stable entity/world identities. |
| C12 | Ordinary backup is delayed | Recover its validated cut, expose actual/unknown lag and lifecycle loss constraints; do not promise the configured send interval as a loss bound. |
| C13 | All eligible backups are full | Park, retaining data; stage to a different ready target only after complete eligibility/capacity proof. No overload cascade or partial slot split. |
| C14 | No eligible backup/checkpoint exists, but ghosts do | Park by default. An arbitrary ghost is not promoted and no automatic empty assignment/despawn is committed. |
| C15 | Control quorum survives but strict data quorum does not | Removal may commit; affected strict slots remain unavailable, never restored from an older ordinary checkpoint. |
| C16 | Manager and backup fail together | Use another proven eligible source/profile or park. No assumption that same-host replicas were independent. |
| C17 | Manager fails during a prepared/ambiguous handoff | Recover the unique handoff decision and retained source/reservations; never time out into two owners. |
| C18 | A cross-slot transaction is prepared or committing | Rebuild reservations and query the durable decision. Do not abort on disappearance or roll unrelated slots back. |
| C19 | Physics group, content revision or rebuilder is missing | Keep the entire required group unavailable; no partial collisions, substitute newest content or duplicate root provisioning. |
| C20 | Candidate fails after its grant committed but before activation | Slot remains unavailable under the committed history; recover/revoke again with a newer epoch before choosing another candidate. |
| C21 | Recovery retention/storage capacity fills | Backpressure/refuse new staging; retain committed/prepared obligations and report the blocker instead of evicting recovery state. |
| C22 | Ordinary checkpoint conflicts with finalized tombstones/world barriers | Reject that cut or perform a separately validated compatible recovery; no silent resurrection or authorization rollback. |

### Return and synchronization

| Case | Scenario | Required outcome |
| --- | --- | --- |
| C23 | Same process reconnects before removal and retains valid grants | Read current control history, reconcile missed state/barriers and revalidate before resuming; transport alone is insufficient. |
| C24 | Same process reconnects after its slots were taken over | Former slots accept successor state as read-only; old local values never overwrite it or trigger automatic failback. |
| C25 | Removed process reconnects without restarting | Invalidate old admission/handles, quarantine caches and join as a fresh game member; unchanged boot id does not revive membership. |
| C26 | Process restarts before failure detection | New boot is not old authority. Fence old admission and perform new-member recovery, preserving backend voter state. |
| C27 | A stale process image/duplicate endpoint claims the old member id | Deny ordinary traffic and route only an authorized recovery path; never admit two instances under one game admission. |
| C28 | Late old snapshots/deltas/operations arrive after takeover | Reject obsolete ownership/recovery/session epochs. Admitted historical events use their explicit separate contract. |
| C29 | Returning local rows have larger ticks/values than survivors | No last-write-wins merge. The committed successor history/cut wins; keep old evidence only for explicit reconciliation. |
| C30 | Ownership changes while the returning node is catching up | Validate continuity or restart that slot from its current source. A delayed old baseline cannot overwrite the new assignment. |
| C31 | Catch-up is slower than ongoing writes or its history expires | Bounded restart/backpressure or failed admission; never mark missing ranges ready. Other zones continue running. |
| C32 | Returning node has the only usable old copy of a parked slot | Offer it as a quarantined candidate, validate a complete eligible cut/backend history, then recover through a new grant. No automatic self-promotion. |
| C33 | A successor/loss decision already committed before that old copy returned | Do not merge its tail or undo the decision. Retain evidence for explicit operator/application recovery only. |
| C34 | Schema/application/tick-duration configuration changed | Refuse incompatible rejoin/recovery; no hidden schema conversion, timer reinterpretation or behaviour hot swap. |
| C35 | Every process restarts with backend stores intact | Recover committed control/data history, directories and grants before gameplay; do not all bootstrap new roots/clusters. |
| C36 | Control quorum is permanently lost | Stay fenced until repaired, or operator-fence the old deployment and explicitly fork a new incarnation; never merge it back automatically. |

### Clients and obligations

| Case | Scenario | Required outcome |
| --- | --- | --- |
| C37 | Resuming session owns no entity or its record was not recovered | Use the separate compatible session recovery mechanism; a ticket/absorbed slot cannot fabricate session state. |
| C38 | A multi-session connection needs cross-server recovery | Explicitly unsupported until its group protocol exists; no silent split or permission aggregation. |
| C39 | Retained event/outbox/cursor is pending at failure/rejoin | Preserve its existing acknowledgement/retention contract; cache cleanup/disposal does not mean delivery or processing. |
| C40 | An ordinary/confirmed/durable command was in flight | Ordinary outcome may be lost/unconfirmed; durable keys query the ledger; no blanket retry of arbitrary handlers. |

## Implementation and verification gates

Phase 14 must prove committed fixed-voter control, fencing, conditional/idempotent removal
and crash-safe grant/handoff records before any automatic absorption. Phase 15 adds dynamic
admission/rejoin and correct voter reconfiguration; removing game work must not rewrite a
voter configuration. Phase 16 proves source eligibility, bounded multi-slot recovery,
replica resynchronization, parked state and client outcomes. Phase 16a adds prepared
cross-slot recovery. There is no supported shortcut in an earlier phase.

Test C01-C40 with virtual clocks, one-way links, loss/reorder, control/data faults,
capacity limits and source changes at every stage; then run the selected real backend/
isolated multi-zone suites. Check safety, explicit unavailable outcomes, bounded memory,
unrelated tick progress and recovered values/identities, not merely successful reconnect.
See [cluster recovery acceptance](Testing.md#cluster-removal-and-reconnection-acceptance).
The library/test harness do not exist yet; this document is not evidence that consensus
or failover has been implemented or verified.
