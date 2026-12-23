# Resilience

> **Status: plan.** This document collects every failure the design is meant to survive and
> the mechanism that handles it. Thresholds are initial values.

A networked game fails in many small ways long before it fails in a big one: a stalled
frame, a flaky link, a handler that raises, a value that turns into NaN, a full disk. The
rule for all of them is the same:

> Every failure is **detected**, has a **bounded, defined response**, and is **reported**.
> Nothing fails silently, and nothing fails by taking the update loop down.

## Lines of defense

```text
   +---------------------------------------------------------------------------+
   | PREVENT    limits on everything, validation before state changes,         |
   |            non-finite and range guards, schema checks at freeze           |
   +---------------------------------------------------------------------------+
   | ABSORB     retransmission, re-dirtying, reordering, interpolation,        |
   |            stall tolerance, error isolation, overload control             |
   +---------------------------------------------------------------------------+
   | REPAIR     state audit and resync, re-baseline, reconnect and resume,     |
   |            cache verification, backup digests                             |
   +---------------------------------------------------------------------------+
   | RECOVER    checkpoints and warm restart, takeover by backup zones,        |
   |            rejoin as a new member                                         |
   +---------------------------------------------------------------------------+
   | REPORT     Result values, events, counters, health status, logs           |
   +---------------------------------------------------------------------------+
```

## Failure catalog

### Network path

| Failure | Detected by | Response | Document |
| --- | --- | --- | --- |
| Packet loss | Acknowledgement bitfield | Reliable messages are resent; lost state is re-marked and sent with current values | [Packet layer](PacketLayer.md), [Replication](Replication.md) |
| Reordering, duplication | Sequence numbers, message ids | Ordering buffers, duplicate filter | [Packet layer](PacketLayer.md) |
| Latency and jitter | Round-trip estimator | Adaptive retransmission timeout, adaptive interpolation delay, input buffer | [Replication](Replication.md) |
| Congestion | Rising loss and round-trip time | Send budget backs off; state is thinned before anything is queued | [Buffering](Buffering.md) |
| Path MTU smaller than expected | Large packets lost while small ones arrive | The connection lowers its datagram size and fragments more | below |
| Client address changes | Valid connection id from a new address | Path is re-validated with a challenge; the connection continues | [Session](Session.md#reconnecting) |
| Link lost for seconds | Idle timeout | Session is kept; the client reconnects with backoff and resumes from a baseline | [Session](Session.md#reconnecting) |
| Corrupted datagram | Integrity tag | Dropped and counted | [Packet layer](PacketLayer.md) |
| Socket error | Error from send or receive | Counted; the socket is reopened with backoff if it is unusable; connections survive because they are identified by connection id | below |
| The other side restarted and forgot the connection | Optional budgeted `Unknown` reply or idle timeout | Confirm an `Unknown` hint by a fresh handshake; if silent, reconnect on timeout | [Packet layer](PacketLayer.md#failure-handling) |
| The other side answers but is stuck | Its tick counter stops advancing | Treated as lost after `progressTimeout` | below |
| Receive buffer overflow during a long frame | Sequence gaps | Tolerated as loss; `ThreadedTransport` drains continuously | [Packet layer](PacketLayer.md#failure-handling) |
| Slow or failing name resolution | Deadline | Async resolver returns pending/failure without blocking; try returned addresses in order, or reject hostnames if unsupported | [Packet layer](PacketLayer.md#failure-handling) |
| UDP flood exceeds library capacity | Receive budgets, queue lag, host/upstream telemetry if available | Shed bounded work and mark degraded; upstream bandwidth or kernel queue loss requires external mitigation | [DDoS protection](DDoSProtection.md) |
| Cluster provider loses discovery, keys or credentials | Watch freshness, JWKS age, token/certificate expiry | Report degraded; reject new admissions when required trust is unavailable, close expired links and apply normal fencing. Never create a new cluster from an empty discovery list. | [Kubernetes provider](KubernetesCluster.md#rotation-and-outage-behavior) |

### The local process

| Failure | Detected by | Response |
| --- | --- | --- |
| Long frame (loading, garbage collection, a dragged window) | Frame delta above `stallThreshold` | Drain sockets before judging ordinary connection deadlines and compensate them locally; never extend ownership leases or dispatch application work before grant revalidation. |
| Clock jump | Negative or implausible delta | Clamped and counted; time never runs backwards |
| Operation handler raises | Error boundary | Ordinary calls retain earlier writes; atomic handlers discard staged managed changes. Report the failure; never imply arbitrary Lua effects were rolled back. |
| System raises | `pcall` around each system | The other systems and the tick continue; repeated failures are reported with the system's name |
| Configured root/mapping/system provisioning fails | Constructor validation or bounded startup handle | Keep gameplay admission closed; report the exact world/root/stage, clean staged ownership within bounds, and do not silently omit a configured world |
| Lifecycle hook raises | `pcall` around hooks | The entity still spawns or despawns; reported |
| Behaviour binding/activation or cleanup fails | Per-binding lifecycle boundary and owner validity | Report attachment/role/stage; revoke failed/ended owners even when cleanup raises. Preserve committed state, continue unrelated bindings and do not blindly retry each tick. Required startup activation failure blocks readiness. See [Behaviours](Behaviours.md). |
| Simulation slower than real time | Tick duration, dropped ticks | Overload control; see below |
| Memory growth | Pool and queue gauges | Every pool and queue is bounded; soak specs fail if a pool does not return to its baseline |
| Bad configuration | Validation in `start` | `start` returns a failed `Result` naming the option; nothing half-starts |
| A worker thread dies (socket I/O, telemetry export, name resolution) | The thread's error state, checked every update | Report and restart with backoff. Fall back to main-thread socket polling only after exclusive ownership is established; report a failed rebind. See [Threading and workers](Threading.md#threaded-transport). |
| Despawn or spawn during iteration | By construction | Despawns are deferred, spawns are appended; see [Entities](Entities.md#entity-lifetime-and-safe-handles) |
| Use of an entity after it is gone | Liveness check on the handle | Refused; a stale handle never touches another entity's data |

### Remote peers

| Failure | Detected by | Response |
| --- | --- | --- |
| Slow peer | Queue depth, budget below the state share | Fewer updates, then a smaller scope, then disconnect with `flood` |
| Many slow peers at once | Total queued bytes across all connections | The peers with the largest queues are resynced, then disconnected, until the total is under its limit |
| A burst of reliable calls to one peer | That peer's reliable queue is full | Per operation: coalesce, drop, or give the peer a new baseline; a peer is not disconnected for being sent too much; see [Operations](Operations.md#when-a-peer-cannot-take-more) |
| A call in flight when the link dropped | Missing application receipt | Confirmed calls retry only within the surviving session ledger. Durable requests query/retry the same key against the journaled outcome. Packet acknowledgements do not prove application commit. |
| A peer that never finishes joining | Stage deadline | Its slot is freed |
| A peer that holds net ids by not acknowledging despawns | Bound on quarantined ids | The peer is given a new baseline |
| Malformed input | Decoder result | Dropped; violation score; disconnect past a threshold |
| Peer stops acknowledging | Reliable window stays full | Disconnect with a reason instead of unbounded queueing |
| Reconnect storm | Join rate | Admission rate limit; clients back off with jitter; baselines share a bandwidth budget |
| Version skew | Handshake version range and capability flags | The newest protocol both sides support is used; otherwise a clear `version` rejection |
| Stale schema cache | Schema hash | The manifest is downloaded again |
| Many reachable attackers send valid expensive calls | Per-principal/operation/global work and fan-out budgets | Refuse/defer bounded work and schedule admitted peers fairly after verification; never silently downgrade durable safety. |

### State

| Failure | Detected by | Response |
| --- | --- | --- |
| Mirror differs from the server | State audit | The affected entities are sent in full; repeated mismatch triggers a new baseline |
| State packets arrive out of order | Per-attribute staleness | Attributes not superseded by a newer packet are applied; nothing the server believes delivered is dropped |
| One entity cannot be encoded or applied | Error from its codec or validation | That entity is skipped and reported; the packet and the tick continue |
| Text that is not valid UTF-8 | Decoder | The message is rejected; invalid text never reaches code that draws it |
| A symbol the receiver has not learned yet | Per-peer acknowledgement of definitions | The string is sent inline until the definition is acknowledged |
| Net id reused after a restart or restore | World epoch in the baseline | Mirrors match only on id, generation, class, and spawn tick |
| Update for an unknown entity | Applier | Ignored and counted; a streak triggers a resync |
| NaN or infinity written to an attribute | Setter guard | The write is rejected and reported; replicated state never contains a non-finite number |
| Value outside its wire range | Codec validation | Rejected or clamped according to the type's declared policy, and counted |
| Reference to a missing entity | Lazy resolution | Resolves when the target appears; nil meanwhile |
| Parent cycle or runaway hierarchy | Check on set and on receive | Rejected; see [Transforms](Transforms.md) |
| World transfer interrupted before commit | Transfer reservation/result | Release staged changes and retain source membership; report failure. |
| Client switch fails after membership commit | Transition epoch and baseline status | Keep authoritative destination; reject old-world inputs and retry/resume or report failure. |
| All-world server replica falls behind | Per-slot watermark, capacity and baseline checks | Mark syncing/degraded, catch up or rebaseline; reject/remove a server that cannot fit all replicas. |
| Runaway spawning | World limits | `spawn` returns nil and a reason past the entity limit |

### Storage

| Failure | Detected by | Response |
| --- | --- | --- |
| Torn write (crash while saving) | Checksum and length in every stored file | Files are written to a temporary name and renamed; an invalid file is ignored and the previous generation is used |
| Corrupted schema or file cache | Hash check when read | The entry is discarded and fetched again |
| Disk full | Write error | The transfer or checkpoint fails with a `Result`; the game keeps running |
| Interrupted download | Bounded verified prefix or piece map | Revalidate cached data and authorization, resume missing ranges, and verify complete content; see [File transfer](FileTransfer.md) |
| One corrupted piece of a large download | Piece hash | Only that piece is requested again |
| An offered file changed on disk | Hash of the bytes read | The offer is withdrawn and reported |
| Crash after changing critical state but before replying | Durable request log | Recover state and receipt from the same commit; retry returns the saved result, not a second mutation. |
| Durable log or quorum unavailable | Commit-gate result | Refuse new protected work or return pending/unavailable. Never downgrade to memory or discard a prepared record. |
| Durable log corruption | Checksum and sequence checks | Stop recovery of the protected state and repair from a valid replica; do not silently restore an older committed history. |

### The client

| Failure | Detected by | Response |
| --- | --- | --- |
| Server unreachable at start | Connect deadline | Retried with backoff over every known endpoint; the game gets a reason and whether a retry is coming |
| A rejection that will not change (`version`, `banned`, `auth`) | Reason class | No automatic retry |
| Server reachable but frozen | Server tick stops advancing | Treated as a lost link: reconnect or fallback endpoints |
| The client was suspended | Frame delta | Old interpolation samples are discarded; the session resumes if it was lost meanwhile |
| Hostile or buggy server input | Decoders, limits, validation | Never raises; counted; the client leaves a server that keeps sending garbage |
| Time synchronization samples stop | Sample age | The last good offset is kept; the render tick never runs backwards |
| A required join/world-switch file cannot be loaded | Asset-stage result/deadline | Fail the join/transition explicitly under its contract; never report readiness or restore old-world access after a committed switch |
| One environment's optional content/presenter fails | Per-instance resource handle and root/revision checks | Report the affected entity/revision, cancel stale loads and apply the game's bounded retry/input-gating policy; do not reset World or disconnect unrelated sessions automatically |
| A redirect leads nowhere | Connect deadline | The client returns to the server that sent it |

### The server process

| Failure | Detected by | Response |
| --- | --- | --- |
| Planned shutdown | `server:stop()` | Begin an async drain and report completed or unresolved notifications, queues, leave and configured checkpoint via its handle |
| Crash of a standalone server | Supervisor outside the library restarts it | Warm restart from the newest valid checkpoint; clients resume with their tickets |
| A Lua error escapes to the host's error handler | The LÖVE adapter's hook | Best-effort non-blocking last-gasp notification; process exit can prevent delivery |
| Server process hangs | Clients and zones see its tick stop | Clients reconnect or use fallback endpoints; a cluster takes over |
| Crash of a clustered zone | Progress suspicion/recheck, then backend-committed exact-admission removal | Recover whole slots only after separate fencing/source/capacity/grant gates; see [Cluster recovery](ClusterRecovery.md). |
| Zone isolated from the cluster | Lease expiry | The zone fences itself; see [Cluster membership](ClusterMembership.md#leases-and-fencing) |
| Zone restarts before its failure was noticed | Boot id in heartbeats | Treated as failed; the new process joins as a new member |
| Coordinator fails in the middle of a change | Durable consensus log | Recover the committed prefix under the backend's election rules; a remembered uncommitted proposal alone is not a decision. |
| New manager fails right after a handoff | Committed handoff/grant and recovery records | Recover the actual decision, prove source eligibility and fence again before any newer grant; retained old data does not automatically restore old authority. |
| A takeover would overload the survivors | Capacity guard | Slots are parked on their backups, intact, until a zone has room |
| The control quorum is gone for good | Operator | Repair it, or physically/operator-fence the old deployment and explicitly fork a new cluster incarnation. No automatic history merge or invented old durable outcomes. |
| Removed zone returns with stale state | Admission/boot identity and committed directory | Quarantine it, pull authoritative all-world baselines/catch-up, then prove readiness; no stale upload, cache wipe of durable obligations or automatic failback. |
| No eligible ordinary recovery source exists | Source/profile validation | Park by default. Explicit authorized loss admission, not timeout, is required for irreversible empty recovery. |
| Slow or broken backup zone | Batch lag, slot digest | Replaced as a backup and re-baselined |
| Failure between prepare and cross-slot apply | Durable decision and participant data logs | Recover the single commit/abort decision and apply idempotently; keep prepared state reserved while the decision cannot be proved. |
| Slow event listener or lost replay cursor | EventHub limits and retained sequence floor | Isolate listener errors, bound dispatch, and report replay gaps; a baseline is not proof of event processing. |

## Mechanisms

### Stronger state and event contracts

The three remaining weak points have explicit opt-in solutions:

| Weak point | Planned solution | Boundary |
| --- | --- | --- |
| A raising handler leaves partial writes | [Atomic mutation scopes](Transactions.md) stage managed state and outbound intent | Plain Lua fields, direct I/O, and post-commit hooks are not rolled back. |
| A retry after crash/takeover repeats a critical change | [Durable request outcomes](DurableOperations.md) commit state, receipt, result, and outbox together | Requires capable persistent storage; quorum mode requires data voters, not just witnesses. |
| Different slots retain different halves of a critical operation | [Recoverable cross-slot transactions](ClusterTransactions.md) durably prepare participants and commit one decision | May block during quorum loss; ordinary ghost reads remain eventual. |

[Typed events](Events.md) reuse these boundaries: a local atomic abort emits no event, and
durable publication records event intent with state. Listener invocation is not itself a
distributed transaction; durable consumers deduplicate event ids with their own mutation.

The diagnostic event journal below is not the durable recovery log. It may drop old entries
and cannot prove a request committed or safely authorize replay.

### Stall tolerance

The game update runs on one thread, so a long frame is normal: loading a map, a collection
cycle, or the user dragging the window on Windows. A stall must not look like every peer
timing out at once.

- Each `update` receives before it judges. Packets that arrived during the stall are read
  first.
- If the frame delta exceeds `stallThreshold`, ordinary remote connection deadlines
  (idle timeout, retransmission, session timeout) may be compensated by the stall.
  Never extend ownership leases, manufacture fresh progress evidence, or reuse this
  compensation for membership/removal/fencing proofs.
- The fixed-tick accumulator is capped, so the simulation does not try to replay the stall.
- With `ThreadedTransport`, the socket thread can receive and send already queued datagrams
  while the main thread is busy, within finite channel limits. It does not generate
  acknowledgements or keep-alives; a remote peer can still time out during a stall.
- In a cluster an uncertain pause can mean the zone has been replaced. Revalidate current
  grants and missed committed barriers before buffered application dispatch, gameplay
  ticks, authoritative flushes or behaviour/native activation. Membership alone is not
  enough; control/recovery I/O can continue while gameplay remains fenced.

### Liveness means progress

Stall tolerance must not hide a server that is really stuck. Socket traffic, including
datagrams queued before a stall, does not prove that the simulation is progressing.

- Every keep-alive carries the sender's last completed tick.
- A client connection whose remote tick stops for `progressTimeout` may reconnect/fail over
  under its session contract. Cluster `failureTimeout` produces suspicion and recheck;
  only control consensus removes a member, and takeover has separate safe-grant/data gates.
- Short stalls are forgiven, long ones are not: `progressTimeout` is the line between them.

### Last-gasp notification

A process often knows it is going down: an uncaught error reaches the host's error handler,
or the user closes the window. Waiting for everyone else's timeouts wastes seconds that
players notice. Under LÖVE the adapter hooks the error handler and the quit event, and
before the process ends it attempts, without waiting:

1. sends `Disconnect` to every client with a reason and, where known, a redirect or fallback
   endpoints, so they reconnect at once;
2. in a cluster, abdicates on every zone link, so takeover starts without waiting for the
   failure timeout; see [Cluster membership](ClusterMembership.md#what-counts-as-alive);
3. submits the event journal to an available async storage backend.

These are best effort: if the host exits or stops updates, queued sends and storage may
never complete. It does not write a checkpoint from the error handler, because the world's
state is suspect at that point. The last completed regular checkpoint is the one to trust.

### Event journal

A bounded in-memory ring records significant server/client diagnostics: connects,
disconnects, violations, resyncs, load changes, safe contained-error origins, views,
handoffs, takeovers and checkpoints. Use the same sanitized canonical record policy as
[Logging](Logging.md), with optional bounded safe stack locations rather than arbitrary
exception text. `server:journal()` exposes bounded snapshots with retention gaps; it is
independent of export level/destination filters and remains available without exporters.
Last-gasp submission and OTLP export are explicit best effort, not duplicate automatic
publication, durable delivery, or the consensus/event recovery log.

### Clock guard

All deadline/authority timing requires a qualified monotonic `Clock`, not a wall-clock
fallback. The implemented `GuardedClock` latches malformed or regressing observations as
explicit failures and never clamps or silently restores confidence. Forward observations
remain authoritative for timer expiry; bounded dispatch/catch-up controls the resulting
work instead of extending deadlines. Native clock/OS suspension and drift assumptions need
feature-local qualification before leases or protected work. See the implemented boundary
and provider limits in [Non-blocking execution](NonBlocking.md#implemented-clock-boundary).

### Error isolation

Game code runs inside the library's loop, so its errors are contained at fixed boundaries:
each operation handler, each system, each lifecycle hook, each event listener. An error
stops that one call. Report origin/stage/type/reason through the local `error` event,
its component-owned logger and a counter. Optional stack locations are bounded/sanitized;
never serialize the arbitrary exception object/text into exported records. Logging failures
use out-of-band status, not recursive error logs, and do not undo gameplay or fence authority.
The error is not swallowed and does not stop unrelated tick/packet work.

Behaviour lifecycle/state reactions use those same explicit boundaries, not a blanket
catch around arbitrary local methods. Delegated action errors belong to their enclosing
handler/system/listener. State-reaction failure does not replay the failed invocation or
discard unrelated pending masks. Read-only presentation views, activation generations and
current authority checks prevent failed cleanup/late completions from reviving old work.

### Value guards

| Guard | Where |
| --- | --- |
| Finite numbers only | Attribute setters, operation arguments, transform setters |
| Range and type | Codec validation before a value is queued |
| Lengths and counts | Checked against the type and `Limits` before memory is reserved |
| Entity references | Generation checked on resolve |

### State audit and resync

The convergence property says mirrors become correct. The audit checks that they did, and
repairs them when a bug or corruption breaks the promise.

```text
   Server                                              Client
     |                                                   |
     |  pick a few views with nothing pending            |
     |  and nothing unacknowledged                       |
     |-- Audit(entity ids, digest of their state) ------>|  digest of the same
     |                                                   |  entities in the mirror
     |<-- AuditResult(ids that differ) ------------------|
     |                                                   |
     |== full state of those entities ==================>|  repaired
     |                                                   |
     |  repeated mismatch, or the applier gave up:       |
     |<-- ResyncRequest ---------------------------------|
     |== new baseline ==================================>|  mirrors reconciled in place
```

- Only views the server believes are fully acknowledged are audited, so a difference is a
  real divergence and not an update still in flight.
- Viewport-throttled changes remain pending until sent and are not audited as if the mirror
  already had the latest value. Compare a stable acknowledged revision, or defer the audit
  when it cannot be compared consistently; do not trigger resync merely for scheduled lag.
- Digests use the profile-independent canonical representation of authorized state, not
  per-connection frame bytes or raw Lua numbers. Comparable references use stable identities
  known to both sides; do not hash a local wire handle as global identity. See
  [Codec](Codec.md#canonical-encoding).
- The audit is a trickle: a handful of entities per second per peer, off by default in
  release builds or set to a low rate.
- `client:resync()` requests a new baseline explicitly. It is cheaper than a reconnect and
  keeps the session.
- The same idea protects backup replicas between zones, with a per-slot digest; see
  [Cluster failover](ClusterFailover.md#backup-replication).

### Overload control

When a server cannot keep up, it degrades in a fixed order instead of collapsing.

```text
   load rises                                                       load falls
       |                                                                ^
       v                                                                |
   +------------------------------------------------------------------------+
   | 0  normal     full send rate, full scope                               |
   +------------------------------------------------------------------------+
   | 1  thin       lower send rate for low-priority classes;                |
   |               file transfers paused                                    |
   +------------------------------------------------------------------------+
   | 2  narrow     smaller scope radius and entity caps per peer            |
   +------------------------------------------------------------------------+
   | 3  hold       new joins refused with "busy"; uploads refused           |
   +------------------------------------------------------------------------+
   | 4  protect    catch-up ticks dropped; health reports "overloaded";     |
   |               in a cluster, the rebalancer moves slots away            |
   +------------------------------------------------------------------------+
```

- The level follows measured tick duration against the tick budget, with hysteresis: it
  rises quickly and falls only after sustained recovery.
- Never weaken validation, committed durable safety, or reliable-delivery semantics.
  Acknowledgements, keep-alives and backups have reserved but finite budgets; if resources
  or network capacity are exhausted, they can be delayed/lost and health reports degradation.
  Never promise capacity or availability under an unbounded flood.
- The current level is an event, a gauge, and part of `server:health()`.

### Checkpoints and warm restart

A checkpoint is a full capture of the world written to a `SnapshotStore`. It is optional and
serves three purposes: restarting a crashed standalone server, restoring a cluster slot that
lost every replica, and moving a world between runs.

```text
   Server                                              Client
     |  every checkpoint interval:                       |
     |  capture -> temporary file -> rename              |
     |  keep the last N generations                      |
     X  crash                                            |  no packets: reconnecting,
     |                                                   |  mirrors kept
     |  restart                                          |
     |  load newest checkpoint that passes its checksum  |
     |  world restored at tick T                         |
     |<-- hello(resume ticket) --------------------------|
     |  ticket verified with the persistent server       |
     |  secret; owned entities found by owner id         |
     |== baseline ======================================>|  mirrors reconciled in place
```

| Aspect | Design |
| --- | --- |
| Contents | Every entity and attribute including `server` audience, owners, parents, the tick, and the schema hash |
| Consistency | Pin a tick-boundary revision using bounded copy-on-write or equivalent versioned staging; capture, encode, compress and write incrementally. Capacity exhaustion fails explicitly. Never publish a mixed snapshot or claim a hard frame-time guarantee. |
| World epoch | Every start and every restore begins a new epoch, and on restore the generation of every free net id is advanced. A client that resumes after a restore can never confuse an entity created after the checkpoint with one it remembers from before. |
| Restore | A checkpoint is decoded and validated completely before the world changes. If the newest generation is unusable, the previous one is tried. |
| Compatibility | A checkpoint is restored only under the schema hash that wrote it, or through a game-supplied migration strategy object |
| Sessions | Signed resume tickets can restore the ordinary session without a stored session table. Configured game-defined session state additionally requires a compatible recovered record; a ticket alone cannot restore its values. See [Session state](SessionState.md#lifetime-and-persistence). |
| Loss | State since the last checkpoint, and everything attributes do not carry |
| Stores | `MemorySnapshotStore` for tests; `LoveSnapshotStore` requires a compatible async storage adapter under LÖVE. |

With optional durability, a recovery snapshot also carries its committed log index, receipt
ledger and rejection floors, outbox state, and any prepared reservations. Replay the log
after that index before accepting requests. A plain attribute checkpoint cannot restore a
strict slot. Protect log truncation with the storage barrier described in
[Durable operations](DurableOperations.md#storage-contract).

Restarting the process is the job of whatever runs the server. The library makes the restart
quick and makes clients come back by themselves.

### Graceful shutdown

`server:stop(reason, { drain = seconds, redirect = address })` returns an admission result
with a lifecycle handle. While the host continues calling `server:update(dt)`, the state
machine:

1. Stops accepting joins and reports `draining` health.
2. Tells clients, with a reason and optionally a redirect target or fallback endpoints.
3. Flushes reliable queues, bounded by the drain time.
4. In a cluster, hands off every managed entity and leaves.
5. Writes a final checkpoint if a store is configured, then closes the transport.

The handle reports completion or an explicit failure. If safety prerequisites cannot be
met by the deadline, it reports the unresolved drain and retains required fencing and
durable state; it does not claim a safe leave or silently discard committed work.

### Health

`server:health()` returns a status and its reasons, for monitoring and for whatever
supervises the process.

| Status | Meaning |
| --- | --- |
| `ok` | Within budget |
| `degraded` | Overload level 1 to 3, a failing exporter or store, or a cluster below its backup count |
| `overloaded` | Overload level 4 |
| `draining` | Shutting down |
| `fenced` | Cut off from its cluster |

The same status is exported as a gauge; see [Telemetry](Telemetry.md).

`client:health()` is a local observation with bounded reasons: `idle` before connecting
or after an intentional disconnect; `connecting` during initial connection, negotiation,
download or join; `ok` while joined with no known degradation; `degraded` while
reconnecting or joined with a locally detected problem; and `disconnected` after an
unexpected failure with no retry in progress. It does not assert that a remote server is
healthy or reachable. Update these observations in the client owner flow, not on scrape.
Export one-hot status and client state separately; an unavailable or stale snapshot must
not continue to present an old `ok` as current. See [Prometheus](Prometheus.md).

### Path and socket recovery

- **Datagram size.** If large packets keep being lost while small ones are acknowledged, the
  connection steps its maximum datagram size down and probes upward again later.
- **Socket errors.** Send and receive errors are classified. Errors that only reflect one
  unreachable peer are counted and ignored. If the socket itself is unusable, the transport
  reopens it with backoff; peers continue because connections are keyed by connection id.
- **Handshake secrets.** The cookie secret rotates on a timer and the previous one stays
  valid for one period, so rotation never rejects a handshake in progress.

### Compatibility

- The handshake carries a protocol version **range** and a set of capability flags. Two
  builds talk using the newest version and the capabilities both support.
- Manifest-driven encoding does not prove application compatibility. Strict binding is the
  default in every build; lenient mode is explicit development-only. Schema/application
  rollout must pass compatibility preflight; see [Schema](Schema.md#evolution-and-versioning).
- Checkpoints, caches, and manifests carry their own format version and are ignored, not
  misread, when it is unknown.

### Fault injection

Every mechanism above is tested by causing the failure on purpose; see
[Testing](Testing.md#fault-injection). A defense without a test that triggers it is treated
as not implemented.

## Risk-resolution operating limits

The [resolution plan](RiskResolutionPlan.md) retains several explicit unavailable outcomes:
capture capacity failure (R015), prepared records without a decision (R047), parked slots
without a safe cut/capacity (R059), unknown all-world ranges (R065), and disaster histories
requiring operator fencing (R070). Bounded threads/queues do not guarantee gameplay liveness.

Health reports the age/watermark of the last usable capture, not just an active capture job.
Aborted captures release pinned versions within their bounded cleanup lifecycle. Critical
apply faults fence the affected state and expose the required recovery source; an ordinary
standalone world without such a source cannot pretend it rolled back successfully.

Before cluster release, rehearse a runbook recording old-deployment fencing, chosen source
cut, new incarnation where required, unresolved receipt/outbox decisions and stale-client
rejection. Prefer supported history-preserving backend repair. No log, timeout or operator
button substitutes for proof of authority or a missing committed data history.

## Not handled

- Restarting a crashed process. That belongs to the host (a service manager, a container
  runtime, a launcher script).
- Losing a majority of a cluster at once is not recovered automatically. The survivors fence
  themselves; an operator either restores the missing zones or uses `forceBootstrap`.
- A hostile zone inside a cluster. Zones trust each other; see [Security](Security.md).
- Bugs in game rules. Atomic scopes can undo uncommitted managed changes, not decide what
  the game meant or undo arbitrary external I/O. Irreversible effects need recipient
  idempotency, reconciliation, or compensation.
