# Telemetry

> **Status: metric foundation partially implemented.** Class-owned Meter/MetricInstrument
> roles, bounded NoopMeter and NoopTracer factories, local MemoryMeter aggregation,
> caller-driven MemoryExporter history, and bounded local MemoryTracer durations exist.
> A bounded shared `Telemetry` host creates disabled or explicitly selected caller-owned local
> memory scopes and can drive a borrowed active capture, memory-route pump, and up to
> eight borrowed local metric exporters. Selected or all-local-meter/log flushes are
> available; general trace and external-export barriers,
> distributed tracing, external exporters and the metric/span catalogue remain target design.
> Logging separately has active scoped capture/privacy/rates, bounded immediate fan-out,
> immutable batches, built-in encoders and a real standalone asynchronous memory destination;
> see [active capture](Logging.md#implemented-active-capture) and
> [implemented memory logging](Logging.md#implemented-asynchronous-memory-destination).

Networking problems are invisible without numbers. Telemetry is part of the foundation so
that every layer can record what it does. Disabled recording is minimal; mandatory local
counters and component logger-handle costs are measured, not assumed free.

The API follows OpenTelemetry's model (meter, instrument, tracer, span, resource,
attributes) so that exporting to an OpenTelemetry Collector is a direct mapping.

## Implemented scoped telemetry host

Import `statesync.telemetry.Telemetry` directly. `Telemetry:new({ budget = budget,
completions = completions, logger = optionalParent })` borrows a live budget and the exact
`CompletionQueue` belonging to that budget; it owns a diagnostic child and reserves two
logical items plus two for active logging and two per selected metric exporter.
Construction freezes the one library-copy `Logging` selection, defaulting
to text. Unsupported options, including external exporters or a per-host format, are rejected.
Both metric and trace scopes default to disabled. The host can instead create explicitly
selected local memory meters and tracers as described below; it does not own those scopes,
their recordings or any exporter. Active logging and borrowed local metric exporters
are opt-in as described below. The host
provides no external export, distributed tracing or durability. Its flush does not flush
separately owned metric/tracer scopes or exporters.

The host has one exact-identity lifecycle driver. Call `claimDriver(token)` with an opaque
table before lifecycle calls; another identity cannot claim or drive it. `releaseDriver(token)`
requires no pending host operation or retained pump work. The token is an ownership convention, not a security
boundary against direct private-field access. Borrowers obtain their own signal handles;
they must not drive or dispose the host or its completion queue.

| API | Implemented behavior |
| --- | --- |
| `start(token)` | Admit a caller-owned completion handle; an update transitions `constructed` to `running`. |
| `getLogger(component, context?)` | Construct an independently owned disabled or configured active component logger while running. |
| `getMeter(name)`, `getTracer(name)` | Construct independently caller-owned disabled or configured local memory scopes while running; each borrows the budget. |
| `flush(token, options?)` | With active logging, capture route watermarks and return the pump's caller-owned handle; otherwise admit a host-only barrier. It never samples separately owned scopes. |
| `stop(token, options?)` | With active logging, permanently fence producers and drain captured routes without stopping borrowed adapters; otherwise fence new factories and complete a host-only stop. |
| `update(token)` | Drive at most one selected metric-export update, one pump route and one host lifecycle decision; never dispatch completion observers. |
| `captureMetrics(token, index?)` | Synchronously capture one selected local meter now; the one-based index defaults to one. This is not a log or cross-signal barrier. |
| `flushSignals(token, options?, index?)` | Capture one selected local meter, then admit the active logging pump's flush; the index defaults to one. Return separate metric sequence and log-admission evidence. |
| `flushAllSignals(token, options?)` | Capture every selected local meter in order, then admit one active logging flush; return all captured sequences and log-admission evidence. |
| `status()` | Read the host state, pending slot, driver ownership and frozen format without progressing work. |
| `dispose()` | Retire host-owned diagnostics and reservation after stop (or before start), with no driver or pending operation; retry cleanup failures. |

Per-scope provider/recording options are unsupported and rejected rather than silently
treated as disabled. Choose memory scopes at host construction:

```lua
local Telemetry = require("statesync.telemetry.Telemetry")
local telemetry = Telemetry:new({
    budget = budget, completions = completions,
    metrics = { mode = "memory", maximumInstruments = 4, maximumSeries = 8 },
    tracing = { mode = "memory", clock = clock, maximumActiveSpans = 4, maximumFinishedSpans = 16 },
})
-- After claiming the driver and starting the host:
local meter = telemetry:getMeter("component.scope")
local tracer = telemetry:getTracer("component.scope")
assert(meter:createCounter("requests"):add(1).ok)
local span = tracer:startSpan("operation")
assert(span:finish().ok)
local counters = meter:snapshot()
local durations = tracer:readPage()
-- The scope owners inspect results and dispose both scopes themselves.
```

Selections are copied and fixed at construction, not changed by mutating the input tables.
`metrics` accepts `mode = "disabled"` or `"memory"`; a memory selection optionally sets
`maximumInstruments` and `maximumSeries` (defaults 32 and 128). `tracing` accepts the
same modes; memory requires a borrowed `clock` and optionally sets `maximumActiveSpans`
and `maximumFinishedSpans` (defaults 16 and 128). Bounds use the existing providers'
bootstrap ceilings. Disabled profiles reject memory-only options; unknown modes, keys,
malformed bounds, unavailable clocks or exhausted budgets fail explicitly. A memory
selection never falls back to a no-op. Each new scope reserves its own finite capacity
from the borrowed budget; creation can fail independently without closing the host.
The host and every created memory tracer borrow the supplied clock, which must outlive
them and is never closed by them. Recording, observation and cleanup follow the existing
[local meter](#implemented-local-metric-aggregation) and [local tracer](#implemented-local-duration-tracing)
contracts. Metrics from distinct scopes are not automatically aggregated, and local span
durations do not implement distributed propagation.

Only one host lifecycle operation may be pending. Its handle is caller-owned and must be
disposed after completion and observer delivery. The host borrows the completion owner;
its owner separately calls `completions:update()` to dispatch observers and disposes it
only after all handles retire. An interrupted handle admission returns
`telemetry_admission_unknown` with the admitted handle in `value`; keep updating the host
to publish its failure. A publication failure retains the decided result for retry.
With logging disabled, cancellation before a decision cancels the operation and
cancelling stop reopens scoped factory creation; flush and stop reject options.
Previously returned scoped handles are not owned or retired by host stop/disposal: each
consumer disposes its own handles, and the borrowed budget must outlive them. Failed scope
construction or cleanup follows the individual scope's documented ownership contract.
Successful host disposal releases its clock reference without closing the borrowed clock;
live tracing scopes retain their own references until they are retired.

```lua
local Telemetry = require("statesync.telemetry.Telemetry")
local telemetry = Telemetry:new({ budget = budget, completions = completions })
local driver = {}
assert(telemetry:claimDriver(driver).ok)
local started = telemetry:start(driver).value
assert(telemetry:update(driver).ok)
assert(started:result().ok)
assert(started:dispose().ok)
local componentLogger = telemetry:getLogger("Component")
local meter = telemetry:getMeter("component.scope")
local tracer = telemetry:getTracer("component.scope")
-- Each consumer retires its own scopes before the borrowed budget is disposed.
componentLogger:dispose()
assert(meter:dispose().ok)
assert(tracer:dispose().ok)
local stopped = telemetry:stop(driver).value
assert(telemetry:update(driver).ok)
assert(stopped:result().ok)
assert(stopped:dispose().ok)
assert(telemetry:releaseDriver(driver).ok)
assert(telemetry:dispose().ok)
```

### Active memory-route logging

Construct a routed `LogCapture` and `LogRoutePump` as described in
[Logging](Logging.md#implemented-bounded-immediate-fan-out), with started memory adapters.
Pass `logging = { capture = capture, pump = pump }` to the host. Both must borrow the
same budget, capture and pump must reference the same fanout and clock source, the pump
must use the host's exact completion owner and claim every fanout route, and adapter
clocks must use that source. Invalid, already claimed, faulted or incompatible owners
fail construction; failed claim rollback releases acquired claims or returns a fenced
host for explicit disposal retry. The selection is copied and cannot be changed later.

The host claims the capture's lifecycle and the pump's exclusive driver; it borrows
both and does not dispose them or their adapters. While running, `getLogger` returns an
active capture logger. Each consumer still disposes its own logger. The owner calls
`telemetry:update(token)` to drive the pump, and separately drives the shared completion
queue for observer callbacks. Other callers cannot drive or dispose the claimed pump or
close/dispose the claimed capture. The library-wide format remains frozen at host
construction; the memory destination retains structured records rather than formatted bytes.

`flush(token, { deadline = absoluteTime })` captures the pump's route watermarks at
admission. `stop(token, { deadline = absoluteTime })` seals cancellation, permanently
fences producers and drains the captured routes, leaving borrowed adapters running.
Deadlines are optional and default to two seconds. Both return the **pump's exact
caller-owned handle**, not a second bridged handle; terminal evidence and errors follow
the [pump contracts](Logging.md#bounded-all-route-pump-stop). A failed admission may
carry that handle in `value`; retain it and continue host updates. Flush cancellation
is supported, but a successfully admitted active stop cannot be cancelled. A failed
or uncertain fence is never reopened; a terminal stop leaves the host stopped whenever
the pump reports that fencing may have occurred. Pump update faults surface as
`telemetry_log_pump_failed`; keep updating to resolve retained obligations.

After stop, continue updates until outstanding pump work retires before releasing the
host driver. Dispose the host to release its capture/pump claims; the caller then
closes or disposes those borrowed owners and their adapters. Host stop does not fence
recordings through already issued memory metric/tracer scopes. Their callers must stop
producers, inspect data and dispose each scope. External exporters and distributed
context propagation require further capabilities.

### Host-driven local metric history

The optional top-level `metricExporter` selects one existing concrete `MemoryExporter`.
Alternatively, `metricExporters` selects a dense ordered array of one through eight
existing concrete exporters, each with a distinct concrete `MemoryMeter`. The options
are mutually exclusive, and the host copies the array; `status().metricExportCount`
reports its fixed length. Duplicate exporters or meters, sparse arrays and selections
above the bootstrap `telemetryMetricExporters` limit are rejected. Selection does not
automatically include or aggregate meters returned by `getMeter`. Construct each exporter
and meter with the host's exact budget and a live borrowed clock, then pass the exporter
or array to `Telemetry:new`. Each guarded clock and source, meter, budget and claim
identity is checked at construction and rechecked after all ownership acquisitions.
Invalid, busy, faulted or already claimed owners are rejected. Exporters may use clock
sources independent of one another and of logging; each deadline and sampling interval
remains in its own clock domain.

The host borrows each pair, claims each exporter's exclusive driver and each meter's
lifecycle, and releases those claims during host disposal. Recording and history reads
remain available to their callers, but other drivers cannot update or dispose the
exporter and the meter cannot be disposed while claimed. Keep the borrowed clock and
budget alive, and retire the exporter and meter yourself after host disposal. A failed
claim rollback or disposal retains any outstanding claim and accounting for explicit
retry; it must not be discarded. The exporter retains its configured sampling interval,
capacity, history and failure behavior.

Host updates visit at most one selected exporter per call in round-robin order while the
host is running or stopping, before advancing its lifecycle. A failed exporter does not
starve the next one; the interval of a selection is therefore also constrained by how
often the host is driven. For multiple exporters, `telemetry_metric_export_failed` carries
`{ index = selectedIndex, error = underlyingError }` in `value`; the single-exporter
form keeps its underlying error string in `value` when available. Concurrent update-stage
failure evidence includes `metricIndex` when a metric exporter failed.

The update that completes startup does not itself sample, and updates after stop do not
sample. A log flush can happen to drive a sample, but its completion is **not** a metric
or cross-signal barrier, and stop does not promise a final sample of every recording.
While running, the exact host driver can call `captureMetrics(token, index?)` to take one immediate
sample regardless of the interval. It returns `telemetry_metric_export_unavailable` when
no exporter was selected, or `telemetry_metric_export_failed` with the underlying error
when capture fails. Capture is synchronous, does not drive logging or publish completion
observers, and resets the exporter's next periodic deadline from the sample time. It does
not coordinate other meters, tracers or log watermarks. Quiesce relevant producers when
the application needs an application-defined consistent observation. The host still
attempts its lifecycle advancement if exporter update fails. If multiple update stages fail together,
`telemetry_update_failed` returns boolean `publication`, `logPump` and `metricExporter`
fields in `value` so no simultaneous failure is hidden. Continue driving or retire the
owners according to their individual failure and cleanup contracts.

```lua
local telemetry = Telemetry:new({
    budget = budget, completions = completions, metricExporters = { networkHistory, worldHistory },
})
-- Claim a driver and complete startup before capturing.
local captured = telemetry:captureMetrics(driver, 2)
assert(captured.ok, captured.error)
-- Each history and its meter remain caller-owned after host disposal.
```

### Selected local metric/log flush

When borrowed local metric exporters and active logging are configured,
`flushSignals(token, { deadline = absoluteLogClockTime }, index?)` synchronously captures
one selected meter and then admits the existing log flush. The one-based index defaults
to one; invalid indices fail before capture. Omit the deadline to use the pump's
default. The successful result's `value.metricIndex` and `value.metricSequence` identify the recorded local frame;
`value.logAdmission` is the pump's exact admission Result, whose `value` is the
caller-owned log handle. Keep driving the host and inspect that handle's terminal result:
admission alone does not mean log delivery succeeded. The metric sample and log watermark
are **ordered, separate cuts**, not an atomic snapshot. Capture happens first, and
intervening activity can appear in the later log watermark. Only the selected meter and
configured log routes are covered; tracers, other meters, external exporters and durability
are not. Metric history may evict the sample before log completion; a sequence is evidence
of capture, not a retention pin.

Malformed options, unavailable selections, an incorrect driver, a pending host job and
metric capture failures are rejected before log admission. If log admission fails after
the sample, the result is `telemetry_signal_flush_log_admission_failed` with the same
receipt in `value`; the sample is not undone. Inspect `value.logAdmission` even on failure:
an uncertain admission can carry an exact handle that must still be driven and retired.
Cancelling or failing the log handle also does not undo the sample.

`flushAllSignals(token, options?)` follows the same contract but captures every selected
meter in index order before admitting the log barrier. Its receipt contains
`metricSequences[index]` and, after all captures succeed, the exact `logAdmission`.
Each cut is separate; this is not an atomic multi-meter snapshot. If capture at index `i`
fails, the result is `telemetry_signal_flush_metric_capture_failed` with the already
captured prefix, `failedIndex = i` and `captureFailure` in `value`; no log barrier is
admitted, and earlier captures are not undone. A log-admission failure after all captures
uses `telemetry_signal_flush_log_admission_failed` and retains every sequence plus the
exact admission Result, including any uncertain handle. Cancellation or eviction does
not roll back captures. This operation is synchronous and may perform up to eight bounded
snapshots; it does not cover tracer scopes, unselected meters, external exporters or
durability, and cannot pin history or promise an atomic cross-signal cut.

## Implemented disabled metric API

Import `statesync.telemetry.Meter`, `MetricInstrument` and `NoopMeter` directly.
`Meter.validate(object)` and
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

`options` may contain `unit` and `description`; histograms may also declare `boundaries`.
Unit defaults to empty: at most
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
`meter_in_use`; diagnostic or reservation cleanup failure returns `meter_disposal_failed`
and retains its cold reservation with declarations fenced until explicit disposal retry.
A constructor whose rollback cannot release that reservation throws the fenced owner for
the same explicit cleanup.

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

Focused cases cover exact metadata ceilings, disallowed identities, malformed
observations, role/callback rejection, constructor rollback, diagnostic reentrancy/retry
and actual collection of retired factories/declaration graphs with instruments retained.
The real bound counter/gauge/histogram recording loop uses the shared isolated warmed
10,000-cycle/4 KiB Lua-heap guard. It excludes cold declarations, caller-created metadata,
active recording/export, mandatory stats counters, native/RSS and whole-frame JIT churn.
The following pipeline, catalogue and exporter examples describe future active behavior,
not APIs supplied by NoopMeter.

## Implemented local metric aggregation

`statesync.telemetry.MemoryMeter` is an independently owned, bounded in-process meter.
It is **not** a `Telemetry` facade or an exporter: it does not sample a clock, keep
time series, or publish to another consumer. Create it with
a borrowed `Budget` that has `items` and
`bytes` dimensions and a static `name`; `maximumInstruments` defaults to 32 and is
at most 128, while `maximumSeries` defaults to 128 and is at most 1,024. The latter
must be at least the former. It reserves all capacity before publication: one item per
owner, declaration and series, plus logical metadata bytes for the configured maxima,
including the meter scope, retained labels and their length-delimited identity keys, and
the configured maxima for histogram boundaries and counts.
This accounting does not measure Lua heap, native memory or caller-retained snapshots.

The meter uses the same name, metadata, label and privacy validation as `NoopMeter`.
Declaring a metric creates its unlabelled series; `instrument:bind(attributes?)`
captures a separate static label set or returns the existing capability for the same
set regardless of input order. Repeating an identical declaration returns the same
capability; conflicting metadata or kind, an exhausted declaration/series ceiling,
and invalid labels raise explicit declaration errors. Every series, including the
unlabelled default, counts toward the limit.

`counter:add(value)` maintains a finite nonnegative cumulative sum;
`gauge:record(value)` retains the latest finite value; and `histogram:record(value)`
retains a finite sum, count, minimum and maximum. An optional `boundaries` plain array
declares up to 16 strictly increasing finite inclusive upper bounds; an additional final
bucket covers values above the last bound. Each `bucketCounts` entry is a **disjoint**
count, not a cumulative count. An empty array creates one unbounded bucket; omitting
`boundaries` keeps the summary-only behavior. The disabled meter validates the same
declaration but stores no buckets. Successful observations return a
shared `Result.success("recorded")`. Wrong operations and invalid values return
`invalid_metric_operation` and `invalid_metric_value`. A non-finite result or exhausted
48-bit histogram count returns `metric_overflow` without changing the prior aggregate.
Declarations/bindings are cold allocating operations; observations use pre-bound series.

```lua
local duration = meter:createHistogram("game.duration", {
    unit = "ms", boundaries = { 1, 10, 100 },
})
local recorded = duration:record(10) -- second bucket, with an inclusive upper bound
if not recorded.ok then return nil, recorded.error end
```

`meter:snapshot()` returns a `Result` containing an independent array in series-admission order, with copied
`attributes`, `name`, `kind`, `unit`, `description`, `value`, `count`, `sum`,
`minimum` and `maximum`, plus independent `boundaries` and `bucketCounts` arrays when
configured. An unobserved gauge has no `value`; an unobserved histogram
has count and sum zero and no extrema. Snapshot creation allocates and does not advance
time. The caller owns its returned copies and must bound their retention.

`meter:dispose()` fences declarations and observations, retires its logger, and releases
its reservation; it never disposes the borrowed budget. A failed cleanup returns
`meter_disposal_failed` and must be retried on the same owner. Retained capabilities
return `meter_closed` for valid observations after retirement, and `isEnabled()` is false.
The low-cardinality key whitelist cannot prove that a game's chosen label values contain
no identity or secret; the game remains responsible for their provenance.

## Implemented disabled tracing

`statesync.telemetry.NoopTracer:new({ budget = budget, name = "game.simulation" })`
borrows a budget, reserves one `items` slot and derives an independent diagnostic
logger. Its scope has the same bounded syntax as a disabled meter. `startSpan(name)`
accepts a nonempty canonical UTF-8 name of at most 128 bytes without ASCII control
characters and returns a shared immutable `Span` capability; a non-nil options
argument is rejected with `unsupported_span_options`. `span:isRecording()` is always
false and `span:finish()` returns a shared `Result.success("filtered")`. The shared
span holds no tracer, clock, trace ID, parent or attributes, and remains inert after
the tracer retires. This API **does not propagate context or sample, record, or export
traces**; it must not be used as evidence of distributed tracing.

`tracer:dispose()` fences future spans, releases its logger and item, and leaves the
borrowed budget live. A failed cleanup returns `tracer_disposal_failed` and retains
the owner for retry; recursive retirement returns `tracer_in_use`. A failed constructor
rollback throws the fenced owner for the same explicit retry.

## Implemented local duration tracing

`statesync.telemetry.MemoryTracer` records bounded local durations, not distributed
traces. Construct it with a borrowed `budget` (with `items` and `bytes`), monotonic
`clock`, and static instrumentation `name`. `maximumActiveSpans` defaults to 16
(maximum 128); `maximumFinishedSpans` defaults to 128 (maximum 512). Admission
reserves logical capacity for the scope, active slots, finished frames and one
replacement before acquiring diagnostics. Accounting is not a deep heap/RSS measure;
caller-retained page copies need separate limits.

`startSpan(name)` validates the same bounded UTF-8 span names as `NoopTracer`, rejects
non-nil options, samples a guarded clock and admits a recording span or raises an
explicit error. Names are retained verbatim: callers must not place secrets, identities
or unbounded dynamic values in them. `span:finish()` samples again and returns
`Result.success("finished")`; repeated successful finishes return the same result.
Completion sequence follows finish order, not start order; exhaustion refuses new spans
and leaves any unfinished spans unrecorded until retirement. An active-capacity refusal
does not evict an active span. Clock faults latch on the tracer; earlier history stays
inspectable and unfinished spans cannot record. Recursive operations return or raise
`tracer_in_use`, as appropriate.

`tracer:readPage({ after = cursor, limit = count })` returns a `Result` containing
independent oldest-first frame copies (`sequence`, `name`, `started`, `finished` and
`duration`), an exclusive cursor and an eviction `gap` flag. The default page limit
and maximum are eight; omitting the cursor starts at the retained floor. `status()`
reports cached counts and the latched fault without sampling time. `dispose()` fences
admission, abandons unfinished spans, and retires owned resources and reservation;
borrowed providers remain the caller's responsibility. Cleanup failures return
`tracer_disposal_failed` and must be retried on the same owner.

```lua
local MemoryTracer = require("statesync.telemetry.MemoryTracer")
-- Keep tracer in host-owned state so failed cleanup can be retried.
local tracer = MemoryTracer:new({ budget = budget, clock = clock, name = "game.simulation" })
local span = tracer:startSpan("simulation.step")
-- Run one local operation here.
local finished = span:finish()
local history = tracer:readPage()
-- Inspect finished.ok and history.ok before using history.value.
-- Bound the lifetime of retained history.value copies in the game.
-- At shutdown, retain tracer and retry if retirement fails.
local retired = tracer:dispose()
-- Inspect retired.ok and retired.error.
```

This capability has no IDs, parent relationships, attributes, sampling policies,
context propagation or external export. It does not establish distributed tracing.

## Implemented memory metric history

`statesync.telemetry.exporter.MemoryExporter` borrows one `MemoryMeter`, a monotonic
`Clock`, and an `items`/`bytes` `Budget`. It samples only through explicit `update()`
calls: the first update captures immediately, and a due later update captures at most
one frame. Missed intervals are not replayed; the next deadline is the current sampled
time plus `interval` (default one second). Before the deadline, update returns
`Result.success("waiting")`; a capture returns `Result.success("captured")`. No getter
samples the clock or advances a producer.

`maximumFrames` defaults to 60 and is bounded by the 256-frame bootstrap ceiling. Each
frame stores a timestamp, non-reusing local sequence and the source's aggregate snapshot.
The history ring evicts the oldest completed frame when full, never a pending operation.
The exporter reserves logical capacity for all frames and one replacement up front;
accounting includes per-series metadata and labels but is not a deep heap/RSS measure.
Caller-retained page copies need separate limits.

`readPage({ after = cursor, limit = count })` returns a `Result` containing independent frame copies in oldest
order, a new exclusive `cursor`, and `gap = true` when the supplied cursor predates
evicted frames. Omitted `after` starts at the retained floor; omitted `limit` is eight,
the maximum page size. Invalid or future cursors and malformed limits raise explicit
failed Results. `status()` reads cached counts, bounds and a safe latched fault. A regressed or
failed clock and an unavailable source are explicit failures; the latter does not erase
earlier frames. Unrepresentable deadlines fail without capturing.

Optional `claimDriver(token)` gives one opaque table identity exclusive update ownership.
While claimed, only `update(token)` may sample; unqualified or wrong-identity updates fail
without reading the clock. A repeated claim by the same identity is idempotent.
`releaseDriver(token)` requires the exact idle owner and does not close the exporter.
`dispose()` refuses while any driver is claimed, and `status().driverClaimed` is passive.
Unclaimed exporters retain their existing `update()` behavior. This is an ownership
convention within one Lua state, not a sandbox against direct private-field access.
`captureNow(token?)` uses the same ownership, clock, capacity and source checks, but
captures immediately even before the next deadline. A successful capture schedules
the next periodic sample one interval after its timestamp; a failed capture does not
publish a partial frame. It is not a durability or cross-signal barrier.

`dispose()` fences updates and reads, releases history and the owned guarded clock and
logger, then its reservation. Borrowed meter, source clock and budget remain the host's
responsibility. A failed cleanup is retryable on the same owner. A telemetry host can
drive up to eight explicitly supplied exporters as described above; automatic registration,
aggregation across meters, OTLP and Prometheus remain planned.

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

The following exporter and Server integration is **planned**, not supported by the
disabled-signal host above:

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

In that planned integration, the host starts this injected `telemetry`, drives `telemetry:update(dt)` once per host
update after producers, and stops it after their drain, inspecting lifecycle handles.
Servers/clients borrow it for recording and do not each pump or close shared exporters.
The example's signatures and no-op scheduling are not the implemented host API. See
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
