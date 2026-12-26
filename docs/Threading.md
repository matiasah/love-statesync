# Threading and worker plan

> **Status: plan.** The threaded transport and worker runtime described here are not
> implemented. This is an implementation and
> verification plan, not a claim that threading improves performance or prevents attacks.

Use the single-threaded implementation as the baseline. Add a small number of
purpose-specific workers only where they improve measured responsiveness or isolate
bounded computation and non-blocking I/O. A worker cannot wrap blocking work. Do not
create a thread per connection. LÖVE threads have separate Lua
states and communicate through channels; a standalone plain LuaJIT server must remain
usable without LÖVE or its threads.

## Ownership and data flow

Optional native physics worlds and bodies remain in their simulation owner's Lua state.
Generic socket, storage and telemetry workers cannot access or step them; separate zone
owners must follow cluster ownership and fencing. See [Physics](Physics.md).

```text
 Main Lua state                         Optional worker Lua states
 +-----------------------------+        +----------------------------+
 | update: sessions, protocol  |        | socket I/O                 |
 | worlds, systems, handlers   |<------>| bounded datagram channels  |
 | replication and state       |        +----------------------------+
 |                             |
 | immutable job input         |        +----------------------------+
 | apply validated result      |<------>| DNS / export / storage /   |
 +-----------------------------+        | optional pure computation  |
                                        +----------------------------+
```

Each server, client, or zone owns its state in one Lua state. World and entity mutation,
including attribute validation, change masks, lifecycle hooks, systems and operation
handlers, remains in that owner's update flow. Connection protocol state, including
acknowledgements, retransmissions and keep-alives, also stays there. Workers do not call
game handlers or retain live entity, world, session or connection objects.

Inputs passed to workers are bounded, self-contained messages or immutable snapshots, not
shared mutable Lua tables or FFI pointers. Account for serialization, copies, channel
memory and snapshot creation in performance measurements. A plain LuaJIT deployment
uses non-threaded paths or explicitly supplied compatible services. Every worker and
channel must satisfy [Non-blocking execution](NonBlocking.md), including shutdown.

## Candidate work

| Work | Worker responsibility | Owner responsibility and limit |
| --- | --- | --- |
| Socket I/O | Own the endpoint socket; receive and send datagrams. | The endpoint handles admission and all protocol state. A worker cannot guarantee delivery during a stall or flood. |
| DNS | Drive an injected asynchronous resolver, never synchronous DNS even in a worker. | Enforce a deadline and report failure; numeric IPs need no resolver. Reject hostnames explicitly if no compatible resolver is configured. |
| Telemetry export | Send bounded batches to a collector. | Bound pending bytes and export rate; count dropped telemetry and report failures. |
| Prometheus scrape host | Own the optional HTTP listener and serve immutable per-server/client snapshots. | Owners publish complete bounded snapshots; other Lua states use explicit bridges, not shared live objects. Enforce freshness, lifecycle generations and connection-detail limits; see [Prometheus](Prometheus.md#collection-http-and-lifecycle). |
| Checkpoints and storage | Incrementally encode/compress captured state or submit work to a genuinely async storage backend. | Pin a consistent revision under bounded capacity; apply completion and publish success only under the storage contract. |
| Pure computation | Optionally encode immutable captures or calculate independent results. | Adopt only after measurement and validate that the result still applies to the current world and schema. |
| Independent zones | Run separate simulation owners in separate Lua states or processes. | Use the cluster's ownership, replication, leases and fencing contracts; thread zones in one process share a failure domain. |

These are not a generic promise to execute arbitrary game methods in workers. In particular,
durable completion must prove the required storage barrier or quorum; a worker accepting a
job is not a commit. See [Durable operations](DurableOperations.md) and
[Cluster](Cluster.md).

## Threaded transport

```text
 Socket worker                           Owner update
 -------------                           ------------
 receive UDP ---- bounded channel -----> endpoint and connection
 send UDP    <--- bounded channel ------ encoded datagrams
 errors      ---- bounded status ------> supervision and reporting
```

- One worker owns one endpoint's socket; client and cluster endpoints remain separate.
  The worker sends already constructed datagrams and receives datagrams with their
  addresses. It does not interpret connection state, authenticate packets, generate
  acknowledgements, or construct keep-alives.
- Bound both directions by datagram count and bytes, including batches and staging; bound
  maximum datagram size and work per batch. Count dropped receive datagrams when the
  channel is full, as specified by [Buffering](Buffering.md). A full send channel must
  report failure or backpressure to the owner rather than claim a successful socket send.
  Each queued send has an owner-local submission id and worker generation. A bounded
  completion/status channel reports actual socket acceptance or classified failure, with
  a qualified same-timebase send timestamp. Queue admission never increments actual-send
  counters or begins an RTT sample; handle ACKs racing the completion idempotently.
- Bound socket draining and CPU use even under flood. Queue capacity and scheduling are
  global as well as endpoint-specific; a shared receive queue cannot guarantee fairness.
- During a stalled update the worker may continue receiving and sending datagrams already
  queued, but cannot create new acknowledgements, retransmissions or keep-alives. Finite
  queues can overflow and remote timeouts can still occur. When the owner resumes, it
  processes bounded received work before evaluating timeouts under the existing stall
  policy; cluster leases and tick-progress checks still apply.
- Optional manual NAT probes use the same worker-owned client-facing UDP socket and bounded
  channels as the normal handshake. Queue acceptance is not socket-send success; a worker
  restart/rebind invalidates candidate mappings and cancels attempts. See
  [Manual UDP hole punching](NatTraversal.md#wire-and-socket-contract).
- On worker failure, surface the error and health state. Restart with bounded backoff.
  Fall back to non-threaded polling only after the old worker has stopped and exclusive
  socket ownership is established; if reopening or binding fails, report degraded service
  and retry rather than pretending the transport is operational. Define in-flight datagram
  loss and rely on the existing connection recovery rules, not duplicate socket owners.

Threading moves socket calls off the owner, but it does not prevent bandwidth saturation,
kernel queue overflow, or an attack using many real sources. Admission limits and upstream
mitigation remain necessary; see [DDoS protection](DDoSProtection.md).

## Job and lifecycle contracts

| Concern | Planned contract |
| --- | --- |
| Admission | Bound workers, active and queued jobs, input/output bytes, and per-update submission and completion work. Refuse or defer work explicitly when full. |
| Ownership | Each job has an owner, ID, worker generation, deadline and bounded input. The owner retains the authoritative state and decides whether a result is still valid. |
| Completion | Deliver success or failure to the owner; validate identity, generation, world/schema version and any feature-specific preconditions before applying a result. Ignore and count stale results; do not apply them to reused entity handles. |
| Cancellation | Mark a job cancelled or expired and reject a late result. Cancellation alone does not prove a submitted external side effect stopped. |
| Failure | Detect worker exit, fail or reconcile affected work, report health, and restart with bounded backoff. Do not retry side effects unless their feature contract makes retry safe. |
| Shutdown | Stop admission, request shutdown and observe completion without a synchronous join. Bound quarantined workers and refuse unsafe restart; preserve durable receipts, committed effects and prepared state. |
| Observability | Expose bounded, low-cardinality counters and gauges for queue occupancy, age, drops, failures, restarts and job latency without logging payloads. |

Snapshots used for checkpoints must represent one tick, including all state required by
the checkpoint contract. A proposed parallel world calculation additionally needs an
explicit conflict/version check and an independently defined policy for stale or failed
results. It must not publish partial mutations or bypass atomic and durable commit gates.
No worker may assume that repeating an external operation is safe.

## Phased implementation

| Stage | Prerequisites and scope | Exit criteria |
| --- | --- | --- |
| 1. Baseline | Roadmap phases 1–8: single-threaded transport, connection, world and replication, with bounded work and measurements. | Existing protocol, entity and failure tests pass; record frame-time, CPU, allocation and queue baselines. |
| 2. Socket worker | Phase 2 transport contracts and phase 8 supervision; `ThreadedTransport` remains scheduled in phase 17. | Loopback and deterministic tests cover both transports, saturation, stalls, worker failure, shutdown and exclusive socket ownership. |
| 3. Async integrations | Implement capability-checked async DNS, telemetry and storage with their features; use optional workers only when every worker operation is non-blocking. | Deadlines, bounded queues, failures, retries and feature-specific completion guarantees are tested across owners and workers. |
| 4. Snapshot computation | Only after a measured bottleneck and after the relevant snapshot feature exists. | Compare copy, queue and compute costs against the baseline; test stale results and verify consistent snapshots. Do not ship an optimization that breaks the feature contract. |
| 5. Parallel zones | Phase 14 cluster core, with later dynamic membership and failover prerequisites as applicable. | Demonstrate independent zone ownership and all-world replication; test phase 14 handoff and fencing. Measure memory and inter-zone traffic as well as CPU. |

The stages describe dependencies, not a strict serial schedule: async DNS and telemetry
may ship before threaded transport as their roadmap phases require. See [Roadmap](Roadmap.md)
for the authoritative phase order.

## Verification

Include owner capture, serialization, channel copies, result installation, worker staging
and provider/native queues in one job reservation and benchmark (R014/R016). A worker
failure cannot lose the bookkeeping needed to classify its queued sends; unresolved sends
become failed/unknown under connection recovery, never claimed sent. Reject a threaded path
whose timestamp/ownership/completion channel cannot meet these requirements.

Quarantine retains native resources until stop is proved. At its finite cap, report degraded/
process-replacement-required and refuse restart; do not create another socket owner.

- Compare non-threaded and threaded protocol outcomes under the same scripted inputs,
  accounting for real scheduling, delay and loss; do not claim identical timing or
  identical packet loss. Use deterministic test doubles for queue and lifecycle logic and
  bounded real LÖVE/UDP loopback integration tests for thread behavior.
- Exercise full receive/send channels, flood budgets, prolonged stalls, queued sends,
  worker crash and restart, failed rebind, duplicate and late completion, cancellation,
  and shutdown with work in flight. Assert bounded memory, explicit errors and no
  concurrent socket owners.
- Verify that world writes and hooks run only on the owner, stale computations cannot
  mutate a despawned or transferred entity, and checkpoint/durable completion respects
  its own consistency and storage barriers.
- Measure frame-time percentiles, tick progress, throughput, queue high-water marks,
  drops, CPU, allocation and copying costs against the same workload and hardware. Report
  both improvements and regressions; the targets in [Performance](Performance.md) are
  not measured results.
