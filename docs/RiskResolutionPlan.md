# Resolution plan for the 100 integration risks

> **Status: decisions and acceptance plan; implementation pending.** R001-R100 preserve
> the order of the subsequent 100-risk review. They do not replace the original
> [200-item audit](../IMPROVEMENT_AUDIT.md) or assert passing runtime tests.

## Executive decisions

Keep the map-free World, constructor-fixed class/world registry, extensible empty STI
root, separate server/world systems, fixed behaviours, conservative cluster recovery and
one library-wide logging format. Resolve risks by strengthening their boundaries, not by
adding another engine, weakening fencing or making optional services mandatory.

The six review gaps have decisions: acknowledged fragments cannot expire inside a live
connection; binding defaults to strict in every build; wire numerics are finite with no
non-finite opt-in; fairness uses positive-weight byte deficit service with conditional
progress; privacy changes use revision-bound exposure gates; authority checks distinguish
message families instead of rejecting every older global view.

### Supported profiles and provider selection

The first integration checkpoint is the standalone vertical slice, not the endpoint of the
approved full-library implementation programme. The unprotected development
profile accepts only explicit in-memory/loopback use. Protected remote standalone,
durability, cluster, native transfer/import and external telemetry profiles are separate
capability selections, not promises made by enabling a module.

Choose **qualified host-injected providers**, not a new bundled consensus, cryptographic
protocol, blocking filesystem wrapper or guessed portable backend. A provider qualification
record pins its implementation/version, platform/runtime, genuinely asynchronous operations,
failure model, resource limits, cancellation/ownership semantics and conformance evidence.
An unqualified combination is unsupported and fails admission/startup; it cannot ship under
an experimental flag claiming the missing safety property. Reviewed established libraries
and proven consensus services are integrated through their supported interfaces, never
reimplemented to close a schedule gap. This is a decided deployment boundary, not a request
for the game developer to choose weaker guarantees.

The maintainer publishes a finite supported-combination manifest with each release. Initial
support excludes mixed-schema cluster rollout, grouped cross-server session recovery,
cross-space collision coupling, native-physics durability, remote executable/Lua-format
content imports and arbitrary resumable large uploads. Future support requires its named contract and
evidence; unsupported combinations remain explicitly rejected.

### Ownership and evidence rules

The maintainer owns all library decisions and release gates. Game integration owners supply
bounded handlers, identity semantics, resource descriptors and idempotent business effects;
deployment operators own physical placement, external services and disaster fencing. Those
responsibilities never let the library advertise an unqualified capability as safe.

Every acceptance below is planned. Its eventual evidence record includes risk id, supported
profile, application/schema revision, provider/runtime/OS versions, exact limits, seed or
fixture, positive and failure outcomes, resource high-water marks and relevant percentiles.
Use `not run`, `failed`, `passed` and `unsupported` distinctly. Documentation reconciliation
does not convert a validation obligation into evidence.

| Area | Risk ids | Owning implementation gate |
| --- | --- | --- |
| Architecture and delivery | R001-R010 | Phases 0-3; recheck every enabled feature |
| Runtime resources and lifecycle | R011-R020 | Phases 1-8; provider/worker gates |
| Protocol and schema | R021-R030 | Phases 1-3 and connection conformance |
| Replication and exposure | R031-R040 | Phases 4a-8; phase 14 clustered exposure |
| Transactions and durability | R041-R050 | Phases 5a, 8a and 16a |
| Cluster safety and recovery | R051-R060 | Phases 14-16a |
| Placement and operations | R061-R070 | Phases 14-17 and deployment qualification |
| Game/native integration | R071-R080 | Phases 5-6 and 9-13; phase 16 recovery |
| Sessions, assets and network boundary | R081-R090 | Phases 2-10 and selected integrations |
| Observability and verification | R091-R100 | Phase 1 roles, phase 8 diagnostics, phase 11 adapters; every release |

## Architecture and delivery

### R001 - Specification is not demonstrated reliability

**Disposition / gate:** Mitigate through evidence; phases 0-8 before standalone release.

**Decision:** Keep design, implementation and verified-support status separate. The first
deliverable is a working authenticated-as-configured session/entity/baseline/delta path,
including failed startup, disconnect and bounded shutdown. No feature checklist or design
closure is release evidence.

**Acceptance:** Run one complete lifecycle with injected failure at each boundary; retain
the results and exact profile. Absent runners/providers report not run, never passed.

**Canonical:** [Overview](Overview.md), [Testing](Testing.md).

### R002 - Scope creates a long coupled critical path

**Disposition / gate:** Accept limited scope; roadmap gates B-D first.

**Decision:** Freeze the standalone vertical-slice scope before optional integration work.
Parallel optional development cannot introduce required imports, startup services or new
release promises into that slice. Defer a feature that cannot satisfy its prerequisites
rather than merging a partial implementation behind a safety bypass.

**Acceptance:** Start the minimal package without STI, physics, exporters, stores or cluster
services; dependency and package tests prove none loads implicitly.

**Canonical:** [Roadmap](Roadmap.md), [Architecture](Architecture.md).

### R003 - Portable asynchronous providers may be unavailable

**Disposition / gate:** Capability-gate; first provider use.

**Decision:** Support only qualified genuinely asynchronous operations on the selected host.
The portable fallback is explicit unsupported capability, not blocking I/O in a worker.
Publish operation-level capability coverage, including open, resolve, flush, rotate and
close, so one asynchronous method cannot qualify an otherwise blocking provider.

**Acceptance:** Stall each backend operation independently and verify owner updates progress,
deadlines are visible and unsupported setup fails before listener/gameplay readiness.

**Canonical:** [Non-blocking execution](NonBlocking.md).

### R004 - Full-world replication has a scaling ceiling

**Disposition / gate:** Accept topology; measured gate before phase 14.

**Decision:** Retain universal game-server coverage. Admission uses the complete all-world
dataset and approximately N-1 remote deliveries per change, with backup and catch-up costs
counted separately. Adding a server is refused if coverage cannot fit; partial coverage is
not an automatic scalability mode.

**Acceptance:** Sweep server count, dataset and change rate; publish the largest tested
envelope and reject the first configuration beyond the declared limits.

**Canonical:** [Cluster](Cluster.md), [Performance](Performance.md).

### R005 - Per-observer state can dominate entity storage

**Disposition / gate:** Mitigate through accounting; phases 6-8.

**Decision:** Reserve view, attribute-version, sent-record, interpolation and scope-churn
memory per admitted observer as well as entity-store memory. Release retired view state only
after its reliability/reference obligations permit it. Client count and entity count alone
are not a complete capacity model.

**Acceptance:** Vary observers, attributes, loss and scope churn independently; assert peak
retained bytes and complete reclamation after the defined barriers.

**Canonical:** [Replication](Replication.md), [Performance](Performance.md).

### R006 - Hot-path targets may fail in integrated execution

**Disposition / gate:** Validate rather than promise; phases 1-8.

**Decision:** Preserve allocation-free hot-path goals, but measure whole owner updates with
mandatory diagnostics and lifetime checks. Distinguish cold construction, steady state,
Lua allocation, native memory and GC pauses. A faster isolated codec cannot excuse a slower
or allocating complete frame.

**Acceptance:** Publish cold/warm p50/p95/p99, outliers, allocation and retained/native-memory
results against a pinned fixture; reject regressions or explicitly revise the target.

**Canonical:** [Performance](Performance.md).

### R007 - Cross-document contracts can drift

**Disposition / gate:** Mitigate continuously; phase 0 documentation tooling.

**Decision:** Each behaviour has one canonical feature owner. This register records the
decision and acceptance, while dependent documents summarize and link to that owner.
Changes update callers/examples, capability status and scenario expectations together.
Preserve original audit, recovery and logging identifiers.

**Acceptance:** Check links, anchors, tables, fences, R001-R100 coverage, audit 1-200 closure,
C01-C40 and L01-L20; review semantic contradictions in addition to structural checks.

**Canonical:** [Contributor guide](Contributing.md), [Testing](Testing.md).

### R008 - Independently valid features can form unsupported combinations

**Disposition / gate:** Reject unsupported combinations; composition-root startup.

**Decision:** Validate the selected capability graph, not a collection of module-presence
booleans. Native physics with protected state, grouped failover and mixed-schema membership
remain unsupported until their combined gates pass. Limits, lifecycle and provider versions
belong to the same support profile.

**Acceptance:** Enumerate supported combinations plus negative neighboring cases; every
unsupported graph fails before gameplay activation, without silently dropping a feature.

**Canonical:** [Architecture](Architecture.md), [Roadmap](Roadmap.md).

### R009 - Separate transform implementations can diverge

**Disposition / gate:** Accept separate modules; phase 9 conformance.

**Decision:** Keep the libraries independent. Publish neutral golden cases for units, angle
direction, parent composition, inversion and invalidation; adapters perform explicit
conversion. Shared class names do not establish ABI or semantic compatibility, and a
future shared module requires a separately justified ownership/versioning change.

**Acceptance:** Run the same nested/static/moving-frame vectors against each supported
adapter and reject unsupported scale/shear conversion.

**Canonical:** [Transforms](Transforms.md).

### R010 - Class-only extension contracts increase integration burden

**Disposition / gate:** Retain class model; phase 1 and every extension.

**Decision:** Keep small single-purpose role bases and supply minimal reference subclasses
with admission, update, completion, cancellation and ownership examples. Do not require
irrelevant methods or allow function callbacks as an undocumented shortcut.

**Acceptance:** A small host integration implements only its selected role, passes the
shared role-conformance suite and tears down correctly after partial construction failure.

**Canonical:** [Object model](ObjectModel.md).

## Runtime resources and lifecycle

### R011 - Local bounds do not prove a global memory bound

**Disposition / gate:** Mitigate with hierarchical reservations; phases 1-8.

**Decision:** Charge every retained allocation to owner and host/process budgets before
admission, including native allocations, copies, encoded buffers, quarantines and borrowed
provider work attributable to the library. Shared backing storage is charged once; each
delivery/reference still has metadata cost. Conservative estimates include overhead.

**Acceptance:** Saturate several subsystems simultaneously, assert both local/global limits
and verify rollback of all precommit reservations on rejection.

**Canonical:** [Non-blocking execution](NonBlocking.md), [Buffering](Buffering.md).

### R012 - One expensive callback cannot be preempted

**Disposition / gate:** Accept cooperative execution; qualify extension work units.

**Decision:** Bound the largest indivisible callback/input unit before admission. Measure
after control returns; reject oversized supported inputs and stop admitting work from a
repeatedly nonconforming extension under its failure policy. Do not claim hard real-time
preemption or retry a callback merely because it exceeded a duration target.

**Acceptance:** Exercise maximum-size units and deliberately slow callbacks; record overrun,
preserve committed outcomes and continue unrelated work when control returns.

**Canonical:** [Non-blocking execution](NonBlocking.md), [DDoS protection](DDoSProtection.md).

### R013 - Critical traffic can starve behind shared budgets

**Disposition / gate:** Mitigate with bounded weighted service; phases 2-8.

**Decision:** Reserve finite control/recovery service after verification, then use weighted
deficit scheduling for admitted peer/classes. Validate that one maximum admissible unit
fits its burst/work allowance. Export oldest eligible age and saturation; no fairness
promise applies before receipt or when the declared service assumptions fail.

**Acceptance:** Mix saturated control, gameplay, bulk and join traffic; prove conditional
progress and explicit degradation without unbounded queues.

**Canonical:** [Buffering](Buffering.md), [DDoS protection](DDoSProtection.md).

### R014 - Cancellation can strand quarantined resources

**Disposition / gate:** Accept finite quarantine; provider/worker qualification.

**Decision:** Revoke completion eligibility immediately, but retain ownership/accounting
until actual termination is proved. A full quarantine refuses restart/new work and reports
process-replacement-required when the provider cannot reclaim safely. Cancellation does
not imply native execution stopped or permit reusing its buffers.

**Acceptance:** Deliver completions after cancel/timeout/disposal; verify no side effects,
no resource reuse, bounded quarantine and an explicit exhausted-state outcome.

**Canonical:** [Non-blocking execution](NonBlocking.md), [Threading](Threading.md).

### R015 - Consistent captures amplify concurrent-write memory

**Disposition / gate:** Bound and fail capture safely; phases 5-8a.

**Decision:** Reserve pinned-version/copy-on-write capacity and cap capture age/work.
Exhaustion cancels the uncommitted capture and releases its versions, never mixes revisions
or blocks ordinary mutation indefinitely. Recovery health reports age of the last usable
cut, not merely that a capture job exists.

**Acceptance:** Mutate all captured columns during a slow capture; demonstrate successful
coherent completion or explicit bounded failure and full version reclamation.

**Canonical:** [Resilience](Resilience.md), [Performance](Performance.md).

### R016 - Worker handoff can move costs onto the owner

**Disposition / gate:** Measure total handoff; phase 17 worker support.

**Decision:** Charge input capture, serialization, channel copies, result installation and
native/backend buffers to the originating job. Workers never share live tables/pointers
or touch gameplay objects. Queue admission and actual socket/storage completion remain
separate outcomes.

**Acceptance:** Benchmark total owner plus worker work with stalled consumers and failed
sends; compare against the non-worker baseline and assert all copy/queue bounds.

**Canonical:** [Threading](Threading.md), [Performance](Performance.md).

### R017 - Simulation timers diverge from real deadlines

**Disposition / gate:** Accept distinct clocks; phases 4-8 and cluster qualification.

**Decision:** Behaviour gameplay timers use remaining fixed simulation ticks and pause
when simulation does. Authentication, queues, session expiry and authority use guarded
monotonic deadlines. Dropped catch-up is reported, not converted into extra simulation or
lease extension; real-time game deadlines require an explicit game service.

**Acceptance:** Repeated stalls/drop events preserve tick-timer progress while real
deadlines expire; resume revalidates authority before any queued gameplay execution.

**Canonical:** [Session](Session.md), [Behaviours](Behaviours.md).

### R018 - Nested retries can multiply outage work

**Disposition / gate:** Share workflow budgets; all asynchronous features.

**Decision:** One workflow owns its deadline, admission reservation and bounded attempt
budget. Inner retries consume that budget and never reset the outer deadline; packet
retransmission has its own existing bound but still consumes global work/bytes.
Reconnection does not create a new business request identity.

**Acceptance:** Fail every nested stage repeatedly and assert bounded total attempts,
bytes, elapsed workflow time and retained unknown durable outcomes.

**Canonical:** [Non-blocking execution](NonBlocking.md), [Session](Session.md).

### R019 - Shared providers can be double-pumped or prematurely closed

**Disposition / gate:** Enforce one lifecycle owner; composition-root integration.

**Decision:** Capture borrowed/owned status at construction and register one update driver
per shared provider. Borrower shutdown never closes the provider; owned teardown follows
producer drain and reports unresolved work. Reject conflicting ownership or driver
registration rather than relying on call order.

**Acceptance:** Two servers share telemetry/store services; dispose each in both orders,
detect conflicting pumping and verify the survivor remains functional.

**Canonical:** [Architecture](Architecture.md), [Telemetry](Telemetry.md).

### R020 - Admission can be confused with terminal success

**Disposition / gate:** Retain two-stage API; phases 1-4 documentation/conformance.

**Decision:** Admission `.ok` never changes readiness, exposes a listener/world, or proves
persistence. Handles provide the only terminal result; observers run through owner updates,
not inline. Examples show both stages and disposal of retained terminal results.

**Acceptance:** Accept then fail startup/write/activation; assert no premature ready event,
one terminal notification and bounded handle/result retention through disposal.

**Canonical:** [Non-blocking execution](NonBlocking.md), [Session](Session.md).

## Protocol and schema

### R021 - Profile negotiation is a coupled constraint problem

**Disposition / gate:** Implement one deterministic solver; phases 2-3.

**Decision:** Freeze security policy first; choose the largest permitted common datagram
ceiling and smallest supported widths satisfying independent maxima. Derive fragment
index/count widths by monotone recomputation at the negotiated minimum path size. A
bounded fixed point either yields the canonical profile or explicit failure; no exhaustive
width cross-product or silent semantic reduction.

**Acceptance:** Golden asymmetric offers select identical profiles; test every width,
alignment, tag/header, minimum-payload and fragment-boundary case plus infeasibility.

**Canonical:** [Packet layer](PacketLayer.md).

### R022 - Nonwrapping counters force reconnection

**Disposition / gate:** Accept finite lifetimes; phase 2.

**Decision:** Compute proactive drain thresholds from configured worst-case outstanding
work/control/retry capacity, not a guessed percentage of sequence space. Refuse admission
before the reserve is consumed and expose remaining capacity. Reconnect starts fresh
transport counters while retaining only eligible session/request semantics.

**Acceptance:** Exhaust every counter namespace independently with pending reliable work;
verify no wrap/reuse, no false delivery and successful supported session reconciliation.

**Canonical:** [Packet layer](PacketLayer.md), [Session](Session.md).

### R023 - Fragment acknowledgement and expiry need one retention contract

**Disposition / gate:** Resolve gap by retention-or-disconnect; phase 2.

**Decision:** A fragment ACK transfers bounded retention responsibility to the receiver.
Acknowledged fragments remain until complete-message admission or connection failure.
An incomplete block deadline fails the connection before releasing retained fragments.
The sender retains the logical parent until all its fragments are ACKed; partial packets
never release that parent.

**Acceptance:** ACK some fragments, lose others, expire either side and reconnect; assert
no live-connection discard, duplicate parent dispatch, skipped ordered gap or false success.

**Canonical:** [Packet layer](PacketLayer.md).

### R024 - Packet admission couples reliable streams

**Disposition / gate:** Accept packet ACK atomicity; mitigate composition in phase 2.

**Decision:** Keep all-new-reliable-frames-or-no-ACK admission. Bound mixed-stream/session
packing and separate latency-sensitive control from pressure-prone bulk batches. Once
peer pressure is known, schedule smaller compatible packets; do not partially acknowledge
or evict already accepted frames to create capacity.

**Acceptance:** Saturate one session/stream in a mixed packet; verify correct ACK bits,
deduplicated retries and conditional progress for independently serviceable traffic.

**Canonical:** [Packet layer](PacketLayer.md), [Buffering](Buffering.md).

### R025 - Lengthless records enlarge decode failure scope

**Disposition / gate:** Retain framing tradeoff; phases 2-8.

**Decision:** Reject the unreadable remainder with bounded counters, never guess a record
boundary. Count resulting repair work against resync budgets and keep low-rate release
state audits enabled. Reliable delivery outcomes remain distinct from successful decode;
protocol faults cannot manufacture handler success.

**Acceptance:** Corrupt each record position, including an otherwise idle final entity;
prove bounded processing and eventual repair or explicit terminal connection failure.

**Canonical:** [Operations](Operations.md), [Replication](Replication.md), [Resilience](Resilience.md).

### R026 - Wire compatibility is not semantic compatibility

**Disposition / gate:** Require application compatibility; phases 3 and 14.

**Decision:** The game declares an application compatibility revision covering handlers,
behaviour configuration, mappings, tick rules and supported recovery interpretation.
Exact cluster schema and application compatibility are both required. A matching layout
does not authorize mixed application artifacts or downloaded implementation code.

**Acceptance:** Identical wire layouts with incompatible application revisions refuse
cluster admission/recovery; client-required semantic capabilities fail binding explicitly.

**Canonical:** [Schema](Schema.md), [Behaviours](Behaviours.md).

### R027 - Production binding default is undecided

**Disposition / gate:** Resolve now; phase 3.

**Decision:** Strict binding is the default in every build, avoiding unreliable release
autodetection. Lenient binding is an explicit development choice with visible degraded
bind reports; it never bypasses protocol, custom-codec, spatial or privacy requirements.
Zero optional event listeners remain valid, not a strict-binding error.

**Acceptance:** Default clients fail missing required counterparts atomically; explicitly
lenient development fixtures obtain only the documented generic/drop behaviour.

**Canonical:** [Schema](Schema.md), [Session](Session.md).

### R028 - Encoding caches depend on live reference mappings

**Disposition / gate:** Separate plan and byte caches; phases 1-6.

**Decision:** Immutable codec plans key by schema/type plus complete profile. Reusable
encoded payloads additionally require identical reference-binding identity/generation and
audience/exposure revision; otherwise encode per recipient. Connection-local identifiers
never enter profile-independent authoritative state representations.

**Acceptance:** Two peers with identical profiles but permuted entity mappings decode the
same logical targets; reconnect/reference changes cannot reuse old bound bytes.

**Canonical:** [Codec](Codec.md), [Operations](Operations.md).

### R029 - Non-finite opt-in contradicts numeric safety

**Disposition / gate:** Resolve by exclusion; phase 1.

**Decision:** Initial built-in numeric wire types reject NaN and infinities on write/read,
without an opt-in. Writers normalize negative zero to positive zero; readers reject its
noncanonical negative-zero representation. Nonzero alignment padding is invalid. Any
future opaque special-number type needs a separate data-only contract.

**Acceptance:** Cross-backend vectors cover finite extremes, signed zero, non-finite values,
padding and quantization ties; every accepted byte string round-trips canonically.
Native readers inspect integer exponent/significand bits before exposing an FFI number
to Lua; post-cast NaN checks cannot safely classify every LuaJIT NaN payload/tag pattern.

**Canonical:** [Codec](Codec.md), [Security](Security.md).

### R030 - Custom codecs can violate declared contracts

**Disposition / gate:** Qualify extension implementations; phase 1/3 freeze.

**Decision:** Require finite wire, decoded-storage and work bounds plus read/write/skip
conformance. Supported custom implementations are preinstalled and qualification-tested;
a peer declaration cannot make arbitrary code trusted. Invalid declarations fail freeze,
and runtime extension faults produce classified failure without continuing corrupted decode.

**Acceptance:** Test truncation at every byte/bit boundary, maximum containers, malformed
inputs, trailing data, skip/read agreement and allocation/work ceilings.

**Canonical:** [Codec](Codec.md), [Object model](ObjectModel.md).

## Replication, exposure and lifecycle

### R031 - Dependency closure exceeds scope or privacy capacity

**Disposition / gate:** Withhold/refuse the whole required view; phase 6.

**Decision:** Authorize and reserve dependency closure before exposing a holder, including
owner/control pins. Decorative assembly references are not dependencies by default.
Capacity cannot widen privacy or permit a dangling required parent. Content tooling reports
the closure that prevents admission so games can section oversized assemblies deliberately.

**Acceptance:** Hidden, cyclic, oversized and changing closures yield bounded refusal or
withdrawal; no hidden reference/value is serialized and control is suspended before removal.

**Canonical:** [Replication](Replication.md), [Maps](Maps.md), [Control](Control.md).

### R032 - Unconditional starvation freedom lacks sufficient conditions

**Disposition / gate:** Resolve with conditional deficit service; phases 6-7.

**Decision:** Use positive-weight byte deficit round-robin for eligible coherent view units;
urgency orders candidates within that service, not instead of it. Credit persists across
sends and caps high enough for one maximum admitted unit. Dormancy/rate suppression and
capacity failure are explicit; no finite latency guarantee exists without service capacity.

**Acceptance:** Low-weight/largest eligible units progress under the declared feasible
workload; zero weights, impossible bursts and overloaded configurations fail or degrade visibly.

**Canonical:** [Replication](Replication.md), [Buffering](Buffering.md).

### R033 - Atomic baselines require complete staging

**Disposition / gate:** Reserve the complete peak; phase 6.

**Decision:** Account for old retained mirrors, new coherent staging, decoding and catch-up
before accepting baseline scope. Blocks bound transport work, not total installation size.
Bound restarts/deadline and report insufficient staging capacity instead of exposing partial
mirrors or repeatedly restarting forever without an outcome.

**Acceptance:** Test exact/one-over peak capacity, changes during every block and exhausted
catch-up history; readiness requires complete validated installation.

**Canonical:** [Replication](Replication.md), [Worlds](Worlds.md).

### R034 - Multi-field coherence depends on a complete-group protocol

**Disposition / gate:** Gate dependent combinations; phases 6 and 9b.

**Decision:** Single-frame interpolation ships only for supported dependencies. Parent/pose/
space-revision combinations require versioned complete groups with common baseline, delta,
ACK, retry and recovery semantics; incomplete groups stay staged. Reject physics/prediction
profiles needing that protocol until its conformance evidence exists.

**Acceptance:** Independently reorder/drop each group field and change frames mid-baseline/
recovery; no mixed frame is exposed, acknowledged as complete or interpolated.

**Canonical:** [Replication](Replication.md), [Physics](Physics.md).

### R035 - Calls and state lack an automatic causal barrier

**Disposition / gate:** Accept separate delivery; phases 4-6.

**Decision:** Ordinary calls do not wait for matching state merely because they carry a tick.
Occurrences include required immutable values; authoritative commands validate expected
revisions where needed. A causal-wait extension is not initially shipped. Games needing
atomic state/effect publication use the supported transaction/event contract.

**Acceptance:** Deliver calls before/after newer and older deltas; outcomes are explicit
without unbounded waiting, fabricated historical reads or repeated effects.

**Canonical:** [Operations](Operations.md), [Events](Events.md).

### R036 - World transfers depend on all serving zones

**Disposition / gate:** Accept safety cost; phases 6a and 14.

**Decision:** Keep the cluster-wide exposure barrier. Prepare has a bounded precommit
deadline; if required acknowledgements/fencing are unavailable, fail before membership
mutation. After an ambiguous/committed decision, retain the gate and query history.
Use ordinary same-world environment transitions where namespace isolation is unnecessary.

**Acceptance:** Partition one potential serving zone during prepare/commit/abort; verify
no leak, no timeout reopen and clear precommit failure versus pending decision.

**Canonical:** [Worlds](Worlds.md), [ClusterRecovery](ClusterRecovery.md).

### R037 - Ownership-audience changes need exposure freshness

**Disposition / gate:** Resolve with generic revision-bound exposure gates; phases 6/14.

**Decision:** Ownership changes and game visibility-policy revocations use the same
close/ack-or-fence/decide/install/open discipline as world movement. Stamp coherent private
state with its exposure revision; serving replicas cannot filter future data using old
ownership. Cluster decisions retain privacy floors in committed recovery metadata.

**Acceptance:** Reorder private deltas, owner changes, cached baselines and abort/commit
messages; neither old recipients nor stale returning replicas receive newly forbidden data.

**Canonical:** [Worlds](Worlds.md#visibility-revisions-and-owner-audience-changes),
[Replication](Replication.md), [Entities](Entities.md).

### R038 - Slot allocation can be confused with membership

**Disposition / gate:** Preserve identities and explicit allocation pins; phases 6a/14.

**Decision:** Keep original slot allocation identity across a world move. Directories index
current membership separately and retain an allocation tombstone/pin while any live entity,
history or obligation names it. Retiring the original world does not delete retained slots
or authorize their entities in that world.

**Acceptance:** Move entities, retire the origin world, restore/handoff their retained slots
and release final pins; routing, filtering and capacity use the correct dimensions.

**Canonical:** [Worlds](Worlds.md), [Cluster](Cluster.md).

### R039 - Ordinary ghost reads can combine incompatible cuts

**Disposition / gate:** Accept eventual reads; phases 14/16a.

**Decision:** Read-only replicas are query convenience, not serializable snapshots.
Game decisions needing consistency revalidate at the manager or use the supported strong
transaction/read path; arbitrary ghost reads cannot be upgraded by comparing ticks.
Document this at server-system and cross-world query boundaries.

**Acceptance:** Present deliberately skewed related ghosts; strict reads return a consistent
version vector or unavailable, and commands reject stale preconditions.

**Canonical:** [ClusterTransactions](ClusterTransactions.md), [Systems](Systems.md).

### R040 - Retained event barriers can block lifecycle cleanup

**Disposition / gate:** Accept obligations; isolate gameplay retirement; phases 4a/8a.

**Decision:** Reserve tombstone/watermark capacity before despawn and retain unresolved
admitted obligations. Games may represent logical death before physical retirement but
cannot reclaim pinned delivery state silently. Explicit authorized cancellation records
failure, never delivery; it cannot erase another durable/prepared obligation.

**Acceptance:** Exhaust tombstones and disconnect a sealed publisher/recipient; prove
bounded refusal, valid dead handles and cleanup only after valid completion/cancellation proof.

**Canonical:** [Events](Events.md), [Entities](Entities.md).

## Transactions and durability

### R041 - Error isolation does not roll back ordinary writes

**Disposition / gate:** Retain immediate semantics; phase 5a opt-in atomicity.

**Decision:** Ordinary errors leave earlier managed writes and report a classified handler
failure. Multi-write invariants use explicit atomic commands; do not silently make every
handler transactional or automatically retry failed handlers. Examples demonstrate both
semantics so games choose a transaction where correctness requires it.

**Acceptance:** Fail after each of two writes: ordinary execution retains the first;
atomic execution publishes neither, with one reported failure.

**Canonical:** [Transactions](Transactions.md), [Operations](Operations.md).

### R042 - Transactions exclude arbitrary Lua and external state

**Disposition / gate:** Retain boundary; reject known unsupported participants.

**Decision:** Stage managed state and outbound intent only. Reject known session/control/
native APIs without a transaction participant; class contracts forbid hidden globals,
retained mutable aliases and external effects. Resource reconciliation happens post-commit
under activation owners or a durable outbox, not inside rollback.

**Acceptance:** Conformance tests reject known forbidden APIs and verify alias-safe managed
containers; extension documentation explicitly identifies effects the library cannot sandbox.

**Canonical:** [Transactions](Transactions.md), [Object model](ObjectModel.md).

### R043 - Atomic apply depends on allocation/failure discipline

**Disposition / gate:** Qualify sealed apply; phases 5a/8a.

**Decision:** Build and reserve the complete apply plan before commit. Critical apply calls
no user code, performs no growth-capable mutation without reserved backing, and never
yields. An unexpected internal failure fences the affected world/slot; recovery requires
a compatible committed source, not a local rollback guess.

**Acceptance:** Inject faults before sealing and between apply steps; precommit leaves no
change, postcommit partial faults stop exposure and recover idempotently where supported.

**Canonical:** [Transactions](Transactions.md), [Resilience](Resilience.md).

### R044 - Protected entities cannot mix immediate simulation writers

**Disposition / gate:** Separate state domains; phases 8a/9/16a.

**Decision:** Keep volatile pose/native simulation separate from protected business records
when their update contracts differ. Every protected writer, including systems, ownership
and lifecycle, uses its commit gate. Native bindings to protected entities remain unsupported
until a dedicated physics commit/recovery participant is qualified.

**Acceptance:** Exercise each writer and reject bypasses/reserved writes explicitly; test
supported linked volatile/protected compositions without claiming cross-domain atomicity.

**Canonical:** [Durable operations](DurableOperations.md), [Physics](Physics.md).

### R045 - Client restart can lose durable retry identity

**Disposition / gate:** Require pending-key persistence for restart guarantees; phase 8a.

**Decision:** A restart-safe caller persists its admitted request namespace/key and intent
through a qualified PendingRequestStore before sending. On restart it queries/retries that
key before offering a replacement action. Without that provider, advertise only the
documented in-process retry guarantee, not user-intent exactly once.

**Acceptance:** Crash before/after local persistence, send and receipt; recover one key and
one committed mutation, or explicit unavailable/unknown without a fresh implicit execution.

**Canonical:** [Durable operations](DurableOperations.md).

### R046 - Storage completion may overstate the failure model

**Disposition / gate:** Qualify barriers by platform; phase 8a.

**Decision:** Separate volatile, process-recovery and stronger durable profiles. A provider
record specifies append ordering, file/directory synchronization, atomic publication,
torn writes and actual failure domains. No portable fallback claims power-loss safety.
Unsupported durability requests fail before protected work admission.

**Acceptance:** Use isolated backend crash/restart tests around append, barrier, rename,
snapshot and truncation; recover all acknowledged records under the claimed model.

**Canonical:** [Durable operations](DurableOperations.md), [Non-blocking execution](NonBlocking.md).

### R047 - Prepared transactions can reserve state indefinitely

**Disposition / gate:** Accept consistency over availability; phase 16a.

**Decision:** Bound prepared admissions and reserved entities/bytes globally and per
principal. A lost decision quorum leaves those records pinned and operations unavailable;
deadlines do not unlock them. Keep unrelated simulation separate and provide authenticated
repair/status tooling, not force-abort controls that contradict committed history.

**Acceptance:** Lose each quorum after prepare; assert retained reservations, bounded
backpressure, unrelated progress and completion only after a proved decision.

**Canonical:** [Cluster transactions](ClusterTransactions.md).

### R048 - Atomic presentation must survive scope/authorization changes

**Disposition / gate:** Stage by identity and visibility generation; phase 16a.

**Decision:** Bind client transaction subsets and markers to session/world/exposure
revisions. Revocation invalidates staged obsolete subsets before exposure; rebuilding uses
a consistent authorized baseline. Hidden participants never appear in marker metadata.
Late markers cannot reactivate disposed staging or old mirrors.

**Acceptance:** Change scope, authorization and world after each envelope piece; lose the
marker and exhaust staging. Observe one valid batch or bounded resync/failure, never partial.

**Canonical:** [Cluster transactions](ClusterTransactions.md), [Replication](Replication.md).

### R049 - Compaction must preserve every live obligation

**Disposition / gate:** Use a joint retention floor; phases 8a/16a.

**Decision:** Truncation requires a durably installed replacement covering state, receipts,
namespace floors, outbox acknowledgements, prepared decisions, exposure metadata and
retained event cursors. Content references have their own corresponding pins. Storage
pressure refuses new work, not live protection.

**Acceptance:** Pin each obligation independently while compacting; crash at replacement/
truncation boundaries and verify no replay, lost decision, privacy rollback or missing content.

**Canonical:** [Durable operations](DurableOperations.md), [Events](Events.md), [Assets](Assets.md).

### R050 - Outbox delivery requires recipient idempotency

**Disposition / gate:** Accept at-least-once delivery; phase 8a.

**Decision:** Use stable effect identities and recipient-persisted deduplication for one
observable business effect. Non-idempotent recipients require an explicit reconciliation/
compensation workflow and cannot satisfy an exactly-once effect profile. Log acceptance
and network success are not business receipts.

**Acceptance:** Lose replies after recipient commit and replay after either process
restarts; verify deduplicated effects or clearly reported duplicate/reconciliation risk.

**Canonical:** [Durable operations](DurableOperations.md).

## Cluster safety and recovery

### R051 - Cluster ownership depends on proven consensus

**Disposition / gate:** Qualified host backend only; before phase 14.

**Decision:** Do not build an in-library voting shortcut. Require a proven durable backend
with conditional committed records, safe reads/recovery, snapshots, voter identity and the
selected configuration-change capabilities. Game admissions and backend voters remain
separate; a test memory backend cannot enable production ownership.

**Acceptance:** Pass the selected backend's real crash/partition/conformance suite and the
library adapter invariants before advertising any cluster profile.

**Canonical:** [Cluster membership](ClusterMembership.md), [Testing](Testing.md).

### R052 - Lease safety depends on clock and pause assumptions

**Disposition / gate:** No unqualified timed grants; phase 14 provider qualification.

**Decision:** Use timed authority only when the backend documents and proves drift,
suspend and renewal ordering assumptions. Otherwise require its supported protected-commit
fencing contract; if gameplay/native effects cannot meet it, reject that profile. Revalidate
on resume before handlers, ticks, authoritative success or resource activation.

**Acceptance:** Pause before every authority boundary, deliver stale renewals and change
clock confidence; no expired owner executes new protected work.

**Canonical:** [Cluster membership](ClusterMembership.md), [Cluster recovery](ClusterRecovery.md).

### R053 - Local fencing cannot stop unfenced external work

**Disposition / gate:** Enforce at recipients; phase 14 and effect-provider qualification.

**Decision:** Protected new effects carry enforceable persistent authority tokens. Previously
committed outbox/event obligations use their retained intent/decision proof and idempotency;
they are not invalid merely because the originating admission ended. Unfenceable arbitrary
native/external effects cannot be advertised failover-safe.

**Acceptance:** Resume an old process with delayed in-flight effects after takeover; reject
stale new writes while completing valid historical obligations without duplicate effects.

**Canonical:** [Cluster recovery](ClusterRecovery.md), [Durable operations](DurableOperations.md).

### R054 - Detection trades recovery latency against false removal

**Disposition / gate:** Retain provisional timings; qualify deployment profile.

**Decision:** Keep suspicion/recheck separate from committed removal and effective fencing.
Tune the initial 4 s/1 s detector using measured game-loop pauses and network behaviour;
report full recovery latency including source selection, grant and activation. False
removal is handled by quarantine/rejoin, never stale-tail merging.

**Acceptance:** Compare crashes, progressing overload, one-way faults and long pauses;
publish false-suspicion/removal counts and end-to-end recovery percentiles.

**Canonical:** [Cluster recovery](ClusterRecovery.md), [Performance](Performance.md).

### R055 - Control and data quorums fail independently

**Disposition / gate:** Accept separate availability domains; phases 14-16a.

**Decision:** Publish control-voter and strict-data-voter topology separately, including
witness roles. A surviving control quorum can remove an admission but cannot fabricate an
eligible data cut. A surviving dataset without control authority remains read-only/unavailable.
Health and recovery status identify the exact missing proof.

**Acceptance:** Independently partition control and data groups; no witness counts as an
entity-data copy and no stale checkpoint satisfies strict success.

**Canonical:** [Cluster membership](ClusterMembership.md), [Cluster failover](ClusterFailover.md).

### R056 - Backup cadence is not a recoverable-loss bound

**Disposition / gate:** Accept ordinary rollback; phases 14/16.

**Decision:** Keep one designated backup as the initial provisional default, subject to
failure-domain/capacity qualification. Expose eligible applied watermark, cut age and known/
unknown lag. Recovery-point objectives use observed eligible data, not send cadence;
acknowledged critical outcomes require the strict data profile.

**Acceptance:** Stall backup transport/application while source ticks advance; promote
only the complete eligible cut and report actual or unknown rollback.

**Canonical:** [Cluster failover](ClusterFailover.md), [Cluster recovery](ClusterRecovery.md).

### R057 - Independent ordinary cuts can violate cross-slot invariants

**Disposition / gate:** Accept ordinary limits; require strict protocol where needed.

**Decision:** Declare game invariants spanning slots and route their protected changes
through supported durable cross-slot decisions. Ordinary recovery may select independent
cuts; do not imply a global recovered tick or repair by merging fields from returning nodes.
Games choosing ordinary semantics supply explicit business reconciliation.

**Acceptance:** Recover related slots at intentionally different cuts; strict invariants
survive their actual decisions and ordinary inconsistency is surfaced, not hidden.

**Canonical:** [Cluster transactions](ClusterTransactions.md), [Cluster recovery](ClusterRecovery.md).

### R058 - Global views and per-slot authority need distinct acceptance

**Disposition / gate:** Resolve with a message acceptance matrix; phase 14.

**Decision:** A newer unrelated view does not automatically invalidate current-slot data.
Check authenticated admission, valid grant/ownership epoch, recovery/exposure revision and
message-specific proof. Unknown future authority triggers bounded control synchronization
without execution. Historical receipts/events use recorded obligations, not permission for
new work.

**Acceptance:** Change unrelated views during retries, then actually replace the slot owner;
accept still-valid work, reject stale authority and preserve proved historical outcomes.

**Canonical:** [Cluster membership](ClusterMembership.md#message-acceptance-and-view-freshness).

### R059 - Safe parking can become permanent unavailability

**Disposition / gate:** Accept no unsafe fallback; phases 16/17 operations.

**Decision:** Expose blocker, eligible-source inventory, capacity reservation and next
authorized repair action. Operators restore data/capacity or explicitly declare permitted
ordinary loss after obligation checks. Missing strict history is not repaired by empty
assignment, timeout, arbitrary ghosts or relabeling unknown outcomes.

**Acceptance:** Exercise each parked reason and permitted repair; prove no automatic loss
decision, retained evidence and correct rejection of unsafe operator requests.

**Canonical:** [Cluster recovery](ClusterRecovery.md), [Resilience](Resilience.md).

### R060 - Queue acknowledgement does not prove event processing

**Disposition / gate:** Retain delivery/processing distinction; phases 4a/8a.

**Decision:** Ordinary associated-event ACK proves bounded queue admission only. Durable
processing requires the recipient to commit its event-id/cursor and managed mutation
together; external effects retain their idempotency contract. A failed listener is reported,
not silently re-executed as a new business action.

**Acceptance:** Crash after queue ACK, fail a listener and restart before cursor commit;
verify ordinary limitations and the stronger opted-in processing profile separately.

**Canonical:** [Events](Events.md), [Durable operations](DurableOperations.md).

## Placement and operations

### R061 - Logical replicas can share a physical failure domain

**Disposition / gate:** Require topology qualification; phase 14 startup and placement.

**Decision:** Count independent host/process/storage domains explicitly for the advertised
failure model. Thread zones and shared volumes cannot be counted as independent survivors.
If constraints cannot be met, refuse that redundancy profile or report an explicitly
selected lower guarantee before admission, never silently downgrade an existing one.

**Acceptance:** Remove one declared physical domain and verify the claimed surviving
control/data copies; reject deliberately aliased deployment descriptions.

**Canonical:** [Cluster](Cluster.md), [Load balancing](LoadBalancing.md).

### R062 - Recovery peaks can trigger secondary failures

**Disposition / gate:** Reserve conservative recovery headroom; phases 14/16.

**Decision:** Model frozen source, destination staging, native rebuild, catch-up and backup
repair overlap. Count accepted reservations and shared-domain limits before each admission;
unknown native cost is not zero. Pace recovery ahead of elective balancing and park work
that cannot safely fit.

**Acceptance:** Lose a member at declared peak load and fail an activating candidate;
assert no oversubscription, unbounded retry staging or partial-slot activation.

**Canonical:** [Cluster recovery](ClusterRecovery.md), [Performance](Performance.md).

### R063 - Load estimates may mispredict move benefits

**Disposition / gate:** Confidence-gate elective automation; phase 15.

**Decision:** Record predicted and actual marginal source reduction/destination increase,
unattributed load and uncertainty. Automatic moves require fresh credible samples and
conservative headroom; otherwise report advice/blockers and postpone elective execution.
This does not disable independently required failure detection/recovery.

**Acceptance:** Use nonlinear/shared-cost fixtures and stale samples; verify cooldown,
bounded evaluation and no move based on missing-cost-as-zero.

**Canonical:** [Load balancing](LoadBalancing.md).

### R064 - Balancing entities does not move serving hotspots

**Disposition / gate:** Accept separate placement; phases 14-15.

**Decision:** Measure simulation, session-serving and forwarding pressure separately.
Choose independent supported session redirects only when their authorization/capacity
benefit is established; a slot handoff never implicitly redirects a session or splits a
group. Report unchanged serving load after an otherwise successful move.

**Acceptance:** Move all controlled slots while retaining clients on the source; measure
actual forwarding/serialization load and reject unsupported group redirection.

**Canonical:** [Load balancing](LoadBalancing.md), [Session](Session.md).

### R065 - An unknown range blocks all-world readiness

**Disposition / gate:** Retain complete coverage; phases 14-16.

**Decision:** A complete validated frozen cut plus committed unavailable marker may satisfy
coverage for a parked range; unknown/partial data cannot. Expose per-range blockers, bound
join attempts and retain quarantined donors for validation. Do not admit a partial server
as ready merely to add capacity.

**Acceptance:** Join with one missing, partial and then complete frozen range; readiness
changes only at the documented boundary while healthy existing servers continue.

**Canonical:** [Worlds](Worlds.md), [Cluster recovery](ClusterRecovery.md).

### R066 - Exact schemas prevent mixed-version rolling upgrades

**Disposition / gate:** Exclude mixed compatibility; phases 14/15 deployment.

**Decision:** Permit rolling replacement only for matching schema and declared application
compatibility. Incompatible releases use an explicit fenced drain/replacement/migration
procedure with supported data conversion; no automatic rolling schema migration ships.
Preflight must detect an incompatible rollout before draining healthy old capacity.

**Acceptance:** Run compatible and incompatible real controller rollouts; reject the
latter safely without new roots, split histories or assumed recovery conversion.

**Canonical:** [Schema](Schema.md), [Kubernetes provider](KubernetesCluster.md).

### R067 - Credential expiry can cascade during identity-service outage

**Disposition / gate:** Fail closed with bounded operational overlap; provider qualification.

**Decision:** Stagger refresh/reconnect, reserve authentication capacity, reopen rotated
token files and validate replacements before use. Publish expiry/rotation headroom and
outage status; no extension of expired proof, switch to weaker validation or replacement
bootstrap is permitted.

**Acceptance:** Stall API/token/certificate services across rotation boundaries; verify
bounded load, timely closed links and normal quorum/fencing recovery.

**Canonical:** [Kubernetes provider](KubernetesCluster.md), [Security](Security.md).

### R068 - Controller discovery can split rollout generations

**Disposition / gate:** Select scope explicitly; Kubernetes deployment gate.

**Decision:** Deployment rollout profiles use explicit Deployment-wide discovery or pinned
compatible seeds spanning ReplicaSets. Generic direct-owner mode remains available for
other controllers but cannot claim cross-generation discovery. Owner-UID checks remain
mandatory; no label fallback or automatic second bootstrap.

**Acceptance:** Roll compatible pods across ReplicaSets with watch/list reordering and API
outage; all new admissions find the existing history or fail visibly.

**Canonical:** [Kubernetes provider](KubernetesCluster.md).

### R069 - Entity recovery does not recover session authority

**Disposition / gate:** Require separate compatible session recovery; phases 7/16.

**Decision:** Recover session identity, current world/switch epoch, configured state,
credential rotation and control suspension under one fenced session authority. A slot cut
or resume ticket alone is insufficient. Missing records fail resume or require explicit
fresh authentication, never default values presented as restored state.

**Acceptance:** Lose only the serving zone for sessions with zero, one and several remote
entities; reject stale ticket/control caches and preserve recovered authoritative records.

**Canonical:** [Session](Session.md), [Session state](SessionState.md), [Cluster recovery](ClusterRecovery.md).

### R070 - Disaster recovery can recreate competing histories

**Disposition / gate:** Require operator-fenced recovery procedure; before cluster release.

**Decision:** Prefer backend-supported repair preserving committed history. A disaster fork
requires independently established old-deployment fencing, a new cluster incarnation,
documented source cut and explicit handling of unknown receipts/outbox obligations.
Never reconnect or automatically merge the old deployment afterward.

**Acceptance:** Rehearse restore/fork with a deliberately delayed old process and client;
neither old tokens nor stale stores grant authority in the new history.

**Canonical:** [Cluster recovery](ClusterRecovery.md), [Resilience](Resilience.md).

## Game and native integration

### R071 - STI and Tiled support needs a pinned feature contract

**Disposition / gate:** Ship descriptor-first support; phase 13 qualification.

**Decision:** The initial adapter consumes bounded inert object/geometry descriptions from
a game-supplied trusted integration; it does not execute remote Lua exports or STI plugins.
File parsers need separately pinned exporter/version/feature fixtures before support is
advertised. Empty BasicStiWorldEntity provisioning needs none of these runtime capabilities.

**Acceptance:** Publish supported/unsupported descriptor cases; reject executable input,
unknown feature/version and blocking resource paths before mutating the assembly.

**Canonical:** [Environments and STI](Maps.md).

### R072 - Replacement can duplicate or resurrect mutable members

**Disposition / gate:** Require identity/migration ledgers; phases 8/13/16.

**Decision:** Key template mappings by root identity and immutable content revision, with
explicit stable-member migration and tombstone policies. Recovery adopts restored entities
before rebuilding resources and never reruns template spawning. Detached items lose the
old assembly's retirement authority even when its historical import record remains.

**Acceptance:** Collect/detach/transfer members, replace content, crash and recover; verify
one identity per preserved member, no collected-item resurrection and correct survivors.

**Canonical:** [Maps](Maps.md), [Durable operations](DurableOperations.md).

### R073 - Complete environment activation may exceed commit capacity

**Disposition / gate:** Require bounded sections; phase 13.

**Decision:** Preparation may be incremental, but one sealed activation has a finite
entity/byte/resource/work bound including logger and behaviour metadata. Oversized content
must be authored as independently activatable sections; optional game presentation may
wait for a bounded section set. Do not silently publish a partial authoritative assembly.

**Acceptance:** Test exact/one-over activation bounds and failure during each prepared
section; old active content survives precommit failure and committed faults remain explicit.

**Canonical:** [Maps](Maps.md), [Transactions](Transactions.md).

### R074 - Physics affinity can collapse scene distribution

**Disposition / gate:** Accept single-manager interacting spaces; phases 9b/14.

**Decision:** Co-locate each interacting physics space, its anchor and dependent spaces.
Measure largest-group capacity before admitting the world/cluster profile. Games needing
more scale separate genuinely independent simulations; distributed collision solving is
not part of initial support or inferred from grid partitioning.

**Acceptance:** Reject a group larger than any eligible manager and any attempted split
that drops interactions; supported groups retain complete collisions across handoff.

**Canonical:** [Physics](Physics.md), [Cluster](Cluster.md).

### R075 - Reconstruction does not continue solver history

**Disposition / gate:** Accept declared-state recovery; phases 9/16.

**Decision:** Rebuild only qualified body/fixture/joint descriptions. Clear incompatible
prediction/contact caches, emit one recovery/replacement notification and resume supported
simulation without replaying historical contacts. Critical contact-driven business effects
use declared state and durable/idempotent intent where their guarantees require it.

**Acceptance:** Recover during active contacts, compare supported settings, and verify no
fabricated contact history, duplicated business effect or deterministic-trajectory claim.

**Canonical:** [Physics](Physics.md), [Durable operations](DurableOperations.md).

### R076 - Moving frames are not physical coupling

**Disposition / gate:** Accept isolated spaces; phase 9b.

**Decision:** Initial moving spaces supply coordinate composition and explicit local
gravity only. Inertial acceleration, reciprocal impulses and cross-space contacts remain
unsupported. Use explicit supported same-space kinematic bodies when interaction is needed;
do not approximate missing coupling invisibly.

**Acceptance:** Separate moving-platform, rotating-interior and exiting-body fixtures;
verify same-tick velocity conversion and explicit rejection of unsupported coupling.

**Canonical:** [Physics](Physics.md), [Transforms](Transforms.md).

### R077 - Behaviour activation can fail after commit

**Disposition / gate:** Supervise resource readiness; phases 5-8.

**Decision:** Commit managed state before activation. Failed activation revokes owned
registrations and reports degraded/failed readiness; required startup failures prevent
admission. Later repair reconstructs only local resources under a fresh activation
generation, never replays spawn/loot/gameplay creation or pretends to roll back the entity.

**Acceptance:** Fail each lifecycle method and asynchronous setup completion; verify
cleanup, no stale callbacks, accurate health and one committed entity lifetime.

**Canonical:** [Behaviours](Behaviours.md), [Systems](Systems.md).

### R078 - Coalesced reactions lose intermediate gameplay edges

**Disposition / gate:** Retain state reconciliation semantics; phases 5-6.

**Decision:** State reactions observe current coherent state, not an ordered write log.
Individual edges are explicit commands or typed occurrences; durable edges additionally
use their outbox/cursor contract. Keep dispatch coalesced and bounded rather than adding
per-entity ticking or an unbounded old-value history.

**Acceptance:** Toggle a field repeatedly before dispatch and mutate it during another
reaction; coalesced state is correct and explicit occurrences retain their selected semantics.

**Canonical:** [Behaviours](Behaviours.md), [Events](Events.md).

### R079 - Server-wide systems are not cluster singletons

**Disposition / gate:** Retain local scheduling; phases 5/14.

**Decision:** ServerSystem means once per local Server tick, not once per cluster or a
cross-world atomic boundary. Systems mutate only current authoritative entities; global
external work requires an explicitly fenced service/intent owner. Root contributions
remain world-scoped and follow their root's authority.

**Acceptance:** Run identical system configuration on multiple servers, move the root and
fence one server; observe correct counts and no duplicate protected global effect.

**Canonical:** [Systems](Systems.md), [Cluster recovery](ClusterRecovery.md).

### R080 - Native replacement invalidates game-owned caches

**Disposition / gate:** Require stable bindings and host cooperation; phases 9/13.

**Decision:** Expose stable generation-qualified binding handles and replacement
notifications. Native pointers may change or become invalid; borrowed objects require
explicit safe-disable/retire cooperation. If old/new exclusive simulation or required
cleanup cannot be proved, reject transfer before mutation.

**Acceptance:** Retain old handles/callbacks across rebuild and late completion; they never
target the new binding, and missing borrowed-owner cooperation refuses the move.

**Canonical:** [Physics](Physics.md), [Transforms](Transforms.md).

## Sessions, assets and network boundary

### R081 - Protected public admission needs qualified providers

**Disposition / gate:** Exclude unprotected remote production; phase 2.

**Decision:** Use established reviewed host/native packet-protection and key-establishment
implementations with secure randomness and replay support. No new cryptographic algorithm
or protocol is part of this plan. A provider qualification record must cover the selected
platform and confidentiality needs; checksum/routing tokens do not qualify.

**Acceptance:** Missing/mismatched capabilities refuse protected startup/negotiation;
interoperability, lifecycle, replay rejection and secret-free diagnostics pass provider tests.

**Canonical:** [Security](Security.md), [Packet layer](PacketLayer.md).

### R082 - Session adoption depends on correct principal identity

**Disposition / gate:** Enforce game identity contract; phase 4.

**Decision:** The authenticator supplies a verified stable principal/identityKey with
documented normalization and account-linking policy. Adoption/replacement rechecks the
one-shot authentication request and session authority at commit. A stale completion,
address, routing slot or unverified label cannot select another session.

**Acceptance:** Test collisions rejected by the game policy, concurrent login, delayed
authentication, account linking and cancelled requests without cross-session adoption.

**Canonical:** [Session](Session.md), [Security](Security.md).

### R083 - Grouped connections lack cross-server recovery

**Disposition / gate:** Explicitly unsupported; phase 4d and deployment validation.

**Decision:** Keep grouped single-server sessions, but reject grouped redirect/failover
profiles until a complete atomic group recovery protocol exists. Games requiring the
existing cross-server guarantee use one session per connection. Never split the group
implicitly or combine credentials/permissions.

**Acceptance:** Exercise supported local detach/resume and negative cluster recovery/
redirect requests; per-session outcomes remain explicit with no partial credential rotation.

**Canonical:** [Multiple sessions](MultiSession.md), [Cluster recovery](ClusterRecovery.md).

### R084 - Session state is not a durable account ledger

**Disposition / gate:** Keep projection boundary; session-state and phase 8a gates.

**Decision:** Critical balances/inventory live in a supported durable game source of truth.
Session state presents an authorized projection and is not included in world transactions.
Reject its writes inside unsupported atomic/durable scopes; recovery cannot manufacture
defaults as restored account state.

**Acceptance:** Crash between durable source commit and projection refresh; rebuild the
projection without another business effect and reject unsupported atomic combinations.

**Canonical:** [Session state](SessionState.md), [Durable operations](DurableOperations.md).

### R085 - Detached sessions retain exclusive capacity

**Disposition / gate:** Accept bounded resume reservations; phases 4/7.

**Decision:** Count detached sessions and suspended exclusive grants against explicit
per-principal/global retention caps. Expose reservation owner/reason to authorized status.
Expiry/revocation closes authoritative barriers before replacement control is issued;
missing manager acknowledgement leaves suspension pending, not assumed complete.

**Acceptance:** Fill retained capacity, lose a manager during suspension and attempt
replacement login/control; preserve exclusivity and report the exact blocker.

**Canonical:** [Session](Session.md), [Control](Control.md).

### R086 - Manual punching has no universal connectivity fallback

**Disposition / gate:** Accept limited connectivity; traversal qualification.

**Decision:** Keep same-socket, game-authorized signaling and bounded direct probes.
Publish supported NAT/address-family cases; timeout returns unreachable/unsupported without
claiming a relay exists. Network/socket changes invalidate candidates and require an
explicit fresh attempt. Broader reachability is a game-hosted networking responsibility.

**Acceptance:** Use isolated NAT fixtures and network changes; supported paths connect,
unsupported ones terminate boundedly without socket ownership or identity shortcuts.

**Canonical:** [NAT traversal](NatTraversal.md).

### R087 - Content retention can exhaust storage or prevent recovery

**Disposition / gate:** Pin by all recovery consumers; phases 8/10/13.

**Decision:** Track immutable revision pins for live roots, client bundles, staged imports,
eligible backups and supported snapshot/log horizons. Garbage-collect only after every
relevant pin is released under its retention contract. If a new revision cannot fit safely,
refuse publication rather than delete required old bytes.

**Acceptance:** Exhaust storage with independently pinned revisions; recover an older cut
and release consumers in different orders without missing/substituted content.

**Canonical:** [Assets](Assets.md), [Maps](Maps.md), [Durable operations](DurableOperations.md).

### R088 - Asset readiness does not establish playable resources

**Disposition / gate:** Separate readiness layers; phases 6/10/13.

**Decision:** Distinguish authorized bytes, local parsing/native resource setup, logical
mirror installation and game input readiness. Games gate required interactions with bounded
policies; client declarations cannot grant server authority. After a committed switch,
failed preparation retries/fails in the destination, never restores old-world access.

**Acceptance:** Delay/fail each readiness layer and send a false Ready; no unauthorized
input, premature presentation success or cross-world rollback occurs.

**Canonical:** [Assets](Assets.md), [Maps](Maps.md), [Worlds](Worlds.md).

### R089 - Inert files can still stress native validators

**Disposition / gate:** Qualify formats and units, not only file bytes; phase 10/13.

**Decision:** Require local allowlisted validators with bounded dimensions, structural
complexity, expanded memory and maximum indivisible native work. Unknown formats remain
quarantined/rejected; a digest or approval is not decoder qualification. Native decode
cannot be made preemptible merely by wrapping it in a handle.

**Acceptance:** Test maximum/over-limit images, geometry and nested data with the actual
supported decoder; assert memory/work bounds and explicit unsupported paths.

**Canonical:** [Assets](Assets.md), [File transfer](FileTransfer.md).

### R090 - Lua limits do not protect upstream availability

**Disposition / gate:** Retain deployment boundary; protected deployment qualification.

**Decision:** Require documented upstream/host UDP protection and measured receive capacity
for an availability claim. Tune bounded prefix budgets against legitimate shared-NAT
populations; do not auto-ban addresses or assign trusted priority before verification.
Application bounds remain useful but do not become an upstream service guarantee.

**Acceptance:** Use authorized isolated load fixtures for shared NAT and saturated receive
queues; record legitimate loss, bounded Lua work and correct degraded status.

**Canonical:** [DDoS protection](DDoSProtection.md), [Security](Security.md).

## Observability and verification

### R091 - Format freezing makes bootstrap order significant

**Disposition / gate:** Retain one library format; phase 1.

**Decision:** The host configures Logging before installing hosts/constructing Telemetry,
then verifies formatInfo. Omission deliberately selects text. Each Lua state configures
its own library copy before its first pipeline; bridges transport canonical records and
the receiver renders them. No object/route override or hidden hot switch is added.

**Acceptance:** Construct early telemetry and attempt late changes; fail with the existing
locked error, without mixed stream encodings or partial reconfiguration.

**Canonical:** [Logging](Logging.md).

### R092 - Dedicated loggers add mandatory lifetime capacity

**Disposition / gate:** Account/preflight handles even when disabled; phases 1/5/11.

**Decision:** Reserve per-component handles/context together with entity/behaviour/system
admission; intern descriptors, not mutable ownership. Release handles after bounded teardown
and ensure queued records capture scalars only. A full record queue cannot reverse a
committed spawn or invalidate its mandatory logger.

**Acceptance:** Benchmark enabled/no-op populations and churn; metadata exhaustion fails
before commit and teardown leaves no owner retained through records.

**Canonical:** [Logging](Logging.md), [Performance](Performance.md).

### R093 - Shared site limits can hide distinct instances

**Disposition / gate:** Accept bounded suppression, improve inspection; phase 11.

**Decision:** Preserve one aggregate site bucket per pipeline. Maintain suppression totals
and, when inspection is enabled, at most four reviewed safe context representatives per
site in each fixed one-second monotonic window within the pipeline metadata budget.
Inspection does not bypass output limits
or promise every failing instance will be sampled.

**Acceptance:** Flood one instance then fail another; observe exact aggregate suppression,
bounded representative capacity and no per-entity bucket multiplication.

**Canonical:** [Logging](Logging.md).

### R094 - Declared-safe strings can contain private values

**Disposition / gate:** Require semantic field review; phases 1/11 and each site.

**Decision:** Register narrow scalar schemas and hard exclusions; review where every string
originates. Privacy/type/size validation precedes all queues, journals and adapters. A
custom formatter never receives excluded data. No generic heuristic claims to detect every
secret embedded in an otherwise allowed game field.

**Acceptance:** Use synthetic sensitive sentinels in permitted/forbidden inputs and caught
errors; inspect all destinations/status paths without real credentials.

**Canonical:** [Logging](Logging.md), [Security](Security.md).

### R095 - No-op output and internal failures need an observer

**Disposition / gate:** Accept no implicit sink; require operational observation.

**Decision:** Keep no routes equal to no I/O. Deployment startup records whether external
logging is configured and who monitors loggingStatus/health through an independent host
channel. Pipeline failures never recurse through themselves, invent stdout fallback or
fence gameplay merely because diagnostics are degraded.

**Acceptance:** Fail every route and the diagnostic destination; status/counters remain
bounded/inspectable and gameplay/consensus decisions are unchanged.

**Canonical:** [Logging](Logging.md), [Telemetry](Telemetry.md).

### R096 - Encoded output and formatter work need separate bounds

**Disposition / gate:** Bound writers and qualify formatters; phase 11.

**Decision:** Reserve encoded capacity using format-specific worst-case escaping/framing,
not captured bytes alone; account batches, fan-out and backend copies. Reject an output
unit that cannot fit, without truncating records. Custom formatters are immutable bounded
class implementations qualified against maximum admitted records.

**Acceptance:** Exercise control-character-heavy strings and largest fields through every
format/route; assert encoded/retained bytes and owner-update work thresholds.

**Canonical:** [Logging](Logging.md), [Performance](Performance.md).

### R097 - Partial fan-out and writes complicate log delivery

**Disposition / gate:** Retain diagnostic delivery semantics; phase 11.

**Decision:** Report per-route accepted/rejected/unknown outcomes and drain watermarks.
Do not re-emit a partially admitted record to all routes or replay an ambiguous broken
stream. Quarantine ambiguous writers, expose truncation/gaps and start a new framed stream
only through the adapter lifecycle; logs are not durable business receipts.

**Acceptance:** Inject partial writes, lost replies, rotation failure, OTLP partial success
and stop expiry; no false all-route delivery or automatic duplicate fan-out.

**Canonical:** [Logging](Logging.md).

### R098 - Active metric caps do not bound historical churn

**Disposition / gate:** Bound label creation and retention together; phase 11.

**Decision:** Keep connection detail disabled by default. Enabling requires active caps,
new-label rate/burst and a deployment-declared backend retention budget; account all series
per admitted identity. Preserve aggregate coverage when detail is refused, and do not
silently enable equivalent detail in another exporter.

**Acceptance:** Churn connections at the allowed label rate against real Prometheus;
measure retained series/response sizes and explicit tracked/untracked coverage.

**Canonical:** [Prometheus](Prometheus.md), [Telemetry](Telemetry.md).

### R099 - Healthy HTTP can mask stale owner snapshots

**Disposition / gate:** Require owner freshness, not only endpoint reachability; phase 11.

**Decision:** Bridge snapshots use one qualified process-wide monotonic timebase and
generation/sequence validation. Missing/expired snapshots are unavailable and ordinary
values omitted, never zero-filled. Operator examples alert on owner availability/age as
well as HTTP up; each instance remains independently observed.

**Acceptance:** Freeze one owner while the HTTP worker runs, change bridge generations and
misalign timebases; stale metrics disappear and availability reports the right owner.

**Canonical:** [Prometheus](Prometheus.md).

### R100 - Scenario counts do not prove interaction coverage

**Disposition / gate:** Invariant-driven release evidence; every enabled profile.

**Decision:** Use deterministic state-machine tests plus real-provider integrations.
Cover supported combinations pairwise and safety-critical multi-feature paths explicitly:
visibility with recovery, durable retry with failover, native activation with fencing and
observability under pressure. Publish exact bounds and distinguish skipped/unsupported jobs.

**Acceptance:** Every R id has an evidence reference or explicit retained-limit rationale;
combined faults assert authority, privacy, durability, boundedness and unrelated progress.

**Canonical:** [Testing](Testing.md), [Roadmap](Roadmap.md).

## Execution and closure

Execute the next implementation work in this order; these are prerequisites, not dates:

1. Establish phase 0 runners, documentation/coverage checks and support-profile evidence
   records. Freeze the strict/finite/fragment/exposure/authority decisions before protocol
   implementation; there is no shipped API to preserve with compatibility shims.
2. Implement core Result/limits/clock/ownership primitives and provider conformance, then
   codec/profile/reliable delivery. Prove an admission-failure and terminal-failure path
   alongside each successful lifecycle.
3. Ship the bounded standalone vertical slice with measured view/staging/diagnostic costs.
   Keep optional integrations unavailable until individually and jointly qualified.
4. Qualify durability and external effects before strict outcomes; qualify fixed-voter
   control, fencing, physical failure domains and full-world capacity before clustering.
5. Add absorption/rejoin/session recovery and supported native resources, then cross-slot
   decisions. Rehearse deployment, credential, parked-range and disaster runbooks.

The design disposition of every R id is recorded here. Implementation closure additionally
requires the acceptance evidence and canonical documents to agree. Retained tradeoffs are
not bugs to hide: their admission limits, observable outcomes and deployment responsibilities
are part of the supported product.
