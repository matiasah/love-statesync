# Telemetry

> **Status: disabled metric foundation implemented.** Class-owned Meter/MetricInstrument
> roles and bounded NoopMeter factories exist. Active aggregation, tracing, host ownership,
> exporters and the metric/span catalogue below remain target design.
> Logging separately has active scoped capture/privacy/rates with a bounded handoff queue,
> immutable batches, built-in encoders and a real standalone asynchronous memory destination;
> see [active capture](Logging.md#implemented-active-capture) and
> [implemented memory logging](Logging.md#implemented-asynchronous-memory-destination).
> That destination does not implement a root Telemetry facade or active metric export.

Networking problems are invisible without numbers. Telemetry is part of the foundation so
that every layer can record what it does. Disabled recording is minimal; mandatory local
counters and component logger-handle costs are measured, not assumed free.

The API follows OpenTelemetry's model (meter, instrument, tracer, span, resource,
attributes) so that exporting to an OpenTelemetry Collector is a direct mapping.

## Implemented disabled metric API

Import `statesync.telemetry.Meter`, `MetricInstrument` and `NoopMeter` directly; no root
`Telemetry` facade exists yet. `Meter.validate(object)` and
`MetricInstrument.validate(object)` require actual role ancestry and class-owned concrete
methods, rejecting abstract, unrelated and instance-callback implementations. Structural
role validation is not exporter/provider conformance evidence.

`NoopMeter:new({ budget = budget, name = "game.simulation", logger = optionalParent })`
reserves one logical `items` slot before acquiring its dedicated logger. It borrows the
Budget/logging parent; absent an explicit parent it derives from the budget's logger.
The required instrumentation name and metric names are ASCII, start with a letter, contain
only letters/digits/underscore/dot/hyphen, and are at most 128 bytes.
Invalid declarations fail before publishing an owner; diagnostic initialization failure
releases admission. Class-role validation precedes admission so an invalid subclass cannot
orphan an acquired logger. Provider resources never returned remain provider-owned.

| API | Implemented behavior |
| --- | --- |
| `meter:createCounter(name, options?)` | Shared immutable disabled counter; `add(value)` accepts finite nonnegative numbers, including zero and fractions. |
| `meter:createGauge(name, options?)` | Shared immutable disabled latest-value capability; `record(value)` accepts any finite signed number. |
| `meter:createHistogram(name, options?)` | Shared immutable disabled distribution capability; `record(value)` accepts any finite signed number. Producers separately enforce semantic bounds such as nonnegative durations. |
| `instrument:bind(attributes?)` | Cold validation of static semantic labels, returning the same shared capability; omitted attributes mean none. No labels/series/history are retained. |
| `instrument:isEnabled()` | Always false; does not sample time, inspect a producer or start a consumer. |
| `instrument:getKind()` | `"counter"`, `"gauge"` or `"histogram"`. |
| `meter:getScope()` | Original instrumentation name, including after retirement. |
| `meter:dispose()` | Shared success after retiring owned logging/accounting; borrowed parents are not disposed. Fences new declarations before cleanup. |

`options` may contain only `unit` and `description`. Unit defaults to empty: at most
32 ASCII letters/digits or `_{}%./*-`, including UCUM-like values such as `"By"`,
`"ms"` and `"{packet}/s"`. Description defaults to empty canonical UTF-8, at most
1,024 bytes. These limits live in the bootstrap `Limits` catalogue, not per-object
format configuration. Options, attributes and meter declarations must be plain tables.

At most 16 labels may be bound, each a nonempty canonical UTF-8 string of at most
64 bytes. Allowed keys are `class`, `operation`, `event`, `type`, `direction`,
`endpoint`, `delivery`, `profile`, `outcome`, `reason`, `kind`, `phase`, `state`,
`status`, `signal`, `route`, `result`, `resource`, `origin`, `mode` and `zone`.
Values must be approved bounded semantic categories, **not identities or sensitive data**:
for example `endpoint="client"` means a logical endpoint role, never its address.
The vocabulary/byte checks cannot establish the meaning or secrecy of arbitrary game
strings; the game remains responsible for those values. Account/session/net ids, raw
addresses, credentials and payload keys are disallowed. Optional connection pseudonyms
need the separately planned opt-in quotas and are not accepted by this default API.

Recording creates no samples/results/tokens per observation: all three kinds return one
shared immutable `Result.success("filtered")` for valid input. This is deliberate consumer
absence, **not measured zero**, successful aggregation, delivery or a required health/stat
counter. Wrong operations (counter `record`, gauge/histogram `add`) return shared
`invalid_metric_operation`; malformed/nonfinite input or negative counter quantities
return shared `invalid_metric_value` without conversion. There are no observation-level
attributes, clocks, output, queues, callbacks, snapshots or optional imports.

The three kind-wide immutable capabilities retain **no** factory, descriptor, labels,
budget or logger. Therefore retained disabled capabilities remain inert and return
`"filtered"` after their originating factory retires; they cannot be enabled in place or
turned into another scope's live instruments. Future active configuration must bind
appropriate new instruments. This no-owner lifetime rule is specific to disabled
capabilities, not permission to record through retired active providers.
New declarations after cleanup starts fail `meter_closed`. Recursive disposal returns
`meter_in_use`; diagnostic cleanup failure returns `meter_disposal_failed` and retains
its cold reservation with declarations fenced until explicit disposal retry.

```lua
local NoopMeter = require("statesync.telemetry.NoopMeter")
local meter = NoopMeter:new({ budget = budget, name = "game.simulation" })
local ticks = meter:createCounter("game.ticks", { unit = "{tick}" })
    :bind({ phase = "simulation" })
local admission = ticks:add(1)
if not admission.ok then return nil, admission.error end
-- admission.value == "filtered": no metric has been stored or exported.
local retired = meter:dispose()
if not retired.ok then return nil, retired.error end -- retain meter for cleanup retry
```

Nine focused cases cover exact metadata ceilings, disallowed identities, malformed
observations, role/callback rejection, constructor rollback, diagnostic reentrancy/retry
and actual collection of retired factories/declaration graphs with instruments retained.
The real bound counter/gauge/histogram recording loop uses the shared isolated warmed
10,000-cycle/4 KiB Lua-heap guard. It excludes cold declarations, caller-created metadata,
active recording/export, mandatory stats counters, native/RSS and whole-frame JIT churn.
The following pipeline, catalogue and exporter examples describe future active behavior,
not APIs supplied by NoopMeter.

## Pipeline

```text
  transport, connection, schema, session, world, replication,
  spatial, transfer, cluster
        |
        |  record through instruments created at construction
        v
+---------------------------------------------------------------+
|                         Telemetry API                         |
|                                                               |
|   Meter               Tracer                Logger            |
|   counters            spans, links          leveled,          |
|   gauges              trace context         structured        |
|   histograms          sampling              records           |
+-------------------------------+-------------------------------+
                                |
                                v
+---------------------------------------------------------------+
|          in-process aggregation and bounded batching          |
+----------+-------------------------+-----------------+--------+
           |                         |                 |
           v                         v                 v
+--------------------+   +------------------+   +------------------+
|   MemoryExporter   |   | ConsoleExporter  |   | OtlpHttpExporter |
+----------+---------+   +------------------+   +--------+---------+
           |                                             |
           v                                             v
   net graph, specs,                              OpenTelemetry
   server:stats()                                 Collector
```

An optional application-level `PrometheusHost` independently publishes bounded
server- and client-instance metric snapshots for HTTP scraping. Individual connection
detail is separately opt-in and bounded. It neither requires a Collector nor exports logs
or traces; see [Prometheus metrics endpoint](Prometheus.md).

## Design rules

| Rule | Reason |
| --- | --- |
| No signal consumer means no optional work | Without a metric exporter, ordinary instruments are shared no-ops; without a trace exporter, spans are not created; without log routes/bridges, logger sites are no-ops. Explicit log routes do not enable metrics/traces. Required bounded admission/health/`stats()` counters remain; include their local cost in the disabled baseline. |
| Instruments and log sites are created once | Metric recording is a number update without per-event string/table construction. Enabled logs have separately budgeted scalar validation/capture; filter before building dynamic values. See [Logging](Logging.md). |
| Attributes are bound ahead of time | `counter:bind({ class = "Player" })` returns a handle used on the hot path. Attribute sets are never built per event. |
| Low cardinality by default | Metric attributes use bounded schema class/operation/event names, delivery modes, profiles, outcomes, directions, zones, and reason codes. Optional connection detail uses only bounded, short-lived, locally generated pseudonyms under explicit quotas; see [Prometheus](Prometheus.md#optional-per-connection-metrics). Account/user, request, transaction, event occurrence and net ids, addresses, and payloads are never metric attributes. |
| Bounded | Pending signals/batches have count/byte/work bounds. Reject/drop new unadmitted best-effort work explicitly and count it; log error reserves, per-route queues, memory-history eviction and expiry follow [Logging](Logging.md#bounds-failure-isolation-and-lifecycle). Durable records are not telemetry buffers. |
| Export never blocks | Exporters use bounded asynchronous adapters, including on workers; see [Non-blocking execution](NonBlocking.md). |
| No secrets | Credentials, resume tokens, tickets, and message bodies are never recorded. |

## Metrics

| Metric | Type | Attributes | Unit |
| --- | --- | --- | --- |
| `statesync.instance.uptime` | gauge | — | s since monitoring-instance registration |
| `statesync.server.uptime` | gauge | — | s since successful server start |
| `statesync.client.state` | gauge | state | one-hot client state |
| `statesync.client.health` | gauge | status | one-hot local client health |
| `statesync.client.update.duration` | histogram | — | ms |
| `statesync.client.rtt` | gauge | — | ms, smoothed RTT for the current server connection |
| `statesync.client.loss` | gauge | — | ratio in the current connection's loss window |
| `statesync.client.accounted.memory` | gauge | — | bytes in measured client-owned buffers/pools |
| `statesync.client.cpu.time` | counter, optional | — | s of provably client-attributable CPU time |
| `statesync.client.cpu.measurement.available` | gauge | — | 0 or 1 |
| `statesync.transport.datagrams` | counter | endpoint, direction | datagrams |
| `statesync.transport.bytes` | counter | endpoint, direction | bytes |
| `statesync.transport.observation.available` | gauge | endpoint | 0 or 1 |
| `statesync.transport.dropped` | counter | endpoint, reason | datagrams |
| `statesync.transport.errors` | counter | endpoint, direction, kind | errors |
| `statesync.connection.packets` | counter | endpoint, direction | protocol packets |
| `statesync.connection.rtt` | histogram | endpoint | ms |
| `statesync.connection.packets.lost` | counter | endpoint | packets |
| `statesync.connection.pings` | counter | endpoint, outcome | ping probes |
| `statesync.connection.timeouts` | counter | endpoint, kind | timeouts |
| `statesync.connection.messages` | counter | endpoint, direction, delivery | messages |
| `statesync.connection.resends` | counter | endpoint | messages |
| `statesync.connection.queue.depth` | gauge | endpoint, delivery | messages |
| `statesync.connection.queue.bytes` | gauge | endpoint, delivery | bytes |
| `statesync.connection.reliable.inflight` | gauge | endpoint | messages |
| `statesync.connection.fragments.pending` | gauge | endpoint | reassemblies |
| `statesync.connection.fragments.expired` | counter | endpoint | reassemblies |
| `statesync.connection.budget` | gauge | endpoint | bytes/s |
| `statesync.session.peers` | gauge | state | peers |
| `statesync.server.peers.limit` | gauge | — | joined-peer capacity |
| `statesync.server.sessions.limit` | gauge | — | session capacity |
| `statesync.session.joins` | counter | outcome, reason | attempts |
| `statesync.session.join.duration` | histogram | outcome | ms |
| `statesync.session.reconnects` | counter | outcome | attempts |
| `statesync.session.disconnects` | counter | reason | disconnects |
| `statesync.session.tick.duration` | histogram | phase | ms |
| `statesync.session.tick.budget` | gauge | — | s |
| `statesync.session.tick.load` | gauge | — | ratio of last total tick duration to budget |
| `statesync.session.tick.lag` | gauge | — | s behind the scheduled tick |
| `statesync.session.ticks.dropped` | counter | — | ticks |
| `statesync.server.update.duration` | histogram | — | ms |
| `statesync.server.accounted.memory` | gauge | — | bytes in measured server-owned buffers/pools |
| `statesync.server.cpu.time` | counter, optional | — | s of provably server-attributable CPU time |
| `statesync.server.cpu.measurement.available` | gauge | — | 0 or 1 |
| `statesync.schema.manifest.bytes` | gauge | — | bytes |
| `statesync.schema.unbound` | counter | kind | items |
| `statesync.world.entities` | gauge | class | entities |
| `statesync.control.changes` | counter | outcome, reason | changes |
| `statesync.control.rejected` | counter | reason | inputs |
| `statesync.replication.bytes` | counter | class | bytes |
| `statesync.replication.updates` | counter | class | records |
| `statesync.replication.scope` | histogram | — | entities |
| `statesync.replication.deferred` | counter | — | views |
| `statesync.replication.baselines` | counter | outcome | baselines |
| `statesync.replication.baseline.duration` | histogram | outcome | ms |
| `statesync.replication.apply.duration` | histogram | — | ms |
| `statesync.client.interpolation.underruns` | counter | — | underruns |
| `statesync.client.server.tick.age` | gauge | — | s since the last observed advancing server tick |
| `statesync.replication.viewport.reports` | counter | outcome, reason | reports |
| `statesync.replication.viewport.classification.duration` | histogram | — | ms |
| `statesync.replication.viewport.refresh.duration` | histogram | — | ms |
| `statesync.operation.calls` | counter | operation, direction | calls |
| `statesync.operation.duration` | histogram | operation | ms |
| `statesync.operation.rejected` | counter | operation, reason | calls |
| `statesync.transaction.outcomes` | counter | profile, outcome | transactions |
| `statesync.transaction.commit.duration` | histogram | profile | ms |
| `statesync.transaction.prepared` | gauge | profile | reservations |
| `statesync.durable.requests` | counter | outcome | requests |
| `statesync.durable.outbox.pending` | gauge | kind | entries |
| `statesync.event.occurrences` | counter | type, direction, outcome | events |
| `statesync.event.listeners` | gauge | type | listeners |
| `statesync.event.listener.errors` | counter | type | errors |
| `statesync.event.subscriptions` | gauge | type | subscriptions |
| `statesync.event.replay.gaps` | counter | type, reason | gaps |
| `statesync.event.cursor.lag` | histogram | type | events |
| `statesync.transfer.bytes` | counter | direction | bytes |
| `statesync.transfer.active` | gauge | direction | transfers |
| `statesync.cluster.handoffs` | counter | result | handoffs |
| `statesync.cluster.rebalance.proposals` | counter | mode, outcome, reason | proposals |
| `statesync.cluster.rebalance.duration` | histogram | outcome | ms |
| `statesync.cluster.rebalance.sample.age` | histogram | — | ms |
| `statesync.cluster.replicas` | gauge | kind | entities |
| `statesync.cluster.members` | gauge | state | zones |
| `statesync.cluster.view` | gauge | — | view id |
| `statesync.cluster.joins` | counter | result | joins |
| `statesync.cluster.slots.moved` | counter | reason | slots |
| `statesync.cluster.takeovers` | counter | result | slots |
| `statesync.cluster.backup.lag` | histogram | — | ms |
| `statesync.world.transfers` | counter | outcome, profile | transfers |
| `statesync.world.transition.duration` | histogram | outcome | ms |
| `statesync.cluster.replica.lag` | histogram | state | ms |
| `statesync.cluster.replica.baselines` | counter | outcome | baselines |
| `statesync.cluster.fenced` | counter | — | events |
| `statesync.resilience.stalls` | counter | — | frames |
| `statesync.resilience.errors` | counter | origin | errors |
| `statesync.resilience.audit.mismatches` | counter | — | entities |
| `statesync.resilience.resyncs` | counter | reason | resyncs |
| `statesync.resilience.load.level` | gauge | — | level |
| `statesync.resilience.checkpoints` | counter | result | checkpoints |
| `statesync.resilience.health` | gauge | status | 0 or 1 |
| `statesync.security.violations` | counter | kind | events |
| `statesync.admission.dropped` | counter | stage, reason | datagrams |
| `statesync.admission.bytes` | counter | stage, outcome | bytes |
| `statesync.admission.budget.exhausted` | counter | stage, resource | events |
| `statesync.admission.jobs` | gauge | kind | jobs |
| `statesync.admission.overload` | gauge | mode | 0 or 1 |
| `statesync.telemetry.dropped` | counter | signal | items |
| `statesync.logging.records` | counter | level, outcome | enabled emissions, not one count per fan-out route |
| `statesync.logging.deliveries` | counter | route, outcome, reason | route deliveries |
| `statesync.logging.queue.records` | gauge | route | pending records |
| `statesync.logging.queue.bytes` | gauge | route | pending bytes |
| `statesync.logging.queue.age` | gauge | route | s, oldest pending record |
| `statesync.logging.adapter.errors` | counter | route, kind | failures |
| `statesync.logging.health` | gauge | route, state | one-hot route state |
| `statesync.traversal.attempts` | counter | outcome | completed/cancelled/failed probe schedules, not connections |
| `statesync.traversal.probes` | counter | kind, event | observation/punch probes queued, sent or failed |
| `statesync.traversal.active` | gauge | — | active attempts and pending observations |
| `statesync.peer.metrics.enabled` | gauge | — | 0 or 1 |
| `statesync.peer.metrics.coverage` | gauge | state | tracked or untracked connections |
| `statesync.peer.metrics.suppressed` | counter | reason | tracking admissions suppressed |
| `statesync.peer.duration` | gauge | connection | s since connection establishment |
| `statesync.peer.observation.available` | gauge | connection | 0 or 1 |
| `statesync.peer.bytes` | counter | connection, direction | connection-attributable bytes |
| `statesync.peer.packets` | counter | connection, direction | protocol packets |
| `statesync.peer.rtt` | gauge | connection | ms, smoothed RTT |
| `statesync.peer.rtt.variance` | gauge | connection | ms, smoothed RTT variation |
| `statesync.peer.loss` | gauge | connection | sliding-window loss ratio |
| `statesync.peer.pings` | counter | connection, outcome | ping probes |
| `statesync.peer.resends` | counter | connection | messages |
| `statesync.peer.queue.depth` | gauge | connection, delivery | messages |
| `statesync.peer.queue.bytes` | gauge | connection, delivery | bytes |
| `statesync.peer.receive.idle` | gauge | connection | s since last valid received packet |

Per-class and per-operation byte counters are the equivalent of Unreal's network profiler:
they show which declaration is spending the bandwidth.
Viewport refresh duration measures server-side classification-to-send time, not the
unobservable instant at which a client actually saw an entity. Do not export camera
coordinates or client dimensions as metric labels or log payloads.
Tick load uses wall-clock tick duration, can exceed 1, and is not CPU utilization.
The [Prometheus catalog](Prometheus.md#performance-and-load-metrics) defines measurement
boundaries, per-instance scope, freshness and why shared process memory and CPU are not
attributed to individual instances. `statesync.peer.*` samples with a `connection` label
are emitted only when connection detail is enabled; their aggregate coverage instruments
do not carry the `connection` label. Unavailable measurements are omitted, not zeroed.
With [multiple sessions](MultiSession.md) on one connection, connection counters and RTT
are recorded once, while session counts and per-session work remain separate. Do not sum
the same connection's packet, byte or latency measurements once per session.

## Traces

| Span | Covers |
| --- | --- |
| `statesync.connect` | Handshake from first request to accept or failure |
| `statesync.negotiate` | Manifest transfer and binding |
| `statesync.baseline` | Baseline build, transfer, and apply |
| `statesync.operation <Class.name>` | One operation: a sender span and a handler span on the other side |
| `statesync.transaction` | Stage, prepare, durable decision, apply, and recovery of one request |
| `statesync.event` | Sampled publication, dispatch/replay, and consumer processing linked by event id |
| `statesync.transfer` | One file transfer |
| `statesync.handoff` | One handoff of an entity's management between zones |
| `statesync.cluster.join` | One zone joining, from the first handshake to active |
| `statesync.cluster.takeover` | One takeover, from suspicion to the promoted entities running |
| `statesync.checkpoint` | One checkpoint written or restored |
| `statesync.tick` | One server tick, sampled |

### Trace context on the wire

A traced operation carries W3C trace context: a 16-byte trace id, an 8-byte span id, and a
flags byte. It is written as a built-in prefix frame in front of the message, only when the
call is sampled, so untraced traffic pays nothing. The receiving dispatcher opens the handler
span as a child of the sender's span, which gives one trace from a server call to a client
handler, or across zones.

Sampling is decided on the sending side: a global ratio, a per-operation `traced` setting,
or always for a peer flagged for debugging.

## Logs

The canonical [Logging plan](Logging.md) defines registered `LogSite`s, typed immutable
records, safe context/trace correlation, level/rate policy, independent routes, class-based
adapters and versioned formats. Each runtime component owns a dedicated scoped logger
handle. One library-level format applies to all byte destinations, defaulting to text if
the game omits `sync.Logging:configure`; no per-object/route formatter is accepted.
Levels remain `debug`, `info`, `warn`, `error`.
Memory, injected async streams/files and native OTLP are separate destinations; text,
JSON Lines and logfmt are representations, not new logger implementations.

Protocol violations, bind summaries, session transitions and contained errors use stable
bounded sites, not per-packet payload dumps. Privacy is applied before capture/journal/
fan-out. Optional peer correlation is a bounded local pseudonym, not a raw session id.
Raw exception text/objects are not automatically logged.

Logging routes share the `Telemetry` owner but not one destination's queue/failure.
With explicit `logging.routes`, those routes replace automatic log bridges from registered
exporters; metric/trace export is unchanged. With routes omitted, registered log-capable
exporters receive one bridge each. Never register the same OTLP path twice.
`statesync.telemetry.dropped{signal="logs"}` counts unsuccessful route deliveries, not
unique lost gameplay events or memory-history overwrites. Ambiguous remote delivery stays
explicitly unknown in route status; it is not proof the destination saw nothing.

## Exporters

| Exporter | Purpose |
| --- | --- |
| `MemoryExporter` | Keeps recent metric values and short time series. Backs graph/spec inspection; required `stats()` counters also exist without export. Log history uses `MemoryLogAdapter`. |
| `ConsoleExporter` | Periodic summaries plus a compatibility log bridge through an injected non-blocking sink. Do not mix summaries with machine-readable log streams; see [Logging](Logging.md#otlp-mapping-and-existing-exporters). |
| `OtlpHttpExporter` | OTLP over HTTP with JSON encoding to an OpenTelemetry Collector. |
| `PrometheusHost` | Optional shared process endpoint for registered server/client snapshots and opt-in connection metrics; independent of OTLP. |

The scrape host is installed before constructing automatically registered servers and
clients. Every sample has its owning server or client label pair; opt-in connection
samples also carry a bounded local pseudonym. The host never copies application-wide
resource totals into per-instance series. Multiple LÖVE owner states require explicit
bridges. See [Prometheus](Prometheus.md) for identity, freshness, wire format, resource
limits, security and acceptance tests.

### OTLP exporter

| Aspect | Design |
| --- | --- |
| Protocol | OTLP/HTTP, JSON payloads, `POST` to `/v1/metrics`, `/v1/traces`, and `/v1/logs` (collector default port 4318). |
| Batching | Metrics are exported on an interval as cumulative sums and histograms. Spans and logs are batched by count and age. |
| Non-blocking | Drive a bounded non-blocking TCP/HTTP state machine from `update`, or use an injected compatible async transport. An optional worker must also be entirely non-blocking. Reject unsupported DNS, HTTP or TLS capabilities explicitly. |
| Failure | Retry only protocol-retryable failures with bounded backoff/age, then report/count loss or unknown delivery. Partial success is terminal, not retried. Telemetry never backpressures gameplay. |
| Resource | Bind safe service/build/pipeline resource metadata once. Preserve each server/client/zone's scoped context; shared telemetry must not relabel old records with another instance's current identity. |
| TLS | LÖVE 11.x ships LuaSocket without TLS. The exporter therefore targets a collector on the same host or a trusted network, and that collector forwards securely. A host may supply a compatible secure HTTP transport subclass to do otherwise. |

```lua
local telemetry = sync.Telemetry:new({
    resource = { ["service.name"] = "arena-server" },
    exporters = {
        sync.exporters.MemoryExporter:new(),
        sync.exporters.OtlpHttpExporter:new({ endpoint = "http://127.0.0.1:4318", interval = 10 }),
    },
    traceRatio = 0.01,
})

local server = sync.Server:new({ telemetry = telemetry })
```

The host starts this injected `telemetry`, drives `telemetry:update(dt)` once per host
update after producers, and stops it after their drain, inspecting lifecycle handles.
Servers/clients borrow it for recording and do not each pump or close shared exporters.
The default no-op configuration needs no additional pump. See
[logging lifecycle](Logging.md#bounds-failure-isolation-and-lifecycle).

## Inspection without a collector

R019/R095 require one host lifecycle/update owner for injected shared Telemetry. Reject
conflicting ownership/driver registration, drain producers before host shutdown and never
close it from a borrowing server. Default no-op instrumentation still has measured core
handle/counter cost; no configured logging route intentionally produces no output.

Deployments needing diagnostics assign an independent observer for logging/export health;
the failed signal cannot be its own only alarm. Connection-detail opt-in is exporter-local,
with aggregate coverage retained when quota refuses detail. Enabling one consumer never
silently adds high-cardinality labels to another (R098).

| Tool | Shows |
| --- | --- |
| `server:stats()`, `client:stats()` | Totals and rates as plain tables |
| `peer:stats()` | Round-trip time, loss, bytes in and out, queue depths, scope size, and optional current local monitoring pseudonym and tracking status |
| `schema:describe()` | Ids, formats, and size bounds of every message type |
| Net graph data | Per-interval series from `MemoryExporter`; the demo draws it |
| Packet log | Optional ring of recent packet headers and message ids per connection, for debugging |
| Event journal | `server:journal()`: bounded safe diagnostic records, reasons and optional sanitized stack locations with retention gaps; see [Resilience](Resilience.md#event-journal) |

Telemetry must not become a failure of its own. Exporter/formatter exceptions update
out-of-band safe status/counters; never recursively log through the failing pipeline.
Disable invalid providers and apply bounded retry/backoff only where supported.
Dead workers restart only after safe reclamation; otherwise quarantine them within limits
and report degraded. No failure may block the update loop or silently switch destinations.

The planned Busted integration suite uses a real disposable OpenTelemetry Collector and an
observable downstream receiver, testing all three signals and outage behavior. It is
explicitly selected and supplements the in-memory exporter tests; see
[Testing](Testing.md#otlp-collector-acceptance).

## Game instruments

A game may create its own instruments and spans from the same `Meter` and `Tracer`, so its
metrics leave through the same exporters and its spans join the same traces.
