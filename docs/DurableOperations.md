# Durable operation outcomes

> **Status: plan.** Optional durability builds on [atomic state changes](Transactions.md).

Packet acknowledgement, application completion, and durable completion are different
events. A method can execute again after a crash, but its committed state changes must not
be applied twice. This plan promises **one committed managed-state outcome per admitted
request id**, not exactly-once execution of arbitrary Lua code.

## Guarantee levels

| Declaration | What success means | Failure boundary |
| --- | --- | --- |
| Ordinary operation | Delivery/execution on the current connection; no durable receipt | A disconnect may leave execution unknown. |
| `:confirmed()` | An application receipt is retained for retry in the live session | Receiver process loss or forgotten session state ends deduplication. No crash guarantee. |
| `:durable({ profile = "local" })` | Atomic state changes, result, and outbox are flushed to a recovery journal before success | Survives process restart with the same intact store, not loss of that store. |
| `:durable({ profile = "quorum" })` | The same record is committed to a durable majority of the slot's data group before success | Survives failures within the group's quorum model; no quorum means no new success. |

Durable operations imply `:atomic()` and a declared result schema. They are initially
server-run only. Client-run handlers may draw, play audio, or call arbitrary code and
cannot honestly offer the same atomic recovery contract.

Unconfigured or incapable storage makes schema/start validation fail with
`durability_unsupported`; it must never fall back to memory or periodic checkpoints.

## Request and receipt API

```lua
-- Demo declaration; Account and its fields belong to the game.
Account:operation("adjust")
    :runsOn("server")
    :from("controller")
    :param("amount", T.int32)
    :returns("balance", T.int32)
    :durable({ profile = "quorum" })

-- Proposed operation-object API; key is reused after timeout or reconnect.
Account.operations.adjust:request(account, {
    key = requestKey,
    observer = outcomeObserver, -- CompletionObserver subclass instance
}, amount)
```

The authenticated principal, its admitted request namespace, and a monotonic request number
form the key. It is not a connection id or an entity's local net id. A canonical payload
digest binds the key to its operation, stable target identity, schema version, and arguments.

| Response | Meaning |
| --- | --- |
| `pending` | Accepted, but not known committed. Query or retry the same key. |
| `committed(result, revision)` | Outcome durably recorded and locally applied. Do not submit a new key. |
| `rejected(code)` | A durable terminal rejection for this request, without state changes. |
| `unknown` | No terminal outcome can currently be proved; not success and not an abort. |
| `expired` | Outside the accepted retry window. Never execute it as a new request. |
| `key_conflict` | The same key was reused with a different payload. |

`server.requests:status(key)` and the corresponding client query retrieve the recorded
outcome after reconnect. Authorization is checked on queries; receipts cannot expose another
principal's data. Repeating an admitted request returns its recorded outcome, even if its
original target has since been despawned or ownership changed. New keys still need current
authorization and a live target.

The caller may persist outstanding keys through an injected `PendingRequestStore` before
sending when it needs to survive its own restart. An admission `Result` contains a handle;
only its terminal result states whether that client-side persistence completed. Sending is
deferred until the required completion, without blocking a thread.

## Commit path

```text
  request key + payload digest
              |
              v
  deduplicate / validate / stage handler
              |
              v
  +-----------------------------------------+
  | one atomic journal record               |
  | key + digest + write set + result        |
  | entity versions + outbox + owner epoch   |
  +--------------------+--------------------+
                       |
           local flush or data quorum commit
                       |
                       v
              apply committed revision
                       |
                       v
        application receipt + outbox dispatch
```

Admission reserves capacity for the entire record. A staged handler runs without external
effects; after sealing and revalidation, commit includes deduplication and state in the
same record. There is no interval where state changed but its receipt did not.

On restart, restore a checkpoint and replay committed journal records after its log index.
Records carry lengths, checksums, format/schema versions, and sequence numbers. Discard only
an incomplete uncommitted tail; corruption of a committed region fails recovery explicitly.
Apply is idempotent by committed index and entity revision. Replay does not invoke handlers,
gameplay hooks, or outbound effects again; restored state receives one recovery notification.

Environment roots and mutable members recover through the same declared-state records.
Keep content revision and required generated-member/tombstone state so replay cannot reset
doors or resurrect collected items by rerunning an import template. Referenced content needs
an explicit compatible retention/store policy for the recovery horizon; a journal is not
a backup of asset bytes. Native/STI resource reconstruction remains a separate capability
and cannot acquire durability from the receipt. Missing exact content or unsupported
reconstruction fails readiness rather than restoring pristine/latest content. See
[environment recovery](Maps.md#transfers-clustering-and-recovery).

If a crash occurred before commit, the same key may run a staged handler again. If it occurred
after commit but before the reply, recovery returns the saved result without reapplying the
mutation. A timeout does not establish which case occurred.

## Storage contract

R045-R050 in the [risk register](RiskResolutionPlan.md#transactions-and-durability) distinguish
end-to-end guarantees. Restart-safe clients require qualified pending-key persistence before
send and reconcile those keys before creating replacement actions. Without it, advertise
only in-process retry identity, not restart-safe user intent.

Qualify volatile, process-recovery and stronger durable profiles separately for each
backend/runtime/OS. Record append/barrier ordering, atomic publication, directory persistence,
torn writes, cancellation and actual storage failure domains. No generic `flush` result or
portable fallback upgrades that profile. Unsupported protection fails before admission.

`JournalStore` exposes async append, a durable completion barrier, ordered read, snapshot
installation, and prefix truncation. Completion means the claimed failure model is covered,
not merely that `write` returned. Work completes through `update`; the backend and any
worker must themselves be non-blocking, as specified in [Non-blocking execution](NonBlocking.md).

- A genuinely asynchronous native or host-supplied backend must document file and directory synchronization,
  atomic replacement, ordering, and torn-write handling on its target platform.
- A `love.filesystem` write/flush alone is not proof of power-loss durability. The bundled
  memory test store and portable save-file store are labelled volatile/process-recovery
  capabilities and cannot satisfy a stronger profile.
- A quorum group persists term/vote and log entries before acknowledging them. It uses
  Raft-style majority commit, leader recovery, snapshot catch-up, and joint configuration
  changes; see [Cluster membership](ClusterMembership.md#durable-agreement).
- A control witness stores metadata, not entity write sets. It cannot count toward a data
  durability quorum. Three data voters tolerate one unavailable data voter.
- All writers of a protected entity must use its journaled mutation gate, including systems
  and ownership changes. An immediate write cannot silently overwrite durable history.
  Fast, rollback-tolerant simulation belongs in separate entities or slots.

The source layout puts these adapters and orchestration in optional `durability/`.
The world consumes only a generic commit-gate interface and knows nothing about disks or
quorums.

## Bounded deduplication and retention

Bound outstanding requests and bytes per principal and globally. Use a sliding sequence
window per durable namespace: compact old receipts into a persisted rejection floor only
after acknowledged delivery or an advertised retention deadline. An old sequence below the
floor is rejected as `expired`, never treated as unseen. A new namespace requires a new
server-admitted token; client-selected namespaces cannot bypass the floor.

Checkpoint receipts, floors, namespace expiry, and outbox acknowledgements with the same
log boundary as state. Truncate the journal only after a replacement snapshot is durably
installed and required replicas have it. Storage pressure refuses new requests or reduces
admissions; it never evicts protection for live requests.

Compute truncation from the joint oldest live obligation: replacement state/receipt
boundary, namespace floors, outbox acknowledgements, prepared decisions, finalized
membership/exposure metadata and retained event processing cursors. Every consumer registers
its durable boundary; an unavailable boundary pins history rather than guessing completion.
Referenced content maintains corresponding asset-store pins. Install the complete
replacement durably and satisfy required replicas before releasing any dependent prefix.
Test compaction crashes while each obligation independently remains pinned (R049).

## External effects and the outbox

New protected effects require current enforceable authority at their recipient. Previously
committed intent instead carries its retained decision/intent proof and stable effect id;
member removal does not erase it or authorize a new effect (R053). Document which case
each provider supports. Unfenceable arbitrary effects cannot claim failover safety.

Commit external-effect intent with state, then deliver it at least once using an effect id
derived from the request and ordinal. Recipients that support idempotency persist that id
with their own result; retries then produce one observable effect. Without recipient
idempotency, duplicates remain possible. For non-idempotent APIs, expose reconciliation or
compensation rather than pretending to offer exactly once.

A baseline cannot recreate a payment, an email, or an arbitrary client event. Durable
outbox items therefore cannot be dropped by `overflow = "resync"` or coalesced with another
request. They remain pending within bounds; saturation rejects new work.

## Verification and availability

Crash-inject before/after append, durable completion, apply, receipt, effect send, and effect
acknowledgement. Verify one committed delta and one recorded result across every restart;
test key reuse, expiry floors, payload conflicts, journal corruption, and snapshot truncation.
For quorum mode, fail leaders and partition data voters without losing acknowledged records.

Durability costs disk barriers and possibly a network round trip. Group commit may amortize
them, but cannot send success early. Losing every durable copy, or deliberately restoring
an older store, loses the guarantee. No external service, snapshot, or library can recover
information that no surviving copy retained.
