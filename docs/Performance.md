# Performance

> **Status: plan.** The numbers here are targets to be measured, not results. They are
> replaced by benchmark output once the benchmarks exist.

LÖVE runs game logic on one Lua state. Networking competes with simulation and drawing for
the same 16 milliseconds, and the garbage collector is shared. The design therefore aims for
predictable cost: work proportional to what changed, and no garbage on the paths that run
every tick.

## Cost model

| Path | Runs | Cost should scale with |
| --- | --- | --- |
| Attribute write | Many times per tick | Constant |
| Change collection | Once per tick | Dirty entities times their viewers |
| Scope update | Every few ticks, amortized | Entities that moved between cells |
| Viewport classification | Bounded updates after camera or bounds changes | Affected in-scope views, viewport count and indexed candidates, within work limits |
| State encode | Once per send per peer | Bytes sent, not entities in scope |
| Operation call | Per call | Parameters, plus audience size for queueing |
| Control authorization | Per controller input/dispatch | Constant-time indexed grant/member and epoch checks, plus bounded game validation |
| Cluster load planning | Periodic and work-bounded | Eligible slots, candidate zones and configured evaluation budget, not unbounded entity scans |
| Optional physics | Per fixed tick | Bounded bodies, fixtures, contacts, spaces and transfer/reconstruction work; measure native step time |
| Optional content preparation | Per admitted root/revision job, incrementally | Validated content bytes/objects and configured work budget, not every world or environment each tick |
| Server-wide systems | Once per local fixed tick per registration | Registered server systems plus explicitly bounded application work, not an implicit multiplier by world count |
| Behaviour decisions/state reactions | Explicit action or opted-in changed state | Invoked active attachments and changed observed fields, not every attachment/entity per tick |
| Packet receive | Per datagram | Bytes received |
| Idle entity | — | Zero |
| Idle connection | Keep-alive interval | Constant |

An idle entity's zero-per-tick target excludes explicitly configured gameplay system queries.
Behaviour metadata must not introduce an idle scan: compile attachment/observed-field
indexes, allocate instances only for eligible bindings, and reserve bounded coalescing masks.
One ordinary system dispatches pending observations; no per-entity tick registration or
per-behaviour clock is allowed. Activation/owned immutable records are measured cold-path
allocations, not a reason to weaken instance isolation or lifetime checks.

## Rules for hot paths

Hot paths are: attribute access, change collection, state encode and apply, operation encode
and dispatch, packet build and parse, and interpolation sampling.

| Rule | Detail |
| --- | --- |
| No allocation per message | No tables, closures, or intermediate strings. Arguments and results travel as positional values. |
| One string per datagram | Bytes are written into a reused buffer and become a Lua string once, at the transport. |
| Pool records | Message records, sent-packet records, views, and fragment tables are pooled and reset. |
| Arrays over hashes | Lookups on the hot path use dense integer indexes resolved when the schema is bound. No string keys, no `pairs`. |
| Compiled codec plans | Reuse validated typed codec objects and plans; measure dispatch overhead. |
| Resolve once | Message ids, attribute slots, stubs, and handlers are resolved at bind time. |
| Bound instruments/sites | Metric recording is a number update. Every runtime component has a dedicated logger handle; immutable site descriptors are shared. Disabled emission avoids values/formatting, while enabled diagnostic capture has separate bounded allocation/work budgets. |
| No time in getters | Sampling and timers run in `update`. |
| Stay on trace | Avoid constructs LuaJIT cannot compile in hot loops: `pairs`, varargs captured into tables, string concatenation in loops, `pcall` per message. The dispatch boundary uses one `pcall` per handler call, not per field. |

Cold paths (schema compilation, binding, handshake, baseline, handoff) favor clarity.

Allocation acceptance distinguishes transient ordinary scalar work from the single
immutable output string needed per datagram. Backend finalization measures that output
explicitly rather than counting it as zero; structured values and retained records have
their documented bounded-storage exceptions. Both backend fixtures enforce the same
ownership/canonical-byte contract without hiding work in an unmeasured caller.

Measure [logging](Logging.md) separately: no-output/filtered calls, mandatory per-component
handle construction/memory, enabled capture, shared-site rate limits, each library-wide
formatter and fan-out to fast/slow/failing adapters. Compare 1/2/8 routes, maximum-sized
escaped records, entity/behaviour churn, rotation and sustained overload. Report per-update
p95/p99, allocations and all queue/encoding/backend peaks; choose numeric fixture budgets
before execution. Enabled logs are not covered by the allocation-free metric/packet claim,
and logging calls never perform sink I/O on the game handler's path.

Thousands of declared ordering streams increase manifest/binding size, while active streams
also consume per-connection sequence state and potentially queued messages. Measure both
declared and active counts across peers; allocate stream state lazily and enforce aggregate
caps rather than multiplying the per-stream window by all declared ids. A larger negotiated
stream id widens message headers, not unrelated packet fields. Payload encoding may be
shared across peers, but connection-specific delivery headers must use each peer's profile.

### Optional stronger guarantees

The zero-allocation target above covers ordinary simulation/message paths, not retained
immutable event payloads, staged atomic write sets, durable request results, or replay
records. These intentionally own bounded storage rather than exposing pooled memory that
listeners may retain. Measure their bytes per occurrence/request and enforce admission
limits separately; do not weaken ownership or crash safety to satisfy a hot-path benchmark.

Durable success is pending until a real storage barrier and, in quorum mode, replication. Cross-slot
transactions add prepare, decision, and apply barriers; disk and network latency is not
covered by the ordinary frame CPU target. Use asynchronous backends/group commit and measure
latency percentiles, reservation age, and unrelated-entity tick progress under saturation.
Ordinary standalone movement must not pay these costs when the capabilities are disabled.

## Techniques

| Technique | Where | Effect |
| --- | --- | --- |
| Struct-of-arrays state | `EntityStore` | Dense iteration, cheap captures |
| Change masks | World, replication | Only changed attributes are examined and sent |
| Ack-driven re-dirtying | Replication | No per-peer world copies, no stale resends |
| Encode once per compatible group | Operations | Share profile-independent bytes or bytes with identical profile and reference mappings |
| Priority under a byte budget | Replication | Bounded work and bytes per send per peer |
| Interest grid | Replication | Scope cost follows movement, not world size |
| Viewport-aware attribute rates | Replication, default | Lower off-screen state rates without changing scope; measure report and classification overhead |
| Dormancy | Replication | Static entities leave the per-tick sets |
| Quantization and bit packing | Codec | Fewer bytes, so fewer packets |
| Coalescing | Connection | Fewer datagrams and system calls |
| FFI buffers | Codec backend | Byte writes without string churn |
| Amortized scope and cleanup | Replication, connection | Work spread across frames |
| Threaded socket I/O | LÖVE adapter | System calls off the main thread |
| Versioned checkpoints spread over frames | Persistence (optional) | Bound incremental work while preserving one consistent revision |
| Zones | Cluster (optional) | More cores and hosts when one state is not enough |

Worker ownership, bounded queues, phased adoption, and measurement are planned in
[Threading and workers](Threading.md). Threading is optional and its overhead must be
measured against the single-threaded baseline.

Clustering is not free. Every game server holds a replica of every world's entity state:
N servers imply roughly N state copies and N-1 remote deliveries per change. Backup streams
and strict logs add overhead; storage may be shared where contracts allow. Benchmark
per-server memory, aggregate traffic, join/baseline time, replica lag, and client-world
switch latency as N, worlds, entities, and update rates grow.

### Early baselines and cluster capacity

The phase 6 standalone vertical slice records frame-time percentiles, CPU time, allocation,
and network bytes for a declared game fixture on loopback and in deterministic tests.
Measure codec, entity and operation dispatch separately as well as end-to-end. Use the same
runtime, hardware, workload and build when comparing alternatives; record all of them.

Before cluster implementation, the phase 6b model uses 1, 2 and 4 modeled game servers and
explicit world counts, entity sizes, change rates and simulated link conditions. Verify
that every modeled server holds all worlds, count fan-out and bytes, and report initial
copy and catch-up work. Distinguish measured allocations/timings from modeled estimates;
do not infer real network, control, consensus, failover or production capacity from the
model. Select and publish fixture-specific capacity budgets before evaluating results.
If the requirement exceeds them, revise the deployment capacity or revisit the design
explicitly rather than silently filtering all-world replicas.

In phase 14, repeat the workload on real cluster implementations and include link,
control, backup and catch-up overhead. Report per-server and aggregate memory and bytes,
CPU, frame/tick latency percentiles, queue high-water marks and replica lag. Tests and load
fixtures stay local unless an external target is explicitly authorized.

Measure load balancing against static assignments using identical workloads, including
transfer peaks, forwarding and the all-world baseline. See
[Load balancing](LoadBalancing.md#observability-and-verification); predicted improvements
are not measured results.

Phase 16 measures [loss/rejoin recovery](ClusterRecovery.md) separately: detection/removal,
fencing wait, eligible-cut selection, capacity wait, snapshot/catch-up, resource activation
and repair. Include peak stale-cache plus staged/all-world/native memory, source fan-out,
shared transfer budgets, unrelated tick p95/p99 and catch-up under sustained writes.
Report parked ranges, failed joins and unknown lag rather than excluding them from success
latencies. Timeout defaults are not measured recovery SLAs.

Measure the universal no-op transform path separately from spatial hierarchies and native
physics: per-entity allocations, lookup cost, empty spatial traffic, active/sleeping body
step cost, contact counts, and peak transfer/reconstruction bytes. Verify unknown no-op
locations never become an origin hotspot. Report workload and backend; no physics scaling
or zero-cost claim is implied.

Measure default empty basic-root provisioning separately from STI parsing: constructor
registry validation, one root per configured world, system contribution/registration bytes
and startup work. Compare 1, 2 and a declared maximum configured world count; server-wide
invocation counts remain one per fixed tick regardless of that count. For content fixtures,
vary shared immutable bytes independently from root/member counts, mutation rates and
collision complexity. Record per-update preparation/cleanup p95/p99, peak staged bytes,
non-yielding activation cost and unrelated tick progress; reject plans above the selected
activation cap rather than hiding a long spawn loop behind an async handle.

For [behaviours](Behaviours.md), compare identical fixtures without attachments, with inactive
attachments, with event-driven bindings and with bulk systems. Vary entity count, eligible
percentage, observed-field change rate, listener fan-out and teardown churn separately.
Record context/owner/observer bytes per binding, steady-state allocations, dispatch and
cleanup p95/p99, pending-mask high-water marks and unrelated tick progress under saturation.
Zero eligible instances must cause no per-entity invocations; an unobserved field write
must schedule no reaction. Publish fixture-specific budgets before evaluating results.

For the optional [Prometheus endpoint](Prometheus.md#verification), compare the same
multi-server/client workload with telemetry disabled, OTLP alone, aggregate scraping and
scraping with bounded connection detail enabled. Vary active connection counts and churn. Record
update/tick p50/p95/p99, allocations, copied snapshot bytes, queue high-water marks,
scrape latency/size and memory during normal and stalled scrapes. Set numeric
fixture-specific limits in advance. Tick-duration/budget is a wall-clock load ratio,
not per-server CPU; report shared process CPU/RSS separately and do not duplicate them
under instance labels. Include Prometheus series creation and retention costs; an active
connection cap alone does not bound historical series under churn.

## Budgets (targets)

For a reference scenario on one desktop CPU core, with a standalone server:

| Scenario | Target |
| --- | --- |
| 32 clients, 1,000 entities, 200 changing per tick, 30 Hz tick, 20 Hz send | Networking under 2 ms per server frame |
| Same scenario | No garbage from the library's hot paths in steady state |
| Client applying 20 Hz state for 300 entities in scope | Under 0.5 ms per frame |
| Typical entity state update | Under 12 bytes including ids and mask |
| Idle joined peer | Under 1 KiB/s in each direction |

A target that proves unrealistic is revised here with the measurement that showed it.

These are initial hypotheses, not universal hardware guarantees. The reference workload
assumes a 64-bit LÖVE 11.x/LuaJIT build, one desktop-class CPU core available to the server
update loop, a warm JIT, no blocking game callback, and loopback or deterministic in-memory
transport. It does not include rendering, physics-native solver cost, operating-system
socket queueing, or external storage latency unless the benchmark names those costs.
Before Phase 6 acceptance, pin a reference machine and record its CPU model/clock policy,
OS/build, LÖVE and LuaJIT versions, memory limit, GC/JIT settings, and workload seed. A
target passes only on that disclosed profile; results from another machine are compared as
measurements, not treated as equivalent without normalization.

## Measuring

R004-R006/R011/R015/R062/R092 require a complete capacity envelope: N all-world copies,
N-1 deliveries per change, per-observer masks/history, staged baselines, copy-on-write
versions, mandatory logger/behaviour handles, encoded buffers, native resources, provider
queues and recovery overlap. Count shared backing once and metadata per reference.
Reject admission beyond measured local/shared-domain headroom.

Measure maximum indivisible units plus total owner updates. Include cold construction and
warm/JIT-disabled cases, GC pause/outlier behaviour, native/RSS high-water marks and
quarantined resources. `collectgarbage("count")` alone does not measure native allocation or
prove whole-frame zero-allocation. Every fixture sets numeric pass/fail thresholds before
running and records exact hardware/runtime/provider/workload versions; no target here is
promoted to a production claim without those results.

- `bench/` holds micro-benchmarks (codec, change collection, encode, dispatch) and scenario
  benchmarks (many clients on `MemoryTransport` with a virtual clock). They run inside LÖVE,
  under the same LuaJIT that games use.
- Allocation is measured with `collectgarbage("count")` around steady-state loops, with the
  collector stopped. The allocation spec fails if a hot path allocates.
- `jit.util`-based checks or `-jv` output are used during development to find aborted traces.
  They are development tools and not part of the suite.
- Per-class and per-operation byte counters from [Telemetry](Telemetry.md) show where
  bandwidth goes in a real game.
- Compare default viewport scheduling and explicit normal-rate overrides using identical seeded camera/entity
  motion, rates and network budgets. Record state bytes in each direction including viewport
  reports, update frequency, time to refresh after entry, classification CPU, allocations
  and per-peer cache memory. Publish the workload and actual results; a lower state rate
  alone does not prove a net bandwidth or CPU improvement.
- Every published result records warm-up duration, sample count, p50/p95/p99, outliers,
  allocation method, per-peer/global queue high-water marks, and whether numbers are measured
  or modeled. Keep a versioned fixture/config beside the result so regressions are
  reproducible; do not lower a target to hide a regression without recording the before and
  after evidence in the roadmap decision log.

## Garbage collection guidance for games

The library avoids producing garbage, but a game still has to schedule the collector. The
documentation will recommend running incremental steps with a time budget each frame instead
of relying on the default pacing, and the demo will show it.
