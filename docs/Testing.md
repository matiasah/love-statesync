# Testing

> **Status: initial harness and bounded L1 conditioner qualification implemented; most
> acceptance remains planned.** The local LÖVE/Busted runner, failure probes,
> runtime/class/layer specs and documentation CI exist.
> A toolchain container fixture exists. The bounded
> [fixed-owner loopback replica runtime](FixedReplicaRuntime.md) has executable tests and a
> two-server/ten-client UDP demo; external-service suites and the general cluster runtime
> do not exist yet.

## Fixed-owner replica runtime

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Spec spec\statesync\replication
powershell -NoProfile -ExecutionPolicy Bypass -File demo\two-servers\run.ps1 -SmokeTest
```

The focused tests exercise atomic snapshot installation, generation fencing, capacity
refusal, explicit source/owner assignments, policy rejection, loss/reordering and no
server-simulated movement. The real UDP demo checks exact final convergence for all ten
players in both servers and all ten independent clients. `spec\demo-smoke.ps1` includes
this demo alongside the existing positive and intentionally failing no-server checks.
These tests qualify the fixed loopback development profile, not secure admission or
general L4/L5 completion.

## L3-to-L1 integration matrix

Run the standalone critical-path matrix with visible test names:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Spec spec\statesync\integration\L3L1Integration_spec.lua -Verbose
```

The matrix uses the real `NetworkConditioner`, `MemoryTransport`, packet tracker,
reliable sender, liveness and RTT primitives. It verifies fixed latency and seeded jitter,
seeded random loss, duplicate/reorder delivery, retransmission after loss, partition/resume,
packet and reliable-window exhaustion, queue backpressure, stall boundaries and bounded
RTT retry deadlines. This is deterministic in-process evidence, not a real UDP or NAT fixture.

Network code fails in ways that are hard to reproduce: a packet lost at the wrong moment, two
events in an unexpected order. The L1 `NetworkConditioner` uses a caller clock and private
seeded generator to replay bounded delay, jitter, loss, duplication and reordering cases, and
supports configured outbound/inbound payload-byte pacing, all-peer and address-specific
directional partitions and finite loss, duplication, delay, early-release and upstream-error scripts.
The `MemoryNetwork` remains a
deterministic explicit-pump queue without time or link simulation.
Real sockets, native physics and external services have separate integration tests with
bounded real-time readiness checks.

`spec/statesync/codec/ArrayType_spec.lua` compares bounded constructor sizing against an
element-by-element oracle across packed, aligned and nullable child types, and checks
that maximum-count planning performs bounded child-bound calls. This does not bound the
work of encoding or decoding an actual array.
`ByteWriter_spec.lua` checks byte-slice bounds, atomic capacity refusal and exact output on
both backends, in addition to the existing writer tests.

`spec/statesync/connection/AckWindow_spec.lua` tests the standalone receive
acknowledgement bitmap, including reordered and duplicate packets, a set-based oracle
across repeated circular reuse, nonmutating sequence classification, invalid input and fixed accounting. It does not exercise
packet authentication, reliable delivery or an endpoint.
`spec/statesync/connection/PacketHeader_spec.lua` checks exact packed bytes, both byte
backends, 48-bit sequences, 128-bit history, truncation, impossible acknowledgements and
cursor rollback. This qualifies the header helper only, not profile negotiation or
packet authentication.
`spec/statesync/connection/MessageHeader_spec.lua` checks golden bytes and profile limits
for all four delivery headers on both byte backends, including truncation, noncanonical
padding and cleanup retry. It does not test schema binding, message bodies or delivery.
`spec/statesync/connection/FragmentHeader_spec.lua` checks exact packed identity bytes,
both backends, profile maxima, truncation, count/index consistency and cleanup retry.
It does not test complete parent envelopes or negotiated profiles.
`spec/statesync/connection/PacketTracker_spec.lua` checks pre-send slot reservation,
canceled sequences, selective/duplicate acknowledgements, explicit loss, backpressure and
cleanup failure. It does not test a sender loop or reliable-message delivery.
`spec/statesync/connection/PacketReferences_spec.lua` checks bounded packet/message
associations, rejected transaction rollback, multiple packet outcomes, identity separation
including fragment indices, and retryable cleanup; it does not test block completion.
`spec/statesync/connection/RttEstimator_spec.lua` checks first and subsequent samples,
receiver-hold subtraction, timeout clamps, capped retry backoff and rejection without state
change; the sender spec composes that backoff with accepted and canceled message attempts.
Neither test measures real time or implements a connection timeout.
`spec/statesync/connection/Congestion_spec.lua` checks atomic send-credit reservation,
definite-failure refunds, bounded loss/RTT response, no-sample handling and cleanup retry;
the manual packet composition also drives it from an acknowledged in-memory datagram and RTT
sample. Neither is a sender loop or a real-network congestion test.
`spec/statesync/connection/Liveness_spec.lua` checks the explicit drain barrier, compensated
idle time, uncompensated progress, keep-alive scheduling, reliable retry/deadline composition
and cleanup retry. It does not establish peer freshness or exercise a connection endpoint.
`spec/statesync/connection/ProfileWidth_spec.lua` checks numeric width selection, symmetry,
malformed offers and exact 48-bit boundaries. It does not negotiate a complete profile.
`spec/statesync/connection/ProfileVector_spec.lua` checks atomic multi-slot publication,
malformed vectors, maximum slot count and retryable cleanup. It does not validate field
meanings or negotiate the complete profile.
`spec/statesync/connection/ProfileOffer_spec.lua` checks golden bootstrap offer bytes,
all truncated prefixes, single-byte mutations on both backends, atomic retention, and
selection after an in-memory datagram. It also checks canonical selected-vector bytes and
offer-bound selection validation, including late-slot refusal and rollback. It does not
test a complete handshake or authenticate the offer.
`spec/statesync/connection/FragmentProfile_spec.lua` checks fixed-point width growth,
block/MTU and semantic boundaries, exhaustive small-profile comparisons, and exact
datagram sizes through existing fragment sender/receiver owners. It does not validate the
enclosing protocol's fixed-byte estimate.
`spec/statesync/connection/OrderedWindow_spec.lua` checks atomic staging and rollback,
ordered release across gaps, duplicate handling, byte backpressure, transferred leases
and retryable terminal cleanup. It does not test reassembly or end-to-end reliability.
`spec/statesync/connection/ReliableSender_spec.lua` checks contiguous admission, horizon
backpressure, local-send cancellation, retransmission timing, deadlines, retry exhaustion,
profile exhaustion and retryable release. It does not test packet associations or fragmentation.
`spec/statesync/connection/ReliableBlock_spec.lua` checks fragment slices, individual
acknowledgements, shared retry/deadline limits, packet-reference outcomes and parent cleanup.
It does not test a fragment wire envelope, reassembly or shared send-queue ID allocation.
`spec/statesync/connection/FragmentReceiver_spec.lua` checks out-of-order assembly, atomic
final-output admission, rollback, conflicting fragments, expiry, retryable cleanup and the
full 256-KiB/1,024-fragment boundary with explicitly increased reservation capacity.
`spec/statesync/connection/FragmentRegistry_spec.lua` checks bounded block and parent
identity, conflicts, aggregate budget pressure, tombstone retirement and retryable
terminal cleanup. It does not test a negotiated replay floor or a complete connection.
`spec/statesync/connection/FragmentComposition_spec.lua` composes fragment identity fields,
block send retention, packet references and reassembly through a lost/retried fragment on
an in-memory datagram pair; it is not an endpoint or complete wire-envelope test.
`spec/statesync/connection/FragmentEnvelope_spec.lua` checks exact parent-envelope bytes,
ordered and reliable identities, reassembly, truncation, single-byte mutations on both
backends, invalid geometry and cleanup.
It does not test authentication, aggregate reassembly management or an endpoint.
`spec/statesync/connection/ReliableReceiver_spec.lua` checks unordered delivery ahead of
gaps, duplicate suppression, transactional rollback, independent queue backpressure,
ring reuse and retryable cleanup. It does not test reassembly or a connection runtime.
`spec/statesync/connection/SequencedWindow_spec.lua` checks stale filtering, packet
rollback, invalid IDs and cleanup retry. It does not test stream allocation or delivery.
`spec/statesync/connection/PacketComposition_spec.lua` manually composes headers,
local message bindings, packet associations, reliable send and ordered/unordered receive retention,
acknowledgements and a round-trip sample over an in-memory datagram pair; it does not test
authentication, handshake or a connection runtime.
`spec/statesync/connection/PacketAdmission_spec.lua` sends a coalesced reliable and
ordered packet over an in-memory datagram pair, verifies all-or-none admission when
one owner is full, retries the packet, and checks participant limits and rollback
cleanup. It also checks fragment output queue capacity, shared-queue rollback and
exclusive-borrow violations. The fixture supplies framing manually and does not test
authentication, fragment routing or a connection runtime.
`spec/statesync/connection/PacketReceiver_spec.lua` uses compiled schema codecs and
memory datagrams plus bidirectional real IPv4 UDP loopback to check coalesced four-mode
body parsing, duplicate and stale filtering, queue backpressure, malformed-frame
rollback, mapping validation and rollback retry. The fixture assembles packet headers
manually; it does not test authentication, fragmentation or an endpoint.
`spec/statesync/connection/ConnectionReceiver_spec.lua` uses a deliberately non-cryptographic
exact-byte test verifier to check route and peer gates, whole-datagram verification ordering,
malformed headers and bodies, impossible ACKs, backpressure, rollback retry, provider and
cleanup failures, and memory-transport delivery. It does not qualify a production provider,
implement a handshake, or exercise an endpoint or encrypted payloads.
`spec/statesync/connection/ConnectionSender_spec.lua` uses deliberately non-cryptographic
test signers and verifiers to exercise sender-to-receiver memory-transport delivery and
IPv4 loopback submission, peer acknowledgements and references, queue backpressure,
uncertain submission, signing failure and retryable transaction cleanup. It does not implement retransmission scheduling,
fragment integration, negotiation or a complete endpoint.
`spec/statesync/connection/EstablishedConnection_spec.lua` composes selected message
bindings with independent send/receive owners. It checks all four unfragmented modes
in both directions through pre-established endpoints over real IPv4 UDP loopback, ordered reordering and retransmission,
sequenced stale suppression, authenticated-ACK routing with test-only non-cryptographic
providers, bounded established routing and round-robin progress, rollback recovery,
registration lifetime, IPv4 endpoint routing, and incremental failure cleanup. Profiles
and test keys are preselected; it does not test a handshake, real cryptography, fragmentation, endpoint
admission, automatic liveness, or the complete schema manifest.
`spec/statesync/schema/StreamMap_spec.lua` checks deterministic UTF-8 byte ordering,
4,000 named streams, 24-bit pool boundaries, malformed declarations, accounting and
cleanup retry. It does not test a schema compiler or manifest.
`spec/statesync/schema/Schema_spec.lua` checks interned local message definitions,
semantic UTF-8 fields, all-or-none freeze, independent compiled codecs, finite capacity
and retryable cleanup, including explicit named-stream lifetime. It does not test full
manifest decoding or binding.
`spec/statesync/schema/Component_spec.lua` checks interned component attributes, policy
capture, structured default encoding and cleanup, whole-schema freeze failure, explicit
unsupported-option rejection and retryable component admission cleanup. It does not test
entity composition or manifest encoding.
`spec/statesync/schema/EntityClass_spec.lua` checks resolved inheritance and composition,
duplicate-field refusal, server-only field exclusion from the client projection,
preflighted format-byte bounds, atomic freeze and retryable
entity cleanup and reserved attribute names. It does not test live entities, generated replication messages or manifests.
`spec/statesync/schema/Operation_spec.lua` checks typed component and entity operations,
access, stream validation, inherited operation/attribute collision refusal and retryable
cleanup. It does not exercise operation dispatch, message generation or a manifest.
`spec/statesync/schema/Service_spec.lua` checks service-local operation rules, canonical
service stream selection, entity-stream refusal and retryable service cleanup. It does not
test service bindings, handler authorization or network dispatch.
`spec/statesync/schema/EventType_spec.lua` checks typed event payloads, defaults,
publisher and stream validation, unsupported-option refusal and retryable cleanup. It
does not test typed event dispatch, occurrence immutability or manifest encoding.
`spec/statesync/schema/NamedType_spec.lua` checks schema-local named type interning,
signature mismatch, finite capacity, freeze and retryable retirement. It does not test
named-type registry manifest encoding.
`spec/statesync/schema/MessageBinding_spec.lua` checks bounded incremental binding,
declaration-order IDs, independent codecs, profile refusal, atomic publication and
cleanup retry. It does not test binding from remote manifests.
`spec/statesync/schema/GeneratedMessageBinding_spec.lua` checks opt-in service-operation
and event payload IDs, independent codecs, name collisions, body/profile refusal and the
aggregate message ceiling. It does not test remote generated bindings or handler dispatch.
`spec/statesync/schema/TypeDecoder_spec.lua` checks canonical reconstruction of all
built-in descriptor kinds, independently bound schema interoperability, all truncated
prefixes of a nested type, primitive-byte mutations, depth/node/capacity refusal and
retryable ownership. It does not test a manifest parser or authentication.
`spec/statesync/schema/MessageCatalog_spec.lua` checks independent message-schema
reconstruction and codec interoperability, atomic remote binding, truncated inputs,
malformed and duplicate declarations, version-one compatibility, exact 4,000-stream
version-two round trips, profile refusal and cleanup retry. It does not test a full manifest,
hash verification or connection negotiation.
`spec/statesync/schema/CatalogHashVerifier_spec.lua` checks SHA-256 verification through
a test-only LÖVE adapter, mismatches, provider failures, exclusive ownership, cleanup
retry and the verified catalog-to-binding path. The fixture is not a production streaming
provider or an authentication mechanism.

## Harness

- Prefer small Lua [Busted](https://lunarmodules.github.io/busted/) specs under `spec/`,
  organized by module and behavior like the sibling projects. Run the normal suite
  **inside LÖVE**, against its LuaJIT and LuaSocket; Busted's test DSL functions are test
  code, not exceptions to the library's class-based extension contracts.
- `spec/run.ps1` assembles `src/` and `spec/` into a temporary LÖVE application, runs Busted
  in it, propagates assertion and startup failures as a nonzero exit, restores environment
  variables, and removes only its own temporary application. It accepts `-Spec` for a
  subset and `-RocksTree` for the LÖVE-compatible LuaRocks tree, as in the sibling runners.
  Defaults select `spec/statesync` plus the separate `spec/love` native-host cases, not
  external-service integration directories.
- Preflight LÖVE, Busted and LuaJIT-native module ABI compatibility; fail with actionable
  instructions rather than installing dependencies or silently switching to system Lua.
  Pin/document test tool and image versions. Select the LÖVE configuration before startup:
  headless cases need no graphics; real physics and graphics cases enable only their
  required modules. CI supplies a suitable display for graphics when necessary.
- The default full **local** suite selects the existing unit, deterministic, loopback and
  applicable LÖVE specs, not container-backed specs. External suites run only when
  explicitly selected; missing prerequisites fail a selected suite, not a false pass.
  Test the promised plain-LuaJIT dedicated-server path separately without `love`; reuse
  applicable Busted specs and add a real process startup smoke test.

The first command and focused selectors work for existing specs. Other named suites below
remain planned; the current runner accepts only `-Suite Local` and rejects unknown suites:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Spec spec\statesync\connection\Reliability_spec.lua
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Suite PlainLuaJIT
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Suite Otlp
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Suite Prometheus
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Suite NatTraversal
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Suite Kubernetes
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Suite Consensus
```

`-Spec` and a non-default `-Suite` are mutually exclusive. Explicit suites report their
prerequisites and coverage; an unavailable suite is **not run**, not passing.

`spec/verify-runner.ps1` exercises success plus intentional assertion, startup, forbidden
dependency and watchdog failures in separate hosts. The runner restores its environment, isolates the
LÖVE save identity and removes only its own temporary application/save directory. Host work
has a finite watchdog. `tools/check_docs.py` checks local Markdown structure and preserved
audit/risk/scenario coverage using Python's standard library; generated `graphify-out/`
reports are excluded. CI currently runs that
documentation check and an isolated Ubuntu 24.04 LÖVE/LuaJIT job. The latter builds
`spec/integration/fixtures/toolchain/Dockerfile` and mounts source read-only. Its actual
qualification status must be recorded after execution, not inferred from workflow YAML.
This optional toolchain fixture is not a Docker requirement of the default local suite.
The rockspec and fixture explicitly pin test-only `dkjson` 2.11 for independent JSONL
parsing and LuaSocket 3.1.0 for real UDP qualification; production imports neither as a
required dependency. Windows JSON qualification uses the already installed matching version;
the real-socket test used an isolated LuaSocket installation rather than modifying the
shared tool tree.
The Linux fixture pins LuaSocket 3.1.0-1 so transport tests can qualify real UDP loopback
rather than only the injected socket adapter.
The standalone Linux LuaJIT transport selection passed 16 cases, including real IPv4
loopback, with no pending tests.
Isolated Linux `luarocks make` smokes imported the current meter, exporter, tracer,
compiler and transport modules and exercised a metric plus real UDP loopback from outside
the source tree. They do not establish installed-package behavioral parity or replace
the full qualification matrix.
An isolated installed-rock LuaJIT smoke also recorded and read a `MemoryTracer` duration,
then retired its tracer, clock and budget outside the source tree.
An installed-rock LuaJIT selection additionally passed 79 active telemetry logging and
`NetworkConditioner` cases from outside the source tree, including their lifecycle and
scripted and size-dependent loss tests. This is focused evidence rather than whole-package parity.
The later direction-local duplication scripts have focused Windows LÖVE coverage for finite
replay, validation, filter order, seeded loss, admission rejection, random-stream stability and
per-copy accounting; the earlier installed-rock selection predates those scripts.
Focused Windows conditioner cases additionally cover direction-local scripted early release,
unchanged seeded streams, bounded upstream error retry and preservation of queued data and
pacing credit, as well as finite delay overrides, malformed sequences, queue refusal and
interactions with seeded loss and early release.
Another installed-rock selection passed 84 registry, named-type and conditioner cases,
with an explicit check that the registry loaded from the installed tree.
A plain Lua 5.1 source smoke registered and looked up a struct, rejected a forged type,
and released all owners without loading FFI.
A full suite passed 984 cases on Windows LÖVE. An earlier Linux qualification passed 972
cases on LÖVE and 966 on standalone LuaJIT, including lint and runner classifications.
Two intervening Linux standalone runs each passed 960 cases but failed existing 4-KiB heap guards:
pure primitive typed dispatch measured 4.797 KiB in one, and pure compiled dispatch
measured 5.828 KiB in the other. Neither reached the subsequent LÖVE suite or runner
classifications. After the registry and identity changes, Linux lint passed but standalone
LuaJIT passed 976 cases and failed the pure compiled-array guard at 4.051 KiB against
4 KiB; the LÖVE and runner stages were not reached. These finite results do not resolve
the intermittent heap-guard failures described below.
After host-managed single-meter export was added, a Windows LÖVE run passed 992 cases.
A subsequent Windows run with additional adversarial tests passed 994 cases but failed
the pure mixed enum/packed compiled-path guard at 7.191 KiB against 4 KiB. No cause
has been established; the isolated enum selection passed 18 cases, which does not
reproduce or resolve the full-host failure. The corresponding Linux qualification passed lint with no warnings,
989 standalone LuaJIT cases, 995 LÖVE cases and all five runner classifications. These
results do not resolve or excuse the Windows failure.
After the duplication-script changes, Windows LÖVE passed 999 cases; Linux lint and
standalone LuaJIT passed 993 cases, but its LÖVE suite passed 998 and failed the pure
compiled-struct guard at 6.594 KiB against 4 KiB. Runner classifications were not reached.
The earlier Windows enum and Linux struct failures remain unattributed; a later passing
run is not evidence that either cause was fixed.
After selected local metric/log flush was added, Windows LÖVE passed 1,004 cases and
Linux lint and standalone LuaJIT passed 998 cases. Linux LÖVE passed 1,003 cases but
failed the pure compiled native write/skip guard at 23.180 KiB against 4 KiB; runner
classifications were not reached. This interval has not been attributed.
With the later scripted timing and I/O-fault additions, Windows and Linux LÖVE each passed
1,014 cases, Linux standalone LuaJIT passed 1,008, and Linux lint, rockspec lint and all
five runner classifications passed. These finite successes do not attribute earlier failures.
After multi-meter export and all-selected-meter/log flush, Windows and Linux LÖVE each
passed 1,022 cases, Linux standalone LuaJIT passed 1,016, Linux lint and rockspec lint
passed, and all five runner classifications matched their expected outcomes. A separate
isolated installed-rock selection passed 122 cases. These results do not resolve the
earlier unattributed allocation-guard failures.
After scripted post-submission uncertainty was added, Windows and Linux LÖVE each passed
1,024 cases, Linux standalone LuaJIT passed 1,018, lint and all five runner classifications
passed, and the isolated installed-rock selection passed 124. Earlier intermittent
allocation-guard failures remain unattributed.
After timed loss windows were added, Windows LÖVE passed 1,027 cases and the isolated
installed-rock selection passed 127. Linux lint and standalone LuaJIT passed 1,021 cases,
but Linux LÖVE passed 1,026 and failed the pure scalar writer's 4 KiB heap guard at
4.719 KiB; the runner classifications were not reached. This failure is unattributed.
With timed delay windows and additional boundary cases, Windows and Linux LÖVE each passed
1,029 cases, Linux standalone passed 1,023, lint and all five runner classifications passed,
and the installed-rock selection passed 129. These later successes do not establish the
cause of the preceding failure.
After additional timed-profile interaction coverage, Linux LÖVE passed 1,030 and standalone
passed 1,024, with lint and runner classifications passing; installed-rock passed 130.
Windows LÖVE passed 1,029 but failed the pure compiled-struct 4 KiB guard at 4.145 KiB.
A separate diagnostic-only Linux interpreter run reported zero measured Lua-heap growth
for the writer and struct probes, while an instrumented LuaJIT run recorded trace aborts
in nested dispatch. Neither diagnostic reproduces or attributes the Windows failure, and
neither replaces the enabled-JIT acceptance gate.
After flag-free compiled formats began classifying flags once at construction, a
predeclared three-host Windows LÖVE matrix passed 1,032 cases per host; Linux LÖVE
passed 1,032, standalone passed 1,026, and lint and runner classifications passed.
This finite result does not establish that the earlier intermittent heap failures are fixed.
After library-selected batch formatting and timed conditioner changes, Windows LÖVE
passed 1,048 cases, including 16 focused batch-formatting cases. An isolated installed-rock
selection passed 146 cases, with an explicit check that `Logging.formatBatch` loaded from
the installed tree. Linux lint passed with zero warnings and standalone LuaJIT passed
1,042 cases, but Linux LÖVE passed 1,047 and failed the scalar-reader 4 KiB heap guard at
4.004 KiB; runner classifications were not reached in that run. A subsequent unchanged-source
Linux run passed 1,042 standalone and 1,048 LÖVE cases, lint and all five runner
classifications. Neither the repeated pass nor the Windows result identifies or resolves
the Linux reader failure or earlier intermittent allocation-guard failures.

The initial harness has been executed on Windows/LÖVE 11.5 r2 and in the pinned Ubuntu
24.04 image with LÖVE 11.5, native lfs/system/term modules, Busted 2.3.0 and luacheck
1.2.0. Linux also runs the current core, primitive codec, spatial, telemetry and connection
specs and actual LuaSystem clock adapter smoke in a real standalone LuaJIT process. The LÖVE
suite additionally checks the actual native host timer without stepping it. Guarded clock fault fixtures, resource
ancestor contention, immutable/stale reservation tokens, no-output logger retirement,
UTF-8 faults and integer golden bytes are covered. The warmed FIFO fixture fixes a
10,000-cycle/4 KiB Lua-heap growth bound; this is not native/RSS or latency qualification.
The completion fixture covers non-inline/late notifications, initial-batch update bounds,
registration order and duplicate observers, reentrancy, callback nil/object exceptions,
observer revocation, queued cancellation quotas, irreversible cancellation races, owner
and generation fencing, constructor rollback and historical-reference reclamation.
The local event fixture separately covers copied declarations, exact zero-through-four
argument tuples (including nil/false), cold/queue/listener admission, dispatch-time ordered
snapshots, removed next/tail listeners, duplicate registrations, once-before-invoke,
callback-borrowed head capacity, reentrant publication/update/teardown, closed listeners,
opaque/nil callback errors, safe origin-only diagnostics and logging-provider faults.
It also checks retained registration identity, drain-first disposal, retryable cleanup,
double-fault constructor ownership handoff and nonwrapping registration numbers.
Actual warmed emit-plus-update dispatch fixes a 10,000-cycle/4 KiB Lua-heap guard using
the shared fixed warm-up sampler, not a proxy listener loop. Registration/constructor
allocations, caller-created payloads, enabled logs, native/RSS and latency are not covered
by that ordinary path. Typed/network/owner-facade event acceptance remains pending.
The slot-pool fixture covers cold shared-budget contention/rollback, exact owner identity
despite matching indices/generations, forged metatables without conversion, malformed and
duplicate returns, immutable capabilities, busy retirement without revocation, exact final
generation exhaustion, reentrant/failing cleanup with retained accounting, explicit retry,
and collection of retired graphs while old slots remain retained. Its actual two-concurrent-
slot acquire/return path runs 10,000 measured cycles under the same isolated warmed 4 KiB
Lua-heap guard. The pool admits logical metadata, not record payloads, native allocations,
asynchronous-use safety or maximum-capacity cold-frame latency.
Disabled metric cases qualify actual Meter/MetricInstrument ancestry and class-owned
overrides before cold admission; bounded names, unit/description and semantic-label
counts/bytes; rejected identity labels; finite observations and wrong operations; shared
explicit filtered outcomes; constructor rollback; recursive/failing diagnostic retirement
and retry; and collection of metadata/factories while immutable no-op instruments remain.
A real 10,000-cycle bound counter/gauge/histogram loop enforces the shared isolated warmed
4 KiB Lua-heap guard. Linux selects these specs in actual standalone LuaJIT as well as
LÖVE. This does not qualify active aggregation, required health/stats counters, tracing,
encoded export, native/RSS or whole-frame JIT churn.
Separate focused Windows LÖVE cases now cover local `MemoryMeter` counter, gauge,
summary and optional disjoint histogram bucket aggregation; bounded declarations and
labels; boundary validation, arithmetic exhaustion, isolated snapshots, retryable
retirement and reclamation; and a warmed bucketed-recording heap guard.
`MemoryExporter` cases exercise explicit interval sampling, eviction gaps, paged snapshot
copies, bucket history isolation, clock/source faults and cleanup. `NoopTracer` cases cover
filtered owner-free spans, rejected propagation options and lifecycle faults. `MemoryTracer`
cases cover bounded local spans, completion-order paging, clock faults, sequence exhaustion,
reentrancy and retryable retirement. Plain Lua 5.1 source smokes also exercise the
metric modules and disabled tracer. The scoped host can create local memory providers
and drive an explicitly borrowed capture and all-route memory pump. Focused integration
cases exercise real record delivery, flush watermarks, nonclosing stop, cancellation,
interrupted admission/fencing and retryable driver release. Focused Windows host cases
also exercise one borrowed metric exporter, exclusive source and driver claims, combined
logging and metric operation, simultaneous signal failures, mismatched budgets, constructor
source/clock swaps, interrupted constructor rollback and retryable release. These cases do not qualify general cross-signal barriers,
distributed tracing or whole-package installed parity.
Immediate exporter and host capture tests additionally cover early samples, periodic
rescheduling, exclusive drivers, disabled exporters and preserved history on failure.
Multi-exporter cases cover the eight-owner bound, fair progression after a source failure,
duplicate rejection, source revalidation, rollback and partial retirement.
A selected local metric/log flush fixture covers distinct ordered evidence, invalid
requests, log admission refusal, cancellation and uncertain handle retention; it is not
qualification of a general multi-signal barrier.
Library-selected batch-format fixtures exercise default text, JSONL/logfmt selection,
custom formatters, bounded-writer overflow, record framing, recursive calls and explicit
provider or writer-rejection faults on both storage backends.
An all-selected local meter/log fixture covers ordered captures, partial failure without
log admission, cancellation and uncertain log handle retention.
Conditioner uncertainty fixtures verify post-submission fencing, preserved duplicate
reservations and pacing charges, and precedence of definite upstream rejections.
Timed-loss fixtures cover both directions, clock boundaries, copied configuration,
non-overlapping window validation, ordinal-script interactions and queued-send preservation.
Timed-delay fixtures cover independent directions, interval boundaries, configuration copying
and precedence over ordinal delays without resetting their progression.
An isolated Linux installed-rock selection passed 114 conditioner, exporter and host
logging/metric cases from outside the source tree, with explicit installed-module path
checks; this is not whole-package parity.
Clock lifecycle cases additionally verify that failed or reentrant logger retirement
fences observations, preserves the borrowed source and permits explicit cleanup retry;
the clock and directly dependent telemetry selection passes 32 Windows LÖVE cases.
Routing-envelope cases independently whitelist the five routing bytes among all 256
possible prefix values and classify inert `2D` without interpreting any payload byte.
They verify absolute coordinates, every incomplete token slice despite adjacent parent
bytes, exact 1200/1201-byte bootstrap bounds, malformed coordinates without conversion,
binary-token goldens and unchanged bytes/bits on rejected complete-prefix writes.
Actual prefix construction/inspection uses the shared isolated warmed 10,000-cycle/4 KiB
guard on both real backends, also selected by actual standalone Linux LuaJIT.
This qualifies neither bootstrap bodies nor connection lookup, profile negotiation,
token generation, authentication, UDP/anti-amplification behavior or output/native allocation.
Canonical scalar fixtures cover five-byte LEB128 bounds/overlong rejection, zigzag
extrema, IEEE normal/subnormal/finite bounds, nearest-even ties and negative-zero/nonfinite
rejection. Separate native LÖVE checks compare deterministic codewords and narrowing
against actual FFI and `love.data.pack`. The 10,000-cycle scalar decode heap fixture
excludes explicit output strings and does not qualify whole-codec/native/RSS allocation.
Both actual byte-storage backends share conformance cases for all byte values, full
65,536-byte capacity, pre-access validation, snapshot independence, rollback and disposal.
Their warmed 10,000-cycle storage fixture fixes 4 KiB Lua-heap and 8 MiB resident/high-water
growth ceilings before execution. A test-only sampler reads actual Windows process memory
counters or bounded Linux smaps-rollup RSS/proc high-water data; missing/unsupported
counters fail explicitly. Warm/sample/collect before the baseline rather than masking
growth by including a previous fixture's uncollected large buffers.
These process-wide RSS/lifetime-high-water deltas are not exact allocation counts or an
interval-local peak. Finalization and whole-codec/native lifecycle qualification remain separate.
Linux status-file HWM is approximate and can regress; report raw deltas without clamping
or claiming a monotonic interval-peak measurement.
The bounded reader fixtures additionally verify that adjacent bytes cannot rescue a
truncated message slice, failures never publish partial field progress, bit padding and
trailing data are canonical, false booleans remain values, retained whole-input size is
bounded, and reset/disposal reclaim input. Deterministic malformed slices exercise every
implemented scalar reader without accepting exceptions as a parse result.
The warmed reader probe includes reset, packed bits, aligned integers, variable integers,
both IEEE widths and exact finish in its 10,000-cycle/4 KiB Lua-heap bound; it does not
hide owner/dispatch/reset work in an unmeasured standalone-helper call.
Matching writer fixtures cover exact golden bytes and real reader round trips on both
storage implementations. The 10,000-cycle complete scalar-build path excludes only final
output creation: limits are 4 KiB Lua heap and 8 MiB process RSS/reported-high-water growth.
A separate 10,000-distinct/64-byte finalization workload permits 2,444,288 Lua-heap bytes
for outputs/headers/string-table overhead plus 8 MiB process-growth ceilings. These fixed
pre-execution bounds do not equate final datagram strings with zero allocation.
UTF-8 slice/text cases cover 1/2/4-byte length-prefix goldens, empty and embedded-NUL
values, exact 255-byte lengths, invalid declarations, overlong/surrogate/out-of-range
scalars and neighbors that must not complete truncated text. Read and skip share rejection
and cursor/bit preservation cases; failed writes preserve pending bits and backing bytes.
A separate 10,000-cycle/4 KiB Lua-heap test covers actual reusable text writes and
validating skips on each backend. It excludes intentional decoded/output strings and
does not qualify native allocation or arbitrary-size text throughput.
Numeric-mode 64-bit fixtures check exact signed/unsigned endpoints, asymmetric limbs,
two's-complement carry, unsafe wire neighbors before reconstruction, malformed values
and complete-field/capacity rollback. Native references compare 2,000 deterministic
word pairs and bounded signed encodings against actual FFI integer storage. The existing
10,000-cycle reader and writer heap probes include both numeric-mode eight-byte methods.
Ordinary reusable reader/writer/text/blob/native-skip/sequence/token-bucket heap probes share
`spec/support/AllocationProbe.lua`: collect previous fixtures **before** warm-up, then
keep GC stopped through exactly **100 fixed 300-cycle warm-up batches and one measured
10,000-cycle batch**. This retains 30,000 warm-up operations while exercising loop
termination repeatedly; a binary FFI probe still exceeded 4 KiB in fresh hosts with
three long batches. Short batches deliberately warm exits as well as loop bodies;
that earlier failure alone does not identify a particular compiler mechanism.
Every operation uses the same protected-call site in one fixed
batch loop; there is no intervening full collection or switch to another call site.
The earlier short warm-up, and then collection/call-site changes after warm-up, produced
order-sensitive failures on the qualified JIT hosts. Warm-up is not dynamically extended
until a pass; JIT stays enabled and the 4 KiB measured ceiling is unchanged. Real OS
samples sit outside each heap interval. Operation/sampler failure restarts GC and fails,
never supplies a passing measurement. This is warmed-path evidence, not startup/JIT
compilation memory or every possible input-dependent trace.
The helper's general warm-up count is 100 batches of `max(1, ceil(3 * iterations / 100))`;
all ordinary acceptance fixtures currently measure 10,000 iterations. Opaque/nil failures
at short, last-warm and measured boundaries stop immediately.
On LuaJIT the helper explicitly clears the prior tests' trace cache **once before
collection and warm-up**, never between warm-up and measurement. Only the two sampler
bookkeeping methods use nonrecursive function-local `jit.off` flags, so sampler trace
compilation cannot enter the operation's heap interval. The operation and library callees
remain JIT-enabled; there is no VM-wide disable or workload/guard change. Both controls
reduce coupling to sampler compilation and prior tests' trace-cache contents; they do not
establish independence from all VM/layout state or a 4 KiB bound during arbitrary live churn.
Full-suite order changes exposed compiled/nullable/writer/reader guards; diagnostic traces
showed shared cache flushes and changed which guard failed. Redistributing the same warm
work did not resolve that coupling and was reverted. Interpreting sampler methods alone
did not isolate the shared cache; cache reset alone still exposed a sampler/compiled guard
on Windows. Neither incomplete control is treated as qualification.
Diagnostic runs are not passing evidence or proof of the allocation origin of every trace.
The helper checks exactly one pre-warm reset, none during all 40,000 operations, and that
the operation's VM stays JIT-enabled. These are isolated warmed-path measurements, not
qualification of whole-frame JIT compilation/cache pressure, latency or native peaks.
Batch-size selection happens before heap/process baselines. Linux trace diagnostics exposed
a newly compiled harness branch at the final count switch when that selection was inside
the measured interval; the sampler boundary was corrected without changing workload,
thresholds, call site or JIT settings. Operation-side compilation still counts normally.
Focused helper cases verify the exact 101-call/40,000-operation distribution and immediate nil/object
exception failure, never an exception-based retry or fabricated passing measurement.

A later full Windows run exposed 6.352 KiB on compiled flags despite those controls.
Temporary VM hooks perturbed the layout and did not establish the failure's allocation
origin. A fixed matched-trip-count warm-up redistribution preserved 30,000 warm/40,000
total operations and passed three fresh Windows hosts, but failed a Linux compiled guard
at 4.027 KiB; that schedule was rejected and the original 100-by-300 regime restored.
Immutable field steps now capture qualified class-owned read/write/skip entry points at
compilation, removing repeated type-method lookup from hot dispatch without allocating
closures. With the original sampler, a predeclared three-fresh-host Windows matrix and
actual Linux LÖVE/standalone suites pass unchanged guards. This is finite fixture evidence,
not attribution of the intermittent growth or proof of zero allocation under every VM
layout. Diagnostic hooks/files are not part of acceptance or the shipped harness.

### Composite-integration qualification blocker

**Current status: the finite integration gate passes after the bounded writer-loop
change below.** The earlier failed matrices and inconclusive diagnostics remain recorded
here; none was retrospectively accepted or used to raise a threshold.

The complete pre-struct checkpoint passed 398 Windows/LÖVE cases on each of three
fresh hosts, 398 Linux/LÖVE and 392 standalone Linux LuaJIT. Quantized/array installed
plain Lua 5.1 checks also passed. The added struct focused suite passes 21 cases, but
**the first full integration attempts were not qualified**:

- The first Windows matrix aborted on the pure byte-storage 4 KiB guard. Standalone
  Linux failed the existing compiled pure codec guard at 4.027 KiB, so Linux/LÖVE and
  runner-failure probes were not reached in that invocation.
- Inspection found storage used a separate single 2,000-iteration warm-up and a
  different measured protected-call site, without the shared probe's cache isolation.
  Storage now uses the existing shared sampler: 100-by-300 warm-up, one 10,000-iteration
  measurement, sampler-only interpreted bookkeeping and one **pre-warm** trace reset.
  This deliberately changes **storage's** warm-up from 2,000 to 30,000; other shared-probe
  schedules stay unchanged. Heap 4 KiB and real RSS/reported-high-water 8 MiB guards remain.
- Actual Format declarations now cold-capture qualified measurement methods and alignment
  flags, supplementing bound read/write/skip plans. This is a real preflight dispatch
  optimization, not a harness-only change or proof of the earlier failure's origin.
- Under these changes, the next predeclared Windows matrix passed 419 cases on hosts
  one and two, but host three failed compiled pure dispatch at 7.453 KiB. Standalone
  Linux failed the new pure struct write/skip guard at 4.066 KiB (412 passing/one failing);
  its later Linux/LÖVE/runner classifications again did not run.

Do not retry until passing, raise thresholds, disable library/operation JIT, hide
compilation with dynamic warm-up, or equate failure movement with an established cause.
A separate **diagnostic-only**, instrumented Linux focused run observed trace-recording
aborts at linked field dispatch and positional preflight, including unsupported bytecode
and return-to-lower-frame reports. It passed 24 cases with instrumentation, which changes
allocation/layout and is **not qualification** or attribution of the failed growth.
No temporary VM hooks are installed in the repository. These observations do not identify a unique source
of growth or prove universal VM-layout independence. Feature work was paused at this
acceptance gate; previous complete checkpoints were not accepted as proof for changed
source. Functional/native/map/array cases and clean lint/docs alone did not release it.

#### Bounded native allocator follow-up

A disposable, network-disabled Linux container compiled a diagnostic observer with its
existing compiler and LuaJIT headers. Source was mounted read-only. The observer forwarded
the original allocator and userdata unchanged and recorded at most 8,192 native events
without Lua allocation or logging in the allocator callback. Reports were produced only
after observation stopped; pointers invalidated by frees/reallocations were not inspected.
Overflow was an explicit diagnostic failure, not silently truncated evidence.

- A focused diagnostic host passed 45 cases. Its one nonzero measured interval was
  428 bytes, exactly matching the observed Lua-heap delta.
- A predeclared cohort of three fresh full standalone diagnostic hosts passed 413 cases
  each. Their nonzero observed intervals were also matched exactly by allocator net
  deltas; the largest was 2,684 bytes. This driver copied the fixed sampler schedule
  but added observation boundaries and reporting, so it was **not the original sampler**.
- A separate final diagnostic left the repository's Lua sampler unchanged and proxied
  its existing GC-count calls in native code to mark the final interval. It passed
  413 cases with no event overflow. One 1,228-byte allocation exactly matched the
  1.19921875 KiB heap delta. The proxy still changes execution and is not acceptance.
- The pinned Linux VM's actual `jit.vmdef` table confirms opcode 71 is `VARG`.
  This identifies the previously reported unsupported instruction, not the allocation
  source or proof that variadic dispatch caused either failed interval.

None of these instrumented hosts reproduced the previously failed 4.066/7.453 KiB
intervals. Consequently they cannot identify the original growth, qualify uninstrumented
source, justify arbitrary dispatch/layout changes or close the gate by themselves.
No heap allowance, warm-up schedule, measured work count or library/operation JIT policy
was changed. The temporary observer/driver and owned containers were removed; no native
diagnostic dependency or hook is installed in the library, tests or local package.
At this point those experiments supplied no justified correction. Repeated instrumented
passes were not accepted as a substitute for a fresh uninstrumented full cross-host matrix.

#### Bounded writer-loop qualification

The verified `VARG` abort at the linked writer's recursive suffix forwarding supplied a
specific JIT-compatibility improvement independent of the inconclusive allocation
attribution: walk the immutable linked steps in one bounded loop, selecting exactly one
positional value for each step. This follows the existing Format measurement idiom,
removes recursive variadic forwarding and adds no argument tables, mutable plan scratch,
resource reservations, generated code or JIT policy changes. Exact nil/false positions,
wire bytes, cold-bound operations and preflight/failure behavior remain unchanged.

The 24 focused compiled-plan cases pass on Windows. One diagnostic-only Linux comparison
passes the same 24 cases and reports zero `Field` VARG aborts, compared with the earlier
48; four read-path call-unroll aborts remain. That trace comparison is not acceptance.
The following separately predeclared, **uninstrumented** matrix then completed:

- Three fresh Windows LÖVE hosts: **419 passing cases each**, abort-first-failure policy.
- Standalone Linux LuaJIT: **413 passing cases**.
- Linux LÖVE: **419 passing cases**, followed by all five expected runner classifications.
- Full lint: **149 checked entries, zero warnings/errors**.

The shared 100-by-300 warm-up, 10,000 measured operations, stopped GC, pre-warm-only
trace reset, sampler-only interpreted bookkeeping and 4 KiB/8 MiB guards are unchanged.
One Windows pure-struct probe measured 2.109 KiB; the bound is not claimed to be zero.
This releases the finite struct integration gate, not a proof of the unique origin of
every historical failure or VM-layout-independent behavior during arbitrary JIT churn.
Future violations still fail acceptance and require investigation rather than retries.

Primitive type cases use independent versioned descriptor/field goldens, every implemented
family on both actual backends, false-value preservation, finite/overflow/domain rejection,
numeric64/native-mode mismatch before progress and frozen owner mode after disposal.
Format cases check copied dense declarations, malformed/sparse/duplicate/unqualified fields,
64 packed booleans, zero-byte alignment barriers, exact UTF-8 byte/varint sizing and
field-index/arity failures. Named-type cases reject forged protected-metatable labels
without reading the candidate and verify weak identity tracking does not retain declarations.
Registry cases exercise named-map interoperability on both byte backends, copied names,
entry/byte limits, rejection of forged declarations, precommit failure and retryable disposal.
The 64-field maximum is also exercised through actual compiled
positional reads and writes, not just metadata.
Compiled-plan cases verify exact body bytes, header/instance alignment, coalesced instances,
exact-reader variants and bounded caller slices,
every truncation of a representative message and suppression of the **entire** return tuple
on late malformed UTF-8/padding, and on trailing data through the exact variants.
Whole-value/capacity preflight preserves
backing bytes and pending bits. Empty formats cannot reopen finalized/retired owners.
Admission exhaustion, actual no-op scope-limit constructor rollback, independent transferred
plan lifetime and opaque/reentrant cleanup faults retain or release accounting correctly.
Separate 10,000-cycle/4 KiB probes cover type-dispatched write/skip, exact format measurement,
and actual compiled write/positional numeric read/validating-skip on both backends. They use
the same fixed 100-by-300 warm-up and one measured 10,000-cycle batch above.
Intentional decoded/final strings are excluded from those nonallocating intervals, not hidden
by reusing interned outputs. These fixtures do not qualify a schema compiler, custom
extensions, caching, negotiated profiles, all input-dependent traces or whole native lifetimes.

Enum/packed fixtures additionally verify copied UTF-8 names and independent descriptor
bytes, spare-code rejection before cursor/cache commit, every unsigned width 0–48,
zero-bit singleton enums/constants and the actual 4,096-member boundary.
Mixed enum/bool/unsigned plans share exact packed bytes. The already specified stream
vectors (`S=5,O=16`: `83 46 02`; `S=12,O=16`: `03 40 23 01`) are now exercised through
real compiled read/write/skip on both backends. These are packing vectors, **not** evidence
of a complete profile solver, fixed bootstrap registry or manifest protocol.
Invalid bit ceilings and cross-byte semantic rejection preserve earlier bit progress.
A separate fixed 10,000-cycle/4 KiB probe covers actual compiled enum/48-bit integer/
boolean write, exact tuple read and validating skip with the same unchanged warm-up.

Nullable fixtures qualify explicit leading/middle/trailing nil and false arity, absent
versus empty/zero-width children, independent scalar/binary/numeric goldens and all
eight starting bit offsets. Every mixed presence mask at each offset is compared with
actual encoded storage size, not only another size calculator. Truncated/invalid UTF-8/
padding/spare-code children restore the whole optional cursor/cache while retaining failure.
Direct optional writes preflight complete packed capacity before a marker changes storage.
Numeric64 representation constraints also apply when absent; redundant nullable nesting,
unqualified children and excessive wrapped metadata fail declaration.
The nullable compiled write/exact-read/skip probe uses leading/trailing nil, false, aligned
integers and a packed enum at the same fixed 10,000-cycle/4 KiB guard and unchanged warm-up.
Current optional children are qualified numeric/native scalars, enums, numeric flags,
quantized leaves, bounded arrays and named structs, not a general extension decoder.

Numeric flag fixtures cover copied UTF-8 descriptor goldens and semantic bit order,
every width 1–48 including high masks beyond signed/unsigned 32-bit range, actual mixed
packed/aligned compiled tuples, invalid-value/whole-capacity preflight, truncation cursor
preservation, nullable empty-mask versus absence and terminal nonzero-padding suppression.
Declarations reject a forty-ninth name and reuse the strict enum-name validator.
An independent nine-byte mixed golden precedes the real compiled 48-bit flag/nullable flag/
aligned integer write/exact-read/skip probe at the same fixed 10,000-cycle/4 KiB guard.

Quantized cases independently specify the 27-byte range/step/clamp descriptor and
positive-zero metadata, then test normalized exact half ties and the immediate binary64
below/above-half neighbors, signed ties, strict versus finite endpoint-first clamping,
nonfinite rejection, exact singleton zero-bit input and independent 48-bit/32-bit-boundary
codewords. Unsupported endpoints, overflow, counts, precision headroom and malformed
options fail declaration. Exhaustive compiled roundtrips check all 81,921 codes in the
documented `0..4096/0.05` grid and all 32,769 codes in a shifted `-819.2..819.2/0.05`
grid, without tolerance or duplicate reconstruction, plus a small explicit decimal
endpoint grid. This is finite coverage, not an exhaustive proof over all admitted binary64
declarations. Both real backends also verify spare-code/truncation precommit rejection,
unchanged output storage/pending bits, full-plan value preflight, nullable singleton zero
versus nil, padding rejection and whole-tuple suppression after corrupted nullable codes.
A separate actual mixed bool/quantized/nullable-quantized/aligned-integer compiled
write/exact-read/validating-skip path uses the original fixed 10,000-cycle/4 KiB warmed
guard. Final strings, arbitrary floating-point modes/grids, compilation, native/RSS and
whole-frame churn remain outside that ordinary heap measurement.

Array fixtures independently specify kind/count/child descriptor bytes, packed child/
neighbor/alignment goldens, nullable nil/false/true explicit-n values and nested array
barriers. They exercise optional arrays at all eight starting offsets, empty versus nil,
all representative child truncations despite adjacent parent bytes, oversized/noncanonical
counts, unknown/metatable/sparse/extra-index inputs, unchanged pending output/backing bytes
and complete compiled preflight. Actual native-mode arrays decode full-range independent
uint64 snapshots and validate skips; empty/absent recursive mode constraints cannot be waived.
Cold cases test exact descriptor ceilings, 16/17-layer recursion and 65,536/65,537 logical
expansion boundaries across recursive declarations and whole formats. The actual maximum
65,535-element zero-bit array roundtrips every value with independent `FF FF 03` prefix.
These cases do not equate logical item bounds with admitted/deep decoded retention.
A real recursive array/nullable/bool/aligned-integer compiled write/validating-skip path
uses the original 10,000-cycle/4 KiB warmed guard on both backends. Array reads deliberately
allocate caller-owned tables and are excluded from that nonallocating interval, not
reported as allocation-free. Construction, maximum-unit latency, native/RSS and many-message
retention remain separate gates.

Struct fixtures specify independent name-sensitive descriptors and prove that property
renaming/reordering changes semantics while outer positional label renaming does not.
They cover copied declarations, exact type-descriptor ceilings, 16/17-layer recursion,
container-inclusive 65,536/65,537 expansion limits, duplicate/unordered declarations,
unknown/metatable/numeric/missing/invalid keys and unchanged output storage/pending bits
after complete preflight refusal. Actual packed/quantized/nullable/aligned mixed goldens,
all 64 named boolean fields, array-of-struct barriers, a declared n property, zero-byte
empty-map alignment and every optional presence offset exercise read/write/skip.
Every representative child truncation preserves the complete struct cursor; late malformed
text withholds the whole compiled tuple. Actual cdata owners decode independent full-native
map fields; absent/empty parents cannot waive recursive mode requirements.
The mixed struct/optional-struct/array/quantized/bool/aligned-integer compiled write/skip
path enforces the original 10,000-cycle/4 KiB warmed guard on both backends.
Decoded map/table/string/native retention, cold construction, maximum-unit latency and
native/RSS remain intentional separate admission/qualification gates.

Large-profile fixtures use actual 262,144-byte raw messages and 262,140-byte binary payloads
plus the independent `FC FF 03 00` prefix through compiled write/exact-read/validating-skip.
They check exact storage/plan accounting, one-byte/prefix/alignment overflow before progress,
oversized wire claims and construction bounds. The binary field ceiling remains distinct
from the whole encoded-message ceiling. A separate cold construction/two-distinct-snapshot
fixture keeps GC stopped through byte-owner retirement and caps Lua-heap growth, process RSS
and reported lifetime-high-water deltas at 8 MiB each, fixed before execution.
Snapshots survive reuse/disposal; decoded-content interning can share equal strings.
These coarse finite-workload observations do not prove allocator counts, interval-local
native peaks, full native64 ownership, negotiated profiles or arbitrary-size throughput.

Explicit native typed-format cases prove distinct semantic descriptors, unsigned/signed
extrema without floating conversion, nullable native arity, whole-plan/direct mode fencing,
mixed-mode declaration failure, exact signedness preflight and all representative truncations.
Native snapshots remain independent through scratch replacement and owner retirement.
Compiled write/validating-skip keep the same fixed 10,000-cycle/4 KiB guard; reads deliberately
allocate and are measured separately. The compiled retained-value case preadmits 20,002
native slots/160,016 payload bytes, includes cold byte-owner/workspace/plan construction,
retains 20,000 native decoded scalars with GC stopped through owner retirement, and fixes
1,542,144-byte Lua-heap plus 8 MiB RSS/reported-high-water growth ceilings before execution.
Retention stays charged after byte owners retire. This is finite ownership/copy evidence,
not allocator counts, every native graph or an immediate managed-memory return guarantee.

Allocating output-string/native-value fixtures remain **separate** with explicit
post-warm cleanup and their larger predeclared allocation ceilings. In particular,
do not apply repeated GC-stopped warm-up strings to finalization: string interning could
reuse the exact measured outputs and hide their allocation.
Explicit full native integer tests cover extrema, exact signed/unsigned cdata types,
independent scalar snapshots surviving workspace reuse/disposal, truncation and
constructor rollback when the extra workspace cannot be admitted. Byte storage and
native value representation are tested as independent selections. Fixed 10,000-build
native writer probes allow 4 KiB Lua heap; decoded values have a separate 1,542,144-byte
ceiling for 20,000 retained scalars, not a zero-allocation claim. Each has an 8 MiB
resident/reported-high-water growth guard. Retained scalar payload/replacement capacity
is preadmitted and released after references are cleared, not before verification.
Native validating-skip loops separately retain the fixed 10,000-cycle/4 KiB Lua-heap
guard without materializing scalars; numeric skips still reject unsafe word neighbors.
Raw-byte skips share complete slice/alignment validation and never imply UTF-8 validation.
Semantic-rejection cases preserve byte/bit/backing state and first failures, reject
already-consumed messages without rewinding them, refuse finalized writer output, and
keep uninitialized/closed lifetimes authoritative. These qualify the fixed `invalid_value`
port, not a compiled/custom-type implementation or arbitrary extension sandbox.
Length-prefixed binary fixtures distinguish arbitrary bytes from UTF-8, enforce read/skip
rejection parity and preserve pending bits/backing storage on failure. Exact 65,536-byte
encoded fields prove two-byte prefixes leave 65,534 payload bytes and four-byte prefixes
leave 65,532; one additional payload byte fails atomically on both real storage backends.
A separate fixed 10,000-cycle/4 KiB warmed write/skip test excludes intentionally
materialized binary/output strings and makes no larger-profile or native-memory claim.
Local sequence fixtures cover zero/count-versus-maximum semantics, whole 48-bit range
admission, atomic insufficient-tail failure, malformed counts, nonwrapping exhaustion,
independent namespace ownership and retirement. A fixed 10,000-range/4 KiB warmed
Lua-heap probe includes real owner dispatch; it is not protocol/session uniqueness proof.
Token-bucket fixtures cover first-update admission, passive cached reads/consumption,
fractional replenishment across refused whole costs, exact burst ceilings, malformed
declarations/costs, clock failure latching, reentrancy and dedicated ownership.
Actual logging-scope exhaustion verifies late-constructor rollback; an opaque logger
cleanup exception verifies closed quarantine, retained accounting and explicit disposal retry.
A fixed 10,000-cycle/4 KiB warmed Lua-heap probe includes real update/guarded-clock/
weighted-consumption dispatch, not just arithmetic. It does not qualify network admission,
native memory, wall-time accuracy or authority leases.
Success and assertion/startup/dependency/watchdog failures have verified exit
classifications on both hosts. This qualifies the bootstrap harness and current primitive
specs only, not a server runtime, any external integration or a remotely executed CI job.

## Layout

```text
spec/
    statesync/
        core/            one spec per utility
        codec/           types, formats, compiler, backends
        transport/       address, memory network/transport, UDP transport, conditioner
        connection/      handshake, acks, delivery modes, fragments, timeout
        schema/          compile, manifest, bind
        session/         negotiation, peers, reconnect, time
        world/           store, change tracking, systems
        event/           typed payloads, listeners, subscriptions, replay
        durability/      request journals, receipts, commit gates, outbox
        replication/     scope, priority, deltas, baseline, interpolation
        spatial/         transform math, hierarchy, parent-relative replication
        physics/         optional body bindings, frame conversion, transfers, lifecycle
        transfer/        catalog, chunks, resume, verification
        cluster/         links, replicas, handoff, views, join, leases, takeover
        persistence/     checkpoints, stores, warm restart
        resilience/      fault-injection scenarios across layers
        telemetry/       instruments, exporters
        LayerDependencies_spec.lua
        HotPathAllocation_spec.lua
    love/                real UDP sockets, LOVE adapters, STI adapter
    integration/
        otlp/            real Collector and observable test sink
        prometheus/      real scraper and isolated multi-server fixture
        nat/             real UDP sockets and isolated NAT-router fixtures
        kubernetes/      isolated provider and multi-zone scenarios
        consensus/       selected real backend conformance and recovery
        fixtures/        pinned container definitions and orchestration
    support/             VirtualClock, MemoryNetwork, schema and world fixtures
    busted-love/         Busted launcher
    run.ps1
```

One behavior per file. Large omnibus specs are avoided.

## Test tools

```text
   +-------------+        +---------------------+        +-------------+
   |   Server    |        |    MemoryNetwork    |        |  Client(s)  |
   |  under test +<------>+  NetworkConditioner +<------>+  under test |
   +------+------+        |  seeded: delay,     |        +------+------+
          |               |  jitter, loss,      |               |
          |               |  duplicate, reorder |               |
          |               +----------+----------+               |
          |                          |                          |
          +--------------------------+--------------------------+
                                     |
                              +------v-------+
                              | VirtualClock |   advance(dt) drives everything
                              +--------------+
```

| Tool | Purpose |
| --- | --- |
| `VirtualClock` | Injected deterministic time for unit, protocol and model scenarios; no real sleeps in those cases. |
| `MemoryNetwork` | Bounded datagram queues connect endpoints in one Lua state; explicit receive calls drive deterministic delivery. |
| `NetworkConditioner` | Seeded bounded delay, jitter, loss, duplication, early-release reordering, finite packet-ordinal loss scripts, direction-specific size loss and byte pacing, and all-peer or address-specific directional partitions; it requires explicit `update()` pumping. Other scripted faults remain planned. |
| Fixtures | Small schemas, worlds, and joined server–client pairs built in one call. |
| `MemoryExporter` | Lets a spec assert on counters instead of reaching into internals. |

## Kinds of tests

| Kind | What it proves | Examples |
| --- | --- | --- |
| Unit | One module's contract | Sequence wrap-around, token bucket, ring buffer |
| Round trip | Encode then decode returns the input | Every wire type at its bounds; both codec backends produce identical bytes; `encode(decode(bytes)) == bytes` for every accepted input |
| Property | An invariant over many seeded cases | Ordered delivery is exactly-once and in order within its session contract when admitted messages eventually get through; mirrors converge under the conditions below |
| Fuzz | Hostile input is harmless | Random and mutated datagrams never raise, never grow memory past limits |
| Scenario | Layers work together | Join, baseline, updates, scope change, reconnect, redirect |
| Architecture | Rules stay true | Layer dependency graph; `love`, `socket`, and `ffi` used only where allowed; no game vocabulary in `src/` |
| Allocation | Hot paths stay clean | Steady-state encode, dispatch, and apply allocate nothing |
| Real socket | The UDP transport works on this machine | Required integration qualification: loopback exchange and oversized datagram handling |
| Real physics | The optional LÖVE adapter obeys native lifecycle and step contracts | Body tracking, locked contact callbacks, isolated spaces |
| Soak | Nothing leaks or drifts | Long seeded runs with churn; pools return to baseline |
| Fault injection | Every documented failure has its documented response | See below |
| External integration | A real service and library adapter interoperate | Prometheus, OTLP Collector, disposable Kubernetes, configured consensus backend |

The transport spec always exercises the injected LuaSocket-compatible adapter, including
nonblocking configuration, bounded reads, and retryable close. When LuaSocket is available,
the same spec also binds real IPv4 loopback sockets, exchanges both directions, and verifies
that a datagram above the receiver's configured limit is discarded. Its missing-backend case
uses an injected empty module, so it remains deterministic even when real LuaSocket is
installed. Focused fault cases also verify that a closing memory endpoint cannot receive
new queue admissions, constructor rollback returns a fenced cleanup owner after double
faults, and UDP socket/endpoint budget reservations survive failed close/release until retry.
`NetworkConditioner_spec.lua` uses deterministic clocks and fake transports to qualify seeded
jitter/reordering/loss/duplication, bounded shared-budget queue admission and per-update work,
upstream failure outcomes, interruption/resume, reentrant operations, constructor rollback,
first-construction rollback identification, uncertain post-submit and bind fencing, exact
clock-horizon admission, staged heap-insertion and removal exceptions, and retryable
queue/logger/transport cleanup. Size-loss cases cover directional thresholds and exact
boundaries, invalid configuration, independent counters, unchanged seeded decisions and
zero queue retention. Scripted-loss cases cover direction isolation, copied configuration,
cycle exhaustion, 48-bit masks, filter precedence, queue refusal and unchanged random state.
Byte-pacing cases cover finite configuration and bursts,
high rates above the queue-byte limit, the exact maximum rate and long-idle saturation,
fractional-time refill, independent inbound delivery and outbound submission, duplicates,
empty datagrams, contention with inbound polling, definite versus uncertain send outcomes,
interruption, clock faults and retained queue ownership. Directional-partition cases check
independence, non-reviving queued duplicates, bounded cleanup and healing, reentrant provider
and reservation callbacks, generation exhaustion, clock faults and retryable close. Peer
cases additionally cover bounded shared-budget admission, exact-address matching, isolation
from unrelated peers, queued duplicate invalidation, overlapping all-peer rules, per-peer
empty-poll healing, conservative reentrant polling, staged commit/release double faults and
ordered policy cleanup. When LuaSocket is available it also sends conditioned datagrams and
exercises exact-address isolation and healing over real IPv4 loopback. These are transport-level cases, not an
end-to-end connection, physical-link bandwidth or authenticated peer-identity test; general
scripted fault rules beyond packet-ordinal loss remain unimplemented.

## Non-blocking acceptance

- Trap blocking DNS, filesystem, HTTP, stdout, sleep, positive-timeout polling, channel
  waits and thread joins in every library/worker path, including startup, shutdown and
  error handling. Verify numeric-address operation without DNS and explicit unsupported
  errors for missing async resolver, store, console, HTTP and worker capabilities.
- Use never-completing fake DNS, storage barriers, HTTP, quorum and worker operations.
  Exercise startup, connect, punching, capture/restore, telemetry and shutdown while
  asserting calls return, exact queue/work limits hold and unrelated updates progress.
  Advance virtual time through deadlines and check explicit failures and cancellation.
- Verify completion once, deferred observer dispatch, full observer queues, worker
  generations, late results, in-flight sends, safe resource reclamation and quarantine
  exhaustion. Check pinned-revision snapshots during concurrent changes and aborted
  capture capacity; no mixed snapshot or partial restore may become visible.
- Under quorum loss, strong reads return unavailable or a bounded pending handle while
  prepared state and durable receipts survive; never convert an unknown commit to failure.
  Test async storage's actual durability barrier separately from admission.
- Run backend conformance and watchdog tests on supported LÖVE and plain-LuaJIT targets.
  A passing watchdog is evidence, not proof of a real-time guarantee or third-party
  callback behavior. See [Non-blocking execution](NonBlocking.md).
- For LuaSocket TCP, simulate in-progress and failed connects, spurious writable/readable
  readiness, accept timeouts, partial sends/receives and EOF. Verify no offset is lost or
  duplicated, socket/HTTP work and `select` counts are bounded, and listener/accepted
  sockets use zero timeouts. Confirm behavior with real TCP loopback on supported runtimes.

## External integration environments

Containers are **test infrastructure**, not runtime dependencies of the library.
Use Docker only for an explicitly selected suite where a real service is needed; ordinary
development and local full-suite runs must not require Docker, Kubernetes or external
network access. Real-socket cases use loopback.
The host runs Busted in LÖVE while the suite orchestrates services, unless a case genuinely
requires containerized or in-cluster game-server processes. Keep shared protocol fixtures
and assertions in Lua/Busted under `spec/integration/`, not a separate untested script
framework.

| Suite | Real dependency and setup | Completion evidence |
| --- | --- | --- |
| `Otlp` | Dedicated local OpenTelemetry Collector container plus an observable OTLP-capable test sink, on a private test network. | Decode and assert exported metrics, spans and logs after the Collector, not just HTTP status or container startup. |
| `Prometheus` | Dedicated Prometheus container and an actual LÖVE server/client scrape fixture on a private test network. | Query both instance roles and bounded connection detail, including one bridged owner state; verify exact values, lifecycle and freshness. |
| `NatTraversal` | Dedicated Linux client, server, observer and NAT-router fixtures on isolated per-run networks, with actual UDP sockets. | Verify same-socket probing and normal handshake through a supported NAT topology and explicit failure with an incompatible mapping/filtering topology. |
| `Kubernetes` | A disposable local Kubernetes cluster, for example kind on Docker, created for the run with a dedicated kubeconfig and isolated test namespace. Provider-only cases use a real API; full cluster cases also run actual zone processes and a proven control backend. | Real discovery, identity and lifecycle outcomes; a fake control backend case cannot claim real membership/failover verification. |
| `Consensus` | The actual selected durable consensus/storage adapter and its supported local services/processes, containerized where appropriate. | Backend conformance, persist/restart, fencing and recovery results under its documented failure model. |

Use pinned, reviewed test images and tool versions, including Kubernetes node images; a
separate explicit setup step obtains approved artifacts. An ordinary test run must not pull
images or install software implicitly. Preflight tool availability, local image presence,
Docker daemon/context, resources and feature support. If a selected integration cannot run,
exit nonzero with the missing prerequisite and report `not run`; never substitute a fake or
an unrelated running service. Do not select or modify an existing Kubernetes cluster by
default.

```text
  Busted inside LOVE              disposable local infrastructure
  +------------------+           +-----------------------------------+
  | test + assertions|---------->| Collector -> observable OTLP sink |
  |                  |           | Prometheus -> scrape fixture      |
  |                  |           | Kubernetes API + zone processes   |
  | bounded deadline |---------->| actual consensus backend          |
  +------------------+           +-----------------------------------+
        loopback                  isolated, per-run test networks
```

Each run gets unique names, labels, temporary directories and dynamically allocated ports.
Publish host-accessible ports only to loopback; container-to-container communication stays
on its dedicated network. Discover assigned ports instead of assuming 4318 is free. Perform
actual service readiness probes with bounded timeouts before Busted assertions; an alive
container alone is not readiness. Use bounded wall-clock deadlines for real I/O and record
service/tool versions and failure diagnostics, while keeping deterministic tests virtual.

An explicit integration invocation authorizes resources for **that disposable fixture**,
not unrelated Docker resources or remote environments. Verify the daemon/context and the
exact created resource identities before every mutation. Every `kubectl` invocation specifies
the generated kubeconfig, its verified test context and relevant namespace explicitly;
never change the user's current context. Refuse collisions or
ambiguous ownership. Cleanup in `finally` removes only this run's known containers, test
network, volumes, cluster and temporary files; never use global prune or delete another
cluster/namespace. Report cleanup failures and preserve bounded, sanitized diagnostics.
An interrupted or forcibly killed runner may leave resources behind: record their exact
identities and provide a separately invoked, ownership-checked cleanup for that run; do
not claim `finally` always executes.
Never mount user credentials, Docker socket into test workloads, or host data; use
short-lived fixture-only keys and test payloads. Normal integration traffic remains local;
load/flood testing outside loopback still needs the explicit authorization and safeguards in
[DDoS protection](DDoSProtection.md#verification-and-rollout).

### OTLP Collector acceptance

- Start a pinned Collector configured with the real OTLP/HTTP JSON receiver and pipelines
  for metrics, traces and logs. Forward to an isolated test receiver that understands the
  Collector's configured output encoding and offers bounded, queryable captured records.
  A test-only decoder/dependency is acceptable when needed; do not assume Collector debug
  logs are a stable machine-readable protocol.
- Drive the actual LÖVE exporter through an instrumented client/server scenario. After
  Collector forwarding, Busted asserts metric name/type/value and allowed resource
  attributes, a correlated parent/child trace, and a log record. Check the three endpoint
  paths, content type and payload serialization independently; a successful POST is not
  evidence of a valid exported signal.
- Stop, delay or reject the Collector within the isolated fixture; verify bounded queue,
  retry/drop reporting and that update-frame work remains within a documented measured
  fixture budget. Set numeric queue, duration and frame-work thresholds for the declared
  CI platform before running the test; record the measurements, not merely a pass flag.
  Restart the Collector and verify subsequent exports recover. Verify credentials and
  application payloads are absent from captured records and retained diagnostics.
- Also test `MemoryExporter`, encoding and failure handling deterministically without Docker.
  The container scenario is required for phase 11's real-export acceptance; fake receiver
  tests alone are insufficient.

### Logging adapters and formats acceptance

These are planned L01-L20 verification labels, not additions to the original 200 audit
items or cluster C01-C40 matrix. [Logging](Logging.md) is canonical. Use deterministic
clocks, byte sinks with scripted partial outcomes, failure-injecting class-based providers,
and isolated library/Lua-state fixtures for configuration freeze/default tests.

The standalone route-queue source adds 11 focused tests covering independent bounded
admission, error reserve, destination batch limits, stream/order checks, explicit
prefix release, interrupted ownership, cleanup retry, and actual asynchronous memory
delivery. Linux passes 578 standalone LuaJIT cases and 584 LÖVE cases, with all five
runner classifications; full Linux lint checks 210 entries without warnings or errors.
A separate plain Lua 5.1 source smoke verifies route admission and retirement.
That checkpoint's Windows full suite reports 583 passing and one failure: the existing
FFI `ByteWriter` warmed scalar-build guard observes 4.633 KiB against its 4 KiB
limit. A separate focused writer diagnostic passes 20 cases and does not reproduce or
attribute the failed full-suite interval. The limits and workload are unchanged; this
was not a passing Windows qualification or an installed-package qualification.

The subsequent FIFO cleanup source adds reservation-failure, recursive-disposal and
nested-owner rollback cases. Ninety-four related cases pass on Windows. The full
Linux source suite passes 587 standalone and 593 LÖVE cases, with all five runner
classifications and lint 211. That checkpoint's Windows full suite reports 592 passing and
one failure in the FFI routing-envelope allocation guard: 4.699 KiB against 4 KiB.
A separate 12-case focused envelope diagnostic passes and does not reproduce or
attribute the failed full-suite interval. The earlier FFI writer failure and this
envelope failure are distinct observations; neither is explained by a later passing
focused run. No allocation threshold or workload was weakened, and the current source
was not fully Windows-qualified or installed-package qualified.

The subsequent immediate-fan-out source adds 27 focused cases for global and per-route
limits, error reserve, immutable full/partial/uncertain evidence, scoped capture binding,
rate and sequence admission, retryable ownership and actual asynchronous memory delivery.
The prior full Windows LÖVE suite passed 620 cases; Linux passed 613 standalone and
619 LÖVE cases, all five runner classifications, and lint 215 before the latest route
release-fencing case. The later reservation-cleanup changes now add 15 focused cases;
the three full-host results below precede the final two sequence cases.
Three subsequent unchanged full Windows hosts each passed 632 and failed one: the first
two reported pure nullable dispatch growth of 7.797 and 5.465 KiB, respectively, and
the third reported pure native compiled write/skip growth of 23.164 KiB, each against
the unchanged 4 KiB guard. A separate nullable/cleanup selection passed 35 cases, and
the codec-only suite passed 297; neither focused result reproduces or attributes the
full-host failures. One separately copied, trace-instrumented full host passed all 633;
it did not reproduce or attribute the failures and is not acceptance evidence. The
diagnostic copy was removed. Two subsequent uninstrumented full hosts with the final two
sequence cases each passed all 635, but do not explain the earlier failures; repeated-host
qualification remains unresolved. A plain Lua 5.1
source smoke covers the earlier active capture, fan-out and explicit retirement.
Passing runs do not erase earlier failures or qualify an installed package or the
still-unimplemented route scheduler, flush barriers or Telemetry facade.

The subsequent nested codec cleanup changes add 16 cases for retryable backend,
native-workspace, reader and writer ownership, constructor rollback and reentrancy.
The focused dependent selection passes 72 cases and one Windows LÖVE full host passes
651. Neither run attributes the preceding allocation-guard failures; the updated
source has not yet been requalified on Linux or as an installed package. A separate
plain Lua 5.1 source smoke passes pure reader/writer round-trip and cleanup without FFI.
Two additional stop-admission fault cases verify that a previously created handle is
returned for retirement; the subsequent full Windows LÖVE host passes 653 cases. A third
case interrupts after cancellation is sealed; the next full Windows host passes 654.

The implemented library-profile subset has ten focused cases for default/explicit
selection, immutable snapshots, bounded custom metadata, nominal class-owned overrides,
transactional malformed/opaque/nil failures, recursive selection/freeze rejection,
irreversible locking and independence from bootstrap no-output handles. The earlier
uninstrumented full checkpoint passes 429 Windows LÖVE cases on each of three fresh
hosts, 429 Linux LÖVE and 423 standalone Linux LuaJIT; all five Linux runner
classifications pass. Full lint checks 154 entries without warnings/errors. The installed
53-module package also passes actual plain Lua 5.1 selection/custom-provider/freeze and
bounded fixture-formatting checks with exact source parity, no optional imports and no
live accounting/logger obligations after cleanup. This does not qualify the still-absent
Telemetry construction integration, active capture or built-in byte encoders/adapters.

The subsequent declaration-only `LogDeclaration` integration **failed qualification**. Its
ten focused cases and all 104 core cases pass. In the predeclared full matrix,
Windows hosts one and two pass 439 cases each; host three reports 438 passing and
one failure in the existing pure `ByteWriter` scalar heap guard: 28.199 KiB versus
4 KiB. Linux standalone passes 433, Linux LÖVE 439 and all five runner
classifications pass; full lint checks 157 entries without warnings/errors and
documentation checks cover 50 files/1,158 links. No threshold, workload, collection
schedule or library JIT policy was relaxed. The installed package then remained at 53
modules, predating those declaration changes. Isolated native Windows attribution
is diagnostic only; instrumented passing runs cannot qualify the failed source.

An isolated native Windows observer subsequently reproduced a different failing
guard: compiled pure flags grew 5.800781 KiB, exactly matching 5,940 net allocator
bytes. Three allocator events had no overflow; one retained allocation had the
runtime's trace tag while the trace recorder was active (one start/one stop).
Known live thread/table headers independently established the GC64 tag offset.
The runtime version timestamp resolves to LuaJIT commit
`43d0a19158ceabaa51b0462c1ebc97612b420a2e`; its trace tag is 9. Native call frames
were `lua51.dll+5b8c0` and `lua51.dll+474b4`. This establishes a compiler-metadata
contribution for that interval, not the cause of the earlier 28.199 KiB writer
failure or a universal exemption for heap growth. A separate fixed three-host
cohort with native trace-root metadata passed 439 cases each; its largest retained
allocation was a 1,308-byte trace rooted in `ByteReader:reset`. Those passes remain
diagnostic, not acceptance. Neither cohort changed the copied operation, sampler,
guard or library JIT policy. Temporary native sources, binaries and app copies
are removed after the investigation.

Immutable context capture adds seven focused cases; all 111 core cases pass.
Cases cover false/zero/empty preservation, sorted immutable snapshots, independent
exported maps, noncolliding flattened inheritance, actual parent-object collection,
sixteen/seventeen inherited fields, exact 4,096/4,097 aggregate bytes, per-string
limits and malformed UTF-8, unsafe/noncoercing rejection, and no-output name-only
retention with zero remaining fixture handles.

The subsequent **new-source** declaration/context checkpoint passes the predeclared
uninstrumented full matrix: 446 cases on each of three fresh Windows hosts, 446 in
Linux LÖVE and 440 in actual standalone Linux LuaJIT. All five Linux runner
classifications pass. Full lint checks 160 entries without warnings/errors; docs
still cover 50 files/1,158 links and all preserved audit/risk/scenario identities.
The original sampler, workload, 4 KiB guards and library JIT policy are unchanged.
All 55 installed module files match source exactly. Actual plain Lua 5.1 checks
declaration/value copies, immutable context inheritance and exact byte limits,
no-output lifetime/filtering, default unfrozen format metadata, no optional imports
and zero remaining budget/logger obligations. The first standalone smoke assertion
used a nonexistent `Result.code`; correcting the fixture to the established
`Result.error` contract passes without a production-source change. This finite
qualification does **not** identify or fix the historical writer interval or prove
universal JIT-layout stability; the native attribution risk remains tracked.

Canonical-record integration adds nine focused shape/copy/ownership/metadata/limit
cases and two deterministic allocation-boundary mutation cases for shared capture.
The latter inject source mutation immediately after validation and restore the
fixture-owned method before assertions; they do not depend on nondeterministic GC
timing. Both scalar/context capture revalidate their private snapshots, and context
copying visits admitted names only. All 141 related core/telemetry cases pass.
Record cases compare an independent complete canonical map and exact 161-byte
example, 8,192/8,193 total bytes including context, exact uint64 decimal timestamps,
trace relationships/flags, component segments, independent exported maps and actual
collection of source options/values/declarations.

The canonical-record **new-source** checkpoint passes 457 cases on each of three
fresh uninstrumented Windows hosts, 457 Linux LÖVE and 451 actual standalone Linux
LuaJIT cases, plus all five runner classifications. Full lint checks 163 entries
with zero warnings/errors; docs retain 50 files/1,158 links and all preserved IDs.
At that checkpoint, all 56 installed modules matched source exactly. Actual plain Lua 5.1 independently
verifies the 277-byte complete time/trace example, exact 8,192/8,193 record boundary,
full-range decimal UTC, false/zero trace flags, independent exported maps and
allocation-boundary scalar-copy rejection, with no optional imports or live
budget/logger obligations. The original sampler/4 KiB/JIT controls are unchanged.
This remains a finite feature checkpoint, not a VM-level stability correction.

JSONL encoding adds eight cases on each real storage backend: exact ordered bytes
and independent `dkjson` parsing; every C0 control, quotes/backslashes and UTF-8;
round-trip binary64 precision/extrema/subnormals; comma-decimal/padded-exponent stdio;
appended frames without reset/finalization; exact capacity and poisoned partial output;
immutable/no-configuration providers and invalid output states; and a worst-control
8,192-logical-byte record in a 64 KiB builder. The decimal fixture temporarily isolates
the actual numeric method's function environment, restoring it before assertions and
on teardown. It changes neither global stdlib functions nor the operating-system locale.
One additional declaration case models locale-specific uppercase-I folding through a
temporary, restored string-method lookup, verifying fixed ASCII privacy exclusions.
All 38 focused JSONL/profile/declaration cases and six-file lint pass. The newly built
owned Linux fixture pins the same `dkjson` 2.11 as Windows.

The first full JSONL matrix correctly **failed the original layer guard**:
Windows host one and Linux LÖVE each passed 473 cases with one forbidden
telemetry-to-codec import; the Windows cohort stopped immediately. Standalone Linux
passed 468, but this did not qualify the source or runner classification matrix.
No heap guard failed. Rather than widening the graph or hiding a dynamic import,
the encoder now borrows `core.ByteBuilder`, a nominal class-owned bounded byte port
implemented by the real `codec.ByteWriter`. Telemetry imports only core/telemetry.
Two focused role/real-backend cases and additional formatter substitution checks
verify that abstract, structural and per-instance callback builders are rejected.
All 41 focused JSONL/profile/declaration/port/architecture cases and nine-file lint
pass. The original architecture guard is unchanged.

The corrected-source full matrix is **not qualified**: Windows host one passes 476;
host two passes 475 with one pure compiled-struct heap failure, 4.137 KiB against
4 KiB. The cohort stops before host three. Actual Linux standalone passes 470,
Linux LÖVE 476, and all five runner classifications pass. Full lint checks 171
entries with no warnings/errors; docs retain 50 files/1,158 links and all preserved
IDs. No workload, warm-up, collection, threshold or operation-JIT policy changes.
The 59-module source has not replaced the prior installed 56-module checkpoint.

A separate bounded native investigation runs at most three copied full Windows
hosts, with allocator observation only around the original final struct samples.
The observer forwards the original public allocator/userdata unchanged, has 8,192
fixed native event slots with explicit overflow, calibrates GC64 byte-nine tags
against live table/thread objects, and records trace events/native return frames.
All three instrumented reports show 476 passing cases and zero allocator events/net
bytes in both struct intervals. They **do not reproduce or attribute** the failing
4.137 KiB interval. The first launcher's redirected-process exit metadata is missing;
after fixing only launcher handle retention, the remaining two report exit zero.
No extra hosts are run. These diagnostic reports neither qualify the source nor
erase the uninstrumented failure. The owned observer/source/binaries/copied app are
removed afterward; repository/library/sampler hooks are not retained.

An actual plain Lua 5.1 **source**, not newly installed-package, smoke passes JSONL
reference parsing, finite precision/extrema/subnormals, complete 8,192/8,193 logical
limits, incomplete-output poisoning/reset, lazy codec/JSON loading, unchanged default
profile and zero live ownership/optional runtime imports. Actual German numeric
locale emits comma decimals and the encoder normalizes them correctly. The initial
fixture used an unavailable `Turkish_Turkey.1254` alias; the supported `Turkish` alias
selects the host's actual Turkish LC_CTYPE. This runtime still lowercases ASCII I
to byte 105, so it is **not** a real reproduction of non-ASCII I folding; the separate
deterministic fixture covers that fault. Privacy exclusions and formatting also pass
under the combined selected locales, which are restored unconditionally. No production
change or shared tool installation is used to correct the locale fixture.

Further cause analysis uses a separate single focused host with a preallocated,
4,096-entry compiler-event collector, not native allocation hooks or a modified sampler.
It reports 736 aborts without overflow across the actual 21 struct cases, including
seven unsupported bytecode-71/VARG aborts at the two forwarding calls in compiled
`write`: three at its measurement call and four at field dispatch. The pinned runtime's
public trace-error definition identifies error 7 as unsupported bytecode. This is
compiler-behavior evidence, not attribution of the uninstrumented 4.137 KiB interval.

The writer now performs single-result selection in its incoming argument frame for
both preflight and linked output. Direct/compiled preflight reuse one-field measurement;
the redundant variadic plan writer is removed. After updating only those three copied
source files, the same diagnostic passes 21 cases and no longer observes unsupported
VARG aborts in compiled `write` (641 total aborts; other causes remain). Actual normal
focused format/compiler/struct/optional specs pass 73 cases, including the original
pure/FFI struct heap probes; three-file lint is clean. Fresh full acceptance of this
concrete source change remains required. Diagnostic passes are never release acceptance.

The first writer-frame full matrix passes all three Windows hosts at 476 each but
fails standalone Linux's direct `Format` measurement guard: 4.852 KiB versus 4 KiB
(469 passing cases); Linux LÖVE/classifications are not reached. Lint171/docs50/1160
remain clean. The added per-field helper frame is therefore withdrawn rather than
weakening the guard. Direct `Format:measureValues` is restored unchanged; compiled
preflight keeps its necessary frame-local iteration while reusing the existing
captured measurements, alignment flags and bit-admission primitive. Exact whole-message
preflight remains in place. This corrected source requires a new complete matrix.

The minimal writer-source matrix then passes Windows host one at476; host two has
475 successes and one pure compiled 48-bit flags failure at7.973 KiB versus4 KiB,
so no host three is run. Linux standalone470/LÖVE476 and all five runner classifications
pass; lint171/docs50/1160 are clean. The restored direct Format is byte-for-byte identical
to its prior qualified installed source. The observed writer VARG correction is retained,
but neither it nor prior5940-byte native trace evidence attributes this newly failed
flags interval. No guard/sampler/JIT control is weakened and installed56 stays unchanged.

Real text and logfmt encoders now join JSONL. Their focused suite and profile-selection
specs pass46 cases with both actual output backends; focused lint12 is clean.
Exact human/logfmt goldens and independent JSON-value parsing cover control/UTF-8
escaping, typed false/zero, extreme finite numbers, exact optional nanoseconds and trace
flags, sorted namespaces, final-LF overflow/poison/reset and appended complete frames.
An 8192-logical-byte worst-control logfmt record fits64 KiB. UTC goldens cover epoch,
subsecond display truncation, leap2000/2400, nonleap2100 and full uint64 maximum.
Actual plain Lua5.1 additionally compares every213504 admitted Gregorian day to the
host's independently implemented explicit-UTC calendar, then checks exact maximum
nanoseconds. Production conversion does not consult the host clock/date/timezone.
Monotonic fallback uses explicit local seconds and three-digit stdio rounding.
These new functional checks do not qualify an active pipeline or resolve the VM gate.
The current source manifest has62 modules; the installed tree remains56 pending a
fresh full current-source Windows496x3, Linux standalone490/LÖVE496 and runner matrix,
followed only on success by installation/parity and actual plain Lua5.1 smoke.

That predeclared current-source matrix now **passes**: Windows496 in each of three
fresh uninstrumented hosts, Linux standalone490/LÖVE496, and all five exact runner
classifications. Full lint checks180 files with zero issues; docs50/1161/all original
IDs pass. The original sampler, warm/measured work, ordinary4KiB/RSS limits and operation
JIT controls remain unchanged. Some passing intervals retain small measured VM heap
growth; this is a finite checkpoint, not a universal zero-allocation assertion or
attribution/fix of the preceding flags7.973/struct4.137/writer28.199KiB failures.

Only after that whole matrix passes is the current62-module package installed. Every
installed module matches source byte-for-byte. Actual plain Lua5.1 proves execution from
the installed encoders, independent JSON parsing, exact uint64 UTC, explicit monotonic
fallback, typed false/zero/subnormal/large scalars, and all three representations under
the actual German comma-decimal numeric locale, restored unconditionally. The default
library profile remains unchanged, optional FFI/network/LÖVE imports stay absent,
and budget nodes/reservations plus logger handles/declarations return to zero.
LuaRocks reports a pre-existing luacheck dependency-metadata warning for luafilesystem;
installation exits0 and the actual full lint succeeds, so no unrelated dependency
installation is performed. Active logging/Telemetry/adapters and full programme remain
outstanding; historical VM attribution stays a separately tracked residual risk.

A subsequent constructor-boundary check reproduces two actual declaration bugs before
the fix: a validated `info` header becomes `not_a_level`, and a validated string field
is published as type `table` when its caller metadata changes before copying.
Deterministic trusted-validation/type-boundary fixtures model source mutation without
relying on GC scheduling; injected methods/environments are restored before assertions.
The constructor now captures header and field scalars in locals, validates those exact
observations and publishes the same values. Both regressions and all69 focused
declaration/record/formatter/profile cases pass; two-file lint is clean. This is a
metadata correctness fix, not an allocation-stability claim. Fresh full acceptance is
predeclared as Windows498x3 (stop first failure), Linux standalone492/LÖVE498 plus all
five runner classifications, then lint/docs and installed parity/plainLua5.1 only after
wholematrix success. The prior62-module installed formatter checkpoint is preserved
until that new-source gate passes.

That new-source matrix passes Windows498x3 but fails actual standalone Linux with
491 successes and one FFI compiled48-bit flags heap failure, 5.234 KiB versus4 KiB.
Linux LÖVE and runner classifications are not reached. Lint180/docs50/1161 pass.
The source metadata correction is also verified independently in actual plain Lua5.1,
with restored fixture environments and no optional native/network/LÖVE imports.
The prior installed62-module formatter checkpoint remains unchanged; no unchanged-source
acceptance retry or weaker sampler/threshold/JIT policy is used.

One separate bounded Linux compiler-cause diagnostic scopes a preallocated4096-slot
observer around the original unchanged sampler. Actual18 flags cases pass with
zero measured diagnostic growth; pure/FFI scopes record303/299 events and no overflow.
Actual runtime `jit.vmdef` identifies loop-exit/root/unroll, down-recursion,
return-to-lower-frame and FFI blacklisting aborts; no bytecode-NYI occurs in the sampled
scope. This observer changes execution/layout and does **not** reproduce or attribute
the uninstrumented5.234KiB interval. It is not acceptance, a VM fix, or permission to
attribute it from older5940-byte native trace evidence. The exact owned helper is
removed after the process exits, and the repository sampler retains no observer hooks.

Additional privacy now has6 focused behavior cases: immutable copied normalized rules,
optional-field rejection before dynamic validation, inherited-context rejection,
strict64/65 and invalid/collision/hard-rule configuration, structural-provider refusal
without callback execution, and policy-reference reclamation with unchanged canonical
values/types/logical accounting. Combined limit/declaration/record/three-formatter/
profile selection78 cases pass; current source is63 modules and the installed tree
remains the previous62-module formatter checkpoint. Automatic Telemetry/logger policy
integration, active capture/queues and all remaining privacy obligations are not claimed.
The new source requires a fresh predeclared Windows504x3 (stop first failure), actual
Linux standalone498/LÖVE504 plus allfive classifications, full lint/docs and, only on
wholematrix success, installation/parity and actual plainLua5.1 policy smoke. Original
workload/sampler/JIT/heap controls and all failed history are retained.

The predeclared privacy-source matrix **passes**: Windows504x3, Linux standalone498/
LÖVE504 and allfive runner classifications. Full lint183 is clean; docs50/1161/allIDs
pass. Only then is the63-module package installed, with exact byte parity for every
module. Actual installed plainLua5.1 verifies copied/normalized rules, optional/inherited
denial before dynamic validation,64/65 bounds, policy-reference reclamation, bothmetadata
regressions, allthree real comma-locale encoders, restored locale, unchanged default
profile, lazy imports and zero budget/logger ownership. Historical failures remain
unattributed; this current finite checkpoint is not a VM-level stability fix.

An additional admitted-value regression then reproduces on both real backends:
`monotonicSeconds = -1 / math.huge` passes canonical nonnegative validation but stdio
renders `-0.000`, causing the human encoder to reject an otherwise valid record.
The display helper now normalizes that exact zero text to `0.000`; canonical observations
and machine scalar encoders remain unchanged. The existing time fixture exercises the
real negative zero, failing before and passing after the fix on both backends.
Combined78 focused cases and two-file lint pass. PREDECLARE fresh legitimate-source
Windows504x3 stop first failure, actual Linux standalone498/LÖVE504+allfive classifications,
full lint/docs and only then installation/parity/plainLua5.1 signed-zero/locale smoke.
The installed privacy checkpoint remains intact pending this gate; no unchanged-source
acceptance retry or sampler/threshold/JIT relaxation is permitted.

The signed-zero-source predeclared matrix now **passes**: Windows504x3, Linux
standalone498/LÖVE504 and allfive runner classifications; lint183/docs50/1161/allIDs
are clean. Installed63 modules again match source byte-for-byte. Actual plainLua5.1
checks genuine negative zero (`1/value == -math.huge`), exact human bytes `mono+0.000s`,
unchanged raw observation through allthree formats under C and the actual German
comma-decimal locale, restored locale, immutable extra policy, unchanged default
profile, lazy imports and zero resource/logger ownership. Historical VM interval
causes remain unresolved; successful legitimate-source cohorts are not universal fixes.

The following legitimate source addition is a real structured `LogHistory` engine,
not the planned async memory adapter. Its focused cases cover count/byte eviction,
pre-eviction oversized rejection, strict stream/sequence domains, generation-bound cursors,
independent nonconsuming snapshots, exact512-record retention and64-record pages,
actual65,536-byte copying from eight8,192-byte records, undersized first-record refusal,
weak-reference reclamation, admission rollback, fenced-owner constructor cleanup failure,
retryable disposal, snapshot reentrancy and safe contained exception objects. Indexed
RingBuffer reads separately cover wraparound/false/costs/invalid indices/closed state.
The initial14-case cohort passes; cursor identity was then tightened before qualification
so stale-generation cursors cannot silently skip new history.

PREDECLARE one fresh legitimate-current-source full cohort: Windows LÖVE514 cases in
each of three fresh uninstrumented hosts, stopping at the first failure; then actual Linux
standalone508/LÖVE514 plus allfive runner classifications. Full lint/docs must also pass.
Only afterward install64 modules, compare every manifest module byte-for-byte, and run
actual installed plainLua5.1 structured-history bounds/cursors/lifecycle/retention checks,
including unchanged default format, optional-import laziness and zero owned resources.
Until then installed63 remains the earlier qualified snapshot. Do not retry unchanged
source for acceptance, adjust samplers/thresholds/workloads/JIT or attribute historical
heap failures to this source addition.

That history-source cohort **stops at its first fresh Windows host**:513 successes/
one failure, the existing **pure** compiled48-bit flag write/read/skip guard measures
7.965 KiB against4 KiB. No remaining Windows hosts, Linux acceptance or installation
are attempted; installed63 is preserved. The29 focused dependent cases pass, full
lint186 is clean and docs50/1163/allIDs pass. This newly failed interval remains
unattributed, not assumed identical to any preceding differently sized/backend interval.
One bounded session-owned Windows compiler-event diagnostic is selected next; it does
not modify repository samplers/library JIT or count as acceptance. Its wrapper/observer
necessarily changes call frames/VM layout, so a diagnostic pass cannot explain away the
unobserved failed interval.

The observer's first bootstrap exits before any tests because Windows LÖVE does not ship
`jit.vmdef`; it is not a sampled failure or acceptance attempt. The corrected helper
therefore reports **unmapped raw runtime codes**, not Linux's reason names. Its single
actual full-workload diagnostic passes514 cases, with pure/FFI flag measurements both
0.000000 KiB,341/337 recorded events,101 fixed invocations and zero4096-slot overflows.
Pure measured raw abort code5 appears at `Class.isInstance`; FFI measured raw codes9/5
appear at reader/compiled-wrapper sites. Other warm-phase raw codes include8/14/16/10.
No mapping from another runtime and no causal inference from these diagnostic passes
is valid. The7.965-KiB acceptance interval was not reproduced or attributed; the original
matrix remains blocked and installed63 stays unchanged. No source sampler, guard,
warm/measured counts or library JIT setting changed.

Actual **source**, not installed, plainLua5.1 independently passes the history public API:
514 sequential inputs retain exactly512 records with floor2/newest513/overwritten2;
pages contain64 records at most65,536 logical bytes, cursor generation mismatches and
missing identities refuse, maps are independent, overwritten/disposed record witnesses
are reclaimed and retained caller maps remain readable. Default text remains unfrozen,
no optional JIT/FFI/socket/LÖVE import appears, and Budget/NoopLogger ownership returns to
zero. The exact exited diagnostic application/save path has been removed. This source
portability evidence does not complete the blocked cross-host/installed64 gate.

A subsequent concrete source simplification removes general primitive-kind dispatch
from `FlagsType` read/write/skip, using the existing bounded bit operations already used
by enums. Shared validation/measurement, bytes, sticky errors, truncation preflight and
padding remain unchanged. The91 focused flags/enums/nullable/plans/history cases pass.
A fixed fresh-host timing fixture uses30,000 warm cycles and three100,000-cycle samples
per backend: before medians0.460240300s pure/0.571110100s FFI; after0.446079100s/
0.571165600s. The shared host and concurrent after-side focused tests mean these are
observations, **not** causal throughput or universal performance claims. Fewer generic
dispatch frames do not attribute any historical unobserved heap interval.

PREDECLARE one fresh legitimate direct-flag-source acceptance cohort: Windows514x3
fresh uninstrumented hosts stopping at first failure; then actual Linux standalone508/
LÖVE514 and allfive runner classifications. Full lint/docs and, only on whole-matrix
success, install64/exact every-module parity/actual plainLua5.1 flags+history+privacy/
default/lazy/ownership checks. Retain all earlier failures, original sampler, fixed warm/
measured work,4-KiB/8-MiB guards and enabled library JIT; this is not an unchanged-source
retry or a claim that simplifying wrappers cures the VM. Installed63 stays intact pending
the new gate.

The direct-flag-source matrix passes Windows514x3 and actual Linux standalone508,
then fails Linux LÖVE's `None` runner classification:513 successes/one **pure struct**
heap guard4.137 KiB versus4 KiB. Remaining intentional runner classifications are not
reached, and no package is installed. Full lint186/docs50/1163/allIDs pass. Flags'
concrete dispatch simplification does not cure or attribute this separate interval.
The host timing application/save path has been removed after both exact processes exit.

PREDECLARE one bounded **diagnostic**, not acceptance: at most three fresh isolated
Linux containers, stopping at the first instrumented test failure. Each copies current
source/tests privately, preserving the original operation and sampler's fixed counts,
flush/GC controls, thresholds and enabled library JIT. Only the copied sampler brackets
its final struct heap samples with a forwarding public allocator observer. It has4096
fixed native slots, explicit overflow/failure reporting and calibrated actual table/
thread header offsets; no Lua trace-event hook. Native sources/binaries remain in an
exact session-owned fixture/container and are removed after the investigation. Raw
header bytes are observations, not guessed type labels or automatic heap exemptions.
An instrumented pass cannot complete the failed release cohort or establish its cause.

The native fixture first needs two harness-only corrections: LF shell endings before
startup, then the copied sampler's missing module return (probe-method errors, not
meaningful heap intervals). Three corrected full Linux diagnostic hosts then each pass
514 cases. Actual GC64 offset9 calibrates as table11/thread6. All three measured pure
struct intervals have exactly zero allocator events/net bytes/growth; FFI has one
808-byte retained allocation with raw header byte9 on the first host, then zero events
on the other two. All intervals report zero overflow/allocation failures. The Linux
runtime is LuaJIT2.1.1703358377, package
`2.1.0+git20231223.c525bcb+dfsg-1ubuntu0.1`. The failing4.137-KiB interval is not reproduced
or attributed; no raw tag is relabeled using another runtime and no bytes are subtracted.
All owned containers have exited/auto-removed. This completes the bounded diagnostic,
not the blocked release gate. Independent implementation work can continue without
claiming qualification or overwriting the accepted installed63 snapshot.

The next legitimate source change adds immutable `LogRecordBatch` values and guarded
`LogHistory:appendBatch` retention, not an asynchronous adapter. Six new batch cases cover
copied/immutable references, malformed dense arrays/indexes, mixed generations/order,
actual64/65-record and65,536-byte boundaries and weak-reference reclamation. Three
history cases cover whole-batch rejection before eviction, within-batch overwrite and
explicit fenced partial failure. The dependent32-case selection passes; full lint189
reports zero warnings/errors. The source manifest now contains65 modules.

PREDECLARE the fresh batch-source release cohort: three fresh full Windows LÖVE hosts
(523 cases each), followed by actual Linux standalone (517) and Linux LÖVE (523) plus
all five runner classifications, stopping at the first unexpected failure. Original
samplers, workload counts, JIT/GC controls and4-KiB/8-MiB guards remain unchanged.
Run full lint, rockspec/doc checks and actual plainLua5.1 batch/history correctness.
Only a completely passing cohort permits replacing installed63 and then checking exact
65-module installed parity and actual installed plainLua5.1 behavior. Passing this finite
legitimate-source cohort would not attribute or eliminate any historical VM interval.

The declared batch-source cohort passes Windows523x3, Linux standalone517/LÖVE523
and all five runner classifications, with full lint189, rockspec lint and
docs50/1164/all original audit/risk/scenario IDs clean. Source actual plainLua5.1
checks bounded retention, cursor identity, copies/reclamation and default/lazy imports.
All65 locally installed modules then match source byte-for-byte. The first combined
installed Lua5.1 fixture reaches codec setup with an insufficient2048-item budget for
a4096-byte pure writer; construction correctly refuses. Correcting only that fixture
to16384 items yields a complete pass: actual64/65 and65,536-byte batch bounds,
514-to512 history with batch overwrite, generation cursors, independent pages, weak
array/record ownership, privacy aliases, all48 exact flag widths, allthree actual
German comma-locale encoders, signed zero, unchanged default/unfrozen profile and zero
resource/logger ownership. No sampler, source JIT or heap guard changes were made.
The installed65 checkpoint supersedes installed63; historical failed intervals remain
unattributed and are not claimed fixed by unrelated batch functionality.

The next source implements actual asynchronous `MemoryLogAdapter` plus `LogAdapter`,
not only roles or synchronous history helpers. Fifteen focused adapter cases exercise
deferred readiness/callback ownership, weak input/history lifetimes, whole-input refusal,
captured/failed flush watermarks and counts, cancellation, sealed stop/deadline drain,
clock regression, exact/saturated counters, completion-publication-only retry,
post-retention interruption/no replay, partial/unknown effects, real handle exhaustion,
nested constructor cleanup handoff and source reentrancy. A Result case verifies optional
failure evidence preserves `ok = false`. The first run exposed a fixture-only subclass
construction error: NoopLogger is a leaf factory, so the fault fixture must explicitly
adopt its subclass as the established history fixture does. Production code did not
silently convert this failed fixture into qualification.

PREDECLARE the fresh memory-adapter-source release cohort: three full Windows LÖVE
hosts (539 cases each), then actual Linux standalone (533), Linux LÖVE (539) and allfive
runner classifications, stopping on the first unexpected failure. Existing samplers,
JIT/GC/workload controls and4-KiB/8-MiB guards remain untouched. Run focused dependent
tests, full lint/rockspec/docs and actual source plainLua5.1 ownership before replacing
installed65. Only a wholly passing cohort permits installing67 modules and checking
exact installed bytes plus actual installed plainLua5.1 lifecycle/default/lazy/cleanup.
The full approved programme and historical VM attribution remain separate open work.

The memory-adapter matrix passes Windows539x3, then stops at actual Linux standalone:
532 successes/one existing **pure compiled-dispatch** heap guard at7.816 KiB versus4 KiB
in `FormatCompiler_spec.lua`. Linux LÖVE/classifications and installation are not reached.
Focused47, full lint194/docs50/1166/rockspec and actual SOURCE plainLua5.1 memory lifecycle,
64-record writes/514-to512 history, deferred host callbacks, captured counts/cursors/copies,
weak lifetime, sealed stop, explicit clock rejection/default/lazy/zero ownership pass.
The source also passes the prior plainLua5.1 batch/flags/privacy/real-locale proof.
Installed65 remains unchanged; source67 is functionally tested, not fully qualified.

PREDECLARE one bounded Linux **compiler-journal diagnostic**, not acceptance. It runs the
full standalone suite with the original sampler/workloads/thresholds, observing only the
two compiled-dispatch probe invocations through a wrapper. Capture up to4096 preallocated
abort entries, report overflow, and map raw reason codes only through this actual
runtime's `jit.vmdef`. The wrapper/observer changes call frames and compiler behavior;
neither a pass nor observed aborts attribute the original7.816-KiB interval. No native
allocation labels, heap subtraction or acceptance retry is authorized by this diagnostic.
Only the fixture observer/wrapper bookkeeping has JIT disabled; library/operations retain
their original JIT controls. Remove the exact helper after its owned process exits.

The diagnostic initially cannot load source before Busted configures its path; explicit
fixture-only source lookup corrects startup. The one actual instrumented baseline passes
533 cases with179 abort entries/zero overflow. A separate exact-runtime inspection
finds `jit.vmdef.traceerr` is **zero indexed**: the first report's reason labels used an
incorrect plus-one offset. Retained raw codes remain authoritative. Correct interpretation
is5 blacklisted,7 unsupported bytecode,8 leaving-loop,9 inner-loop,10 loop-unroll and
16 `NYI: return to lower frame`. Do not reuse the incorrect rendered labels.
All15 raw16 entries (pure5/FFI10) identify `CompiledCodec.write`'s terminal `CALLT` at
line112. Runtime bytecode inspection confirms that instruction, not a guessed source cause.
An initial inline runtime-inspection command has only a shell-quoting startup failure;
a literal mounted script supplies the actual table/bytecode evidence.

The narrow source correction keeps final alignment as an ordinary checked call and
returns from the dispatch frame. Existing83 dependent codec/recursive/adapter cases pass.
One matched after-correction compiler journal passes533 with144 entries,
zero overflow and **no raw16 lower-frame aborts**. No other abort or historical heap
interval is claimed fixed; the diagnostic is not release acceptance.
PREDECLARE the fresh uninstrumented corrected-source Windows539x3/Linux standalone533/
LÖVE539/allfive release cohort, stopping at the first unexpected release failure.

The corrected-source cohort passes Windows539x3, Linux standalone533/LÖVE539 and all
five runner classifications. Full lint194/docs50/1166/rockspec checks pass with original
JIT/GC/count/4-KiB/8-MiB controls intact. All67 installed modules then match source
byte-for-byte. Actual installed plainLua5.1 verifies deferred host callback dispatch,
64-record async writes/514-to512 completed history, captured barriers/counts,
generation pages/copies, weak batch/record lifetime, sealed stop, explicit clock
rejection and zero budget/logger ownership. Its separate installed interoperability
proof verifies64/65 and65,536-byte batch bounds, privacy aliases,48 flag widths,
the exact mixed compiled-message golden/read/skip and one/two-result write contracts,
allthree actual comma-locale encoders, signed zero, unchanged default/unfrozen profile
and optional-import laziness. The pre-existing LuaRocks native-luafilesystem metadata
warning remains; actual lint/runtime validation passes, with no dependency replacement.
Installed67 supersedes installed65. Historical7.816-KiB and all earlier failed intervals
remain unattributed; elimination of one observed compiler abort is not a universal VM
stability guarantee or completion of the full implementation programme.
All owned diagnostic/qualification containers have exited and auto-removed. The four exact
temporary smoke/journal/runtime-inspection helpers are removed after final installed
validation; evidence logs remain in the session workspace. No observer, custom allocator,
background process or source JIT override remains.

Active capture now has16 focused cases covering concrete roles, immutable inherited
context/static/dynamic snapshots, filtered hostile-input/no-clock behavior, automatic
privacy, aggregate cross-scope rate, invalid inputs without admission/token loss,
independent count/byte error reserve,64-record/65,536-byte nonconsuming prefix bounds,
stale identity rejection, exact sequence exhaustion, close/drain/disposal, reentrancy,
latched shared clock faults, unknown post-enqueue interruption and retryable fenced
nested TokenBucket construction. A real captured batch passes through actual asynchronous
MemoryLogAdapter pending/update/terminal retention before explicit capture release.
The first focused run exposed fixture-only use of nonexistent Result `.code` rather
than `.error`, and an incorrect diagnostic component name (`GuardedClock` rather than
the actual `SyncGuardedClock`); corrected fixtures pass. The expanded directly dependent
set initially passes53 tests. A further case distinguishes known canonical oversize
from unexpected constructor failure: the former refuses without burning admission,
the latter fences instead of being mislabeled malformed game input. Cost accounting is
shared with LogRecord over owned scalars; bootstrap ceilings are distinct from history/
batch bounds. The final coupled set, including LogRecord callers, passes63 tests.
Full fresh source qualification and installation are recorded separately;
the previous installed67 checkpoint is not relabeled as qualifying these additions.
The first capture-source full cohort passes Windows554x3, then stops at Linux standalone
547 successes/one existing FFI recursive-array heap guard failure:5.602 KiB versus4 KiB.
Linux LÖVE/classifications and installation are not reached. A first broad journal
disrupts native64 writer tracing (two468.750-KiB diagnostic failures) and yields no
usable final journal; it is not acceptance evidence. The corrected observer scopes
only the two array probes, preserving their actual operations/workloads/thresholds.
That diagnostic passes548 with163/93 preallocated abort entries and zero overflow.
Actual zero-indexed reasons include recursive restart/inner-loop/blacklisting/unroll
events, not a reproduced or attributed5.602-KiB interval. No speculative array/codec
change or unchanged-source acceptance retry follows. The subsequent genuine capture
failure-path/accounting changes receive a separately declared fresh full cohort.
That final source cohort passes Windows555x3, Linux standalone549/LÖVE555 and allfive
runner exit classifications, with original JIT/workload/heap/process controls unchanged.
Full lint199 has zero warnings/errors; docs50/1169/allIDs and rockspec lint pass.
All69 installed module files match their source bytes. Actual installed Lua5.1 (no
LuaJIT/LÖVE) verifies independent scopes and immutable false/context values, shared
cross-scope burst/refill and additional privacy, actual asynchronous memory start/
write/flush/stop, retained capture ownership across pending/terminal writes, stale
prefix refusal and later-prefix release, weak record/context reclamation, unchanged
default/unfrozen library format and optional-import laziness. All budget dimensions,
reservations and logger/declaration counts return to baseline. The inherited LuaRocks
native-luafilesystem metadata warning remains; no dependency replacement masks it.
Installed69 supersedes installed67. This finite qualification does not attribute the
earlier5.602-KiB failure, erase diagnostic interference or finish the remaining fan-out/
Telemetry/metrics/external-output programme.

| Case | Required assertions |
| --- | --- |
| L01 | Without game format configuration, `formatInfo()` reports default text across independently constructed telemetry/server/client components. No output destination or platform access is implicitly enabled. |
| L02 | Configure JSONL/logfmt/custom once before construction and verify every byte route uses it. Reject logger/component/Telemetry/route/adapter overrides and changes after library freeze; native OTLP remains structured protocol, not opaque formatted body. |
| L03 | Every runtime component has a distinct logger handle with correct immutable scope; children cannot mutate parents/siblings. Standalone core components use dedicated no-op handles without telemetry imports. Values/class descriptors have no per-cell runtime logger. |
| L04 | Intern site descriptors across entity/behaviour instances but not private context/handle lifetimes. Shared rate buckets cannot multiply by creating entities; reserve handles before lifecycle commit, reject metadata exhaustion before owner admission, and release them on teardown without retaining owners in queued records. |
| L05 | Filtered/no-route calls do not inspect dynamic values, encode or perform I/O. `isEnabled` is not a reservation. Enabled validation/capacity races return the exact structured emission outcome without implying sink delivery. |
| L06 | Reject unknown/over-limit fields, non-finite numbers, tables, metatables, invalid UTF-8 and objects with throwing conversion methods without invoking them. Mutating caller tables after admission cannot change output. |
| L07 | Parse every JSONL output object, including final LF, quotes/controls/newlines/Unicode and scalar types; compare all fields and deterministic key order. Preserve exact decimal timestamp strings without float rounding or partial truncation. |
| L08 | Assert text escapes and monotonic fallback without fictitious UTC. Round-trip the declared `logfmt.v1` types/escaping using a profile-compatible reference parser; never infer interoperability from visual appearance alone. |
| L09 | Fill one route and global budgets while another destination works. Check exact partial fan-out/counts, FIFO, configured 75% non-error count/byte ceilings and bounded error admission; no healthy-route blocking or unbounded duplicate queue. |
| L10 | Overwrite memory history and expire inspection pages: report retained floor/gaps/counts explicitly. Journal-selected safe records remain available independently of export filters, without automatic duplicate republishing. |
| L11 | Script short byte writes/EOF/unknown delivery. Resume only the known suffix with one ordered writer, reject unsafe sink sharing and quarantine ambiguous streams; no interleaved or blindly duplicated JSON fragments. |
| L12 | Verify native OTLP types, severity 5/9/13/17, hex trace ids, decimal 64-bit fields, path/content type and response parsing. Partial-success/warning responses are never retried, including zero rejected records; retry only valid retryable failures. |
| L13 | Reject unsupported file/console async capabilities before startup. On a real capable backend, test append/rotation/file/space bounds, disk/permission/rename errors, partial crash tails and recovery of only owned known files; no blocking fallback or unrelated deletion. |
| L14 | Throw from each formatter/adapter boundary, fill queues and stop a worker. Failures reach bounded safe out-of-band status/health, never recursive log emissions; unrelated routes/game ticks continue. Do not restart unreclaimed operations. |
| L15 | Test constructed/starting buffer admission, closed emission failure, flush capture watermarks, emissions after flush, bounded retry ages/deadlines and stop with pending/unknown delivery. Only actual sink acceptance can make the watermark successful. |
| L16 | Share one injected telemetry between two servers/clients. Pump/start/stop once at the host; producers never double-pump/close it. Borrowed sinks survive child teardown and immutable library formatter config is not disposed by one route. |
| L17 | Reject mixed console summaries in machine-readable streams unless disabled/separate, with no silent downgrade. Canary secrets/headers/tickets/error strings/private payloads never appear in any ring, journal, encoded batch or captured downstream output. |
| L18 | Reject unrelated extension objects, missing methods, incompatible framing and limits unable to fit a record. Custom adapters/formatters preserve class, bounded-write and library-wide presentation contracts. |
| L19 | Fail all diagnostic destinations during cluster loss/takeover/rejoin. Real consensus/grant/outcome decisions stay unchanged; queued records retain old admission/epoch metadata and repeated blockers are bounded summaries, not per-entity floods. |
| L20 | Measure no-op/filtered/enabled capture and each format at declared route/component/record counts, including component churn and slow output. Run real Collector plus platform sink conformance, reporting budgets/coverage rather than treating mocks as proof. |

Before benchmarks choose numeric frame-work, allocation, retained-byte and queue thresholds
for the declared fixture/platform. Exercise exact boundary values and one over each cap,
including escaped-output expansion and private handle/site registration counts. Verify
cleanup returns to baseline and no sampled formatter/adapter can advance gameplay time.
Phase 1 gates component/default-profile/capture/memory behavior; phase 8 gates journals;
phase 11 gates output, actual provider non-blocking evidence and the
[real Collector suite](#otlp-collector-acceptance). No harness or runtime exists yet.

### Prometheus acceptance

- In deterministic and loopback Busted specs, start one host with two servers, one
  explicitly named and one generated. Assert distinct `server` and `server_instance`
  labels and exact independent counters; also register two client instances and assert
  their distinct client label pairs without mixing roles. For an 8 ms tick and 10 ms
  budget assert a 0.8 load ratio, converted histogram buckets, sum and count. Test
  escaping, duplicate names, instance-id collision rejection, lifecycle/restart,
  cross-state bridge admission, stale/absent snapshots, bounded queue replacement,
  registration capacity, disabled mode and bind failure.
- Advance a virtual clock through instance registration, server start/stop and a client
  connection lifecycle; assert uptime, one-hot server/client health and client state.
  Test intentional disconnect, reconnect, failed connect and stale snapshots. An HTTP
  scrape must not advance timers or send a ping, and `up` alone must not imply owner health.
- Drive known datagram byte lengths and successful/failed sends, a 42 ms RTT observation,
  ping reply/timeout, detected packet loss and a reliable resend. Assert exact in/out
  counters, correct endpoint and owner attribution, unit conversions, queue values and
  absent-before-first-sample semantics. Keep pre-admission traffic out of connection detail;
  verify metrics describe local observations and do not claim remote or kernel totals.
  Inject lost worker accounting and assert availability drops and incomplete totals are
  omitted without blocking or dropping gameplay traffic.
- With connection detail off, no per-connection labels appear in either exporter. With
  scrape detail enabled, exercise two client connections against caps of one tracked
  connection and a bounded new-label rate. Assert the tracked/untracked gauges and
  suppression reason, unchanged aggregate counters and successful gameplay; verify
  promotion when capacity returns, new pseudonym on reconnect, no cross-side identity
  claim, no sensitive labels and no detailed OTLP series without its own opt-in.
- Exercise concurrent/slow clients, oversized requests/responses and worker failure while
  ticks continue. Enforce predetermined fixture limits on update work, memory and
  concurrency; verify explicit status or `503` before an oversized response and detectable
  interrupted writes, with no fabricated per-server CPU or process-memory attribution. Check that OTLP and the
  scrape host can consume the same instruments independently.
- Run a real pinned Prometheus image and a dedicated fixture image containing the actual
  LÖVE runtime, two server and two client instances, with an owner in another Lua state.
  Connect fixture clients to a server over loopback inside that container; expose the
  scrape listener to Prometheus only on the fixture's private network. Publish the
  Prometheus query API to an ephemeral loopback port, wait for a successful scrape, and
  query expected instance and tracked-connection labels and values. Test unregister,
  staleness and recovery; verify the target, not merely the HTTP response, through
  Prometheus's API.
- Measure latency, allocations, copied bytes and memory against the disabled and OTLP-only
  baselines with declared numeric budgets. A selected suite fails clearly if its images,
  runtime or worker support are missing; it never replaces real ingestion with a mock.
  Follow the ownership, isolated-network and cleanup requirements above.

### NAT traversal acceptance

- Deterministic Busted specs use an explicit NAT model with virtual time and seeded packet
  loss/reordering. Check endpoint-independent mapping with endpoint-dependent filtering:
  no connection from one-sided probes, then successful ordinary cookie handshake and join
  with overlapping probes on the same socket. Test endpoint-dependent mapping, expired
  candidates, no hairpinning, differing address families, dropped probes, and rebinding;
  incompatible cases end in an explicit connection timeout without port prediction or
  fabricated success. A finished probe schedule is not itself a connection result.
- Verify exact `2D` and `2D` plus 16-byte observation-tag datagrams, legacy reserved-kind
  silent drop, no inbound reply or allocation, no trust in a candidate/tag, and unchanged
  protected admission. Test per-attempt, per-target and global limits, token-bucket bounds,
  out-of-budget work, cancellation, observer-send error, stale handle and socket-worker
  restart without advancing time from getters. Ensure metrics contain no address or tag.
- Test `punch = true`, custom attach/detach on a running server, duplicate/shared-controller
  rejection and cancellation of in-flight work. The simple `openFor` plus punched `connect`
  must prepare and reuse sockets automatically; async failures are visible and an ordinary
  connection without the feature does not load it, send probes or change behavior.
- For the selected real suite, create isolated fixture-only Docker networks with no
  Internet egress and pinned reviewed Linux images. Client/server traffic and an observer
  traverse fixture-owned router namespaces; compare an endpoint-independent successful
  topology with an endpoint-dependent or filtering failure. Use real UDP socket identity
  and normal handshake assertions, not a mock NAT. Functional traffic is bounded and
  stays within these isolated fixtures; no external load or network stress is authorized.
- Before setup, verify the local Docker context, non-overlapping fixture subnets, required
  kernel features and fixture resource ownership. If `NET_ADMIN` is needed, grant it only
  to dedicated router/setup containers in their own network namespaces; never use host
  networking, privileged containers or the Docker socket inside workloads. Drop setup
  privileges for game processes. If isolation or capabilities cannot be established,
  fail the selected suite as not run. Clean up only the exact resources created for this
  run, following the general policy above.

### Kubernetes and cluster acceptance

- Run provider Busted specs against the actual API of the disposable cluster: create the
  namespace-scoped test workloads, verify owner UID discovery, readiness, rollout, service
  account projected token/audience and TokenReview, and test API/RBAC denial and recovery.
  Use the provider's required vetted TLS/identity adapters and fixture-only credentials;
  never weaken production validation to make the test pass.
- Run separate multi-zone tests only when game-server images and the real control backend
  exist: wait for all-world catch-up and committed membership, then exercise join, graceful
  drain, abrupt termination and quorum loss. Assert manager fencing, recovery and client
  isolation according to the selected durability profile, not Kubernetes readiness alone.
  Check supported workload kinds and node/image versions explicitly.
- Kubernetes API/list-watch, credential rotation and fault cases still need deterministic
  fake-service specs. Real-cluster tests supplement those and cannot prove consensus safety,
  behavior across every CNI or production network-policy enforcement.

### CI and release gates

Phase 0 establishes the local Busted runner and a CI job that actually runs it. Later
feature phases add their own integration jobs once dependencies exist. Run focused local
specs during development, the complete local suite for runtime changes, and the affected
real-service suite for a changed integration. CI may schedule expensive suites separately,
but a feature is not release-ready until its required real-service job has passed; skipped,
unavailable, cancelled and failed jobs remain distinguishable. Save sanitized bounded
reports, seeds, versions and relevant timing on failure; avoid production credentials or
remote load targets. Run version/OS matrices only for explicitly supported environments.

Physics-specific fake-backend and supplemental real-LÖVE scenarios, including frame changes,
ownership, failover and protected-state rejection, are listed in [Physics](Physics.md#phases-and-verification).
Control grants, access declarations, independent cameras, revocation races, prediction and
manager failover have focused scenarios in [Control](Control.md#resource-limits-and-verification).
Deterministic load-balancing fixtures, mode/objective substitution and fenced handoff
failure cases are in [Load balancing](LoadBalancing.md#observability-and-verification).
Entity-associated late delivery and tombstone tests are in
[Typed events](Events.md#entity-associated-events-after-despawn).
Transform no-op, stationary/moving body, same-space collision and body/shape transfer
tests are specified in [Physics](Physics.md#phases-and-verification) and
[Transforms](Transforms.md#universal-transform-contract).

### Class-based architecture

- Check library-owned public and private behavior for class ownership and inheritance,
  including iterator objects, codec plans and operation bindings. A bare function,
  closure-based iterator or unrelated extension table must be rejected; host-required
  adapter entry points are the narrowly documented exception.
- Verify listener objects, command objects and strategy subclasses preserve error
  isolation, disposal, rollback and admission behavior. Exercise missing overrides,
  incorrect bases and retained object lifetimes; see [Object model](ObjectModel.md).
- Verify entity method lookup: a class override wins, otherwise the first matching
  component in declaration order wins, otherwise the entity base method is used. Duplicate
  attribute and operation declarations remain errors. Confirm `world:each` returns a
  callable iterator object rather than a standalone closure.

### Construction and configuration

- Construct independent servers, clients, schemas and local event hubs with `Class:new`;
  verify construction alone does not bind sockets or start sessions.
- Check named definitions resolve to the same object within one schema and remain
  independent across schemas. After freeze, existing-name lookup works without mutation,
  while new definitions, duplicate members and builder changes fail explicitly.
- Declare an operation once through either its constructor or the owner builder and compare
  its binding; duplicate declarations through either route must fail. Check declaration
  builders return the documented chainable object.
- Compare constructor options with setters/getters, including invalid values, pre-start
  chaining and the refusal to change a started server's port. Getters must not tick clocks
  or initiate networking; actions retain their documented `Result` or handle.

### Viewport-aware replication

- With a virtual clock, lossless delivery, one entity, ample budget and an `onChange`
  attribute changed at 20 Hz, compare peers with accepted reports and initially eligible
  state over `[0, 10)` seconds. With a 20 Hz normal rate and no attribute override, assert
  exactly 100 off-screen updates and 200 on-screen updates, excluding baseline and refresh
  records. Verify off-screen sends are at least 0.1 seconds apart and carry the latest
  value, not every intermediate value.
- Repeat with an explicit `offscreenRate = 2`: assert 20 off-screen updates at least
  0.5 seconds apart. With `offscreenRate = "normal"`, assert 200 off-screen updates.
  Test a custom `AttributeRatePolicy` subclass, invalid/conflicting declarations, policy
  failure, rate ceilings and coherent groups without changing lifecycle traffic.
- Vary client size, camera position, zoom, rotation, viewport offsets, multiple views and
  entity bounds intersecting an edge. Verify conservative bounds, margins and hysteresis;
  unchanged dimensions with a moved camera must still produce a new report.
- Drop and reorder reports and state packets, delay acknowledgements, then make an entity
  visible or stop changing it. Check current-value promotion, rate caps, pending bits,
  eventual delivery after recovery and no old acknowledgement clearing a newer update.
  Include interpolation after a long gap and parent/coherent-group dependencies.
- Reject invalid dimensions, non-finite coordinates, reversed or oversized rectangles,
  excessive views, out-of-order sequences and report floods within fixed memory/work
  budgets. Unknown, expired and unsupported reports or missing bounds use normal rates.
  Verify viewport hints cannot expand active-world scope, audiences or permissions.
- Resize, switch worlds, reconnect and redirect with delayed old reports. Ensure the old
  epoch is never reused, dimensions are not sent to unrelated clients, and session loss
  cleans up caches. Verify automatic LÖVE dimensions, zero-view reports and normal
  scheduling when camera or bounds are unknown. A newer zero-view report immediately
  invalidates the previous camera and promotes off-screen pending state. Exercise headless
  servers and clients without LÖVE graphics.
- Associate multiple cameras with one active world and reject a wrong-world or stale-epoch
  report even when two worlds use identical coordinates. After a switch, old camera
  classifications cannot affect the new world; a destination-world camera needs an
  explicit association before its views are reported.
- Verify spawn/despawn, operations, events, baseline, audits, durable state and all-world
  cluster replicas retain their own contracts. Benchmark total bidirectional bytes, CPU,
  allocations, cache memory and on-screen refresh latency with the default and normal-rate
  overrides.

### Fault injection

Each row of the failure catalog in [Resilience](Resilience.md#failure-catalog) has a spec
that causes the failure and checks the response. Faults are injected through the same
interfaces production code uses, so no test-only branches exist in the library.

| Injector | Faults |
| --- | --- |
| `NetworkConditioner` | Loss, delay, jitter, duplication, reordering, finite packet-ordinal scripted loss, size-dependent loss, payload-byte pacing, and all-peer or exact-address directional partitions are implemented; other scripted faults and authenticated identities are planned. |
| `VirtualClock` | Stalls, backward and forward jumps, clocks running at slightly different rates on different nodes |
| Faulty `Transport` | Send and receive errors, a socket that must be reopened |
| Faulty `FileStore` and `SnapshotStore` | Write errors, a full disk, truncated and corrupted files |
| Faulty game code | Handlers, systems, hooks, and listeners that raise; non-finite values; despawning during iteration; use of dead handles |
| Faulty peers | Invalid UTF-8, out-of-range values, state packets delivered out of order, a peer that never acknowledges, a peer whose tick stops while its packets continue |
| Worker threads | A socket, export, or resolver thread that dies mid-run |
| Cluster harness | Killing, freezing, and isolating zones; delaying acknowledgements; joining and leaving during other changes; killing the coordinator between proposal and commit; restarting a zone under a new boot id before it is detected; failing a zone right after a handoff; a takeover with no spare capacity |
| Durable stores and data groups | Crash before/after append, durable barrier, receipt, snapshot installation, and truncation; torn tails, committed corruption, stale terms, and independent control/data quorum failures |
| Event consumers | Dispose/subscribe during dispatch, throw or republish recursively, lose cursors, duplicate delivery, revoke authorization during replay, and overflow retention |

### Standalone and cluster milestones

- For phase 6, run the standalone entity/operation slice over real UDP loopback and with
  seeded in-memory loss and reordering; verify baseline delivery, state convergence and
  operation dispatch. Record the fixture and measurements in
  [Performance](Performance.md#early-baselines-and-cluster-capacity).
- For phase 6b, verify all-world copies and per-change fan-out for 1, 2 and 4 modeled
  servers. Report measured and modeled costs separately. Phase 14 repeats the scenarios
  with actual cluster code and measures real link and control overhead.
- For phase 14, inject failures before and after the handoff barrier and committed grant,
  including a lost control quorum and missing transfer state. Assert at most one authorized
  manager, explicit unavailability without proof, and recovery appropriate to the data
  profile. Run durable backend conformance and crash/restart tests against the selected
  real backend as well as deterministic test doubles.
- Mixed-schema cluster upgrades remain unsupported. Any future proposal must first meet
  the compatibility, failover and rollback test obligations in
  [Schema](Schema.md#cluster-schema-upgrade-investigation).

### Cluster removal and reconnection acceptance

These are planned tests, not evidence of an implemented cluster. Execute every
[C01-C40 scenario](ClusterRecovery.md#scenario-matrix) under its declared ordinary/strict
profile. Use independent injected clocks, authenticated main-loop versus worker progress,
one-way partitions, per-store crash points, bounded queues and deliberately distinct
control/data voter sets. Observe committed records and accepted effects, not only sockets.

Across each transition assert: at most one current valid grant; no application dispatch
without its readiness/authority gate; monotonic ownership/recovery generations; no false
strict success; retained prepared/event obligations; bounded staging/retries; and unrelated
ready-slot progress. Unknown data/lag remains unknown. Success checks must compare actual
values, identities, directory/range coverage, cut vectors and control/session revisions.

| Cases | Required value/lifecycle assertions |
| --- | --- |
| C01-C02 | Kill one process, then separately break one link with a fresh relayed response. Only the first removes the exact admission; neither observation directly activates a successor. |
| C03-C04 | Worker responses with a frozen main loop never renew authority. Advancing but slow progress is not alone death; actual lease/no-progress expiry still fences. |
| C05 | Public endpoint failure changes client connectivity without automatically changing slot epochs/membership. |
| C06-C07 | Partition current control voters and independently remove data voters. No local denominator shrink; a witness restores only its declared control availability. |
| C08-C09 | Crash the leader before/after removal commit; replay stale reports and reuse provider addresses. Only committed exact-identity decisions survive; fresh evidence is rechecked. |
| C10 | Suspend/jump the clock, then deliver queued input and a stale renewal. Grant validation precedes handler/system/behaviour/native execution and protected flush; compensation never extends a lease. |
| C11-C12 | Compare every recovered ordinary field/lifecycle to the chosen complete backup cut, not the latest ghost. Validate measured lag or explicit unknown and preserve stable global ids without reviving dead handles. |
| C13-C14 | Exhaust in-place capacity and then remove all eligible sources. Stage to another target only with a verified whole cut/reservation; otherwise parked, zero partial authority and no inferred empty slot/despawn. |
| C15-C16 | Survive with control only, then lose manager plus backup. Strict state waits for a valid data quorum/prefix; ordinary state uses only its admitted source profile. |
| C17-C18 | Crash on both sides of each handoff/prepare/decision/apply boundary. Query one durable outcome; preserve reservations and never abort or restore old authority on timeout. |
| C19-C20 | Remove a physics rebuilder/content revision, then crash a granted destination before activation. Whole groups remain unavailable; any replacement needs another valid fenced epoch. |
| C21-C22 | Fill recovery storage and present an older checkpoint conflicting with finalized tombstones/world barriers. Refuse/backpressure or park; do not erase obligations or resurrect identities. |
| C23-C24 | Reconnect a still-admitted process with retained versus superseded slots. Keep a proved still-current authoritative cut rather than an older ghost; former slots exactly match successor cuts read-only. Only current grants can resume. |
| C25-C27 | Rejoin a removed live process, a fresh boot and a restored/duplicate image. Old admission/activation handles stay invalid; backend voter stores remain intact and no duplicate admission gains authority. |
| C28-C29 | Make stale local values/ticks larger and inject late old snapshots/deltas/commands. Current epoch/cut wins with no upload/merge; admitted historical events use their separate policy. |
| C30-C31 | Change owners during catch-up and overflow retained history under sustained writes. Validate continuity or restart that slot boundedly; missing ranges never satisfy readiness. |
| C32-C33 | Return the sole old copy before versus after committed successor/loss decisions. It can unblock a compatible parked slot only as a validated candidate, never overwrite a recovered one. |
| C34-C36 | Change application/tick duration, restart every process with stores intact, and separately destroy quorum permanently. Reject incompatibility; restore existing directories without duplicate roots; disaster forks require old-deployment fencing and a distinct incarnation. |
| C37-C38 | Resume sessions with no owned entities/missing records and a multi-session group. Do not fabricate state from tickets or slots; unsupported group failover is explicit and never silently splits. |
| C39-C40 | Retain pending publications/cursors and in-flight ordinary/confirmed/durable requests. Recovery respects each real receipt/replay contract; no blanket handler retry or fake listener acknowledgement. |

Crash/cancel before and after each control append, durable barrier, source selection,
snapshot install, grant commit and activation. Duplicate trusted removal/loss requests and
lose their replies; recover the same outcome, and reject old expected admission/recovery
revisions against replacements. Verify all-range acknowledgements reject obsolete source
generations and unknown/partial parked cuts. Inspect page/work/memory limits, global
transfer reservations and one-attempt retry/backoff behavior.
Race removal with handoff/grant commits: only assignments still owned by the removed
admission become orphaned. Expire inspection cursors between pages; report a stale/expired
snapshot explicitly rather than presenting mixed revisions as one recovery status.

Run deterministic schedules first, then the selected real durable backend's conformance,
process-kill/restart, control/data partition and storage-fault suites in isolated authorized
environments. Record backend assumptions and missing coverage. Model doubles, a reconnect
event, screenshots or an in-memory successful demo cannot establish consensus durability.
Phase 14 gates fixed-voter removal/grants; 15 gates re-admission/reconfiguration; 16 gates
absorption/all-world synchronization; 16a gates prepared cross-slot cases.

### DDoS and admission acceptance

- Simulate forged source churn beyond limiter capacity, malformed datagrams, cookie
  tampering/replay, and unvalidated replies. Assert fixed memory and pre-validation work
  bounds and response payload no larger than the triggering request.
- Exercise authenticated malicious peers, multiple messages per packet, shared NAT/IPv6,
  large fan-out, resync storms, full worker/export queues, and bounded scheduler fairness
  after verification. Check trusted priority cannot be claimed using a checksum/connection id.
- Run controlled loopback benchmarks with published fixture rates, actual legitimate-client
  latency/acceptance targets, memory high-water marks and recovery times. The harness must
  reject non-loopback load targets unless explicitly authorized/allowlisted. See
  [DDoS protection](DDoSProtection.md#verification-and-rollout).
- No test may claim the library protects an already saturated upstream link or guarantees
  fair delivery into a full kernel UDP queue.

Cluster specs run many zones in one Lua state on `MemoryNetwork`, with one virtual clock per
zone. Two properties are checked across seeded schedules of the faults above:

> **Single manager.** At every instant, no entity is managed by two zones that both hold a
> valid lease.
>
> **Async recovery age.** With a surviving eligible backup, recovered state is from its
> actual applied log/tick, not falsely bounded by the batch-send interval. Without an
> eligible copy, report unprotected/unavailable or explicit loss according to the profile.
>
> **Durable outcome.** An acknowledged strict request has one committed delta and result
> after recovery within the declared storage/quorum failure model.

### Transaction and event acceptance

- Atomic error after the first write leaves all managed state, hooks, and outbound events
  unchanged. Post-commit hook failure cannot undo or duplicate a committed revision.
- Kill at every prepare, decision, apply, receipt, and outbox boundary. Cross-slot demo
  transfers conserve the total, and no transaction returns a half-applied terminal success.
- A prepared transaction whose decision quorum is unavailable remains reserved. Stale
  managers, forced history forks, and expired request ids cannot produce duplicate commits.
- Model-check voter reconfiguration and transaction state machines with leader changes,
  delayed messages, restarts, and snapshots. Seeded tests supplement, not replace, the
  consensus backend's safety contract.
- Run EventHub tests without an entity world: manifest binding, listener disposal and once,
  immutable retained payloads, listener isolation, authorization, gap reporting, and replay.
- Durable event delivery may repeat; consumer cursor plus managed mutation commit together.
  Verify that a crash between effect application and acknowledgement produces one committed
  consumer outcome when idempotency is configured.

### Multi-world acceptance

- Join without a configured policy and assert the default world and its authorized baseline.
  Install a custom policy selecting a second world; assert the client receives that world's
  identity/epoch and only its permitted, in-scope entities and attributes before `joined`.
  Mutate entities while a fragmented initial baseline is in flight and verify catch-up,
  no missing or duplicated state, and no early join event or cross-world disclosure.
- Check policy invocation only after authentication, denied/invalid/deleted world selection,
  raised errors, no decision, deadline, saturation and cancellation. Revalidate authority
  and target availability across selection/baseline races; a client world hint never
  authorizes access. Exercise revocation while chunks are staged, preserving the distinction
  between dropping unsent data and recalling bytes already sent. No failed custom policy
  silently falls back to the default world.
- Exercise a deferred policy without blocking unrelated clients, late completion after
  disconnect, selection-generation limits and a runtime policy swap with a request in
  flight. Resume, detached-session identity adoption and redirect keep an already assigned
  world even if the policy changed; an unassigned retry may select again.
- Two worlds containing entities built from the same content and overlapping coordinates have independent entities, systems,
  interest and world-qualified identity. Forged world ids or stale switch epochs cannot
  disclose state or execute an entity operation.
- Local transfers preserve stable ids and valid local handles, run at one tick boundary,
  validate parent/dependency groups, and leave the source unchanged on precommit failure.
- Reorder and duplicate baseline, state, operation, and membership traffic during rapid
  switches and reused net ids. Disconnect, reconnect, failed asset loading and superseded
  switches never restore old-world access after commit.
- Three game servers each converge to every world's entities including server-audience
  fields, while clients receive only their own active world. Exercise joins under concurrent
  writes, bounded catch-up, insufficient capacity, lag, rebaseline, and failover.
- Delay world membership replication on one serving zone during a move. Its exposure gate
  must acknowledge or be fenced before commit; stale ghosts and queued sends cannot leak
  the moved entity. A partitioned un-fenced zone blocks the move and never opens on timeout.
- Crash at each world move commit/receipt boundary; assert only the selected ordinary,
  durable or cross-slot guarantee. World snapshots restore registry, session epochs,
  entity membership and indexes at the same checkpoint boundary.

### Constructor provisioning and STI root acceptance

- Construct a Server with no world options and no STI/graphics/filesystem/physics backend:
  startup provisions one configured default World and exactly one empty
  `BasicStiWorldEntity`, with no content I/O or native objects. Bare low-level World
  construction remains empty/map-free. Scope/baseline entity counts account for the ordinary
  root rather than assuming a Server's world has zero rows.
- Configure two worlds with different `StiWorldEntity` subclasses and a complete explicit
  entity registry. Verify configured order, selected/default-first world, distinct stable
  root handles and correct per-world mapping. The same root class reused by two worlds
  still yields different roots, system instances and mutable state.
- Reject an empty worlds list, duplicate keys, invalid default key, unregistered root or
  target class, wrong root base, incompatible inheritance and a shared mutable system
  instance. Check constructor snapshots by mutating input lists afterwards: running
  configuration does not change. Late declarations in a shared schema cannot expand an
  already constructed server's allowlist.
- Extend the basic class, override only `mapObject`, and verify unchanged inherited
  provisioning/lifecycle/system defaults. Override only `createSystems`, and verify basic
  allowlisted mapping remains intact. Inherited fields/operations preserve exact wire types;
  conflicting redeclarations fail before binding.
- Exercise Basic class/type selection, conflicting class/type, untyped decoration, explicit
  ignored types, missing mappings, unknown registered-class names, allowlisted typed
  properties and attempts to set reserved identity/authority/world fields. Unknown classes
  returned by a custom mapping fail import rather than becoming runtime definitions.
- Required startup content and contribution preparation are pending asynchronously.
  Inject errors/cancellation/limits at each stage; no configured world is silently omitted,
  no gameplay admission opens early and staging has bounded cleanup. Empty roots do not
  require the Phase 13 importer.
- Restore a checkpoint and join an existing cluster: adopt the committed configured
  world/root directory without allocating duplicate defaults or replaying template spawns.
  Mismatched world keys, root classes/content revisions or system configuration fail
  readiness. Designated-root transfer/despawn returns `world_root_pinned`; orderly world
  retirement removes only its owned systems/resources after resolving all references.
- Checkpoint a retired configured world and restart: its reserved key remains retired,
  without a replacement root or systems. An individual provisioned-world restore must
  rebind compatible root pins/contributions atomically or fail; missing provisioning
  metadata cannot leave registrations attached to obsolete root handles.
- Undeclared runtime world creation is rejected; ordinary registered environment entity
  spawning within a configured world remains valid. Count/byte/mapping/system limits use
  below/at/above boundary cases and combined global saturation.

### System scheduling acceptance

- Record a tick trace with server `beforeWorlds` and `afterWorlds` systems and two worlds,
  each with `input`, `simulate`, `postSimulate` systems. Assert exact trace order, fixed
  tick id/dt, constructor world order, configured-before-contributed registrations within
  each phase, and one server-system invocation per tick rather than per world.
- Repeat with zero/one/several admitted fixed ticks in an update and retired/unready worlds.
  Network send rate and world count do not multiply server invocations; getters do not
  invoke systems. `beforeWorlds` writes are visible during the world tick; `afterWorlds`
  observes that local tick's completed world work.
- Reject wrong bases/phases, duplicate names/instances and `ServerSystem.atomic = true`.
  A server-wide method cannot bypass authority, reservations or world transaction scope.
  Failure after writes does not promise rollback of other worlds or external effects.
- Add/remove systems during iteration and inside their own invocation. New registrations
  run only on a later tick; executing methods finish before removal; stale handles cannot
  remove a new registration. Re-registration changes tie-break position deterministically.
- Root contribution runs once during authority provisioning. Baseline replay, client
  scope re-entry and duplicate import requests never register another system. Replacement/
  retirement removes the exact owner generation and preserves constructor/unrelated systems.
  Partial contribution factory failure leaves no registrations active.
- Content-only reload preserves the designated root and its existing contribution
  registrations; no duplicate `createSystems` call is inferred from a content revision
  change. Root classes/method bodies cannot be hot-swapped by a file or live schema edit.
- Raise from a server system, world system and contribution. Report scope/name/phase
  without halting unrelated work or silently retrying in the same tick. Enforce registration/
  pending-change/cleanup limits and check shutdown with pending owned resources.
- Run two local Server instances/zones. Server systems execute once on each, not as an
  implicit cluster singleton. During root handoff, fence old root-contributed authority
  before activating its successor; read-only ghosts cannot run authoritative contributions.
  Recovery reconstructs registrations in declared order while persistent state comes
  from entities, not stale serialized scheduler objects.

### Entity behaviour acceptance

The canonical design is [Entity behaviours](Behaviours.md). These are planned focused
specs, not executed tests. Keep declaration, lifecycle, state dispatch and event ownership
in separate files; world-only fixtures must not load session/event/native modules.

- Compile two attachments with colliding method names and prove only explicit named
  delegation reaches each one; existing entity/component method precedence is unchanged.
  Reject duplicate names, wrong bases/roles, missing concrete semantic versions/components,
  foreign-schema requirements, unavailable observed fields, missing state-reaction overrides,
  non-boolean/client-visible initial-only enablement and mutable/executable/over-cap config.
- Derive an entity class, inherit attachment order and replace one inherited attachment
  explicitly. Preserve its position/role, append new attachments and reject implicit
  replacement, unknown/non-inherited replacement and incompatible requirements.
- Capture Server configuration, mutate original descriptor/config tables and verify no
  changed running composition. Reject supported-API edits after capture/freeze; two
  servers/worlds/entities using one declaration never share mutable behaviour instances.
- A name-only generic client receives state without behaviour code. A client with a required
  local presentation attachment fails binding before `Ready` if its received dependencies
  are missing. Hidden server-only fields/authority requirements are not downloaded.
  Wire schema alone cannot accept mismatched application/recovery behaviour descriptors.
- Trace fresh spawn as coherent state, entity hook, bind and activate in declaration
  order; teardown reverses attachment order before the terminal entity hook. Hooks that
  despawn, disable or transfer another attachment prevent stale activation. No getter
  constructs an instance, invokes a hook or advances time.
- Mirror entry, scope exit/re-entry, semantic disable/re-enable, role handoff, local world
  transfer, reset and shutdown create/revoke the exact expected activation owners.
  `getBehaviour`, cached action entry and late completion reject stale activations before
  cleanup returns. Owner counters never wrap or alias a new lifetime.
- Server ghosts/owner associations do not activate authority behaviour; presentation
  runs only in an explicitly composed view. In a listen server/offline presentation
  fixture, writes through presentation entity/world/derived handles fail while the
  separate authority binding remains writable. No grant or prediction is inferred.
- Inject bind/activate/deactivate/unbind errors and partial resource acquisition. Assert
  failed lookup status, bounded cleanup, diagnostics and unrelated attachment progress.
  No automatic per-tick bind retry occurs; required startup activation failure prevents
  readiness. Ordinary post-commit failure does not roll back entity creation/state.
- Abort staged spawn, despawn or enablement; no uncommitted lifecycle callback/listener
  escapes. One committed false-to-true-to-false staged sequence reconciles final eligibility
  only. Atomic delegated failure discards managed writes; instance/native/service effects
  are not falsely reported rolled back.
- Record a system trace with constructor and root `postSimulate` work. The single behaviour
  dispatcher runs last among constructor systems, before same-phase root/runtime work.
  Its client counterpart occupies `present`. No observers means no dispatcher; zero
  eligible instances means zero per-entity calls, not scans of dormant entities.
- Change several observed attributes repeatedly, then apply one coherent mirror update.
  Coalesce names/current revision, expose no intermediate transaction/packet state, and
  do not call a state reaction for initial installation or interpolation sampling alone.
  Unobserved changes schedule nothing. Callback-created and after-slot changes wait for
  the next invocation; budget deferral retains masks fairly without recursive dispatch.
  A preceding callback may commit newer values: notification snapshots do not claim to
  pin world state, and the change view reports the current coherent revision.
- In event-layer owner-handle specs, revoke an owner during a listener snapshot, including
  from failing teardown; later callbacks are skipped and registrations released without
  importing world classes. Separate composed fixtures verify explicit delegation, unchanged
  ordinary failure semantics and no implicit network subscription.
- Reconnect/scope re-entry never duplicates listeners/subscriptions, closes borrowed shared
  subscriptions, acknowledges durable processing from disposal, or recreates behaviour for
  a historical event about a dead entity. Injected services remain borrowed and unavailable
  services fail explicitly; multi-session views never share instances or activation tokens.
- Capture a partially elapsed simulation timer and restore/handoff it with a different
  process clock/local tick. Preserve remaining simulation ticks under the selected
  persistence profile, pause through downtime/the driving rule's disable, and do not replay rewards,
  operations, template spawns or earlier observations during reconstruction.
  Unrelated attachment disable does not pause it; incompatible fixed-tick duration requires
  migration or fails recovery rather than reinterpreting remaining counts.
- During cluster takeover fence old authority before successor activation. Delay native/
  service completions across handoff, world move, content reload and reused entity ids;
  validate all relevant generations/revisions. Native effects keep their actual
  transaction/fencing guarantees, not assumed exactly-once execution.
- For descriptor count/bytes, active bindings, observation masks, listeners, lifecycle
  depth, pending cleanup and work quotas test below, at and above each configured bound,
  plus aggregate saturation. Admission fails before managed mutation where capacity is
  needed; no live owner, admitted mask or durable cursor is silently evicted.
- Benchmark no attachments versus inactive, event-driven and bulk-system workloads with
  declared entity/active ratios. Measure allocations, dispatch p95/p99, retained bytes and
  unrelated tick progress; no per-entity tick loop or behaviour performance claim passes
  merely because a fixture produces correct state.

### Entity-backed environment acceptance

The canonical model is [Entity-backed environments](Maps.md), not a built-in map class.
These are planned tests, not evidence that an importer/physics integration already exists.
Keep ordinary entity/world tests available before Phase 13; put importer state-machine
cases in focused adapter specs with fake readers/resource backends, and real STI/native
cases in the optional LÖVE integration suite.

- Construct, tick, capture and replicate a low-level empty World without STI, assets, spatial or
  physics modules. There is no map parameter, implicit current-map identity or automatic
  map-change event. Add/remove an environment entity without changing the World id,
  session assignment or world-switch epoch.
- Instantiate two roots referencing one immutable content revision in one World, each with
  a door and item; also instantiate that content in a second World. Require distinct live
  identities and state. Open one door, damage one section and pick up one item; assert no
  other instance changes. Replacing/retiring one root leaves all unrelated entities intact.
- Verify decorative geometry creates no replicated row per tile. Stateful parts use declared
  attributes/operations; arbitrary edits to an STI table or native fixture are not accepted
  as persistent authoritative state. Unknown/duplicate content-local object ids fail
  preparation rather than alias two live members.
- A baseline/resync/reconnect adopts current doors/items without running factory spawning
  on a client. Restore a checkpoint with an open door and a removed-item tombstone; assert
  recovery preserves those states and creates no duplicate/template-reset members. Missing
  exact content revision fails affected readiness; no automatic newest-content fallback.
- Exercise all pre-commit interruption points: async read, parse, factory description,
  entity reservation, inactive native construction and commit revalidation. Inject failure,
  timeout, cancellation, changed root revision, transfer, authority loss and despawn.
  The old assembly remains active, no staged member ticks/collides/replicates, and reservations
  return to baseline after bounded cleanup. Late completions cannot attach to a reused handle.
- Duplicate prepare/activate requests within retained request lifetime return the same
  handle/outcome and activate once. After attempt expiry, reconcile the live revision before
  retry. Inject a post-commit hook/native/cleanup failure: retain committed logical state,
  report it and fence uncertain simulation; never report rollback or activate a second copy.
- Preserve member identities only for explicitly compatible reload mappings. Reject reload
  without a policy for live dependents/state. Detach or pick up an item before root
  retirement and assert the former registry entry cannot despawn it; entity removal and
  external native-object destruction produce explicit invalidation/failure, not silent
  shared-state edits.
- Supply fixture-specific limits for parse bytes, object/member counts, queued jobs,
  staged/native bytes, associations/tombstones, pinned revisions and commit work. For each,
  test one below, exactly at and one above. Saturate many roots together to exercise global
  caps as well as per-root bounds. Assert bounded cleanup and unrelated tick/packet progress
  while the reader, renderer or native backend is pending or failing. Reject a prepared
  plan that would exceed the non-yielding activation cap instead of looping over it at commit.
- Publish content for a hidden root and deny its asset request; dependency/content references
  cannot reveal the root or authorize downloads. Changing an unrelated environment does not
  resize interest/partition policy or pin all members in scope. Test large-root relevance
  through the selected neutral policy and bounded independently visible sections.
- Distinguish logical mirror readiness, verified bytes and resource/game readiness.
  Optional late content for a joined session must not mutate its pinned required bundle.
  A game-declared preparation deadline gates only affected input; forged readiness cannot
  bypass server collision/permissions. Scope exit/revision change cancels pending resources,
  while shared-session caches never confer another session's access/approval.
- Same-world environment/space movement does not switch a session's World. Cross-world
  movement validates current entity/anchor/joint closure and destination asset authorization;
  failed post-commit download cannot restore old-world access. A zone handoff/recovery adopts
  declared members and rebuilds resources rather than replaying initial spawning.
- In supported physics fixtures, terrain, a hinged/kinematic door and a character collide
  only in their explicitly selected space; transform parenting alone supplies no joint.
  A ship root in a containing space can anchor a separate interior space without cycles
  or implied cross-space contacts. Native replacement activates at most one representation;
  borrowed resources and unsupported shapes/joints cause explicit refusal, not destruction.
- Pin actual STI/Tiled/LÖVE versions and supported inert syntax in the real integration.
  Include two concurrent presenters of shared content, a headless authority path without STI,
  unsupported/executable content, missing dependencies and a blocking-only loader. Reject
  incompatible paths explicitly; never execute downloaded Lua or treat absent fixtures
  as successful integration tests.

### Multi-session connection acceptance

- Verify unchanged default `Authenticator` one-session behavior, aliases and events.
  A game subclass of `GroupAuthenticator` handles both multi-member requests and legacy
  single-session clients; test immediate, deferred, rejected, expired and cancelled
  single-request bridging, including identity adoption and one-shot decisions. Reject a
  group when the group authenticator, capability or configured limit is absent; never
  invoke a single-session authenticator repeatedly as a substitute.
- On an enabled server, assert two independently verified sessions use one connection and
  stable distinct slots.
- Make each group member fail in turn; assert no peer admission, published state, session
  adoption, rotated token or `peerJoined`. Exercise missing decisions, deferred failure,
  exception after acceptance, timeout, cancellation, duplicate completion and saturated
  capacity. External verifier side effects are not falsely reported rolled back.
- Test group-atomic adoption/replacement and session-specific join failures after successful
  group admission: completion reports per-session outcomes without removing joined siblings.
- Reject dynamic join/voluntary removal on an established group. Force-revoke one session
  and verify siblings remain active; slots are never reused and ambiguous facade access
  remains an error even when one member remains.
- In the same and different worlds, verify isolated mirrors, owned attributes, assets,
  grants, operations, subscriptions, viewports and state; forged, stale or cross-session
  slot/reference pairs never reach handlers. A world switch clears only that session.
- Inject loss and reordering in mixed session packets. Verify per-session ordering and
  reliable admission before packet ACK, aggregate/per-session quotas and fair progress.
  Drop the connection, resume the surviving group, and test lost acceptance responses,
  failed member/token, revoked member, and absence of partial rebound or duplicate sessions.
- Group redirects and cross-server failover fail explicitly until implemented; default
  single-session paths remain functional. Measure packet/bandwidth/work overhead and
  count one shared connection without counting its packets once per session.

### Game-defined session-state acceptance

- Configure different schemas in separate servers, plus a server with no class. Verify
  independent defaults, schema freeze/binding, invalid types, names, writes and capacity
  failures; clients cannot write records or mutate structured values through aliases.
- Verify immediate and deferred initializers, initial snapshots, missing decisions, invalid
  values, timeouts, errors, cancellation and late completions; resume never reruns an
  initializer or replaces a recovered record with defaults.
- With at least two sessions in different worlds, verify `owner`, explicit cross-world
  `all`, and `server` fields against actual manifests, payloads, views and notifications.
  An invisible record reveals no reference. No credentials or secret ids are serialized.
- Exercise initial snapshots concurrent with writes, per-observer revisions, loss,
  duplicates, reordering and late removal; converge without stale resurrection or
  unbounded retained masks. Saturate view, fan-out and snapshot limits and verify
  explicit failure or bounded resynchronization.
- Switch worlds, detach/resume, expire sessions and reuse connections; assert session
  values survive only within the stated lifetime, old references/handles become invalid,
  listeners are isolated, and world entity visibility is unchanged.
- Restart or redirect without a compatible recovered record and assert explicit failure,
  never default-valued success. Test any supported backup/fencing and actual recovery
  lag; `world:atomic` and durable handlers reject untracked session-state writes.

### Headless world-transition acceptance

- Without any renderer or listener, the default policy invalidates old mirrors and sets
  `client.world` to `nil` until the baseline and marked catch-up barrier are installed. Server
  entities retain identity/state; switching mirrors never invokes authoritative destruction.
  Freeze and crossfade intents require no graphics and cannot retain live old-world access.
- Verify started/progress/finished ordering, bounded coalescing, late registration through
  `worldTransition()`, terminal outcomes, listener errors and dispatch saturation. Check
  that callback failures neither block networking nor undo the authoritative move.
- Exercise cached, partial, concurrent and retransmitted asset chunks, approval waiting,
  large individual files, baseline bytes and entity counts. Counts match actual work,
  cached bytes are separate, percent is correct or `nil` for unknown totals, and 100% of
  one action never marks the transition ready prematurely.
- Fail and restart manifests and baselines; disconnect, resume, revoke and supersede switches.
  Verify attempt/revision changes, stale-event fencing, explicit failure, and no old-epoch
  inputs or partial destination mirrors. Unrelated clients and the update loop progress.
- For optional preload, verify destination authorization for metadata and every chunk,
  provisional expiry/revocation, asset approval and quarantine, revalidation before commit
  and rejection when capabilities are missing. Precommit failures preserve the old world;
  after commit, recovery stays in the destination and no precommit entities were exposed.

### Required asset acceptance

- With and without the optional module, test default and custom initial world selection,
  server-wide and selected-world bundles, and join/baseline ordering. Another world's
  catalog, names, hashes and chunks are never exposed, including forged requests and
  authorization changes while sends are queued.
- A locally recognized, fully validated candidate completes without a prompt; multiple
  suspicious items produce one bundle request. Test the narrow text default and an
  explicitly configured validator or trusted exact-content entry. Test absent listeners,
  rejection, deferral, deadlines, duplicate/late decisions and listener errors.
- Reconnect, resume, adoption, redirect and world switches recheck scope and policy.
  Invalidate approvals on bundle/policy/epoch changes; verify cache reuse never reuses a
  suspicious approval across unverified connections. Test explicit authenticated identity
  reuse and revocation, with no rollback of committed world transfers.
- Spoof extensions and types; reject malformed format candidates, digest/length mismatches,
  corrupt resumes, traversal/symlink escapes and unsupported validators or stores. Exercise
  optional and background requests to verify they cannot bypass consent.
- Exercise manifest, cache, quarantine, approval, validation and compression limits with
  slow peers and expansion bombs. Check bounded per-update work and progress by unrelated
  clients. A forged `Ready` never grants authority or bypasses server-side scope checks.

### Client and cluster endpoint isolation

- Start standalone with telemetry endpoints disabled: only the client socket is opened.
  An explicitly enabled scrape host opens a separate TCP listener. Start a networked cluster: distinct
  UDP sockets/ports, connection tables and protocol domains exist; a client packet cannot
  dispatch cluster handlers and a cluster packet cannot enter the client dispatcher.
- Reject duplicate port configuration, missing keyed cluster authenticator, disallowed
  wildcard bind and socket bind failure. A failed runtime join leaves the existing
  standalone client endpoint usable and closes only resources allocated for the join.
- Separate bind and advertised addresses in container/NAT fixtures. Cluster seeds and
  membership use cluster addresses; redirect/fallback payloads contain only explicit client
  addresses, never private cluster addresses or secrets.
- Reject forged or replayed cluster data after handshake; test secret rotation, packet loss,
  separate budgets and cluster-link failure while the public endpoint is still usable.
  In-process thread links use channels and do not open a cluster UDP socket.
- Deployment validation documents external tests for private IPv4/IPv6 reachability,
  firewall/security-group rules, and absence of public container port mappings; unit tests
  do not claim that a private IP or VM proves actual network isolation.

### Kubernetes provider acceptance

- Against fake paginated/watch APIs, discover Pods by exact direct-controller UID, including
  ReplicaSet, StatefulSet, DaemonSet and an allowed custom owner. Deployment scope traverses
  Pod -> ReplicaSet -> Deployment UIDs across a rollout. Reject unrelated matching labels,
  same-name/new-UID owners, missing/ambiguous owners, unsupported scopes and cross-namespace
  assumptions. Preserve separate list/watch versions; resync after `410`, cancellation,
  cache overflow, owner deletion/recreation and owner-read or API/RBAC failure without
  treating partial lists as membership. Restrict resource resolution to configured mappings.
- Exercise new, terminating, unready, replaced and dual-stack Pods; an unready joiner must
  be discoverable without becoming client-ready. Discovery deletion or API loss cannot
  create a new cluster, grant a slot or bypass durable membership and fencing.
- Use signed test tokens and trusted test keys to reject wrong issuer/audience, expired or
  not-yet-valid tokens, forbidden algorithms, malformed/oversize JWTs, missing Pod binding,
  unauthorized ServiceAccounts and certificate/candidate/Pod UID mismatches. Verify no token
  is sent until the peer certificate and owner-scope identity are independently authorized.
- Exercise JWK rotation, unknown `kid` storms, stale-key cutoff, TLS/issuer/JWKS-origin
  failures, no credential forwarding on redirects, projected token rotation and certificate
  expiry. A deleted Pod token can remain valid offline until expiry; TokenReview mode must
  reject it when the API reports deletion, validate returned audience, and fail closed on
  required review failure. Never log credentials.
- Verify separate client/cluster sockets, encrypted authenticated cluster datagrams and
  replay rejection, including oversized-token bounded post-cookie framing. Test quorum
  loss, graceful termination, abrupt kill, replica catch-up and stale-owner fencing using
  the common control backend. An authorized disposable Kubernetes integration test must
  cover the supported workload types; it supplements deterministic tests.

### Negotiated wire profile and ordering

- Check schema-derived maximum ids and reserved values for message types, classes and
  streams; separately check configured net-id, generation, world-binding, packet, message
  and fragment lifetime maxima. Test zero-based count versus maximum-id boundaries, sparse
  ids, widths at 8/16/32/48 bits, `2^48 - 1`, overflows and incompatible peer capabilities.
  At 32/33 streams, 256/257, 4096/4097 and each implementation maximum, assert the
  smallest compatible width and explicit failure if either peer's limit is too low.
  Four thousand distinct application names plus control select 12 bits when permitted;
  verify every id is unique. With no pool, 4,095 names plus control fit the default
  4,096 limit, while 4,096 names plus control fail; pool slots count against that limit.
- Golden-test little-endian/LSB-first delivery headers for both codec backends, including
  stream 3 and a 16-bit sequence `0x1234`: `83 46 02` at 5 stream bits and `03 40 23 01`
  at 12. Test wider sequence fields, full headers and no-ack flags, exact offsets and
  encoded lengths: the documented illustrative packet has 22 bytes overhead excluding frames.
  Reject nonzero padding, out-of-range/undeclared ids, malformed slot ranges, unsupported
  sealers, inconsistent counts, truncated vectors and echoes before allocation.
- Interleave connections with different token lengths, kind/flag widths, ack bitmaps, message
  ids and counters on one socket. Verify envelope bytes `0D`, `1D`, `5D`, `9D`, `DD`.
  Unknown tokens are dropped; authenticated mode rejects wrong-profile and stale-token
  packets without dispatch. Test duplicate/reordered handshake packets, delayed data
  before accept, accepted data immediately afterward, unsupported versions and malicious
  unvalidated offers while enforcing the per-datagram anti-amplification and work budgets.
- Exercise a maximum-size canonical bootstrap offer/selection/echo and bounded credentials
  under the 1200-byte bootstrap ceiling. Reject infeasible MTU/fragment profiles and
  fragment count/index boundaries, including a path-MTU decrease to and below the negotiated
  minimum. Check that unauthenticated input never triggers unbounded search or allocation.
- Under loss/reordering, interleave different ordered message types sharing a name and
  verify one send order; distinct names make independent progress. Test both directions,
  `sequenced` latest-wins separately from `ordered`, reliable-unordered IDs independently,
  and intentional entity-pool collisions. Exhaust a window without silently losing a
  reliable message or acknowledging a packet whose reliable frames could not be retained.
- Vary complete profiles across simultaneous peers and reconnects using the same cached
  manifest: generated headers, entity references and codec caches must follow each
  connection. Reject a cached or received mapping with the wrong hash, duplicate id/name,
  dangling binding, capacity mismatch or stale profile. Verify digest equality across
  equivalent state encoded under different wire profiles. Test cookie echo tampering and
  authenticated transcript downgrade rejection; checksum-only mode cannot prove this.
- Flood valid and invalid stream ids and activate many streams across peers. Assert bounded
  lazy allocations, peer/global caps, preserved sequence state after idle, explicit
  saturation behavior, and control-budget availability. Exhaust packet, ordered, sequenced,
  reliable-unordered and block counters separately; reserve drain/reconnect capacity and
  never wrap, drop an admitted ordered id or acknowledge a missing reliable frame. Test
  net-id generation retirement and optional world-reference binding/ack/exhaustion. Test
  runtime limit failures and reconnect with a changed schema; no truncation, aliasing or
  live profile switch is allowed.

### Convergence property

The central replication property, stated so it can be tested:

> Given a fixed scope, available capacity and a seeded network that resumes delivery within
> a declared recovery bound, once the server stops changing state, every client's mirror
> converges to the state allowed for its audience within a stated test deadline. Arbitrary
> indefinite loss or overload cannot have a finite convergence guarantee.

### Architecture checks

`LayerDependencies_spec.lua` parses `require` calls in `src/statesync/` and fails when a
module requires something its layer may not; see the table in
[Architecture](Architecture.md#dependency-graph). The same spec checks that:

- `love` appears only under `adapter/`;
- `socket` appears only in the UDP transport, OTLP exporter and Prometheus HTTP adapter;
- `ffi` appears only under `codec/backend/`;
- `cluster/`, `transfer/`, `traversal/`, `spatial/`, `prediction/`, `persistence/`, `durability/`, and `adapter/` are not
  required by any core layer;
- `adapter/kubernetes/` is never required by standalone, core, or common cluster code;
- `event/` has no dependency on `world/`, entity lifecycle, or entity net ids;
- no source file under `src/` names demo concepts such as `Player`.
- World construction/state has no map field, map loader or tile-format dependency. Concrete
  gameplay classes remain in game/demo/spec fixtures; only the documented class-only
  `integration/sti/` preset supplies bundled STI root classes. Lower core layers never
  require that preset or parser/native adapters, and default provisioning imports no STI runtime.

## Integration risk-resolution acceptance

The [R001-R100 register](RiskResolutionPlan.md) is the authoritative per-risk checklist.
Every implementation entry records its disposition, canonical contract, owning phase,
named fixture/command, measured result and exact dependency/platform versions. A retained
tradeoff still needs its limit/rejection test; unsupported capabilities need startup/
admission negatives. A mock proves its state-machine case only, never provider durability,
cross-process fencing, power-loss behaviour or native maximum-unit cost.

The six specification gaps have these mandatory targeted checks:

| Risk | Required evidence |
| --- | --- |
| R023 | ACK a fragment, delay its siblings beyond expiry and verify connection failure before reclamation. Under completion/loss/reordering, retain the logical parent until every fragment is ACKed and admit it once. |
| R027 | Omit binding options in every build profile and reject missing/incompatible required bindings atomically. Lenient succeeds only when explicitly selected for development. |
| R029 | Compare both codec backends at finite extremes, signed zero, non-finite inputs and nonzero padding. Normalize negative zero on write; reject its noncanonical encoding on read. |
| R032 | Run positive-weight byte-deficit service with mixed maximum-sized coherent units and verify declared progress deadlines under feasible service. Reject zero weights/unserviceable units; overload exposes age rather than claiming bounded convergence. |
| R037 | Delay owner/policy metadata on an eligible serving ghost, race its cached private delta with revocation, then partition/abort/recover. No new private exposure passes stale authorization or a committed privacy floor. |
| R058 | Change an unrelated slot's global view and accept unchanged valid authority; reject stale admission/slot grants. Retained historical receipt/outbox proofs finish only their committed obligations, not new mutations. |

Combined fixtures supplement, not replace, each risk's acceptance:

| Case | Integration workload and faults | Required outcome |
| --- | --- | --- |
| X01 | Compose all selected modules/providers, share them across owners/states, hit aggregate limits and inject cancellation/retry storms (R001-R020). | One lifecycle driver, inherited deadline/attempt budget, finite queues/copies/quarantine and explicit unsupported-profile refusal. |
| X02 | Negotiate maximal schema/profile widths, exhaust counters, change path MTU and mix ordered streams during reassembly pressure (R021-R030). | Deterministic bounded solver, reserved drain capacity, no parent loss/partial bind/noncanonical decode or impossible admitted profile. |
| X03 | Fill observer capacity with references/coherent groups while moving entities and narrowing owner/policy visibility (R031-R040). | Feasible dependency closure, bounded baseline staging, conditional fair service and no privacy widening from stale caches/ghosts. |
| X04 | Interrupt prepared/apply/storage/compaction boundaries; restart a client with pending requests and external effects (R041-R050). | Stable request identity, no forced unlock/false rollback, joint safe retention and explicit recipient unknown/reconciliation outcomes. |
| X05 | Stall main loops, isolate minority/backup links, alter unrelated views and recover only independently complete cuts (R051-R060). | Proven effective fencing, separate data eligibility, per-message authority and conservative parking without mixed-cut repair. |
| X06 | Lose a real physical domain at peak load, roll compatibility, rotate credentials and recover sessions/disaster histories (R061-R070). | Measured recovery headroom/cut age, no accidental bootstrap/mixed-schema readiness or inferred session authority. |
| X07 | Prepare STI descriptors, replace members/resources and interrupt large native/behaviour/root activation (R071-R080). | No remote code, stale-handle use, repeated creation edges or unbounded activation; explicit postcommit repair and affinity limits. |
| X08 | Exercise protected admission, stale identity adoption, grouped-session refusal, NAT changes and asset retention/native complexity (R081-R090). | Qualification-specific support, one-shot identity checks, purpose/capacity refusal, bounded connectivity failure and truthful readiness. |
| X09 | Configure/no-configure logging, emit safe/unsafe strings, overload shared sites, fail all routes and force partial writes (R091-R097). | One default/frozen format, bounded mandatory metadata and encoded work, no secret capture, recursive fallback or broad duplicate replay. |
| X10 | Churn detail owners through the backend retention horizon while freezing one owner and replacing worker generations (R098-R099). | Historical-series budget holds; shared-clock age/unavailability exposes stale snapshots despite HTTP success. |
| X11 | Run recovery/view baselines/transactions/assets/logging together with mutation, slow providers and independent observation (R004-R006/R011/R015/R033/R062/R087/R092/R100). | Full combined Lua/native/RSS/GC/update peaks remain within the declared admission envelope; individual mock passes are insufficient. |
| X12 | Recheck every supported profile and every negative capability against R001-R100 plus unchanged audit/C/L scenarios (R007/R008/R100). | No missing traceability, inferred provider proof or claim that scenario counts equal release evidence. |

Before any fixture, commit numeric memory/work/latency/age/retention thresholds and exact
workload/fault assumptions to its support-profile record. Test each boundary, one below/
above, and interruptions at every transition. Store actual results separately from targets;
repeat qualification when implementation/runtime/provider/platform/limits change.

The first release gate is an end-to-end standalone path, including malformed input,
reconnect, strict binding, views and teardown. Protected remote, persistence, native content,
cluster and external telemetry profiles remain unavailable until their own actual-provider
evidence and the applicable combined cases pass. C01-C40 and L01-L20 keep their identities.

## Benchmarks

`bench/` is separate from the suite and is run on demand; see
[Performance](Performance.md#measuring). Benchmark results are recorded in the performance
document when they change a budget.

## Demo

The demos have independent applications under `demo/`. Their smoke suite runs the
in-memory and threaded examples, verifies the client fails without a server, then starts
the client before the standalone UDP server and checks that they exchanged packets.
The ten-player case also checks all ten independent clients observe all ten players
moving, verifies startup without a server fails, and reconnects the clients. The UDP
tests require ports `22122` and `22123` to be free.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\demo-smoke.ps1
```

## Definition of done for a change

1. Focused specs for the changed behavior, including its failure paths.
2. A fuzz or property case for anything that parses network input.
3. The full local suite passes; affected real-service suites pass when their feature phase
   requires them. Report any unavailable suite explicitly.
4. LuaDoc is complete for every touched file, and the relevant document is updated.
5. For hot-path changes, the allocation spec passes and the affected benchmark is re-run.
6. For work originating from the 200-item audit, update that item's disposition and cite
   the owning contract plus its spec, benchmark, or explicit non-executable rationale. A
   group-level reference is not enough to close an individual item.
7. For numeric claims, test the exact boundary, one below, and one above; for lifecycle
   claims, inject interruption at every transition and assert one terminal outcome and
   bounded retained state.
8. For the 100-risk pass, update the individual R entry's evidence/status and run applicable
   combined cases above. Documentation-only reconciliation is not runtime closure.

The audit checklist is not itself a test suite. Until source and specs exist, its status is
**design specified** only. An item becomes **implemented and verified** only after its
focused evidence runs in the project harness; an unavailable external suite remains
**not run**, not passing.
