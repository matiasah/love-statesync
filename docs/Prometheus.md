# Prometheus metrics endpoint

> **Status: plan.** The instance names, registry, endpoint and tests below do not exist yet.

An application can enable one optional HTTP `/metrics` endpoint for its in-process
`Server` and `Client` instances. Every exposed sample identifies its owning instance.
Individual connection metrics are a separate bounded opt-in. The endpoint supplements,
rather than replaces, [OTLP telemetry](Telemetry.md): Prometheus scrapes metrics; OTLP can
also export traces and logs. Neither exporter is required for standalone operation.

```text
  application process
  +----------------------------------------------------------------+
  | server A (lobby) -- bounded snapshot --+                       |
  | server B / client -- snapshots --------+-> PrometheusHost      |
  | server C (other Lua state) -- bridge --+        |              |
  +-------------------------------------------------|--------------+
                                                    |
                                           HTTP GET /metrics
                                                    ^
                                               Prometheus
```

One host aggregates only its own application process. Separate processes expose separate
endpoints and are separate Prometheus targets. LÖVE threads have separate Lua states:
same-state registration can be automatic, but the application must explicitly connect
each other owner state through a bounded bridge. An unregistered state is not magically
discoverable, and its instances are not reported as covered. A remote game's `Client` is
not automatically scraped through its server: the server can report its side of that
connection, while client-local metrics require a separately enabled, reachable endpoint or
an independently configured OTLP exporter in the client process.

## Host and instance API

All interfaces are planned class methods. Enabling the host is an explicit application
decision; there is no listener or extra metrics-collection work by default.

| API | Contract |
| --- | --- |
| `PrometheusHost:new(options)` | Create an application-owned host with bounded registry, snapshot and HTTP limits; construction does not bind a socket. |
| `host:installDefault()` | Install this host for subsequently constructed servers and clients in the calling Lua state; return a `Result`. Reject a conflicting installed default or already-created uninstrumented instances rather than imply they are monitored. |
| `host:start()` | Return an admission `Result` containing a lifecycle handle immediately. Advance startup via `host:update(dt)`; the handle succeeds only after bind is confirmed, and bind failure never silently picks another port. |
| `host:attach(instance)` / `host:detach(instance)` | Explicitly register an eligible server/client whose telemetry was enabled at construction, or unregister it without stopping gameplay. Reject duplicates, invalid names, unsupported instrumentation or capacity exhaustion. |
| `host:bridge(options)` | Reserve a bounded registration/snapshot bridge to another owner state; return a `Result` containing the bridge on success, not a shared live server object. |
| `host:update(dt)` | Perform finite routing and supervision work; without a worker, also advance the nonblocking HTTP state machine within its budget. |
| `host:status()` / `host:stop()` | Inspect listener, registration and connection-detail coverage, or initiate non-blocking shutdown and return an admission result with a lifecycle handle; stopping monitoring does not stop gameplay. |
| `SnapshotBridge:new(descriptor)` / `bridge:installDefault()` | Construct and install the other state's bridge from its bounded startup descriptor; report admission progress through bridge status. |
| `Server:new({ name = ..., telemetry = ... })` | Optionally name the server; default registration in an installed host creates a distinct server-scoped telemetry context. The existing explicit telemetry configuration remains supported. |
| `Client:new({ name = ..., telemetry = ... })` | Optionally name a client instance; default registration creates a distinct client-scoped telemetry context. The name is local monitoring metadata, not a user or account identity. |

```lua
-- Illustrative planned game setup; errors are checked explicitly.
local sync = require("statesync")
local metrics = sync.exporters.PrometheusHost:new({
    bind = "127.0.0.1",
    port = 9464,
})
local installed = metrics:installDefault()
assert(installed.ok, installed.error)

local lobby = sync.Server:new({ name = "lobby" })
local simulation = sync.Server:new() -- registered with a generated name
local client = sync.Client:new({ name = "local-client" })
local started = metrics:start()
assert(started.ok, started.error)
-- Drive metrics:update(dt); started.value reports actual listener readiness or failure.
```

Servers and clients created after installation in the host's Lua state register automatically.
An installed host adds an instance-scoped metrics consumer even when an instance also
supplies explicit telemetry exporters; it does not replace them. Sharing a `Telemetry`
configuration never merges values: construction creates separate instrument and
aggregation contexts, which may share exporter transports. When OTLP is also enabled,
bind bounded `statesync.server.name`/`statesync.server.instance` or
`statesync.client.name`/`statesync.client.instance` metric attributes to the corresponding
scope rather than mutating a shared resource or mixing counters.
Installation after uninstrumented instances exist fails visibly; no historical metrics
can be reconstructed. A bridge must be explicitly installed in each other owner state before
its instances are created or attached. Expose host status and registration failures so a game
can identify missing coverage. Track live servers in each state for the late-installation
check, and track live clients likewise, without enabling metric collection; an unknown,
unbridged state cannot be checked.
Same-state registration failures at construction raise a configuration error, consistent
with other invalid constructor options.

The host reserves a bridge and supplies its bounded descriptor to the other state at
thread startup; that state constructs a `SnapshotBridge` and installs it as its default.
Registration and admission acknowledgements are asynchronous and bounded. An instance in
that state cannot claim monitored readiness before its identity is admitted: `Server:start`
or `Client:connect` returns a failed `Result` with `metrics_registration_pending` without
starting network activity while admission is unresolved, so the application can retry
after the bridge reports ready.
Rejection or bridge failure returns a distinct error. Lifecycle control uses separately
reserved bounded capacity from replaceable snapshots; it is not lost when data is coalesced.

### Identity and lifecycle

- Every sample, including histogram buckets and scrape-health samples, carries exactly
  its owner's label pair: `server` and `server_instance`, or `client` and
  `client_instance`. The name is configured or generated, such as `server-1` or
  `client-1`; it is not an entity, account, peer, session or cluster membership id.
- Names are nonempty, bounded, validated UTF-8, immutable for an instance lifetime, and unique among
  active instances of the same role on the host. A duplicate explicit name in that role
  is rejected. Generated names skip active collisions and are unique within the host
  lifetime. Never derive names from credentials, client input or addresses.
- The host assigns `server_instance` or `client_instance` from one non-reused,
  monotonically increasing host-wide sequence within its lifetime. An unregistered instance
  and a later one of the same role with the same configured name have distinct series.
  Overflow is an explicit admission failure. Prometheus's normal
  target `job`/`instance` labels distinguish endpoints; do not overwrite them. Operators
  must not configure conflicting target labels for the owner labels or `connection`.
- Identity is scoped to the endpoint lifetime, not a guaranteed globally unique durable
  identity across process restarts. On restart counters reset; reuse of a label set between
  scrapes can make a reset unobservable. Deployments needing unambiguous cross-restart
  identity must add a unique application-incarnation target label through configuration.
  Bound active instances and monitor series churn and Prometheus retention.
- `stop`/unregister removes a server's samples on subsequent response generations.
  A client remains registered across disconnect/reconnect; explicitly detach it when it
  is no longer monitored. An already in-flight response may contain an earlier snapshot.
  Restart/replacement registers a new instance and cannot reuse stale bridge messages. Stopped hosts can be
  explicitly reinstalled; no server or endpoint is created by a scrape.

## Performance and load metrics

The [instrument catalog](Telemetry.md#metrics) lists planned types, attributes and units.
The host consumes the same owner-scoped telemetry, not a second counter system; scrapes
never reset counters. The following measurements apply to each registered server and/or
client as indicated. Owners sample values, not the HTTP handler.

| Measurement | Scope | Definition and availability |
| --- | --- | --- |
| Instance uptime | Both | `statesync.instance.uptime`: monotonic seconds since this monitoring identity was registered, not operating-system process uptime. Re-registering creates a new identity and resets it. |
| Server uptime | Server | `statesync.server.uptime`: seconds since successful `Server:start`; omit until started. |
| Server health | Server | Existing `statesync.resilience.health`: one-hot `status` for `ok`, `degraded`, `overloaded`, `draining`, `fenced`, sampled from `server:health()` after start; omit before health is available. |
| Client state | Client | `statesync.client.state`: one-hot state from `client:state()`, including idle, connecting, negotiating, downloading, joining, joined and reconnecting. This is not a fabricated remote health check. |
| Client health | Client | `statesync.client.health`: one-hot `status` from the planned `client:health()` (`idle`, `connecting`, `ok`, `degraded`, `disconnected`); a local observation, not proof of server health. |
| Update latency | Both | Server `statesync.server.update.duration` and client `statesync.client.update.duration` histograms: elapsed update-call time including waits, not process CPU. |
| Tick latency | Server | `statesync.session.tick.duration` histogram, including `phase="total"` and bounded phase labels; wall-clock elapsed time per completed tick. |
| Tick budget/load/lag | Server | `statesync.session.tick.budget` is seconds per fixed tick; `statesync.session.tick.load` is last completed total duration divided by budget and may exceed 1; lag is nonnegative delay behind schedule. Before the first completed tick, load is unavailable. Dropped ticks count discarded catch-up work. |
| Traffic | Both | `statesync.transport.bytes` and `.datagrams` by `direction="in"` or `"out"` count successful local socket reads/writes; include transport-level, pre-admission traffic. Bytes are UDP payload bytes, not IP/UDP headers or interface totals. Compute bytes/s and packets/s with `rate`. |
| Protocol packets | Both | `statesync.connection.packets` counts outgoing packets accepted by the transport for sending and incoming valid packets attributable to a connection, before duplicate filtering. These can differ from socket datagrams; rejected send attempts have separate errors. |
| RTT and ping | Both | `statesync.connection.rtt` records acknowledged-packet RTT observations; the client `statesync.client.rtt` is the current connection's smoothed RTT. `statesync.connection.pings` counts existing control-stream probes by bounded `sent`, `reply`, `timeout` outcomes. No extra network probe is sent merely for scraping. |
| Loss and retransmission | Both | Existing loss and resend counters reflect the library's local ACK/loss-detection policy, not all network or kernel drops. Client `statesync.client.loss` is the current connection's sliding-window ratio; omit until its estimator has sufficient data. |
| Connections and sessions | Both | Peer/session counts by bounded state; join/reconnect/disconnect counts and join duration by bounded outcome/reason. Connection timeouts distinguish idle and progress; no peer identity is an aggregate label. |
| Queues and fragmentation | Both | Sum connection queue messages and bytes by delivery mode, reliable messages in flight, pending/expired reassemblies, budget, drops and admission saturation. |
| Replication | Both | Existing replication bytes, updates, scope and deferrals, plus baseline count/duration; client apply duration, interpolation underruns and age of the last observed advancing server tick where available. |
| Capacity and work | Server | Configured `statesync.server.peers.limit` and `.sessions.limit`, plus server-owned entities, worlds, physics objects and managed slots where the corresponding features exist. Peer and session limits differ because detached sessions have a reserve. |
| Memory | Both | `statesync.server.accounted.memory` or `statesync.client.accounted.memory` covers explicitly measured instance-owned library buffers/pools only; document covered categories. Shared Lua heap, native graphics/physics and process RSS are excluded unless separately attributable and measured. |
| CPU | Both | Optional server/client `.cpu.time` cumulative seconds only through a host-supplied provider that can prove instance attribution. Emit the corresponding `statesync_server_cpu_measurement_available` or `statesync_client_cpu_measurement_available` as 0 or 1; omit unsupported CPU time and never copy process CPU to every instance. |
| Errors and overload | Both | Transport and resilience errors use bounded classifications; server overload level, audit failures, resyncs and dropped ticks use existing instruments. Do not label samples with error text. |

For transport and connection families, `endpoint="client"|"cluster"` distinguishes
the public client-facing endpoint (including a client's outbound endpoint) from an
optional server-to-server cluster endpoint. There are no addresses in the label. An
absent endpoint emits no fabricated traffic. Phase 11 ships only paths already available;
cluster-labeled samples arrive with the cluster feature.

The existing metric registry needs corresponding instruments and aggregation definitions
before these samples ship. Use bounded histogram buckets and labels; do not create one
series per entity, camera, address, request or operation instance. Per-connection series
exist only under the separate quotas below. Class and operation labels are limited to
the validated schema. Establish numeric cost and memory budgets for each benchmark fixture
before claiming any performance target.
If shared resources cannot be attributed reliably, omit the corresponding server
measurement and report its availability instead of guessing.

Shared process CPU, RSS, Lua heap and other application-wide quantities are **not**
fabricated as per-instance measurements. If needed, monitor them separately with an
application/process exporter or infrastructure agent. A name is user-visible monitoring
metadata, not a secret.

Health gauges describe an owner's last published local observation; they do not prove
end-to-end reachability or that a stalled owner is still advancing. The host's snapshot
availability/age indicates freshness, while Prometheus's own `up` indicates whether the
scraper reached the HTTP target, not whether a server or client is healthy. This plan adds
no separate health-check HTTP route or active probe. On unavailable RTT, loss, progress or
CPU samples, omit the value rather than inventing zero; keep snapshot availability visible.

For ping outcomes, count each locally sent probe once as `sent` and its first final outcome
once as `reply` or `timeout`; a late reply after timeout does not become a second outcome.
Timeouts are observations, not proof of packet loss. Connection RTT samples use the
acknowledgement estimator defined by [Packet layer](PacketLayer.md#ping-round-trip-time-and-timeout),
not ICMP ping. Counter values and queue totals are local observations; thread-worker
results are handed back in bounded messages and recorded once by the owner.
The socket worker publishes cumulative per-endpoint observations with generation and
sequence checks, so replacing an older pending summary cannot lose counts. If a worker
failure or attribution/reporting gap makes a cumulative total incomplete, set
`statesync_transport_observation_available` to `0` and omit affected totals rather than
claiming exact traffic; remain unavailable until a new monitoring identity starts cleanly.
For affected connection traffic, expose `statesync_peer_observation_available=0` with
the connection label and omit its incomplete traffic totals. Metrics must never block or
drop gameplay traffic to preserve accounting.

## Optional per-connection metrics

The application can enable connection detail separately from the scrape host. It is
disabled by default. When enabled, `statesync.peer.*` detail families expose established
client-facing connections owned by either a server or a client, with that owner's label
pair plus a local `connection` pseudonym. Cluster links are not included. These are
**separate families** from owner-wide transport
and connection aggregates: a normal aggregate query does not double-count the detail.
They report local connection duration, bytes and packets in/out, smoothed RTT and
variation, loss ratio, ping outcomes, resends, queue depth/bytes and receive-idle age.
Histograms stay aggregated by default to limit the number of series.
Multiple sessions sharing a connection use one connection-detail series; session totals
are counted separately and cannot multiply packet or byte totals. See
[Multiple sessions](MultiSession.md).

The pseudonym is generated locally when a validated connection is admitted to tracking,
is never reused within the owner instance, and ends with that connection. A session resume or
redirect creates a new pseudonym. Server-side and client-side pseudonyms are unrelated;
they are not wire connection ids, account identities or a cross-process join key.
`peer:stats()` on the server and `client:stats()` on the client can reveal the current
local pseudonym and whether it is tracked to authorized game-side diagnostics. Never
export user/account names, IPs, credentials or payloads as labels. Even pseudonyms can
be linkable during a connection, so access to metrics still needs protection.
Pre-admission or unassociated traffic contributes only to applicable owner-wide
instruments. A detail byte count includes attributable successful UDP payload reads/writes,
not IP/UDP headers; a protocol-packet count uses the same boundary as the aggregate
connection-packet counter. The detail need not sum to transport totals.

Enabling detail requires finite per-instance and per-host active-connection caps, a
per-host new-label token-bucket rate and burst, and the existing total-series and response
byte caps. Account for all label combinations and histogram series when admitting detail.
On a cap, keep gameplay and aggregate instruments running; do not disconnect clients,
evict a live tracked identity, silently merge connections or grow buffers. Report a
bounded reason counter and host status, and expose `statesync_peer_metrics_enabled` plus
`statesync_peer_metrics_coverage{state="tracked|untracked"}` when enabled. Reserve
worst-case series and response space before admitting a detail identity; a later oversize
serialization still fails with `503`, not an incomplete successful scrape. Tracking
admission consumes one token; admit waiting eligible connections as capacity permits,
within bounded update work using existing bounded connection records, not an unbounded
waiting queue. A newly tracked connection starts from available local
cumulative stats; earlier Prometheus samples cannot be recovered. The active cap does not
bound historical series over unlimited retention: size the label-creation rate, scrape
interval and Prometheus retention together and monitor actual churn.
Use these existing owner-local statistics rather than introducing a parallel traffic
counter. Connection detail must be explicitly enabled per exporter; enabling it for the
scrape host must not silently export connection labels to OTLP.

Example configuration, with illustrative limits rather than performance promises:

```lua
local metrics = sync.exporters.PrometheusHost:new({
    connectionDetails = {
        enabled = true,
        maxTrackedPerInstance = 64,
        maxTrackedTotal = 256,
        newLabelsPerMinute = 60,
        newLabelBurst = 10,
    },
})
```

## Collection, HTTP and lifecycle

- Under LÖVE or plain LuaJIT, the host may drive a LuaSocket non-blocking TCP/HTTP
  state machine from `update`, with finite socket and serialization budgets. An optional
  compatible worker can own the listener and receive immutable snapshots via bounded
  channels. The composition root injects LÖVE worker services; telemetry
  modules do not import `love`. HTTP, DNS and worker operations must satisfy the
  [non-blocking contract](NonBlocking.md) everywhere, not only on a simulation tick.
- Server and client owners produce versioned snapshots at a configured bounded cadence.
  A bridge has bounded latest-snapshot capacity; older pending snapshots may be replaced because
  each contains cumulative counters and complete current gauges/histograms. Neither a
  scrape nor a getter runs an owner update, resets counters, or accesses an entity/world.
  Generation and sequence checks reject old snapshots after unregister/replacement.
- Snapshot timestamps and the host's freshness clock must use the same validated
  process-wide monotonic timebase, including across Lua states. If that cannot be
  established, report the owner's snapshot unavailable rather than pretend it is fresh.
  Each response is internally consistent per instance; different snapshots are not
  promised to represent one global instant.
- Expose `statesync_scrape_snapshot_available` and, when a valid snapshot exists,
  `statesync_scrape_snapshot_age_seconds`, each with its owner's label pair. A snapshot
  older than the configured maximum is omitted along with its ordinary metrics and
  availability becomes `0`; do not serve stale counters as current or invent zeros.
  Recovery installs the next valid complete snapshot. An unregistered instance disappears as
  described above.
- Default bind is `127.0.0.1:9464`, only after explicit enablement. The listener is TCP,
  distinct from client and cluster UDP sockets. `port = 0` is an explicit test/deployment
  choice and the assigned port is returned by status. Do not retry on a different port
  after a configured bind fails.
- Serve `GET /metrics` using Prometheus text exposition `0.0.4`, UTF-8, LF line endings,
  final LF and `Content-Type: text/plain; version=0.0.4; charset=utf-8`. Other paths and
  methods get explicit `404`/`405`. Group each family with one HELP/TYPE declaration,
  escape label values/help text correctly, and never emit duplicate name/label sets.
  Reject colliding mapped metric names or reserved labels (`server`, `server_instance`,
  `client`, `client_instance`, `connection`, `job`, `instance`, `le`, `quantile`, and
  names beginning `__`) in application instrument declarations; do not silently merge
  series. The built-in detail instruments alone may use `connection`. With no registered
  instances, return a valid empty exposition, not a fabricated sample.
- Bound active instances and tracked connections, names, instruments, series, histogram
  buckets, snapshot bytes, pending updates, connections, request/header size, response size, work per update and
  deadlines. Build a complete immutable response within budget; if unavailable or too
  large, return `503` before sending `200`. Send the exact `Content-Length`. A connection
  failure after headers can still interrupt a response; close it and report the failure,
  never claim it completed. Slow readers, excess requests, failed workers and queue
  saturation are bounded and reported through host status.
- No built-in TLS or authentication is assumed. Loopback is the default, not protection
  from other local users. A non-loopback bind requires explicit operator configuration
  and a trusted network/authenticated TLS proxy or equivalent access controls; never
  publish this management endpoint as the client or cluster endpoint by accident.

## Prometheus mapping

Map dotted instrument names to stable snake-case names; counters end in `_total`,
durations use `_seconds`, and byte measurements use `_bytes` without duplicating an
existing suffix. The dimensionless tick-load gauge maps to
`statesync_session_tick_load_ratio`; the client and connection loss gauges map to
`statesync_client_loss_ratio` and `statesync_peer_loss_ratio`. Convert millisecond
instruments to seconds, including histogram bounds and sums. Publish gauges as gauges and
classic histograms as ordered cumulative `_bucket`
samples, `_sum` and `_count`; the `le="+Inf"` bucket equals `_count`. Define consistent
bucket boundaries per metric family across instances, and reject incompatible definitions.
Use bounded known metric names/labels and Prometheus escaping; never silently normalize
two different declarations into the same series. Scraping does not reset cumulative
counters or couple their aggregation to OTLP export.

For example, after a tick of 8 ms with a 10 ms budget:

```text
# HELP statesync_session_tick_load_ratio Last completed tick duration divided by budget.
# TYPE statesync_session_tick_load_ratio gauge
statesync_session_tick_load_ratio{server="lobby",server_instance="1"} 0.8
# HELP statesync_session_tick_duration_seconds Server tick duration.
# TYPE statesync_session_tick_duration_seconds histogram
statesync_session_tick_duration_seconds_bucket{server="lobby",server_instance="1",phase="total",le="0.01"} 1
statesync_session_tick_duration_seconds_bucket{server="lobby",server_instance="1",phase="total",le="+Inf"} 1
statesync_session_tick_duration_seconds_sum{server="lobby",server_instance="1",phase="total"} 0.008
statesync_session_tick_duration_seconds_count{server="lobby",server_instance="1",phase="total"} 1
# HELP statesync_client_rtt_seconds Smoothed round-trip time to the current server.
# TYPE statesync_client_rtt_seconds gauge
statesync_client_rtt_seconds{client="local-client",client_instance="3"} 0.042
# HELP statesync_peer_bytes_total Connection-attributable UDP payload bytes.
# TYPE statesync_peer_bytes_total counter
statesync_peer_bytes_total{server="lobby",server_instance="1",connection="conn-1",direction="out"} 1024
```

Illustrative PromQL:

```promql
statesync_session_tick_load_ratio
histogram_quantile(0.95, sum by (le, server, server_instance) (rate(statesync_session_tick_duration_seconds_bucket{phase="total"}[5m])))
sum by (server, server_instance) (rate(statesync_transport_bytes_total{server!="",direction="out"}[5m]))
sum by (client, client_instance) (rate(statesync_transport_bytes_total{client!="",direction="out"}[5m]))
statesync_client_rtt_seconds
rate(statesync_peer_bytes_total{server="lobby",direction="out"}[5m])
statesync_peer_metrics_coverage{state="untracked"}
```

Use the freshness/availability metrics when interpreting these queries. Rates and
percentiles require sufficient recent observations; they are not instantaneous CPU use.
See the Prometheus [exposition format](https://prometheus.io/docs/instrumenting/exposition_formats/)
and [naming guidance](https://prometheus.io/docs/practices/naming/).

## Verification

R098-R099 require a declared historical-series envelope, not just active caps. Let `A` be
the host active-detail cap, `b` its new-label burst, `r` its creation rate per second, `T`
the deployment retention horizon and `F` the reserved series per identity. Budget at least
`F * (A + b + ceil(r * T))` detail series plus bounded aggregate/application families.
This conservative model is not a measured TSDB memory cost; validate the real retention and
churn fixture and reject detail enablement without finite consistent inputs.

Qualified snapshot bridges share the same process-wide monotonic timebase, not unrelated
per-state zero origins. If confidence is unavailable, report the owner snapshot unavailable.
Operational alerts check snapshot availability/age and owner progress alongside HTTP `up`;
a live worker does not prove simulation health. Freeze one owner while continuing real
scrapes, replace bridge generations and test misaligned clocks.

Focused Busted tests cover name allocation/collisions, separate server/client-scoped meters,
same-state automatic registration, multiple owner-state bridges, lifecycle and generation
fencing. With a virtual clock, two servers must expose independently changed counters,
exact tick load and histogram buckets, correct units/escaping, and no unlabeled samples.
Exercise missing/expired snapshots, unregister during scrape, slow readers, malformed HTTP,
bind conflict, full queues/response limits and worker failure; assert bounded work,
explicit status, no partial success and ongoing server ticks. Verify enabling both OTLP and
Prometheus does not reset, duplicate or mix their values.

An explicitly selected disposable integration suite runs a real Prometheus server on an
isolated test network, scrapes the actual endpoint and queries its API for both server
label sets and expected metric values, including one client and one tracked connection.
Include a separate Lua-state bridge and test that stopped servers disappear. Pin images,
restrict access to local test resources, and clean
up only owned fixtures as in [Testing](Testing.md#external-integration-environments).
Measure scrape duration, bytes, memory, allocation and update/tick p50/p95/p99 versus the
same workload with telemetry disabled and with OTLP alone; set numeric fixture budgets
before the run. No runtime, scaling or security guarantee is claimed without those tests.
