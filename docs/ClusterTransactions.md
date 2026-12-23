# Recoverable cross-slot transactions

> **Status: plan.** Optional strict transactions depend on
> [durable operation outcomes](DurableOperations.md) and durable cluster agreement.

Co-locating related entities remains the cheapest solution. When a critical change really
spans slots, this protocol prevents one slot keeping a debit while another loses its credit.
It uses two-phase commit with a quorum-replicated decision record, not best-effort remote
method calls. It does not impose a cluster-wide simulation tick or make every ghost strongly
consistent.

## Placement in the stack

```text
  game operation
        |
        v
  +------------------------+
  | TransactionCoordinator |
  +------+----------+------+
         |          |
         v          v
  +------------+  +----------------------+
  | control log|  | participant managers|
  | decisions  |  | staged write sets   |
  | membership |  | reservations        |
  +------------+  +----------+-----------+
                            |
                            v
                 +----------------------+
                 | slot data quorums    |
                 | prepared + committed |
                 +----------------------+
```

The control log records decisions and participant configuration epochs. Each participant's
data group durably retains its proposed state. Witnesses in the control group cannot replace
data replicas. General all-world replicas are never participants or recovery sources unless
they also meet the explicit strict-data-voter eligibility requirements.

## API and admission

`server.transactions:begin({ key, command, participants, deadline }, observer)` returns a request
handle, not a synchronous success. `participants` is a bounded explicit set of stable entity
or slot identities. `command` is a `TransactionCommand` subclass instance containing
bounded schema-validated input whose canonical digest binds the key; `observer` is an
optional `CompletionObserver` instance. Admission checks input before executing the command.
First fetch committed
versions of the explicitly declared entities asynchronously, then invoke the non-yielding
command's `execute(tx)` method with those values through `tx:read`. It declares predicates, writes, and
outbox intent using `tx:expect`, `tx:set`, and `tx:emit`; it does not mutate remote ghosts.
Undeclared reads fail rather than yielding or silently rerunning a command. Validate every
read version again at prepare. Initial support covers explicit entity reads, not range
queries or absence predicates that would require index/range reservations.

Only journal-protected slots with healthy data quorums can participate. Otherwise return
`consistency_unavailable` before executing work. The same key and payload-digest rules as
durable operations apply. Default limits cover participants, entities, bytes, reservations,
age, and concurrent transactions; large batches must be split explicitly.

For a multi-world group move, the participant write-set supports world membership removal
and insertion, destination placement, and related links, not just attribute `tx:set`.
Every relevant slot and the controlled session gate are declared participants; membership
revisions and client exposure barriers follow [Worlds](Worlds.md#replica-exposure-barrier).
No participant treats an eventual all-world replica as an authority.

## Protocol

```text
  Coordinator              Control quorum             Slot A and Slot B
       |                         |                            |
       |-- Begin(id, set, hash) ->|  durable admission          |
       |<-- committed ----------|                            |
       |-- Prepare(id, versions, writes) -------------------->|
       |                         |             validate, reserve,
       |                         |             persist in data quorum
       |<-- Prepared(certificate) ---------------------------|
       |-- Decide(COMMIT, certificates) ->|                  |
       |<-- committed --------------------|                  |
       |-- Apply(id, decision index) ------------------------>|
       |<-- Applied(id, revision) ----------------------------|
       |-- Complete(result) ---->|                            |
       |<-- committed ----------|                            |
       v
  return committed receipt
```

1. **Begin.** Record the id, request digest, participants, configurations, and recovery
   deadline before sending prepare. Admission reserves decision-log space as well.
2. **Prepare.** Each manager reads current committed versions, validates predicates,
   authorization and its ownership token, and stages one atomic write set. It reserves
   touched entities (including reads) so neither simulation setters nor another transaction
   can invalidate that set. Persist the write set, result fragment, and reservation on its
   data quorum before returning a certificate bound to the transaction digest and log index.
3. **Decide.** All certificates allow the control state machine to commit exactly one
   `COMMIT`; any rejection permits `ABORT`. An abort is also logged, not inferred from silence.
   Both decisions are conditional on no prior terminal decision for this id.
4. **Apply.** Participants verify the committed decision, durably record it, apply the
   staged revision idempotently, and release reservations. Abort discards the staged data.
5. **Complete.** Return the stored result only after every participant has reported apply.
   Until then, a status query returns `committing`, not failure or a second opportunity to
   execute. Hook and outbox delivery follow the same post-commit rules as local transactions.

Participants process each reservation attempt without waiting on other entity locks; a
conflict votes no. The coordinator aborts, releases successful reservations, and offers a
bounded jittered retry under the same business request key with a distinct internal attempt.
Never leave ordinary systems blocked inside Lua while awaiting a remote response.

## Recovery and failure matrix

[Member removal/reconnection](ClusterRecovery.md) changes neither a participant's prepared
reservation nor its required decision proof. Quarantined returning records are offered to
the proper backend recovery path, never merged as newer world rows. Control removal cannot
shrink data quorums, implicitly abort prepared work or authorize an older ordinary cut.

| Failure | Required response |
| --- | --- |
| Coordinator dies before a decision | A replacement reads the control record. It can obtain missing certificates or durably decide abort after the deadline, provided no commit exists. |
| Coordinator dies after commit | A replacement retransmits that decision; it must never abort or rerun the business operation. |
| Participant dies after preparing | Its promoted manager reconstructs the staged write set and reservations from the certified data log, then queries the decision. |
| Commit exists but one participant is unavailable | The transaction remains `committing`; affected strong reads return `unavailable` or a bounded pending handle, never block the caller. Healthy unrelated entities continue. |
| Deadline expires at a participant | Ask the control quorum for a decision. A timeout alone cannot release prepared state or decide abort. |
| Decision quorum is unavailable | Prepared entities remain reserved. Two-phase commit may be unavailable indefinitely; availability is sacrificed for atomicity, not thread responsiveness. |
| Handoff or rebalance touches reserved entities | Finish the transaction first, or durably transfer its records and reservations before granting a new ownership epoch. |
| A stale manager returns | Reject its writes and certificates using the committed ownership epoch and data-log term. It cannot complete a new prepare. |
| One participant loses all durable data copies | Mark the transaction unavailable and require repair. Never pair a committed sibling with an older ordinary checkpoint and call that successful recovery. |

A durable control state machine and its retention rules are prerequisites, not optional
optimizations; see [durable agreement](ClusterMembership.md#durable-agreement).

## Isolation and visible state

Prepared admission charges entities (including reads), bytes and decision-log reservations
per principal and globally (R047). Decision-quorum loss can pin them indefinitely; status
and authenticated repair identify the blocker. No force-unlock timeout or implicit rerun
is supported, and unrelated volatile simulation should not share those records.

Prepared reservations plus version validation give serializable managed-state transactions
for their declared participants. All mutation paths on those entities must respect them.
Cross-slot reads requiring that guarantee use `server.transactions:read(...)`, which checks
the decision barrier and committed versions. Reading arbitrary ghosts is still eventual.

Different managers cannot expose an update at literally the same instant over a network.
Before all participants apply, ordinary ghost readers may temporarily see different
versions. Strong readers see a consistent result or `unavailable`, never a partial success.

Client replication envelopes carry a transaction id, participant revision vector, and a
completion marker. A client buffers a visible subset until all of that subset and the marker
arrive, then applies it as one presentation batch. The marker lists only authorized,
in-scope participants; it never reveals hidden entities. If capacity, scope, or timeout
prevents assembly, request a consistent baseline. No promise of simultaneous visibility
across different clients is made.

Bind each subset/marker to its session slot, world/switch epoch, entity incarnation and
exposure revisions (R048). Revocation, scope withdrawal or world switch invalidates obsolete
staging before exposure; late markers cannot restore it. Rebuild through a complete
authorized consistent baseline when continuity is lost. No hidden participant count or
identity may leak through the completion marker.

Ownership/visibility changes require the supported exposure participant: close required
serving gates during preparation, include the visibility decision in the compatible control
commit, then install/open only its coherent revision. If the selected profile cannot
coordinate this, reject before prepare rather than publish an independent privacy change.

No whole-slot rollback is used to undo a partially committed transaction. That could erase
unrelated acknowledged work. Recovery replays decisions and preserves monotonic committed
indexes.

## Agreement and authority prerequisites

- Use the committed control log for membership, transaction decisions, and ownership grants.
  Reconfiguration uses joint old/new majorities. Arbitrary majority acknowledgements of
  unrelated proposals are not sufficient.
- A slot's strict data log has its own quorum and configuration epoch. A new backup is a
  learner until it has the complete committed and prepared state. Membership voters and
  data voters are different roles.
- Ownership grants carry `(cluster incarnation, slot, ownership epoch)` fencing tokens.
  Persist token checks at data logs and external-effect recipients, not just at receivers
  of ordinary state packets. Check ownership before apply and before exposing success.
- A failure timeout is suspicion, not proof that the old manager stopped. Reassignment must
  follow a committed revocation/release or a conservatively expired exclusive lease with
  documented clock-drift and pause assumptions. Ordinary heartbeats do not renew ownership.
- `forceBootstrap` creates a new cluster incarnation and explicit disaster-recovery fork.
  It cannot preserve unknown outcomes from a lost quorum or authorize retries in the old
  namespace. Require physical/operator fencing of the previous deployment first.

## Verification and rollout

Model-check small transaction and reconfiguration state machines, then run seeded failures
at every prepare/decision/apply boundary. Assert conservation (for demo transfers), no partial
terminal outcome, durable deduplication, reservation recovery, and rejection of stale epochs.
Include coordinator replacement, data and control quorum loss independently, moving a slot
while prepared, and clients changing scope mid-commit.

Ship local atomic handlers first, durable single-slot requests second, and cross-slot
transactions last. Ordinary low-latency simulation and standalone servers remain supported
without this optional machinery. High-value external work uses an idempotent outbox or a
durable saga with explicit compensations; an irreversible third-party action cannot be made
atomic by putting it inside a command method.
