# Structured logging, adapters and formats

> **Status: active capture, bounded fan-out and a limited memory-route pump implemented.**
> Core `Logger`, `LogSite`, `NoopLogger`, immutable site declarations/scalar/context capture,
> canonical record snapshots/batches, bounded structured history, text/JSON Lines/logfmt encoders,
> format-profile selection, `LogFormatter`/`LogAdapter` roles and asynchronous
> `MemoryLogAdapter` exist. `LogCapture` supplies concrete active scoped ports,
> automatic capture privacy and shared site rates. It can use a standalone handoff queue
> or synchronously admit records to a `LogFanout` with independently bounded routes.
> A scoped Telemetry host can drive a borrowed routed capture and memory-route pump;
> full adapter scheduling and external output remain plans. The finite cross-host
> encoder/package checkpoint passes; historical intermittent VM allocation causes remain
> unresolved rather than being attributed to formatting or claimed fixed.
> A metadata-only matrix later failed Linux's existing FFI flags heap guard. The subsequent
> privacy-source matrix includes that correction and passes; installed63 exact parity and
> actual plain Lua5.1 checks are recorded below. The further negative-zero human-display
> fix also passes its fresh full matrix and installed parity/plainLua5.1 locale checks.
> The later history/direct-flags source fails separate flags/struct guards. Its successor
> batch-source checkpoint passes Windows523x3/Linux517/523/all runner classifications
> with installed65 parity and actual plainLua5.1 coverage. Historical failures remain
> recorded, not attributed to unrelated batch changes. The newer memory-adapter source
> and a narrow compiled-writer frame correction pass Windows539x3/Linux533/539 and all
> runner classifications, with installed67 parity/actual plainLua5.1 ownership checks.
> Active-capture source then qualifies Windows555x3/Linux549/555/allfive with installed69
> parity and actual plainLua5.1 capture/handoff/reclamation checks; its earlier array-guard
> failure remains recorded, not explained away by unrelated capture changes.
> See [Testing](Testing.md#logging-adapters-and-formats-acceptance) for the failed preceding
> cohort, diagnostic limitations and complete qualification record.
> This is the canonical logging contract within [Telemetry](Telemetry.md).

Logging answers what a local instance observed, why it rejected work and where recovery
is blocked. It must remain useful during an outage without becoming another source of
blocking, memory growth, secret exposure or gameplay failure.

Diagnostic log records are **not** the control consensus log, slot data log, durable
request ledger, event outbox or audit ledger. Losing a diagnostic record changes none of
those decisions. Applications needing crash-safe business/audit outcomes use
[durable requests](DurableOperations.md) or their own explicit durable contract, not a
file logger or a successful Collector response.

## Decisions and pipeline

- Keep the existing `debug`, `info`, `warn`, `error` levels, ordered by severity.
  Default to `info`. An error log does not stop a process or fence a manager.
- Capture one bounded canonical record before fan-out. Adapters select destinations;
  one library-wide formatter selects byte-output representation. Components, loggers,
  telemetry instances and routes cannot override that format.
- Every runtime component owns a dedicated scoped logger handle, not a separate output
  pipeline. All handles obey the game-selected library format; omitted configuration
  selects the built-in `TextLogFormatter`.
- Register sites and immutable context during construction. Filter before capturing
  dynamic values; allocate/copy only for enabled, admitted diagnostic work.
- Use independent bounded route queues. A broken file or remote collector cannot block
  another destination, game simulation, membership recovery, metrics or traces.
- No destinations means a no-op logger, not implicit stdout, file creation or networking.
- Use class instances for every extension. No function-valued sinks, serializers,
  redaction callbacks, downloaded plugins or implicit host-logger discovery.

```text
component-owned Logger -> LogSite -> level/rate/privacy checks -> immutable LogRecord
                                                              |
                                    bounded per-route fan-out |
                   +--------------------------+----------------+----------------+
                   |                          |                                 |
             MemoryLogAdapter     library-wide LogFormatter             ExporterLogAdapter
             bounded local ring         text / JSONL / logfmt           structured records
                                              |                                 |
                                  StreamLogAdapter / FileLogAdapter       OtlpHttpExporter
                                              |                                 |
                                       AsyncLogSink                         /v1/logs
```

`LogPipeline` belongs to `Telemetry`. It never imports World, cluster, platform adapters
or a game logger. Platform sinks are injected. Metrics/traces keep their own signal
budgets; they do not pass through a text log formatter.

## Library configuration and component ownership

The game may call `sync.Logging:configure({ format = "jsonl" })` before constructing its
first `Telemetry` (including one selected by a composition root). Named choices are
`"text"`, `"jsonl"` and `"logfmt"`; a custom `LogFormatter` subclass instance is also
accepted. Omitting configuration selects `"text"` automatically, without a game factory,
object option or platform dependency. This chooses a format, not a default output device:
no routes/exporters still means no I/O.

The library freezes that profile on the first `Telemetry` construction in its Lua state.
`sync.Logging:formatInfo()` returns its read-only name/version/default-or-explicit status.
Later format changes raise `logging_configuration_locked`; initial support does not
silently mix encodings in existing streams. Configure each independent Lua-state copy
explicitly when desired. Canonical bridge records use the receiving library's profile;
logging presentation is not gameplay/cluster schema compatibility.

Reject logging `format`/`formatter` overrides on Server, Client, component, Logger,
Telemetry, route or adapter options. Unrelated gameplay/codec formats are unaffected.
Those logging objects select scope, level or destination, not presentation.
Every byte-output route uses the one profile. Memory stores canonical records and OTLP
uses its mandatory native structured wire encoding; neither is an object-level alternative
text format or a way to override the library profile.

Each runtime subsystem/component stores a protected `logger: Logger` with its own immutable
scope: servers/clients, endpoints/transports, connections, schemas/binders, sessions,
worlds/replicators, runtime entities/behaviours/systems, integrations and log adapters.
Composition roots derive children with `parentLogger:child(component, context?)`;
constructors derive their dedicated handle from an injected parent rather than reusing a
sibling's mutable logger. Standalone components receive a dedicated `NoopLogger` when no
logging parent exists. They never install a private formatter/sink or a global singleton
logger shared by all component instances.

Immutable class/schema declarations, scalar value objects (`Result`, ids, field values,
immutable Budget reservation capabilities)
and stateless helpers are not independent runtime logging owners; their owning component
reports failures. Logger/site handles are diagnostic ports, not recursively nested logger
owners. Do not allocate a logger per attribute cell or attach runtime state to
shared entity-class tables. Intern immutable site descriptors across instances, but keep
bound handles/context private. Bound component/context/handle counts as well as site names;
mandatory handles have measurable construction/memory cost even when output is disabled.
Component paths contain fixed subsystem/class names, never ids/addresses. Rate limits
belong to the shared site descriptor per pipeline, not a fresh bucket for every entity.
Systems/behaviours receive their active logger through normal construction/registration
before execution. Keep the handle alive through bounded teardown, then release it without
closing the parent/pipeline. Queued records retain only captured values, not the owner;
post-disposal emission fails explicitly.

Account for mandatory handles under existing owner/admission limits and reserve them in
construction/registration/spawn lifecycle preflight, not after a managed commit. Descriptor/
handle exhaustion is explicit before owner admission. A full record queue never rejects
an already committed spawn or invalidates its owner's logger handle.

To preserve the dependency graph, `Logger`, `LogSite` role bases and `NoopLogger` live in
`core/`. They require no telemetry/exporter/platform module. Active bound implementations
live under `telemetry/logging/`. Bootstrap primitives use the leaf no-op implementation;
logging-internal components own scoped diagnostic logger handles targeting bounded
out-of-band status, never recursively writing into the pipeline they service. Thus even a
failed formatter has an identifiable logger owner without stdout fallback or dependency
cycles. These are constructor/composition contracts, not downloaded logger factories.

## Classes and API

### Implemented bootstrap ports

`core.Logger.validate(instance)` and `core.LogSite.validate(instance)` reject unrelated
objects, inherited abstract methods and instance-level callbacks before retention.
Role checks use actual class identity, not a matching display name. Class ancestry is
bounded to 64 classes; malformed cyclic declarations fail.

`core.NoopLogger:new({ component = "Server", context = { worldId = 1 } })` creates a
dedicated no-output root. `child`, `withContext`, `site`, `getScope` and idempotent `dispose`
are implemented. Child handles survive parent disposal and retire independently.
Context bindings are validated/copied as names; the no-output implementation discards
scalar values instead of retaining data it can never emit. Declarations are copied and
interned within a root/child family. Conflicting declarations in that family fail.
Independent families do not share declaration identity or immutable context.

Bootstrap ceilings are 65,536 live logger/site handles per Lua state, 4,096 descriptors
across live families and 256 descriptors per family. Names are at most 64 ASCII bytes,
component paths 256 bytes, and messages 1,024 UTF-8 bytes. Context has at most 16 inherited
fields/4,096 accounted scalar bytes, with individual strings limited to 1,024 bytes.
Sites declare at most 16 typed fields; string `maxBytes` is required and at most 1,024.
These ceilings come from `Limits.bootstrap()`. They are finite bootstrap limits, not yet integrated construction reservations or a
qualified native/RSS footprint. Exhaustion and invalid declarations raise explicit
declaration errors before the handle is admitted. Last-owner retirement releases family
metadata, including across historical root churn.

No-output `emit` never traverses its argument. It returns a shared immutable successful
`Result` whose immutable `value` has `outcome = "filtered"` and zero admitted/rejected
routes. A retired owner returns failed `logging_closed`, not filtered success. Declared
metadata is still validated at registration, including obvious excluded/reserved names;
name checks do not prove application strings secret-free. No format, output route, clock
or platform module is installed. `format` and `formatter` logger options are errors.

### Implemented immutable declarations and scalar capture

`core.LogDeclaration:new({ name, level, message, fields })` now supplies the shared
metadata used by `NoopLogger` and future active sites. The outer descriptor, field map
and each field descriptor must be exact plain tables. The same bootstrap name, severity,
message, field-count/string and hard-excluded-name rules apply; registration no longer
has a separate copy of the privacy/type rules inside the no-output implementation.
Definitions copy metadata and expose immutable `name`, `level` and `message` values.

| API | Implemented behavior |
| --- | --- |
| `getFieldCount()` | Exact copied field count. |
| `getField(index)` | Field name, scalar kind, optional flag and optional string ceiling in sorted name order; no mutable field descriptor escapes. |
| `matches(other)` | Complete semantic comparison of headers and field metadata, independent of input map traversal order. |
| `measureValues(values)` | Returns logical scalar bytes, or `nil, reason`, without copying values or invoking caller metamethods. |
| `captureValues(values)` | Returns an independent mutable scalar map plus the same byte count, or `nil, nil, reason`; no partial map is returned on failure. |

Runtime values must be an exact plain map of declared keys. Nil is accepted only for
optional fields; omitted values are allowed when all fields are optional. False, zero
and empty strings remain present. Numbers must be finite and strings must satisfy their
declared UTF-8/byte bounds. Objects, callbacks, unknown/numeric keys and metatables are
rejected without coercion. Stable failures are `invalid_log_values`, `unknown_log_field`,
`missing_log_field` and `invalid_log_value`. Declaration errors still raise explicitly.

Logical byte accounting adds present key bytes and string bytes, or eight bytes for each
present number/boolean. It excludes table/header overhead, native memory and all record
metadata/context. Up to sixteen 1,024-byte strings are finite but may exceed a later
pipeline's supported record limit. The owning record/pipeline must perform its own
admission and maximum-unit checks; this helper does not grant retention resources.
Capture intentionally allocates a caller-owned table; only measurement is covered by
the ordinary warmed-path guard.
Reserved/hard-excluded names use fixed ASCII case folding, independent of host locale;
for example, locale-specific conversion of uppercase `I` cannot hide an `IP` field.
The owned copy is validated again before publication, so allocation-time mutation of
the caller's source cannot substitute a nested object after the first validation pass.

Valid UTF-8 controls remain values for byte formatters to escape. Name checks do
not prove application strings secret-free. These helpers are **not** a complete immutable
canonical record, redaction pipeline, queue, route or output implementation. No-output
sites still ignore emission arguments and report filtered admission exactly as before.

### Implemented immutable context snapshots

`core.LogContext:new({ values = scalarMap, parent = optionalContext })` captures
an independent immutable flat snapshot. Omitted values mean no additional fields;
the parent, if present, must be a `LogContext`. Neither source maps nor parent
objects remain referenced. This is a scalar value definition, not a runtime owner
with a logger, resource reservation, clock or output device.

| API | Implemented behavior |
| --- | --- |
| `with(values)` | Captures a flattened child with additional plain scalar values; any inherited name collision is an explicit `log_context_collision`, including an identical replacement value. |
| `getCount()` / `get(index)` | Exact field count and sorted name/value pairs; no nested mutable metadata or value objects escape. |
| `getScalarBytes()` | Logical key/string bytes plus eight per number/boolean, not deep heap or retention admission. |
| `toTable()` | Allocates an independent mutable flat map; editing it cannot change the snapshot. |

The existing bootstrap limits apply to the **complete inherited result**: sixteen
fields, 1,024 UTF-8 bytes per string and 4,096 logical scalar bytes. False, zero and
empty strings remain present. Invalid names, reserved/hard-excluded names, nested
objects, metatables, nonfinite numbers and invalid UTF-8 fail before publication,
without coercion. Capture and `toTable()` intentionally allocate; indexed reads
are passive. Additional privacy policy, canonical-record admission and active
logger binding remain separate work. Name checks do not prove string provenance.

`NoopLogger` shares the same admission helper but captures **only names and byte
accounting**. Constructing no-output handles does not start retaining scalar values
or context objects that can never be emitted, nor does it freeze library formatting.
Capture copies only admitted names and revalidates the private snapshot before
publication; source mutation cannot expand the copy loop or publish unvalidated values.

### Implemented canonical record snapshots

Import `telemetry.logging.LogRecord` directly until the facade exists. Its immutable
`new(options)` constructor accepts these exact inputs:

| Input | Admission |
| --- | --- |
| `declaration` | Existing immutable `core.LogDeclaration`; severity/name/static message come only from it. |
| `streamId` / `sequence` | Reviewed 1-64-byte ASCII generation identity (`[A-Za-z0-9][A-Za-z0-9_.-]*`) and integer 0 through 281,474,976,710,655, matching the existing local `Sequence` ceiling. |
| `component` | Fixed scoped-logger path, at most 256 bytes, with nonempty ASCII identifier segments of at most 64 bytes. |
| `monotonicSeconds` | Explicit finite observation from zero through the guarded-clock ceiling of 4,294,967,296 seconds. This constructor does not observe time. |
| `context` / `values` | Optional immutable `LogContext` (empty by default) and declared scalar values. Required field absence still fails. |
| `timestampUnixNano` | Optional canonical ASCII decimal string from `"0"` through `"18446744073709551615"`; no leading zeroes, sign, conversion through a Lua number or invented UTC. |
| `traceId` / `spanId` / `traceFlags` | Optional nonzero lowercase 32/16-digit hexadecimal identities and integer flags 0-255. Span and flags require a trace; no correlation metadata is invented. |

Unknown options and malformed metadata raise explicit stable constructor errors.
The owning future pipeline must turn capture/admission failures into its documented
emission `Result`; this immutable constructor is not itself `emit`.

The resulting version-one record exposes the canonical metadata, immutable context
and read-only `fields` lookup. `getFieldCount()` and `getField(index)` enumerate only
present fields in sorted order, including false/zero/empty values. Use these indexed
APIs rather than `pairs` on proxy maps under Lua 5.1. `toTable()` allocates a complete
independent canonical map, including independent context/field maps; absent optional
metadata stays absent. Records retain no source options/value map or site declaration.
Sharing the already immutable flattened context is safe and retains no runtime owner.

`getScalarBytes()` includes **all canonical key and scalar bytes**, including
metadata/context and present optional time/trace fields. Numeric/boolean scalars cost
eight logical bytes. `Limits.bootstrap().logRecordBytes` is 8,192; 8,193 is rejected
before publication. This is neither encoded size, deep Lua/native memory nor a
retention reservation. The pipeline must additionally admit actual retained resources
and worst-case encoding buffers. Field snapshots are revalidated after copying;
construction is bounded but intentionally allocates.

```lua
local Record = require("statesync.telemetry.logging.LogRecord")
local record = Record:new({
    declaration = siteDeclaration, context = immutableContext,
    streamId = "generation-1", sequence = 0, component = "Game.Replicator",
    monotonicSeconds = observedSeconds, values = { count = 0 },
})
local snapshot = record:toTable()
```

Identity allocation, sequence progression/exhaustion, guarded clock ownership, extra
game redaction, rate/admission decisions, route queues, automatic format execution and output
remain separate runtime responsibilities. The value constructor does not enforce
cross-record ordering or prove arbitrary string provenance safe.

### Implemented library format selection

Import `statesync.telemetry.logging.Logging` directly until the `statesync` facade exists.
`Logging:configure(options)` selects one profile for that loaded library copy; it does not
construct a logger, enable output, call a byte formatter or load a platform integration.
`formatInfo()` returns the same immutable snapshot until a successful selection/freeze.
Snapshots contain `name`, `version`, `contentType`, `framing`, `explicit` and `frozen`.
Earlier snapshots remain unchanged rather than being live mutable views.

Named profiles are `text`, `jsonl` and `logfmt`, all version 1 with `line` framing.
Text/logfmt declare `text/plain; charset=utf-8`; JSONL declares `application/x-ndjson`.
An omitted `format` selects default text with `explicit = false`; explicitly selecting
text sets `explicit = true`. Before freezing, `configure({})` restores the default.
Configuration accepts no other keys or per-object instance receivers.

For custom selection, pass an actual `telemetry.logging.LogFormatter` subclass instance
with class-owned `describe()` and `format(record, writer)` overrides. `describe()` returns
an exact plain descriptor containing:

| Field | Admission contract |
| --- | --- |
| `name` | 1-64 ASCII bytes matching `[A-Za-z][A-Za-z0-9_.-]*`; built-in names are reserved. |
| `version` | Finite integer 1-65,535. |
| `contentType` | 1-128 printable ASCII bytes; a media-type label, not a parsed MIME grammar. |
| `framing` | `line` for complete LF-delimited lines, or `record` for individually bounded record buffers. |

The descriptor is captured once; later mutation of the caller's table cannot change
profile metadata. The provider is borrowed, not disposed by configuration, and must honor
its immutable/stateless declared representation. Role/metadata validation is **not**
qualification of the provider's actual bytes, bounded work or failure behavior.
No custom `format` operation runs during configuration.

Selection is transactional. Invalid options/metadata, opaque/nil provider exceptions and
recursive selection/freeze leave the previous profile intact and clear the declaration
guard. Reentrancy fails `logging_configuration_in_use`; errors are rethrown, not converted
to filtered success or stringified. `formatInfo()` remains a passive read.

The internal `_freeze()` hook captures an immutable frozen snapshot and the borrowed
custom provider, if any; it is idempotent and rejects subsequent configuration, even an
equivalent selection, with `logging_configuration_locked`. There is no public reset.
The scoped `Telemetry` constructor calls this hook after validating its declarations
and before publishing runtime ownership. Creating bootstrap `NoopLogger` or `NoopMeter`
handles does not freeze the profile. Tests restore fixture-owned private state only;
games cannot use that as a supported unfreeze API.

### Implemented library-selected batch formatting

`Logging:formatBatch(batch, writer)` appends an immutable ordered `LogRecordBatch` to a
caller-owned bounded, byte-aligned `ByteBuilder` using the single library-wide selected
formatter. Omit configuration for the default text profile, or configure `jsonl`,
`logfmt` or one class-based custom formatter before the first freeze. The call freezes
the selection after preflight, uses the same profile for every record, and returns a
`Result` containing the frozen format metadata on complete formatting. It does not reset
or finalize the builder, admit an adapter write, perform I/O or prove delivery. The caller
must reserve output capacity and account for the finalized byte string separately.

Preflight rejects invalid batch/builder roles, unavailable or unaligned output, and a
multi-record batch with `record` framing; these failures do not start formatting. For
`record` framing, format one record per builder so the boundary is preserved. Once
formatting starts, an exception, malformed formatter result, formatter failure or invalid
writer state returns `log_batch_format_failed`; `value.index` identifies the failed
record when known and `value.reason` is a stable code. The builder is asked to reject,
so a conforming builder cannot finalize a partial batch until reset. Failure of that
rejection returns `log_batch_writer_rejection_failed`; the caller must quarantine the
builder rather than use its output. The selected profile stays frozen after a formatting
failure. Concurrent or recursive formatting fails `logging_format_in_use`, including
attempts to change configuration from a builder or formatter callback.

Role validation alone cannot establish that a game-supplied builder actually enforces
sticky rejection or that a game-supplied formatter honors its framing, bounded work or
non-I/O contract. Those providers require independent qualification. The existing
`codec.ByteWriter` and the three built-in formatters are covered by focused tests.

```lua
local Logging = require("statesync.telemetry.logging.Logging")
local formatted = Logging:formatBatch(batch, writer)
if not formatted.ok then return formatted end
local bytes = writer:finish() -- caller owns the bounded writer and resulting string
```

### Implemented JSON Lines byte encoder

`telemetry.logging.JsonLinesLogFormatter:new()` creates an immutable, stateless
`LogFormatter`. It accepts no options and does not select/freeze the library profile,
create a logger or output device, or apply additional privacy policy. Import it directly
until the facade and automatic pipeline construction exist.

`formatter:format(record, writer)` accepts an immutable `LogRecord` and an open,
byte-aligned `core.ByteBuilder`, concretely implemented by `codec.ByteWriter`.
The neutral core port preserves telemetry's no-codec-import boundary and requires
nominal class ancestry and class-owned operations; arbitrary method-shaped objects,
abstract roles and per-instance callbacks fail `invalid_log_writer`.
It appends exactly one complete UTF-8 JSON object
and final LF. It neither resets nor finalizes the writer; callers can append multiple
complete records to a bounded batch before calling `finish()` themselves.
`describe()` returns an independent copy of the version-one JSONL profile metadata.

The fixed key order is `schemaVersion`, `streamId`, `sequence`, `level`, `component`,
`name`, `message`, `monotonicSeconds`, optional `timestampUnixNano`, `context`, `fields`,
and optional `traceId`, `spanId`, `traceFlags`. Context and field keys are sorted
independently. Empty maps remain objects, absent optional metadata stays absent, and
false/zero/empty scalars keep their types. Unix nanoseconds remain an exact decimal
**string**, never a rounded JSON number.

All C0 controls, quotation marks and backslashes are escaped; valid UTF-8 is preserved.
There is no BOM, ANSI decoration or raw newline inside a record. Finite numbers use
seventeen significant digits, ASCII decimal points and normalized lowercase exponents
without redundant exponent zeroes. Decimal rendering probes the current trusted stdio
decimal separator without changing process locale; it does not call object conversion.
The internal shared `LogEncoding` helper contains scalar escaping/rendering, not a
second public format-selection or output API. Production imports no JSON dependency.

The returned `Result` reports complete **formatting**, not queue admission, publication
or delivery. Invalid record/writer identities and closed/finished/unaligned output fail
explicitly. A partial write poisons the builder so `finish()` cannot publish a truncated
record; `reset()` is required before reuse. No hidden growing buffer, silent truncation,
successful partial object or sink fallback is used.

```lua
local JsonLines = require("statesync.telemetry.logging.JsonLinesLogFormatter")
local formatter = JsonLines:new()
local result = formatter:format(record, writer) -- caller owns the bounded writer
if not result.ok then return result end
local bytes = writer:finish() -- intentional output allocation; caller owns delivery
```

Encoding allocates bounded temporary/output strings and is not an ordinary zero-allocation
path. Record logical bytes are not encoded bytes or native/retained memory admission.
The worst-control 8,192-logical-byte fixture fits a 64 KiB builder on both real backends;
each caller must still provision/check its actual capacity and resource budget.
Active capture/privacy is separately implemented below. Routes do not yet automatically
call the library-selected batch formatter or deliver bytes to external sinks.
Current source has functional JSONL coverage on both backends, actual Windows/Linux
hosts and installed plain Lua 5.1, including real comma-decimal rendering. The finite
Windows496x3/Linux496/standalone490 checkpoint passes the original heap guards; it
does not attribute or fix the preceding intermittent ordinary-path failures.
See the [complete evidence and limits](Testing.md#logging-adapters-and-formats-acceptance).

### Implemented text and logfmt byte encoders

`telemetry.logging.TextLogFormatter:new()` and
`telemetry.logging.LogfmtLogFormatter:new()` have the same immutable, no-option,
stateless `describe()` / `format(record, writer)` contract as JSONL. They borrow an
open byte-aligned `ByteBuilder`, append one complete LF-terminated frame, and never
reset/finalize output, select/freeze configuration, sample clocks, apply game redaction
or own queues/I/O. Partial output poisons the builder until explicit reset; formatting
success does not mean admission or delivery. All three are direct module APIs while
automatic Telemetry pipeline composition remains unimplemented.

Text emits the [uniform human layout](#formats-and-interoperability). UTC comes only
from the supplied canonical `timestampUnixNano`; the internal `LogTime` helper splits
whole seconds from decimal fractional digits without converting complete nanoseconds
to a floating-point number. Gregorian display truncates fractional nanoseconds to
three fractional digits (milliseconds), including zero/epoch and the complete uint64 range.
Without supplied UTC, display is `mono+<seconds>s` with exactly three fractional
digits using trusted stdio rounding, not truncation. Decimal separators normalize to
ASCII without changing the host locale. No local timezone, current date or wall clock
is consulted. DEBUG/INFO/WARN/ERROR are fixed ASCII labels, not locale case conversions.
An admitted IEEE negative-zero local observation displays `mono+0.000s`, never fails
formatting or creates a misleading negative local time. Canonical and machine values
are unchanged by this human-only zero normalization.
The signed-zero correction passes the fresh Windows504x3/Linux LÖVE504/standalone498
matrix and allfive runner outcomes. All63 installed modules match source; actual
plainLua5.1 proves exact human bytes under C and real comma-decimal locales while the
canonical observation keeps its raw negative-zero sign through allthree encoders.
The unquoted message escapes all C0 controls, quotation marks and backslashes;
typed string context/fields are quoted. Optional `trace_id`, `span_id`, `trace_flags`
precede sorted `context.*` and sorted `fields.*`; explicit zero flags are preserved.

`logfmt.v1` fixes reserved key order to `schemaVersion`, `streamId`, `sequence`,
`level`, `component`, `name`, `message`, `monotonicSeconds`, then optional
`timestampUnixNano`, `traceId`, `spanId`, `traceFlags`. Sorted `context.*` and sorted
`fields.*` follow. Every string, including identity and timestamp values, uses JSON
quoting/escaping; booleans and round-trippable finite numbers remain unquoted typed
scalars. Optional values are omitted, not encoded as `null`; false/zero/empty values
remain present. This specific token grammar is not universal third-party logfmt
interoperability. Production requires no JSON library.

```lua
local Text = require("statesync.telemetry.logging.TextLogFormatter")
local formatter = Text:new() -- direct explicit encoder, not library configuration
local result = formatter:format(record, writer)
if not result.ok then return result end
local bytes = writer:finish() -- caller owns the batch and destination
```

Independent exact goldens and JSON-value parsing exercise both actual output backends,
including all C0 controls/UTF-8, numeric extremes, correlation, capacity/reset and batch
framing. Calendar goldens cover 2000/2400 leap centuries, nonleap 2100 and the uint64
maximum; actual plain Lua 5.1 additionally agrees with an independent host calendar for
all 213,504 admitted Gregorian days. These are functional proofs, not completion of
the active logging pipeline, async output, all L01-L20 obligations or universal VM
stability. Current finite acceptance passes Windows496x3, Linux LÖVE496/standalone490
and all five runner classifications. Installed62-module parity and actual plain Lua5.1
checks pass all three encoders, complete UTC, monotonic fallback and real comma-decimal
locale, with no optional native/network imports or remaining resource/logger ownership.
Encoding intentionally allocates bounded strings; logical
record bytes are not retained/native/encoded-byte admission.

### Implemented additional privacy-name policy

`core.LogPrivacy:new({ fields = { playerKey = true } })` copies an immutable additional
deny profile. Empty options mean no extra exclusions. The map contains at most64
otherwise-safe ASCII field/context names (each at most64 bytes), with values exactly
`true`. Unknown options, false/invalid rules, metatable maps, normalized duplicates and
over-limit declarations fail explicitly. Already hard-excluded names and reserved
canonical metadata are invalid additional rules, not requests to override or remove
those protections/headers.

Matching shares `LogDeclaration`'s locale-independent ASCII lowercase/underscore-removal
normalization: `playerKey`, `PLAYER_KEY` and `player_key` match the same rule.
`privacy:checkDeclaration(declaration)` rejects `private_log_field` for **any** incompatible
declared field, including optional fields absent from an emission.
`privacy:checkContext(context)` rejects `private_log_context` across the complete
flattened inherited context. Both take immutable class instances and raise on invalid or
incompatible declarations under the existing constructor/declaration-error convention.
These are checks of reviewed names, not callbacks or arbitrary string transformations.

Direct `LogRecord:new` accepts optional `privacy = policy`. It validates policy identity
and checks declaration/context compatibility **before** inspecting/capturing dynamic
values. Structural method-shaped policy objects fail `invalid_log_privacy` without
executing their callbacks. Success preserves canonical schema, scalar types and logical
byte accounting; the record retains no policy or input configuration. An omitted or
empty extra policy preserves existing behavior and never disables hard exclusions.

```lua
local Privacy = require("statesync.core.LogPrivacy")
local LogRecord = require("statesync.telemetry.logging.LogRecord")
local policy = Privacy:new({ fields = { playerKey = true } })
policy:checkDeclaration(declaration) -- register-time compatibility, including optional fields
policy:checkContext(context)         -- includes inherited names
options.privacy = policy             -- explicit direct capture; no output is enabled
local record = LogRecord:new(options)
```

Additional names are **deny rules**, not permission to silently drop required fields,
substitute strings for numbers/booleans, or pretend altered data satisfies a typed site.
Games revise incompatible declarations/context before startup. The future Telemetry
constructor will capture one immutable policy for its pipeline and check registrations
and captures consistently. Standalone LogCapture already enforces its constructor-fixed
policy on complete registrations/contexts/captures. Root Telemetry/route integration,
safe stack preparation and separately specified value sanitization remain unimplemented.
The direct value API is not evidence that every future component automatically applies
a game's policy. Field provenance still requires review: a secret embedded in an
otherwise allowed application string is not made safe by its name.
The finite privacy checkpoint passes Windows504x3, Linux standalone498/LÖVE504 and
allfive runner classifications with unchanged heap/JIT controls. Installed63-module
parity and actual plainLua5.1 tests verify policy behavior, metadata corrections, all
three comma-locale representations and zero remaining resource/logger ownership.
This does not attribute or eliminate the historical intermittent VM intervals.

### Complete target API

Names below omit the implementation's normal `Sync` class prefix, as other feature
documents do. Constructors use `Class:new(options)` and validate their role bases.
Only operations explicitly labeled implemented in this document exist today.

| API / class | Contract |
| --- | --- |
| `sync.Logging:configure({ format = ... })` | Library-level pre-construction selection, default `"text"`; accepts a named built-in or one `LogFormatter` instance. No per-object format overrides. |
| `sync.Logging:formatInfo()` | Read-only library profile name/version and whether the game explicitly selected it. |
| `Telemetry:new({ logging = ..., exporters = ... })` | Captures logging configuration, dependencies, limits and ownership. Construction performs no I/O. |
| `telemetry:logger(component, context?)` | Creates a dedicated bounded logger handle with immutable component scope, using the shared pipeline/library profile; excess registration is an explicit declaration error. |
| `logger:child(component, context?)` | Derives a dedicated child handle with its component path and safe context. Does not mutate/reuse the parent's handle or create another pipeline. |
| `logger:withContext(context)` | Creates a scoped child without mutating its parent or previously admitted records. Context collisions are errors, not overwrites. |
| `logger:site(descriptor)` | Captures a stable name, level, static message and declared typed fields; returns a `LogSite`. Duplicate conflicting declarations are errors. |
| `site:isEnabled()` | Read-only level/route availability check. It cannot guarantee later rate/capacity admission. |
| `site:emit(values?)` | Synchronously returns a structured `Result`; validates/captures/enqueues only, never formats, writes I/O or returns a delivery guarantee. |
| `telemetry:setLogLevel(level)` | Bounded owner-thread change of that pipeline's default threshold for subsequent emissions, never its library format. Explicit constructor component overrides remain; queued records keep their admitted policy revision. |
| `telemetry:loggingStatus(options?)` | Bounded paged inspection of route state, queue/age/drop/failure counts and safe last-error codes; no progress from getters. |
| `telemetry:start()`, `:flush(options?)`, `:stop(options?)` | Admission `Result` plus lifecycle/completion handle under [Non-blocking execution](NonBlocking.md). Log flush semantics are defined below. |
| `telemetry:update(dt)` | Advances bounded route/exporter work, deadlines and completions, not gameplay clocks. |
| `LogAdapter` | Destination base: `start`, `writeBatch`, `flush`, `stop`, `update`, `status`; async mutations return admission results and completion handles. |
| `LogFormatter:format(record, writer)` | Writes one complete representation to a bounded route-owned byte writer; returns a `Result`. No I/O, arbitrary object conversion or mutable shared output state. |
| `LogFormatter:describe()` | Returns the custom representation's bounded name/version/content-type/framing descriptor for capture before runtime use. |
| `AsyncLogSink` | Host byte-output base: bounded async lifecycle/write/flush, with explicit file/rotation capabilities where required. `update` drives progress; status is read-only. |

`emit` outcomes are explicit:

- Deliberately filtered calls return a shared successful result with `outcome = "filtered"`
  and zero admitted routes. They do not traverse values; use `isEnabled` before constructing
  expensive data. Declaration validation still occurs when sites are registered.
- An enabled valid record admitted everywhere reports `outcome = "accepted"` and route
  counts. Partial fan-out reports `outcome = "partial"`, admitted/rejected counts and
  bounded route/reason detail; it never claims every destination accepted it.
- Invalid values, rate limiting, or zero-route admission after a capacity/failure race
  return a failed result such as `invalid_log_value`, `log_rate_limited`,
  `log_queue_full` or `log_route_unavailable`. Local counters/status record the reason.

Constructed/starting pipelines may accept bounded records before output starts; formatting
and I/O wait for successful startup and owner updates. Stopping/stopped/failed pipelines
reject new emissions as `logging_closed`, not an apparently accepted filtered record.

There is no per-record completion handle. Acceptance is memory admission, not writing,
fsync, durable retention or remote processing. Library call sites need not branch gameplay
on logging outcomes; failures remain visible through independent diagnostics.

### Registered sites and values

A site descriptor has `name`, `level`, static `message`, and a `fields` map. Each field
declares `type = "string"|"number"|"boolean"`, optional `optional = true` (default false),
and a bounded `maxBytes` for strings. Field names are fixed ASCII identifiers; values may
not add unknown keys. Site names are stable names such as `cluster.slot_parked`, never
entity ids or a dynamically generated message.

Values/context are flat scalar maps. Reject tables, userdata, functions, metatables,
non-finite numbers, invalid UTF-8, unknown fields and over-limit values with bounded work.
Never invoke `tostring`, `__pairs`, `__index` or arbitrary conversion on supplied objects.
Required nil/missing values fail; optional nil/missing fields are absent. Do not truncate
ids or arbitrarily crop a JSON record to fit. Error-stack capture has its own bounded
preparation path rather than accepting an unbounded exception object.

Capture a sanitized copy before returning from an admitted emission. Callers may reuse
their value table immediately; workers/adapters cannot observe later changes. Precompile
field order/type checks and component-prefix overrides at registration, not per record.
Implemented declaration construction captures header/field scalar observations before
validation and publishes those same observations. It never rereads a changed caller
header or field kind after validating a different value. This complements owned-value
revalidation; it does not make arbitrary application-provided strings safe.
Routes are constructor-fixed. The formatter is fixed at library level, not a route
constructor choice; recreating a route/Telemetry cannot override it. Runtime plugin
loading/hot format switching is not part of level changes.

## Canonical record and privacy

| Field | Meaning |
| --- | --- |
| `schemaVersion` | Integer `1` for the diagnostic record contract, independent of entity/cluster protocol versions. |
| `streamId`, `sequence` | Local pipeline-generation identity and increasing Lua-safe integer admission sequence. Never silently wrap; establish a new stream generation before exhaustion. Not global cluster order. |
| `level`, `component`, `name`, `message` | Registered severity, component, stable site name and static human-readable description. |
| `monotonicSeconds` | Observation from the injected guarded clock. Drives ages/rate limits, never interpreted as Unix time or compared across processes. |
| `timestampUnixNano` | Optional exact decimal-string Unix nanoseconds from an injected clock capability; omit if unavailable. Do not multiply a large Lua floating-point epoch into fictitious nanosecond precision. |
| `context` | Bounded copied scalar context: safe role/instance/world/zone/admission metadata as applicable. Never retained component/entity objects. |
| `fields` | Validated declared scalar values; no payload dumps. |
| `traceId`, `spanId`, `traceFlags` | Optional validated trace correlation, with span id only alongside trace id. Trace context is not authority. |

The local log observation time is not the time a remote event occurred, a global tick or a
consensus commit time. UTC jumps do not expire queues/leases or reorder records. Optional
wall-clock reads live behind the clock boundary, never direct `os.time` calls in loggers.

Privacy is enforced before *any* queue, journal, memory adapter, formatter, worker or
exporter receives the record:

- Never include credentials, tokens, tickets, authentication headers, message bodies,
  asset contents, private session state or camera payloads. Do not log whole options,
  peers, worlds, entities, HTTP responses or arbitrary caught errors.
- Bind only reviewed safe context/field declarations. Reserved record metadata cannot
  be overridden. Constructor-configured extra redacted field names are deny rules:
  reject incompatible declarations/context, including optional/inherited names, rather
  than stripping required values or changing types. They cannot enable hard-excluded
  data. Sanitization errors reject the record.
- Raw addresses, account/session identifiers and user-authored text are not defaults.
  Optional connection correlation uses quota-limited local pseudonyms, never a secret or
  raw session id. Such ids are not metric labels.
- Caught-error records default to safe origin/stage/type/reason codes. Optional local
  stack capture includes bounded sanitized source locations, not the exception's arbitrary
  text, absolute paths or local-variable dumps; it uses the same policy for export.
- Review field provenance: a secret embedded in an allegedly safe string is still a leak.
  Name filters and pattern redaction cannot prove arbitrary application data safe.

New game adapters receive sanitized immutable records, never raw values for later
redaction. Logs stay local by default; enabling a remote route explicitly authorizes that
destination. Transport credentials are private adapter configuration and never record
context. Unprotected remote endpoints are not an automatic fallback for failed TLS.

## Adapters and sink contracts

### Implemented immutable record batches

`telemetry.logging.LogRecordBatch:new(records)` captures an exact plain dense array of
1–64 immutable `LogRecord` values. Construction first copies the bounded index and then
validates that owned copy: every record must share one `streamId`, sequences must strictly
increase (gaps are allowed), and aggregate logical canonical bytes must not exceed65,536.
The separate bootstrap ceilings are `logBatchRecords = 64` and `logBatchBytes = 65536`;
these describe delivery values, not history-page limits or encoded-byte buffers.
Empty, sparse, metatable-bearing, mixed-stream, duplicate/regressing or oversized input
raises an explicit constructor error. A later invalid record publishes no partial batch.

| API | Implemented contract |
| --- | --- |
| `getCount()` | Captured record count,1–64. |
| `getBytes()` | Sum of all records' logical canonical costs, at most65,536. |
| `getMaximumRecordBytes()` | Largest individual cost, allowing a destination to reject incompatibility before mutation. |
| `getRecord(index)` | Borrow an already immutable `LogRecord` at a one-based integer index. Invalid indexes raise `invalid_log_batch_index`; no mutable array is returned. |
| `streamId`, `firstSequence`, `lastSequence` | Read-only captured generation and ordered endpoint metadata. |

Both metadata and the owned record index reject ordinary writes. Editing or collecting the
caller's array cannot change the batch, and no global instance registry prolongs its lifetime.
The batch intentionally retains immutable record references until its last owner releases it.
It does not retain the caller's array, allocate queue capacity, sample time, encode, perform
I/O or freeze the library format. Creating a batch is not delivery admission. Future route
owners must separately charge pending/in-flight retention, including deep/native overhead;
the logical limit is not a physical-memory or escaped-output-size claim.

### Implemented structured history

`telemetry.logging.LogHistory` is the actual reusable structured retention engine for the
implemented memory adapter, **not itself** an implementation of asynchronous `LogAdapter` lifecycle,
pending-route admission, flushing, output or `Telemetry` construction.

Construct it with `LogHistory:new({ budget, streamId, logger?, maximumRecords?,
maximumBytes? })`. The budget and optional logging parent are borrowed. `streamId` is a
required fixed ASCII generation identity with the same64-byte domain as `LogRecord`.
The owning capture/pipeline must allocate a genuinely new generation when restarting;
the helper does not generate globally unique identities. Limits default to and cannot
exceed512 records/524,288 logical canonical bytes; callers may lower them. Both ceilings
apply simultaneously. Cold admission reserves one component item and the ring's full
slot/byte capacities before publication. No platform, clock, formatter or I/O is loaded.

| API | Implemented contract |
| --- | --- |
| `append(record)` | Accept only immutable `LogRecord` values in this stream with strictly increasing48-bit sequence. Gaps are allowed, reuse/regression is not. Refuse an oversized record before eviction; otherwise evict oldest completed history until both bounds fit. This does not evict pending deliveries owned by any route or imply durability/other-sink delivery. |
| `appendBatch(batch)` | Accept only an immutable `LogRecordBatch`. Check generation, first sequence and every record's destination fit before any eviction, then retain in order under one reentrancy guard. A batch may exceed history capacity: its earlier completed-history entries may be overwritten by its own suffix, with every eviction counted. This is not a pending-delivery queue or an asynchronous adapter operation. |
| `readPage(options?)` | Return successful `Result.value` with independent canonical maps, or explicit validation/capacity/lifecycle failure. Default start is the current retained floor, limit64 records and65,536 logical bytes. Caller limits may only lower these bounds. Copies deliberately allocate caller-owned data; no retained record object or mutable internal table escapes. |
| `status()` | Return a caller-owned cached snapshot: lifecycle state, busy flag, stream, actual retained count/bytes, configured ceilings, oldest/newest sequences, overwritten count/saturation and safe fault code. No time, provider pumping or record consumption. While busy, counters are observations during an operation rather than a transactional payload snapshot. |
| `dispose()` | Fence admission, drop owned completed-history references and retire owned ring/diagnostics/capabilities. Borrowed budget/parent remain live. Failed cleanup returns `log_history_disposal_failed` with admission quarantined for retry; repeated completed cleanup succeeds. |

Supply `readPage({ streamId = page.streamId, afterSequence = page.nextSequence })` to
resume after a prior page. A sequence cursor **requires** its matching stream identity;
missing identity is `invalid_log_history_page`, another valid generation is
`log_history_stream`. Never apply a bare cursor from an old generation after reconnect.
An empty result preserves the supplied exclusive cursor; a first read without a cursor
starts at the retained floor. Pages expose `streamId`, `records`, `nextSequence`,
`oldestSequence`, `newestSequence`, `overwritten`, `overwrittenSaturated`, `gap`,
`hasMore` and actual copied logical `bytes`.

`gap` means an explicit cursor precedes `oldestSequence - 1`. It signals an unavailable
sequence range, not its cause or an exact loss count: filtering/unrouted records may
also leave sequence holes. `overwritten` separately counts actual record evictions,
saturating at281,474,976,710,655; the saturation flag distinguishes an exhausted exact
count. It is not bytes, pending-queue drops or a durable recovery position.

A record that cannot fit an otherwise empty requested page returns
`log_history_page_capacity`, not an empty success with a nonprogressing cursor. After a
nonempty page, hitting either bound sets `hasMore` and stops before copying the next
record. Logical bytes include the canonical record's own accounting but not table
overhead, native/encoded storage or outer page metadata. Multiple retained pages belong
to the caller and do not count as continuing private history ownership.

Append validation failures (`invalid_log_record`, `invalid_log_record_batch`, `log_history_stream`,
`log_history_order`, `log_history_record_capacity`) leave history unchanged. Snapshot
copying and mutations share a reentrancy guard: nested append/appendBatch/read/dispose returns
`log_history_in_use` without changing the active operation. Unexpected named append/
snapshot-boundary failures return `log_history_failed`, latch a safe stage code and
fence this history until explicit disposal; no exception object/payload is retained.
An unexpected mid-batch retention failure returns that same explicit failure and latches
`log_history_batch_failed`. It does **not** promise rollback: status can show an admitted
prefix, and earlier completed history may already have been evicted. The fenced owner
permits status and retryable disposal, not continued admission or reads. A future adapter
must preserve this partial/unknown distinction rather than report successful whole-batch
delivery or blindly replay. Ordinary validation rejection remains unchanged-input.
Closing/disposed admission and reads return `logging_closed`. Constructor failure
normally rolls back and raises a safe fixed initialization error; if rollback itself
fails, it throws the fenced `LogHistory` owner so callers can retain it and retry
`dispose()` rather than orphaning charged resources. Status remains available.

```lua
local history = LogHistory:new({ budget = telemetryBudget, streamId = "local-1" })
assert(history:append(sanitizedRecord).ok) -- record already uses stream local-1
local result = history:readPage({ limit = 16 })
assert(result.ok, result.error)
local page = result.value
local nextPage = history:readPage({
    streamId = page.streamId, afterSequence = page.nextSequence, limit = 16,
})
assert(nextPage.ok, nextPage.error)
assert(history:dispose().ok)
```

### Implemented route-local pending queue

`statesync.telemetry.logging.LogRouteQueue` provides one independently bounded
pending queue of immutable `LogRecord` values. It is a building block, not the
automatic fan-out scheduler, `Telemetry`, an adapter, or an output destination.
Construct it with a borrowed `budget` and a fixed `streamId`. Optional `logger`
defaults to the budget logger. `maximumRecords` defaults to 1024 (range 4–1024),
and `maximumBytes` defaults to 1,048,576 (range 1–1,048,576). It reserves one
component item plus the ring's full configured item and logical-byte capacity.

The fixed `maximumBatchRecords` (default 64, range 1–64), `maximumBatchBytes`
(default 65,536, range 1–65,536), and `maximumRecordBytes` (default the lesser of
8,192 and the batch byte ceiling) can be selected to fit a known structured
destination. A record larger than the individual bound is rejected before enqueue;
all bounds count canonical logical bytes, not heap size or encoded output bytes.

| API | Actual behavior |
| --- | --- |
| `admit(record)` | Admit a canonical record in the fixed stream with strictly increasing sequence, or return an explicit failure. Non-errors can use at most 75% of each queue bound; errors can use the entire bound. Admission means only this queue accepted responsibility, not delivery or another queue's acceptance. |
| `peekBatch()` | Copy a bounded immutable oldest prefix without releasing records or progressing a destination. |
| `releaseBatch(batch)` | Verify the entire current prefix by record identity before releasing it. A stale batch changes nothing. Release itself is not a delivery acknowledgment. |
| `close()` | Permanently fence new admissions while retaining pending records for explicit handling. |
| `status()` | Return passive queue counts, bytes, last admitted sequence, state, and any safe internal fault. |
| `dispose()` | Refuse pending records. Retry owned cleanup after failure without disposing the borrowed budget or diagnostic parent. |

Sequences may have gaps, but duplicates and regressions are refused even after a
queue drains. An unexpected interruption during admission or release fences the
queue and reports `log_route_unknown`; inspect the retained prefix rather than
assuming zero effects or blindly replaying it. Queue cleanup failures report
`log_route_disposal_failed` and retain remaining obligations for retry.

Records must already satisfy the capture owner's privacy policy; the queue itself
does not validate game privacy declarations, apply rate limits, attach adapters,
drive asynchronous writes, perform fan-out, expire old records, or provide flush
barriers. A focused interoperability test keeps a prefix charged while the real
memory adapter writes it and releases it only after successful terminal evidence.

### Implemented active capture

`statesync.telemetry.logging.LogCapture` owns actual active capture and bounded
handoff or immediate fan-out independently of the memory-route pump. It can be
explicitly supplied to the [scoped Telemetry host](Telemetry.md#active-memory-route-logging).
Its concrete `CaptureLogger` and bound `LogSite` implement the existing core roles;
this is not a no-output alias. No formatter, sink, platform module or I/O is imported.
It does not freeze library-wide format configuration or accept per-object formats.

Construct with required `budget`, concrete `clock` and reviewed `streamId`; optional
`privacy` is a `core.LogPrivacy` immutable definition, `logger` is a diagnostic parent
(default the budget logger), and fixed `level` defaults to `info`. With no `fanout`,
`maximumRecords` defaults to1024, range4–1024; `maximumBytes` defaults to1,048,576,
range1–1,048,576. Smaller byte ceilings can explicitly refuse every otherwise valid
record. Alternatively, pass a same-budget, same-stream `fanout` and configure its
route/global bounds there; capture rejects standalone `maximumRecords`/`maximumBytes`
overrides in that mode.
Construction does not sample the borrowed clock. Diagnostics remain out-of-band by
default; do not make a logging owner's diagnostics recursively feed itself.

Cold admission reserves257 metadata/component items and1,048,576 logical metadata
bytes (256 declarations at a conservative4096-byte ceiling), plus the standalone ring's
full configured count/byte capacity when no fanout is bound. Each independent logger additionally reserves257
items (itself plus its bounded256 possible cached sites), its scope bytes and full
logical context bytes. At most256 independent loggers can coexist per capture.
Each distinct static site additionally owns the existing TokenBucket's item, guarded
clock and dedicated diagnostic handles. All charges are explicit logical/reference
budgets, not physical heap or encoded-byte promises. No pending record is evicted.

| API | Actual behavior |
| --- | --- |
| `getLogger(component, context?)` | Return an independently owned concrete core Logger with copied immutable scalar context. No component/game instance is retained. |
| `logger:child(component, context?)` | Return an independent flattened-context child. Its parent can be retired without closing it. Components are fixed ASCII segments; full scopes remain bounded. |
| `logger:withContext(context)` | Derive additional noncolliding immutable scalar context without changing scope. |
| `logger:site(descriptor)` | Snapshot and intern exact static metadata. Matching names share one rate owner across all scopes; conflicting declarations fail. Additional privacy exclusions apply even to absent optional fields. At most256 names exist per capture generation. Repeated registration on one logger reuses its port. |
| `site:isEnabled()` | Passive severity, clock-fault, count and known-byte availability hint; no time observation or dynamic-value traversal. It does not reserve remaining bytes or predict rate replenishment. |
| `site:emit(values?)` | Check filtered/closed/count conditions before inspecting values. Observe guarded time, update the shared site's rate and capture immutable declared scalars before exact byte admission. Default aggregate rate is10/s, burst20. Invalid inputs and known all-route refusals consume neither sequence nor tokens. Standalone success means pending capture; routed success carries full or partial local fan-out evidence, never output delivery. |
| `peekBatch()` | In standalone mode return a copied immutable oldest prefix, at most64 records/65,536 logical bytes. Empty returns `log_capture_empty`; routed mode returns `log_capture_routed`. Peeking does not release ownership or advance a destination. |
| `releaseBatch(batch)` | In standalone mode verify and release the entire current identity prefix; stale prefixes return `stale_log_batch`. Routed mode returns `log_capture_routed`; release each route through its fanout instead. Neither release is a delivery acknowledgment. |
| `claimLifecycle(identity)`, `releaseLifecycle(identity)` | Claim or release exact exclusive close/disposal control; this does not own producer ports. |
| `close(identity?)` | Permanently seal emission and new ports; pending batches remain readable/releasable and existing ports remain disposable. Supply the exact identity while claimed. |
| `status()` | Caller-owned passive state/count/bytes/live-loggers/next-sequence/safe-fault snapshot, plus lifecycle claim and cleanup state. In routed mode count and bytes sum all pending route deliveries, including repeated references to the same record. |
| `logger:dispose()` | Release this logger's context/site capacity without closing children, the capture or already retained records. Later bound-site emission returns `logging_closed`. |
| `dispose(identity?)` | Refuse live logger ports (`log_capture_handles`) or standalone pending records (`log_capture_pending`). Retry owned rate/queue/clock/diagnostic cleanup. A routed capture detaches without disposing the borrowed fanout or discarding its pending records; borrowed clock/budget/parent remain alive. Supply the exact identity while claimed. |

`claimLifecycle(identity)` borrows one opaque table identity for exclusive `close` and
`dispose` control. Reclaiming the same identity is idempotent; another identity, or a
missing/stale identity on an open claimed capture, gets `log_capture_lifecycle_owned`.
An invalid identity gets `invalid_log_capture_lifecycle`. An unclaimed capture keeps
the existing no-identity API. A closed, retiring or disposed capture cannot be newly
claimed; a new claim on a known capture, clock or fanout fault returns
`log_capture_unknown`. An idempotent reclaim only confirms identity, not continuing
health or admission availability. Claim or
release during a guarded capture or fanout operation returns `log_capture_in_use`.
`releaseLifecycle(identity)` does not close the capture or retire its independent logger
ports. It refuses with `log_capture_pending` after a partial disposal, so the exact owner
must retry disposal until it succeeds; successful disposal clears the claim. Unclaimed
partial disposal remains retryable without an identity. `status().lifecycleClaimed` and
`status().retiring` expose passive state without exposing the identity. The lease retains
one borrowed identity reference and does not copy the token or add a reservation.

This is a cooperative lifecycle lease, not an exclusive producer claim: existing or
new logger ports can still emit until capture or fanout admission is fenced. It does not
keep the separately borrowed clock, budget or fanout alive, prevent source faults, or
attach the capture to Telemetry. Owners must coordinate those independent lifetimes.

Nonerror admissions cannot exceed `floor(0.75 * maximumRecords)` or
`floor(0.75 * maximumBytes)` **including all currently pending traffic**. Errors can
use the full bounds, but are still refused when genuinely full. Neither count nor byte
refusals burn rate credit or sequence. Each fresh generation starts at sequence0; a capture attached to an already-used fanout
continues after its last accepted or uncertain sequence. It admits
the exact48-bit maximum once and thereafter returns `log_sequence_exhausted`, never
wraps/restarts after draining. Clock faults latch across all sites through the common
capture guard; a recovered-looking provider cannot revive that owner generation.

Unexpected admission/release interruption fences the owner and returns
`log_capture_unknown`, not a proven zero-effect rejection. Retained status/prefixes
remain inspectable; do not blindly replay a potentially captured emission or assume
rollback after release interruption. Other safe failure codes include `log_filtered`,
`invalid_log_values`, `log_capture_record_capacity`, `log_capture_full`, `rate_limited`, `clock_failed`,
`log_capture_in_use`, `logging_closed`, and retryable `log_capture_disposal_failed`.
No caught object is retained or stringified. Constructor cleanup failure throws the
owning fenced capture; a failed nested rate construction keeps its fenced TokenBucket
inside that owner for retry. The TokenBucket constructor now uses the same explicit
owner-handoff rule instead of losing ownership when rollback itself throws.
Canonical cost uses the record implementation's shared base-accounting helper over
an owned validated scalar snapshot. Known8-KiB record oversize refuses before record
construction, byte admission and token/sequence consumption. An unexpected constructor
exception is an internal unknown/fenced outcome, never relabeled malformed game input.
Capture count/byte/logger/metadata ceilings live in the immutable bootstrap limits,
separately from history and batch ceilings.

Example capture using the host's qualified `clock` and finite `items`/`bytes` budget:

```lua
local Capture = require("statesync.telemetry.logging.LogCapture")
local capture = Capture:new({ budget = budget, clock = clock, streamId = "local-1" })
local logger = capture:getLogger("Server", { world = "lobby" })
local site = logger:site({
    name = "server.queue", level = "info", message = "Work admitted",
    fields = { queued = { type = "number" } },
})
assert(site:emit({ queued = 3 }).ok)
local batch = assert(capture:peekBatch().value)
-- Keep this prefix charged while the host drives a matching adapter's write handle.
-- Release only once the host has explicitly resolved downstream responsibility.
assert(capture:releaseBatch(batch).ok)
logger:dispose()
assert(capture:close().ok)
assert(capture:dispose().ok)
```

In the memory-adapter example below, use that same stream identity and pass `batch`
to `memory:writeBatch(batch)`. Admission leaves it pending; `memory:update()` supplies
terminal evidence. Release capture only according to the host's explicit outcome
policy; a pending or unknown delivery is not proof of safe retry. The focused real
interoperability test retains capture ownership until the actual memory write succeeds.
External batch views are immutable caller-owned values and may outlive capture release;
their retention is not counted as remaining capture ownership.

The standalone handoff does not itself perform fan-out. The optional routed mode below
implements immediate per-route/global admission. The optional memory-route pump below
provides bounded round-robin service and limited captured flush/all-route stop barriers,
not age-based expiry or independent format freeze. A configured Telemetry host can
drive the pump; its caller separately drives the shared CompletionQueue.

### Implemented bounded immediate fan-out

`statesync.telemetry.logging.LogFanout` owns one through eight named
`LogRouteQueue` instances in declaration order. It reserves one component item plus
one item per route, in addition to each queue's own reservation. It borrows the common
`budget` and a diagnostic parent, and fixes the `streamId` at construction. Route
options are copied and validated before resources are acquired; names are unique fixed
ASCII identifiers. Each route accepts the count, byte and batch options described
above. Global pending limits default to 4,096 route deliveries and 4,194,304 logical
bytes; `maximumRecords` and `maximumBytes` may lower them, but not exceed them.

`admit(record)` synchronously attempts each independent route in declaration order.
The global limits count each admitted route reference separately. Both global and
per-route count/byte bounds reserve the final 25% for errors. Success carries immutable
`value` evidence with `outcome = "accepted"` or `"partial"`, accepted/rejected/unknown/
unattempted counts, and a read-only `routes` list containing each route's name,
outcome and safe refusal reason. Read details by numeric index from 1 through `count`;
the immutable lookup is not a Lua 5.1 `ipairs` array. No route accepted returns `log_fanout_unavailable`
with `"rejected"` evidence. Known complete refusal does not consume the sequence;
any accepted route does, so do not replay a partially accepted record to the group.
Admission is local pending memory, not delivery, persistence or sink acceptance.

An uncertain route mutation returns `log_fanout_unknown`, marks later routes
`"unattempted"`, and fences further admission; inspect retained route prefixes rather
than blindly replaying. Unexpected errors outside per-route evidence also fence the
fanout and return `log_fanout_unknown`. `peekBatch(name)` and `releaseBatch(name, batch)`
operate on one fixed route; release requires an exact current identity prefix and is not
a delivery acknowledgment. `status()` returns passive global and per-route counts,
bytes, state, last sequence, fault, and whether a capture is attached. `close()` fences
admission without dropping records; `dispose()` refuses pending records and retries
cleanup after failure.

To bind an active producer, pass `fanout = fanout` to `LogCapture:new`. The binding is
exclusive and requires the exact same `budget` and `streamId`. While attached, manual
`fanout:admit`, `close`, and `dispose` return `log_fanout_owned`; route peeks and explicit
releases remain available to the host unless a route consumer has claimed them as described
below. A failed constructor or cleanup retains that
binding until its owner is successfully retired. After all capture loggers are disposed,
retiring the capture detaches it; pending routes remain owned by the fanout. Captured
records receive the capture's privacy and shared rate policy before fan-out. Manually
admitted records must already satisfy the caller's privacy policy. An uncertain host
release fences the bound producer too: its status reports the route fault and closing
state, and new loggers, sites, and emissions are refused.

```lua
local Fanout = require("statesync.telemetry.logging.LogFanout")
local Capture = require("statesync.telemetry.logging.LogCapture")
local fanout = Fanout:new({
    budget = budget, streamId = "local-1",
    routes = {
        { name = "memory", maximumRecords = 8, maximumBytes = 65536 },
        { name = "secondary", maximumRecords = 8, maximumBytes = 65536 },
    },
})
local capture = Capture:new({ budget = budget, clock = clock, streamId = "local-1", fanout = fanout })
local logger = capture:getLogger("Server")
local site = logger:site({
    name = "server.queue", level = "info", message = "Work admitted",
    fields = { queued = { type = "number" } },
})
local result = site:emit({ queued = 3 })
assert(result.ok, result.error)
-- result.value.outcome can be "accepted" or "partial".
-- The host must submit each route prefix to its adapter and resolve its outcome.
```

The host retains responsibility for each prefix until its chosen destination's terminal
outcome is resolved; after explicitly releasing all prefixes and assuring that no manual
peek remains in use, abandon manual peeks on each route and dispose logger, capture and
fanout in that order. Fanout itself does not attach or schedule adapters; the separate
limited memory-route pump below can take exclusive ownership and supplies bounded captured
flush and all-route stop barriers. Neither provides automatic failed-delivery replay,
queue-age expiry, format freezing or automatic Telemetry construction.

### Exclusive local consumer ownership

The fanout and concrete memory adapter expose independent, explicit ownership primitives;
they do not automatically bind to each other. `consumer` is a
non-nil table used as an identity, compared with `rawequal` and retained until detachment.
It is a coordination mechanism for cooperating Lua code, not a security boundary against
direct access to private Lua fields or bypasses of documented methods. Claims refuse
unresolved manual peeks; the host must still coordinate all manual peek holders and
external delivery before releasing or explicitly abandoning them.

| API | Actual behavior |
| --- | --- |
| `fanout:claimRoute(name, consumer)` | Exclusively claim one route. An existing claim, even by the same identity, is refused. An unresolved manual peek returns `log_route_consumer_pending`. Producers and other unclaimed routes remain independent. |
| `fanout:fenceAdmission(consumer)` | Permanently fence new admissions, even with capture attached, only when that exact consumer claims every route and no guarded operation or relevant owner fault prevents a clean fence. |
| `fanout:peekBatch(name, consumer?)` | When claimed, only the exact consumer can peek. Its first successful peek leases the immutable prefix; repeated peeks return that same batch. Unclaimed peeks continue to return current prefixes and advance a bounded per-route high-water mark. |
| `fanout:captureRouteWatermarks(consumer)` | Atomically snapshot the last admitted sequence on each route claimed by that exact consumer, without closing capture or granting a lease. |
| `fanout:peekBatchThrough(name, watermark, consumer)` | With the exact claimed consumer, lease a bounded exact queue prefix through the inclusive captured watermark, never including a later record. |
| `fanout:releaseBatch(name, batch, consumer?)` | When claimed, require both the exact identity and its exact leased batch. Unclaimed releases never clear manual peek tracking. Release is the caller's explicit responsibility decision, not proof of downstream acceptance. Interrupted or failed release retains tracking or the lease. |
| `fanout:returnBatch(name, batch, consumer)` | Return the exact claimed lease without removing records, only after all holders are unable to use it and the consumer has proved every downstream effect is absent. It refuses a faulted fanout. This is an explicit caller assurance, not a way to abandon pending or uncertain delivery. |
| `fanout:abandonRoutePeeks(name)` | Clear unclaimed manual peek tracking without releasing records. Call only when all manual peek holders are known unable to use their batches and no associated downstream effect is pending or uncertain. Claimed routes refuse this operation. |
| `fanout:detachRoute(name, consumer)` | Require the exact identity and no outstanding lease; otherwise retain the claim for retry. Closure does not prevent detachment. Disposal refuses any claimed route, even an empty one. |
| `memory:claimConsumer(consumer)` | Claim an idle `MemoryLogAdapter`; a pending write/control operation or another claim prevents it. |
| `memory:start(options?, consumer?)`, `writeBatch(batch, options?, consumer?)`, `flush(options?, consumer?)`, `stop(options?, consumer?)`, `update(consumer?)` | When claimed, require the exact consumer; manual calls and other identities return `log_adapter_consumer_owned`. Observation through `describe`, `status`, and `readPage` remains available. |
| `memory:detachConsumer(consumer)` | Require the exact identity, no pending operation and disposal of every claimed caller-owned control/write handle, including one returned in a failure `Result`. Return `log_adapter_in_use` or `log_adapter_consumer_handles` without detaching while obligations remain. Adapter disposal also refuses an active claim. |

Manual peek tracking uses one greatest exposed sequence per fixed route, not a list of
batch objects. Multiple peeks remain possible, including a longer prefix after additional
admissions. No release clears this mark: another overlapping snapshot may still be in
flight even after the whole prefix is removed. Inspect
`status().routes[index].manualPeekThrough` without progressing the route. Before a claim
or disposal, call `abandonRoutePeeks` only after every manual peek holder and associated
delivery is known resolved, including duplicate or stale snapshots. This explicit assurance
cannot be checked by the library; never give it while effects remain pending or uncertain.

Malformed route peek or release results are contained as `log_fanout_unknown`; the fanout
fences admission, records the safe fault and clears its busy guard. Any existing manual
tracking or claimed lease remains owned. The fault is not evidence that a release had no
effect, and retry is safe only when the caller can prove the relevant outcome.

Claimed memory adapters retain at most one control and one write handle reference. A new
operation in a slot requires the previous handle in that slot to have been disposed, so
handle tracking stays bounded. A failure result with a handle transfers that handle to
the consumer exactly as before; the consumer must still drive publication and dispose it.
Neither detachment nor a terminal handle automatically resolves a route lease. The
consumer must classify effects before releasing the exact prefix; uncertain outcomes must
remain retained, not be blindly replayed or abandoned. This mechanism only protects
`LogFanout` routes and `MemoryLogAdapter` through their documented APIs; other adapter
classes require their own equivalent integration before use by a future scheduler.

### Claimed all-route admission fence

`fenceAdmission(consumer)` is a bounded, permanent producer-admission fence, not a drain
or delivery receipt. It requires the same exact consumer identity to own **every** fixed
route, including empty routes. A partial owner, an unclaimed route or an equal-but-distinct
table returns `log_route_consumer_owned`; a non-table identity returns
`invalid_log_consumer`. It does not acquire or transfer claims. It preserves all queued
records, existing exact leases and the attached capture, and does not reserve additional
budget or start adapter work. Calls are idempotent while the same identity still owns
every route; detachment does not reopen admission and prevents subsequent reclaims.

The fence returns `log_fanout_in_use` without changing admission while the fanout or
attached capture is in a guarded operation. Retry after that operation completes. An
emission interrupted before entering the capture guard may instead observe the completed
fence and return a closed-admission error; it cannot admit records past the fence. A
latched fanout, route, capture or capture-clock fault returns `log_fanout_unknown`,
not a clean-fence success. Any earlier uncertain admission still requires explicit
handling; this method does not relabel it as absent or delivered. Once the fence succeeds,
the exact owner can separately snapshot watermarks and resolve retained leases, and the
capture may later detach without reopening admission. Existing `close()` behavior remains
unchanged: it still refuses while a capture is attached.

The limited pump below invokes this fence for stop using its private consumer identity.
A subset-route pump cannot stop the shared producer: it must own every route before
sealing global admission.

### Claimed route watermarks and bounded leases

`captureRouteWatermarks(consumer)` takes one guarded observation of all routes currently
claimed by that exact identity, in fanout declaration order. It returns an immutable,
caller-owned value with `streamId`, `count`, and indexed `routes`: each entry has a
`name` and an inclusive `watermark`. The watermark is the last sequence admitted to
that route, or nil if it has never admitted one. Different routes can have different
watermarks after partial fanout admission. An empty queue retains its previous admitted
watermark; it does not reset the stream. A faulted fanout or route refuses the snapshot,
and reentrant capture or admission returns `log_fanout_in_use`. Snapshot construction
failure returns `log_fanout_snapshot_failed` without closing or changing the fanout.

After capture, `peekBatchThrough(name, watermark, consumer)` leases only the oldest
exact route prefix whose records are at or below that watermark, respecting the route's
existing batch count and byte limits. Nil represents the captured no-admission boundary;
it never includes a later sequence. Other watermarks must be integers in the supported
sequence range. New admissions remain enabled and stay queued beyond the boundary.
Only the exact claimed consumer may use this operation; it is not an unclaimed manual
peek. A compatible pre-existing lease is returned unchanged. If that lease extends
beyond the requested watermark, including a nil boundary, the call instead returns
`log_route_consumer_pending`: it never truncates, replaces, returns, or releases an
in-flight lease. The usual exact-batch `releaseBatch` and no-effect-only `returnBatch`
rules continue to apply.

`log_route_empty` means no currently retained prefix falls through the boundary. It is
not proof that earlier records were delivered: a prior consumer may already have released
them, and the route queue does not evict records itself. Consumers must track the outcome
and ownership of their own earlier leases. A watermark is a scalar observation, not an
authority token or a delivery receipt; preserve its stream/route association. The lower
level `LogRouteQueue:peekBatchThrough(watermark)` has the same inclusive/nil boundary
but does not provide fanout consumer ownership.

Each snapshot is bounded to the fixed maximum of eight routes and is returned to the
caller without a new persistent fanout reservation; retained snapshot copies are the
caller's responsibility. Existing fixed queue and lease limits and budget accounting
are unchanged. Malformed bounded-peek results, an inconsistent empty result, or a
prefix that does not match the live queue fence fanout admission with
`log_fanout_unknown`; the claim and any previously issued lease remain retained.
These APIs do not themselves deliver, flush, stop, or establish a drain barrier.

### Limited round-robin memory-route pump

`statesync.telemetry.logging.LogRoutePump` binds one through eight fixed fanout routes
to distinct, **already running** exact `MemoryLogAdapter` instances of the same stream.
The pump uses a private claim identity rather than its public pump object. The fanout
must use the supplied budget; route batch/record limits must fit the
destination. Construction claims each route and adapter exclusively and reserves
`1 + routeCount * (1 + logBatchRecords)` budget items for bounded metadata and batch
references, in addition to the fanout and adapter reservations. Optional flush support
also reserves `4 * (1 + routeCount)` items, and stop metadata reserves a further
`1 + 2 * routeCount` items. These are logical reference slots, not a physical heap bound.
It does not own or dispose the borrowed
fanout, adapters, source clock, or shared completion queue.

```lua
local Pump = require("statesync.telemetry.logging.LogRoutePump")
-- Start each memory adapter, drive its start handle to completion and dispose that
-- handle before constructing the pump. The fanout and adapters share streamId.
local pump = Pump:new({
    budget = budget, fanout = fanout,
    clock = clock, completions = completions, -- optional together; enable flush
    routes = { { name = "memory", adapter = memory } },
})
-- Host updates drive at most one route visit; also drive completions separately.
local result = pump:update()
if not result.ok then
    local status = pump:status() -- inspect each route's retained outcome and fault
end
```

#### Exclusive pump driver lease

The optional `pump:claimDriver(identity)` binds lifecycle driving to one exact table
identity. Reclaiming the same identity is idempotent; another identity gets
`log_pump_driver_owned`. While claimed, all mutating entry points require that identity:
`update(identity)`, `flush(options?, identity)`, `stop(options?, identity)`,
`returnRejected(name, identity)`, `close(identity)` and `dispose(identity)`. For a default
flush or stop deadline, pass `nil` as the first argument. Missing, stale or different
identities get `log_pump_driver_mismatch` when the operation is otherwise open; already
closed operations can return `log_pump_closed` first. Passive `status()` remains available and
reports `driverClaimed` without exposing the identity. When unclaimed, existing calls
without a driver continue to work; passing an old identity does not authorize them.

Claiming an unclaimed pump and `releaseDriver(identity)` both require an idle pump:
no owned batch, write or stop handle, flush or stop barrier, uncertain effect, or
pending cleanup. Otherwise they return `log_pump_pending` and preserve ownership. Queued
route records need not be empty. Published caller-owned barrier handles remain the
callers' responsibility and do not prevent handoff. A caller that drove the pump without
a claim must stop driving it and resolve its in-flight pump obligations before a new
driver claims it; an unrecoverable unknown remains quarantined rather than being
silently handed off. The identity lease is cooperative, not a security boundary or proof
that callers have completed unrelated external effects.

```lua
local driver = {}
assert(pump:claimDriver(driver).ok)
assert(pump:update(driver).ok)
local flush = pump:flush(nil, driver) -- retain and retire any returned handle
-- Continue updates until pump obligations retire before releasing the driver.
```

During guarded work, recursive mutations or handoffs are refused. Once disposal starts,
including after a partially failed detach, the driver remains claimed and only the exact
driver may retry `dispose(identity)`; it cannot release the lease or resume pumping.
Successful disposal clears the claim. An unclaimed legacy disposal can likewise be
retried without an identity. The borrowed driver reference is covered by the pump's
existing fixed owner metadata reservation. This lease does not attach a Telemetry host,
protect borrowed owners against independent disposal, or establish a cross-signal barrier.

Each update visits one route in round-robin order: an idle visit leases and submits one
bounded prefix; a later visit progresses its real async write. Only exact complete
acceptance evidence for that batch, followed by successful handle disposal, permits
prefix release. The pump never dispatches completion observers. It continues visiting
healthy routes when another faults, but `update` returns `log_pump_failed` while any
route fault or retryable cleanup failure remains. `status` reports copied per-route
`writing`, `retained`, `records`, sequence endpoints, terminal `outcome`, `fault`,
`cleanupPending`, `uncertain` and `disabled` fields; status does not progress work.
`records` is the currently retained count, not a delivery counter.

Every admitted handle, including one in a failed admission result, remains owned until
terminal and disposed. A transient handle-disposal failure or a known no-effect busy prefix release is retried
on later visits.
A terminal known rejection or unknown delivery latches a fault and keeps the prefix;
there is no automatic replay. For a terminal **proved zero-effect rejection only**,
after its handle has retired, `returnRejected(name)` explicitly returns the lease
without removing queue records and permanently disables that route in this pump.
This does not retry, clear the recorded fault, or prove that the adapter is healthy.
Unknown evidence, interrupted operations or releases cannot use that escape; their
claims, retained prefixes and any outstanding handles remain quarantined. No general
recovery API exists for these cases. Never assume a fault means no effects.

`close()` fences new pump submissions only: it does not seal producers, drain queued
records, or initiate adapter stops. Outstanding flushes and stops resolve as interrupted
on a subsequent update; continue calling `update()` for already admitted write or adapter
stop handles. A previously admitted stop may already have fenced producers or started
adapter controls; `close()` cannot undo those effects.
`dispose()` requires a closed pump with no retained batch, handle, uncertain operation
or pending cleanup or barrier publication, and detaches its claims without consuming other
queued records. A successfully stopped pump can also dispose without an explicit close.
Disposal failures leave the remaining claims/resources for retry. A constructor failure
normally rolls back all claims; if rollback itself fails it raises the still-fenced pump
object, which the host must retain and retry disposing. After detachment the host owns
any remaining route records and the lifecycle of the adapters and other borrowed owners.

#### Bounded asynchronous pump flush

Supplying **both** `clock` and `completions` enables `pump:flush(options?)`; omitting
both leaves ordinary pumping unchanged and returns `log_pump_flush_unsupported` for
flush. The clock is a borrowed `Clock` source wrapped by an owned `GuardedClock`;
`completions` is an exact `CompletionQueue` using the pump's budget. A flush admits
one caller-owned pending handle and never delivers, completes, or calls observers inline.
The host drives `pump:update()` and separately dispatches `completions:update()`, then
disposes each terminal handle after its notifications retire.

Each request captures a separate inclusive watermark for every pump-claimed route,
including nil for a route with no prior admission. Up to four flushes may overlap;
the fifth returns `log_pump_flush_capacity` without a handle. Each update still visits
at most one route, and inspects/publishes at most four bounded barrier records. While
barriers are active the pump leases only through an outstanding captured boundary;
later admissions remain queued unless another admitted flush explicitly captured them.
Producers are not closed. A pre-existing pump-owned write remains owned and is resolved
before its route is marked done. A successful result means only that every record still
pending for these routes at capture, including the pump's in-flight prefixes, was proved
accepted by its memory adapter and its exact route lease released. It says nothing about
earlier records manually released by other consumers, durability, history eviction,
other routes, or later arrivals.

Options accept only a finite absolute monotonic `deadline`; the default is two seconds
from the guarded admission observation. An invalid or already-expired deadline is
refused before handle admission. Updates and expiry require host calls. The handle can
request cancellation before its terminal decision; cancellation stops waiting, not an
already admitted write. `close()` similarly interrupts barriers without cancelling
separately owned writes. Deadline, cancellation, clock failure, a route fault or uncertain
delivery produces a failed terminal Result. Its immutable `value` has `outcome`,
`count` and indexed `routes`: each route has `name`, captured `watermark` and `outcome`
(`"accepted"` if proved drained, otherwise `"unknown"`). Unknown includes work still
pending; it never proves rejection or permits replay. A route's outcome can remain
unknown even if it is later accepted. No exact written/rejected/unknown counts are
provided by this limited barrier.

Before recording a non-cancellation terminal decision, further cancellation is sealed;
the same result is retained until the completion owner accepts publication. A transient publication failure makes
`update()` return `log_pump_failed` and is retried without repeating writes. If handle
admission is interrupted after the completion owner admitted it, `flush()` returns
`log_pump_flush_admission_unknown` **with the caller-owned handle in `value`**; keep
updating the pump and dispose that handle after its failed result is published. A failure
without a handle did not admit a flush. Faulted or unresolved route leases and write
handles remain quarantined under the existing pump rules.

#### Bounded all-route pump stop

With the same optional `clock` and `completions` configuration, `pump:stop(options?)`
admits a distinct caller-owned completion handle, permanently fences producer admission,
and captures one post-fence watermark per route. It does not overwrite any of the four
independently admitted flushes; flushes admitted before stop continue through their own
boundaries, even if stop times out. New flush and stop requests are refused once fencing
may have occurred. A partial-route pump returns `log_route_consumer_owned` before
allocating a stop handle or fencing another route's producer.

Stop requires every adapter's guarded clock to borrow the **same source object** as the
pump and each adapter to use an exact `CompletionQueue` implementation. A mismatched
clock or unsupported completion owner is refused before fencing. This permits the same
absolute deadline to be passed to adapter controls without mixing clock domains. Options
accept `deadline` and boolean `stopAdapters`; the deadline defaults to two seconds from
the pump's guarded observation and `stopAdapters` defaults to true.
Invalid or already-expired deadlines are refused before fencing. A successfully admitted
stop handle is cancellation-sealed before the irreversible producer fence.

After capture, round-robin updates drain all captured route prefixes before starting
**any** adapter stop. Each adapter control uses its real asynchronous handle; the pump
retains and progresses handles even if returned in a failure Result or recovered after
an interrupted admission, and retires each only after terminal evidence. A known no-effect
busy or completion-capacity refusal may be retried until the deadline. The immutable
terminal Result contains `outcome`, `fence` (`"fenced"`, `"not_fenced"`, or `"unknown"`),
`captured`, `count`, and indexed `routes`. Each route reports its `name`, `watermark`,
delivery `outcome` (`"accepted"` or `"unknown"`), and `adapter` (`"stopped"`, `"failed"`,
`"unknown"`, or `"not_started"`). By default, successful stop means all captured pending
prefixes were accepted and released and every claimed memory adapter's stop completed
and its control handle was retired. With `stopAdapters = false`, successful stop instead
leaves the borrowed adapters running and reports `"not_started"` for each adapter; it
still permanently fences producers and drains every captured route. The pump remains
stopped and must be disposed to release its adapter claims. Neither mode is a durability
guarantee. Changing the option does not change timeout, uncertain-outcome, or handle
ownership rules.

Expiry, clock failure, interrupted admission, uncertain delivery or control failure
returns a failed Result; unresolved effects are never relabeled rejected or replayed.
A failed `stop()` admission may still carry a **caller-owned handle in `value`**; keep
updating the pump until it is terminal, then dispatch and retire it normally. If the
fence was applied or its outcome is unknown, it is not rolled back; inspect the terminal
`fence` evidence rather than assuming producer admission remains open. `status().state`
`"stopping"` means fencing may have occurred, not that it was proved. The stop result can
be terminal while an already-admitted adapter handle is still being progressed:
`status().stopPending` and per-route stop fields report retained cleanup. Continue updates;
`dispose()` refuses pending or uncertain control ownership. A quarantined uncertain
control has no automatic recovery or replay. After a failed stop with no unresolved
ownership, explicitly close and dispose the pump to detach; the host then handles any
remaining route records and borrowed adapters.

This primitive is not a full scheduler: it has no pump-owned start, automatic failed-write
retry/backoff, queue-age expiry, byte/output adapters, or Telemetry integration. Memory
writes use the adapter's own default deadline; periodic host updates and explicit error
handling remain essential.

### Implemented asynchronous memory destination

`telemetry.logging.MemoryLogAdapter` is a concrete `LogAdapter` subclass, not a synchronous
history alias. Construction requires `{ budget, clock, completions, streamId }`, with
optional `logger`, `maximumRecords` and `maximumBytes` for completed history. The supplied
clock is a concrete `core.Clock` source; `completions` is a `core.CompletionQueue`.
Both and the budget/parent logger are borrowed. Construction samples no time, starts no
work and loads no platform, codec, sink, network or filesystem dependency. It owns a
dedicated logger, guarded clock wrapper, `LogHistory`, and a separate cold reservation
of65 items/65,536 logical bytes for one component plus at most64 pending records.
History's own full count/byte reservation is additional. These are logical/reference
budgets, not physical-heap/deep/native-memory claims.
History and memory-adapter cleanup preserve their accounting capabilities if reservation
release fails; disposal reports failure and may be retried without reopening admission.

`LogAdapter.validate(value)` checks ancestry, dedicated diagnostics and class-owned
overrides for `describe`, `start`, `writeBatch`, `flush`, `stop`, `update`, `status` and
`dispose`. It does not certify an arbitrary provider's nonblocking behavior. The concrete
memory descriptor is immutable: `inputKind = "records"`, `maximumInFlight = 1`,
`maximumBatchRecords = 64`, `maximumBatchBytes = 65536`, and `maximumRecordBytes`
equal to the smaller of the configured history byte ceiling and the8-KiB record ceiling.
There is no formatter override, implicit startup or default output destination.

| API | Actual behavior |
| --- | --- |
| `start(options?)` | From `constructed`, return an admission Result carrying a pending caller-owned handle; enter `starting`. Only `update()` can make it `running`. Startup cancellation/expiry returns to `constructed`; a clock/owner fault instead fences it. |
| `writeBatch(batch, options?)` | While running, preflight one immutable batch's generation, committed order and individual destination fit, then retain it without modifying history inline. One write may be pending. Occupied capacity returns `log_adapter_in_use`; incompatible input is explicitly rejected before retention. |
| `flush(options?)` | Admit one control barrier capturing all writes through the current watermark, including an already terminal latest write and earlier known failures. Later writes do not extend or alter it. A pending write may coexist with this barrier; a second control operation is explicitly busy. |
| `stop(options?)` | While running and with the control slot available, immediately enter `stopping` and reject new admission. Seal cancellation before returning the pending handle; stopping never reopens this generation. Drain or classify pending input on updates. Terminal stop enters `stopped`, including failed deadline/drain outcomes. Restart requires another owner and genuinely new stream identity. |
| `update()` | Process only the initially captured write/control slots, at most64 record retentions and two terminal publications, with one guarded time sample when needed. Never dispatch borrowed completion callbacks. Expected write cancellation/rejection is reported on its handle; quarantined owner failure additionally makes update fail. |
| `readPage(options?)` | Delegate bounded independent completed-history copies without progressing a pending operation. Stopped history stays readable until disposal; a fenced history reports its own explicit failure. |
| `status()` | Independent cached lifecycle/fault, pending record/byte counts, current control kind, cumulative acceptance/rejection/unknown counts, saturation flag, first write-failure code and nested history status. No clock sample or job/record reference escapes. |
| `dispose()` | Retire only idle `constructed`, `stopped` or `failed` owners. Refuse running/pending/reentrant disposal. Retry partial owned cleanup without closing the borrowed clock, completion owner, budget or parent logger. |

If an unexpected write or control admission failure occurs after creating its completion handle,
the failure Result has `error = "memory_log_admission_failed"` and carries that
caller-owned handle in `value`. The adapter fences new work; keep pumping it until the
handle is terminal and explicitly dispose the handle. Previously pending writes are
classified through their own handles; this failure does not imply they were delivered.
With the exact `CompletionQueue` implementation, the adapter also recovers the handle
if that owner's admission was interrupted after creating it but before returning it.
Custom completion subclasses do not obtain that additional recovery guarantee.

Operation options accept **only** an optional absolute monotonic `deadline`. Default is
the admission observation plus2 seconds. It must fit the guarded clock's finite range
and lie strictly in the future; invalid/expired options fail explicitly, without creating
a handle. No deadline is reset by retry or completion publication. Progress/expiry require
host updates; there is no wall-time completion promise without them. A stop deadline can
reject an uncommitted pending write earlier than that write's own deadline.

Cancellation records intent only: an eligible write stays retained/pending until update
proves zero effect and reports `log_operation_cancelled`. Before actual history mutation
the adapter seals cancellation. Once retention has begun, interruption is conservatively
unknown, never known rejection or a reason to replay. Whole-batch history success means
all records were accepted by this bounded observer; a smaller history can already have
overwritten the batch's prefix. It means neither permanent retention nor durability.

Write terminal Results carry immutable `value` evidence on success **and failure**:
`outcome = "accepted"|"rejected"|"unknown"`, submitted `records`, logical `bytes`,
`firstSequence`, `lastSequence`, `acceptedRecords`, `rejectedRecords`, `unknownRecords`.
Known precommit cancellation/deadline/clock rejection classifies the entire batch rejected.
Unexpected partial/history/post-retention failure uses `memory_log_delivery_unknown`,
classifies the whole batch unknown and fences the owner, even if safe history status
shows a prefix. It never retains/stringifies the exception or fabricates rollback.

Flush/stop evidence includes `watermark`, latest `delivery`, first earlier `priorFailure`,
and cumulative `acceptedRecords`, `rejectedRecords`, `unknownRecords`,
`unresolvedRecords`, `countsSaturated` **through the captured watermark**. Counts describe
write attempts, not unique/durable records: retrying a known zero-effect write is a new
attempt. Cumulative counts saturate at281,474,976,710,655; reaching it exactly is still
exact, exceeding it sets the flag. Later writes cannot change an older barrier's counts.
A successful later write does not erase a selected earlier failure: subsequent barriers
remain failed for that generation. Known retention is still reported as accepted if
completion publication is delayed; unresolved counts mean no terminal delivery evidence,
not merely an undispatched callback.

The adapter retains input until terminal publication is accepted. If completion publication
fails, it keeps the charged job and exact already-proved outcome, fences new admission,
and subsequent updates retry **only publication**, never history mutation. A still
unreclaimable job blocks disposal. Handles belong to the caller: terminal handles and
notifications can outlive adapter disposal, consume their borrowed completion capacity,
and must be explicitly retired. Only the host calls `completions:update()`; sharing an
owner among adapters does not multiply callback dispatch. Constructor rollback failure
throws the owning adapter for explicit retained cleanup, just like history ownership.

Example using a previously constructed, host-owned class-based `clock` and finite `budget`
with `items`, `bytes`, `handles` and `observers` dimensions:

```lua
local CompletionQueue = require("statesync.core.CompletionQueue")
local MemoryLogAdapter = require("statesync.telemetry.logging.MemoryLogAdapter")
local queue = CompletionQueue:new({
    budget = budget, maximumHandles = 8, maximumObservers = 16,
})
local memory = MemoryLogAdapter:new({
    budget = budget, clock = clock, completions = queue, streamId = "local-1",
})
local started = assert(memory:start().value)
assert(memory:update().ok)
assert(started:result().ok)
local write = assert(memory:writeBatch(sanitizedBatch).value) -- batch stream local-1
local flush = assert(memory:flush().value)
assert(memory:update().ok)
assert(write:result().ok and flush:result().ok)
assert(queue:update().ok) -- dispatch any registered class-based observers
local stopped = assert(memory:stop().value)
assert(memory:update().ok)
assert(stopped:result().ok)
assert(memory:dispose().ok)
for _, handle in ipairs({ started, write, flush, stopped }) do
    assert(handle:dispose().ok)
end
assert(queue:dispose().ok) -- borrowed clock and budget still belong to the host
```

This supplies a real standalone memory destination. Standalone active capture/privacy/
rates is implemented separately above. Automatic Telemetry/pipeline ownership, fan-out,
external byte sinks and metrics/exporters remain separate implementation requirements,
not implied by this lifecycle.

### Planned external adapter implementations

| Adapter | Initial behavior |
| --- | --- |
| `StreamLogAdapter` | Submit complete library-formatted byte batches to an injected `AsyncLogSink`, suitable for host-provided console, pipe or structured stream output. No private formatter or direct `print`/`io.write`. |
| `FileLogAdapter` | Stream specialization requiring genuine async append/open/close and configured bounded rotation capabilities. No automatic `love.filesystem` or blocking worker fallback. |
| `ExporterLogAdapter` | Structured bridge to one registered native log-capable `Exporter`, initially OTLP. Does not stringify records into opaque JSON message bodies; the console facade instead binds the common byte route. |
| Game-defined `LogAdapter` subclass | Receives canonical records or formatted bytes as declared at construction; may integrate a compatible host logger/backend without changing component code. |

Each adapter declares `inputKind = "records"|"bytes"`, accepted format/framing, bounded
in-flight capacity and non-blocking capabilities. A byte route requires a compatible
library-wide formatter/framing; a route cannot inject its own formatter. Missing overrides,
incompatible types or unsupported capabilities fail before startup without format fallback.
Native structured adapters serialize the protocol's canonical fields; they cannot install
a private text layout. Byte adapters receive the library-formatted bytes unchanged.

`writeBatch` retains an immutable bounded batch until its handle resolves. Terminal results
distinguish complete acceptance, known rejection and partial/unknown delivery. Providers
must account for their internal buffers under route/global caps, not hide another queue.
One slow in-flight batch does not stop round-robin work on other routes.

A stream has one writer and ordered batches. Resume known partial writes from their exact
byte offset; never blindly replay a partially written JSON line on the same connection.
On an ambiguous/broken stream, stop/quarantine it and report unknown delivery. Independent
destinations and retried OTLP requests may duplicate records; stream id/sequence support
inspection/deduplication, not an exactly-once claim.

Sinks/providers are borrowed by default. Routes own their queues/operations, not a borrowed
host handle; ownership transfer must be explicit. Reject concurrent routes/exporters sharing
one single-writer sink without an explicit compatible host multiplexer. Workers use
bounded immutable message bridges, not shared live Lua objects.

### Files and rotation

File output is opt-in. The host supplies an approved static directory/base name, never a
path constructed from remote fields. Initial rotation is size-based with configured
`maxFileBytes` and `maxFiles`, including the active file. Reserve active/archive/temporary
space before work; bound metadata inspection, directory work, pending bytes and cleanup.
No unbounded directory scans, synchronous rename/delete/fsync, or hidden compression job.

Complete a known partial record before normal rotation, then serialize append/rotate
operations. Disk-full, permission, rename or retention failures disable/back off that
route with explicit status; never delete unrelated files or silently remove arbitrary
archives to fake success. Startup reconciles only its bounded known file set through the
async provider. A crash may leave a partial trailing record; seal/report an incomplete file
and start a new framed stream instead of appending to an unknown fragment. Rotation does
not make buffered logs durable. Native OS/console/file integrations are supported only
after their actual non-blocking capabilities pass conformance on that platform.

Direct syslog/GELF/vendor SDK integrations and compressed/time-based archives are deferred
built-ins. Games can implement the declared adapter interface; no compatibility or safe
worker wrapping of an arbitrary blocking logging library is implied.

## Formats and interoperability

| Formatter / representation | Contract |
| --- | --- |
| `JsonLinesLogFormatter` | UTF-8 without BOM; one complete JSON object plus LF per record, including the last. Preserve booleans/numbers, omit absent values, escape controls/newlines, fixed reserved-key order and deterministic context/field order. Nanosecond timestamps remain decimal strings. |
| `TextLogFormatter` | The default single escaped line defined below. No raw control/newline injection. Color is off by default; any explicit library-level color choice requires compatible interactive byte sinks throughout, never a private per-route choice. No ANSI in JSONL/logfmt. |
| `LogfmtLogFormatter` | Library-defined `logfmt.v1` profile: stable reserved keys then `context.*`/`fields.*`; safe fixed ASCII keys, JSON-style quoted/escaped strings, lowercase booleans and round-trippable finite decimal numbers. Not a claim that every third-party logfmt parser supports the same escapes/types. |
| OTLP/HTTP JSON | Native OTLP `LogRecord` mapping through `OtlpHttpExporter`, not JSON Lines or a configurable text formatter inside `body`. |
| Game-defined `LogFormatter` subclass | Installed once through `sync.Logging:configure`, not on a component/route. Explicit version/content/framing contract and bounded writer/failure behavior identical to built-ins; no dynamic source/template evaluation. |

The default text layout is:

```text
<time> <LEVEL> <component> <site> - <message> [trace_id=... span_id=... trace_flags=...] [context.<key>=...] [fields.<key>=...] LF
mono+12.345s WARN cluster.failover cluster.slot_parked - Slot recovery parked context.zone_id=2 fields.reason="capacity_unavailable"
```

Brackets above mean optional groups, not literal brackets. Render available UTC as
`YYYY-MM-DDTHH:mm:ss.SSSZ`, truncating display precision to milliseconds; otherwise use
explicit `mono+<seconds>s` with three rounded fractional digits. Severity is fixed ASCII uppercase. Escape
message controls; sort context/field keys, quote string values with JSON escaping, and
retain finite numeric/boolean types. End every record with LF. Trace correlation precedes
context when present. This is a uniform human display, not a promise to parse text forever;
games needing a machine contract select the library-wide JSONL/logfmt profile.

Format only after admission, during bounded `update` work. Never publish a partly formatted
record. Capture/encoded byte limits include escaping and delimiters, with separate reserved
working/in-flight buffers. Formatting overflow/failure rejects the affected record/route
delivery and is counted; it cannot truncate a valid record or kill other destinations.
One record's formatting unit must fit the configured supported work/buffer limits and a
file must fit the maximum framed record; reject incompatible limits at startup. The
library formatter's configuration is immutable/stateless; each route owns its writer.
Extension code is cooperative and cannot be preempted; test its actual bounded behavior.

The JSONL schema and logfmt profile version independently of gameplay/network schemas.
Additive optional record fields may be ignored by readers; renamed fields, changed types
or incompatible framing require a new explicit format version. Text is not a machine
parsing compatibility API. Do not mix formats in an existing file/stream.

### OTLP mapping and existing exporters

Use the official [Logs Data Model](https://opentelemetry.io/docs/specs/otel/logs/data-model/)
and [OTLP specification](https://opentelemetry.io/docs/specs/otlp/):

- Map `debug/info/warn/error` to severity numbers `5/9/13/17`; preserve severity text.
  Static message becomes body, site name becomes event name, component becomes
  instrumentation scope, and safe context/fields become typed attributes. Resources are
  attached once per resource group, not rebuilt from arbitrary live objects.
- Map validated trace/span ids to hex strings; OTLP JSON uses lowerCamelCase keys,
  integer enum values and decimal strings for 64-bit integers/timestamps.
- Set source/observed Unix timestamps from the valid local emission observation when
  available. Otherwise omit unavailable timestamps, retain monotonic/availability metadata,
  and let a Collector record its own observation; never invent epoch time.
- POST `application/json` to `/v1/logs`. Bound request/response/decoded sizes and parse the
  actual response, not merely HTTP status.
- A partial-success response is terminal, even with zero rejected records and a warning:
  report rejection/warning counts without retrying that request. Retry only protocol-
  retryable failures with bounded jitter/backoff; timeout/lost replies can mean duplicates.
  Never promise Collector acceptance equals downstream durable storage.

`Telemetry.exporters` remains the unified metric/trace configuration. Exporters advertise
their supported signals. If `logging.routes` is omitted, create one bridge for each
log-capable registered exporter, preserving the existing console/OTLP example. If routes
are explicitly supplied, they replace automatic log bridges; metrics/traces still use
the exporter list. To include a registered OTLP exporter explicitly, reference that same
instance through one `ExporterLogAdapter`. Reject duplicate bridge ownership and duplicate
use of an exporter instance; it is pumped/disposed once by `Telemetry`, not by each bridge.
`MemoryExporter` retains its metrics/stats role; log history uses `MemoryLogAdapter`.

The console exporter's compatibility binding delegates to the common `StreamLogAdapter`
byte path and the library-wide formatter, not a private exporter layout or an OTLP-style
structured protocol bridge.

Console metrics summaries remain separate from log-route bytes. Sharing a human text
console is allowed only with an explicitly compatible sink; JSONL/logfmt streams reject
mixed summary output unless summaries are disabled or given a separate sink. There is
no automatic format downgrade. OTLP log queues/requests retain separate budgets from its
metric and trace traffic.

## Bounds, failure isolation and lifecycle

Pipeline-only settings below remain provisional initial targets, not measured production
recommendations. Declaration/context/record and implemented history ceilings reflect the
actual shared bootstrap contract; they are not competing larger future defaults.
Pipeline construction must validate its related limits together before enabling routes.

| Setting | Initial target / policy |
| --- | --- |
| Library format | `"text"` when the game omits `Logging:configure`; one frozen byte-output profile for all instances/routes in that library copy. |
| Threshold / component rules | `info`; bounded constructor component-prefix overrides. |
| Routes / distinct site descriptors per pipeline | 8 / 256; separately bound component logger/context/site handles, including runtime entity/behaviour lifetimes. |
| Context / value fields | 16 / 16 scalar keys; field and site names64 bytes, matching implemented bootstrap capture/registration. |
| String / captured record | 1 KiB / 8 KiB, including safe context/resource accounting. Reject oversized records. |
| Per-route pending / global pending | 1,024 records and 1 MiB / 4,096 route deliveries and 4 MiB; both count and byte limits apply. |
| Batch / in flight | 64 records or 64 KiB encoded including framing, whichever comes first; one in-flight batch per route initially. Separate bounded encoding/backend buffers also count toward total telemetry limits. |
| Age / scheduling | 250 ms maximum batch delay target, 30 s maximum queued/retry age; bounded per-update record/byte work with round-robin routes. No wall-time latency guarantee without updates. |
| Error reserve | Non-error records may occupy at most 75% of per-route and global pending count/byte budgets. Errors remain bounded/rate-limited and may also be dropped. FIFO among admitted records; no silent old-record eviction to prioritize a new error. |
| Rate limiting | Per-site token bucket, initially 10 records/s with burst 20; bounded configurable overrides. Aggregate suppression counters, no recursive per-drop log. |
| Retry | Where the adapter/protocol permits: at most 3 retries, jittered 0.5 s base/5 s cap, bounded by record age. No blind partial-stream replay. |
| Memory history | Implemented engine and standalone asynchronous adapter:512 records/512 KiB simultaneous completed-history ceilings, plus separate64-record/64-KiB in-flight reservation. Pages at most64 records/64 KiB logical bytes. Automatic pipeline integration remains planned; history eviction is distinct from pending-route overflow. |
| Flush / stop deadline | Initial 2 s from injected monotonic clock; explicit written/rejected/unknown/unresolved counts. No blocking exit hook. |

Independent fan-out is not atomic all-sink delivery. Reserve/copy within global bounds and
record each route's outcome; drop the newest *unadmitted* delivery on saturation. Do not
evict accepted queued records except explicit expiry/shutdown failure with accounting.
Shared canonical storage may be reused, but retained references, encoded buffers, backend
queues and suspended operations remain bounded/accounted; no unbounded retry worker.

Adapter/formatter exceptions are contained at their own named boundaries. Disable an
invalid formatter or unsupported adapter; transient I/O may retry only under its contract.
Repeated failures open bounded backoff/disabled state. Unreclaimable operations quarantine
their resources and prevent unsafe reuse/restart. Never log a logger failure through the
same logger. Expose safe last-error codes, local counters, lifecycle results and a coalesced
out-of-band health notification instead. Logging degradation alone never fences gameplay.

`start` checks required capabilities and opens requested routes asynchronously. An invalid
requested route is an explicit startup failure, not an implicit stdout/memory substitute;
optional runtime destination failure after startup is isolated and observable.
`flush` captures admitted per-route watermarks and completes when those records reach
terminal adapter outcomes. Later emissions do not extend it. `stop` first closes admission,
then drains to its deadline. A successful flush means only the declared sink accepted the
watermark; expiry/partial/unknown delivery is not success. It does not fsync a durable ledger.

A host-owned injected `Telemetry` is borrowed by servers/clients: the host starts, pumps
it once per host update and stops it after producers drain. Those instances record/sample
only; they do not each pump or close shared exporters. The default no-op telemetry requires
no extra host pump. Multiple Lua states use explicit bounded bridges. Fenced game instances
may keep exporting diagnostics while gameplay is stopped; process kill can lose memory logs.

The [diagnostic journal](Resilience.md#event-journal) is a separate bounded local observer,
not an implicit exporter route. Its selected required records can remain available while
ordinary log sites are filtered; shared capture/privacy rules still apply. Account for
that local capture cost in disabled-exporter baselines. Journal export is explicit and
does not automatically republish the same observations through every live log route.

## Example configuration

Illustrative planned game code; the sink is a host-provided `AsyncLogSink` subclass.
Omit the first call to use the default text format everywhere instead:

```lua
sync.Logging:configure({ format = "jsonl" })

local telemetry = sync.Telemetry:new({
    logging = {
        level = "info",
        routes = {
            {
                name = "console",
                adapter = sync.logging.StreamLogAdapter:new({ sink = consoleSink }),
            },
            {
                name = "inspection",
                adapter = gameMemoryAdapter, -- preconstructed with clock/budget/completion ownership
            },
        },
    },
})

local logger = telemetry:logger("game.lifecycle", { role = "server" })
local ready = logger:site({
    name = "game.simulation_ready",
    level = "info",
    message = "Simulation is ready",
    fields = { worlds = { type = "number" } },
})
local server = sync.Server:new({ telemetry = telemetry })
```

The host drives `telemetry:start()`/`update` to readiness before starting the server.
After the server's actual readiness completes, `ready:emit({ worlds = 1 })` reports its
real world count; this illustrative default has one world. Each host update drives server
then telemetry once. Shutdown drains producers before stopping telemetry, inspecting both
completion handles. Components derive their own logger children, but cannot select a
format. For files choose the file adapter with a capable host sink; for OTLP use the
exporter bridge, not a text format override.

## Cluster diagnostics

Record transitions, not every entity/tick/heartbeat: suspicion/clear, committed removal,
fencing, recovery stage/blocker changes, grant/activation, parking, loss and rejoin readiness.
Use bounded safe identifiers/proof references and old/new epochs without payloads or
credentials. Aggregate repeated blockers and inspect detailed state through
`cluster:recoveryStatus`, not an unbounded per-entity log stream.

Queued records keep the zone/admission/boot and recovery cut observed at emission; never
rewrite them to a returning instance's new identity. Create new scoped context on rejoin.
Local sequence/UTC ordering does not establish consensus or prove a grant; correlate
with actual committed references. Log loss cannot remove prepared/event obligations.
See [Cluster recovery](ClusterRecovery.md) and [Cluster failover](ClusterFailover.md).

## Implementation and verification

### Risk-resolution qualification

R091-R097 in the [resolution plan](RiskResolutionPlan.md#observability-and-verification)
retain dedicated component handles and one library-wide byte-output format:

- The host configures Logging before installing scrape/telemetry hosts or constructing any
  pipeline, then inspects `formatInfo`. Independent Lua states configure their own copy
  explicitly; bridges carry canonical records rendered by the receiver. Omission remains
  text, and late changes remain `logging_configuration_locked`.
- Benchmark mandatory no-op and active handle/context costs under actual entity/behaviour
  populations. Reserve metadata before lifecycle commit and release it after bounded
  teardown. Queued records retain only scalar copies; full record queues never reverse a
  spawn or invalidate its mandatory logger.
- Keep one shared rate bucket per site/pipeline. Inspection may retain at most four reviewed
  bound-context representatives per site in a fixed one-second monotonic window, charged to
  a finite metadata budget. Sample only already-reviewed immutable context, never traverse
  a dropped emission's dynamic values. Suppression totals remain exact; representative
  sampling may be incomplete and grants no extra output tokens or per-entity buckets.
- Field review includes value provenance, not only names/types. Use synthetic sensitive
  sentinels in conformance tests across capture, journal, memory, formats, adapter failures
  and export. Arbitrary declared-safe game strings cannot be proven secret-free by a
  generic sanitizer; hard exclusions still precede every retained copy.
- Validate format-specific worst-case escaping/framing against a maximum encoded record
  and the existing 64 KiB batch/writer limit. Reserve encoded buffers, fan-out and backend
  copies separately from the 8 KiB captured-record limit. Excess fails explicitly, never
  truncates a record. Custom formatter maximum-unit work requires qualification.
- A partial admission is not re-emitted to every route. Per-route watermarks preserve
  accepted/rejected/unknown outcomes; ambiguous streams quarantine instead of blind replay.
  Logs never acquire durable business/audit semantics through retries or successful flush.
- No routes still means no I/O. Deployment startup records whether output is configured and
  who observes `loggingStatus`/out-of-band health through an independent host path. Fail all
  destinations together in tests; no recursive diagnostic logging, implicit stdout fallback
  or gameplay fencing is permitted.

These are planned conformance obligations, not evidence that the provisional bounds pass.

Phase 1 supplies core logger/site bases, dedicated component handles, library-default
format selection/freeze, canonical capture/privacy/limits, memory
adapter and deterministic tests. Phase 8 routes the diagnostic journal through the same
safe record policy. Phase 11 adds byte formatters, async stream/file capabilities,
exporter bridges and real Collector/platform conformance. Cluster phases add transition
sites without making logging part of their safety proof.

The [logging acceptance plan](Testing.md#logging-adapters-and-formats-acceptance) gates
disabled-path cost, exact format output, mutation safety, partial fan-out/writes, overflow,
privacy, lifecycle, adapter failure and actual OTLP interoperability. Existing 200-item
audit numbering and cluster C01-C40 scenario identities do not change.
