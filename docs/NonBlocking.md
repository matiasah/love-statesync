# Non-blocking execution

> **Status: core primitives implemented; runtime execution largely planned.** Immutable
> Result/reservation values, accounting scopes, guarded clocks and bounded completion
> ownership exist. Network/storage/world state machines below remain unimplemented.

## Implemented completion ownership

`core.CompletionQueue:new(options)` is a single-Lua-state completion owner, not a worker,
job scheduler or I/O backend. Supply a live `budget` with `handles`, `observers`, `items`
and `bytes` dimensions and optionally `logger`. It reserves its whole handle/observer
capacity plus FIFO capacity before accepting operations. Opaque notification references
have no payload-byte charge; count bounds cover their metadata, not physical heap/RSS.
Terminal payloads, native jobs and retained external buffers still require their feature's
separate byte/native reservations. Construction/registration are allocating lifecycle
operations, not an allocation-qualified scalar packet path.

| Option | Default | Hard bootstrap ceiling |
| --- | --- | --- |
| `maximumHandles` | 1,024 | 1,024 |
| `maximumObservers` | 4,096 | 4,096 |
| `maximumObserversPerHandle` | min(64, owner observer limit) | min(64, owner observer limit) |
| `callbacksPerUpdate` | min(128, owner observer limit) | min(128, owner observer limit) |

These are finite initial bootstrap profiles; game-wide frozen profile integration is
still pending. Counts must be positive finite integers. Insufficient budget or invalid
declarations fail construction explicitly, and partial initialization releases its owned
reservations and logger. If rollback cannot release owned resources, construction throws
the fenced completion owner for explicit disposal retry. Owners borrow, never close, the
parent Budget/logger.

### Owner and handle APIs

`core.Result.failure(code, value?)` can carry explicit producer-defined failure evidence,
such as known-rejected/unknown delivery counts, without changing `ok = false` or its safe
code. Omitting the payload retains the previous nil behavior. Like successful Result
payloads, it is not copied or automatically frozen; each feature defines its ownership.
The memory log adapter publishes its own immutable evidence rather than caught objects.

- `createHandle()` returns a `Result` carrying a pending handle or `handle_capacity`,
  `counter_exhausted`, `handle_initialization_failed` or `completion_closed`.
  Admission allocates a dedicated Handle logger and immutable result envelope. Recursive
  handle creation or completion-owner disposal during that initialization returns
  `completion_in_use`; initialization failure releases the reentrancy guard.
- `handle:status()` reads `pending`, `succeeded`, `failed` or `disposed`.
  `handle:result()` reads the exact terminal Result, nil while pending, or
  `nil, "handle_closed"` after disposal. Neither getter drives progress or callbacks.
- `handle:getGeneration()` supplies the captured owner generation. Both owner identity
  and generation must match `complete(handle, generation, terminalResult)` and
  `makeIrreversible(handle, generation)`. Mismatches fail `stale_completion`; never wrap
  owner generations or handle identities. Generations are local to one Lua state, not
  durable/cluster/session authority epochs. Construction failure may consume one.
- `complete` requires a real `core.Result`, commits exactly one terminal state and queues
  existing registrations. Duplicate terminal reports fail `already_terminal`, malformed
  results fail `invalid_completion`, and no observer runs inline. If staging notifications
  fails or raises, it returns `completion_queue_unavailable`, restores the FIFO and existing
  registrations, and leaves the handle pending without storing the result. The producer
  retains its proved result and can retry; no partial notifications are delivered.
  Completion acceptance is not proof of observer delivery. The immutable envelope does not
  freeze its payload.
- `handle:cancel()` idempotently records cancellation intent while eligible. It does not
  complete/dispose a pending job or free a native obligation. `isCancellationRequested()`
  reads intent. `makeIrreversible` seals future cancellation before the feature's actual
  irreversible step, but fails `cancellation_pending` if cancellation won first.
  Cancellation after sealing fails `cancellation_unavailable`; after terminal completion,
  it fails `already_terminal`. Only the feature owner decides/proves the terminal outcome.
- `handle:dispose()` fails `handle_pending` until terminal, then `completion_in_use`
  while notifications or an active callback borrow it. Successful/idempotent disposal
  releases its logger, retained terminal Result and owner registration. Undisposed terminal
  handles still consume the handle limit; no terminal-result eviction or forced teardown.
- `owner:dispose()` fails `completion_in_use` while handles, notifications or an update
  are live; otherwise it fences operations and releases only its own capacity/FIFO/logger.
  Cleanup failure returns `completion_disposal_failed` and retains remaining obligations
  for retry. Disposal is idempotent after success. An owner being retired or already retired
  rejects new operations and `update` with `completion_closed`.

The owner cannot validate a native operation, prove durability, join a thread, release a
feature's job buffers or infer cancellation safety. Complete only after feature-specific
cleanup/commit evidence; uncertain external effects remain pending or use that feature's
explicit unknown-outcome contract. This primitive does not add deadlines or authority leases.

### Observer lifetime, dispatch and errors

Subclass `core.CompletionObserver`, override the class method `onComplete(handle, result)`,
and initialize through `CompletionObserver.new(self, { logger = optionalParent })`.
Construction/registration reject missing overrides, bare functions, unrelated tables,
per-instance callbacks and disposed observers with explicit programmer-contract errors.
Every observer owns its logger and has idempotent local `dispose()`. Queues borrow it;
they never dispose game observers.

`handle:onComplete(observer)` returns a `Result` carrying an immutable registration,
or `observer_capacity` / `completion_closed`. Each accepted registration is independent,
including multiple registrations of the same observer. Existing registrations are queued
in registration order at completion; late registrations append to the owner's FIFO.
Registration never calls the observer, including when the handle is already terminal.
If enqueueing a late registration fails or raises, it returns
`completion_queue_unavailable` without admitting a registration or leaving an orphaned
notification; the caller can retry. Publication excludes reentrant owner, handle and
registration mutations with `completion_in_use`; passive status reads remain available.
During callback dispatch, nested `update()` still returns `reentrant_update`.
`registration:status()` reads `pending`, `queued`, `dispatching`, `delivered`, `failed`
or `cancelled`; retained tokens hold no observer/handle/owner after retirement.

`registration:dispose()` cancels pending delivery immediately. A pending record is
unlinked and its capacity returned; an already queued cancelled record keeps its slot
and observer-count charge until dequeued. Otherwise cancellation/re-registration churn
could invalidate promises already admitted. Cancellation drops the observer/method reference
immediately, but preserves the handle/owner until queued reclamation. An in-progress
callback cannot be revoked retroactively: disposal fails `completion_in_use`.
Disposing an observer prevents its other not-yet-started calls; updates reclaim those
registrations as cancelled without invoking it.

`owner:update()` snapshots at most `callbacksPerUpdate` initial FIFO entries, including
cancelled entries. Registrations added by a callback wait for another update, even if its
callback budget has spare capacity. Nested update fails `reentrant_update`.
Capacity/handle borrowing remains charged until an invoked callback returns. Each
registration is attempted at most once; callbacks are cooperative/non-yielding, not
preemptible. A narrow `pcall` isolates each callback, including an error whose object is
nil; other queued deliveries continue. Caught objects are never retained, formatted or
converted. Failed registration state and `getCallbackFailures()` expose the failure
explicitly. That getter returns a saturating 48-bit count and its saturation flag.
Updates do not silently claim the callback succeeded.

```lua
local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local CompletionQueue = require("statesync.core.CompletionQueue")
local CompletionObserver = require("statesync.core.CompletionObserver")

local Ready = Class.define("Ready", CompletionObserver)
function Ready:onComplete(handle, result)
    self.outcome = result
end

local budget = Budget:new({
    limits = Limits:new({ handles = 2, observers = 4, items = 4, bytes = 0 }),
})
local owner = CompletionQueue:new({
    budget = budget, maximumHandles = 2, maximumObservers = 4,
})
local observer = Ready:new()
local handle = owner:createHandle().value
local registered = handle:onComplete(observer)
assert(registered.ok, registered.error)
assert(owner:complete(handle, handle:getGeneration(), Result.success()).ok)
assert(observer.outcome == nil) -- No inline callback.
assert(owner:update().ok)
assert(observer.outcome.ok)
assert(handle:dispose().ok)
assert(owner:dispose().ok)
observer:dispose()
assert(budget:dispose().ok)
```

The completion fixture exercises this real implementation under LÖVE and standalone
LuaJIT. It is not evidence that the planned server, worker or storage backends exist.

Local lifecycle notifications use the separate
[implemented EventEmitter](Events.md#implemented-local-lifecycle-emitter), not completion
handles or typed/network events. Its update takes a bounded initial occurrence batch,
keeps the active head and revoked snapshot records charged through callbacks, isolates
listener/diagnostic faults and never dispatches inline. It requires drain-first retirement;
cleanup is retryable, including an explicit fenced-owner handoff when constructor rollback
fails. These local primitives do not qualify arbitrary provider callbacks as non-blocking.

## Implemented clock boundary

`core.Clock` supplies source-role construction/validation, a dedicated logger and local
disposal. Concrete subclasses override `now()` and initialize through `Clock.new`.
`core.GuardedClock:new({ source = clock, logger = optionalParent })` borrows a source;
construction does not sample it. `now()` returns `seconds` or `nil, reason`.
Observations must be nonnegative, finite and no greater than the bootstrap 2^32 seconds
(about 136 years), preserving useful floating-point resolution. Equal and forward
observations are accepted; a forward jump is never silently rebased.

Malformed/regressing observations, returned provider failures and provider exceptions
latch `invalid_clock_value`, `clock_regressed` or `clock_source_failed`. The guard neither
clamps to a plausible value nor automatically restores confidence. Subsequent reads
return the latched failure without sampling again. Authority owners must stop protected
work and requalify a new source/owner generation rather than reset an existing deadline.
Caught provider objects are never retained, converted or logged. Clock reads do not emit
records recursively into a logging pipeline that may itself depend on that clock.

`getFault()` and `getLastObservation()` read cached state without sampling or progress.
Disposal first fences built-in clock observations and closes only the guard's logger, not
its borrowed source. If diagnostic cleanup fails, `dispose()` raises
`clock_disposal_failed` and keeps the owner fenced for explicit retry; recursive cleanup
raises `clock_in_use`. A fenced clock cannot be admitted as a new source. This pure-Lua boundary
does not prove a provider monotonic or pause-safe: native source and lease assumptions
still need qualification. In particular, LuaSocket `gettime()` is a wall-clock API, not
a sufficient monotonic authority/deadline source.

### Explicit native sources and qualification limits

`adapter.love.LoveClock:new({ logger = optionalParent })` borrows `love.timer` and reads
only `getTime`, never `step`, `sleep` or a frame update. `adapter.system.SystemClock:new`
uses the optional LuaSystem `monotime` API, not `gettime`. Native module availability is
required when selecting the adapter; absence fails explicitly without a wall-time fallback.
Neither adapter is imported by core. Pass the selected instance into a `GuardedClock`.

The reference versions are LÖVE 11.5 and LuaSystem 0.7.1. Their pinned source contracts are
[LÖVE's timer](https://github.com/love2d/love/blob/11.5/src/modules/timer/Timer.cpp)
and [LuaSystem's timer](https://github.com/lunarmodules/luasystem/blob/v0.7.1/src/time.c).
LÖVE uses QueryPerformanceCounter on Windows and monotonic POSIX clocks on the qualified
Linux build (its native fallback path is not a qualified authority profile).
LuaSystem uses GetTickCount64 on Windows and CLOCK_MONOTONIC on Linux.
The Windows LuaSystem path is coarse and not a sub-frame work-budget timer; use the
qualified LÖVE source for that host. Linux CLOCK_MONOTONIC does not include system suspend.

Native observation smoke tests establish functional delegation, bounds, local disposal
and no frame stepping on the tested hosts. They do **not** establish drift bounds,
suspend safety, consensus-lease eligibility or a numeric latency guarantee. Those
feature-local qualifications remain mandatory; a finite monotonic sample alone is not
proof that a paused owner may execute protected work.

Library-controlled runtime work must not synchronously wait for I/O, another thread, a
lock, a timer, a peer, a quorum or a storage barrier. This applies to constructors, startup,
updates, getters, shutdown, adapters and workers, not just the game frame. A worker does
not make a blocking call acceptable. A pending operation is a state, not a thread waiting.
The host must keep driving the relevant updates; no progress is promised after it stops.

This is not a hard real-time guarantee: OS scheduling, page faults, garbage collection,
runtime/module loading and game or third-party code can delay execution. Injected providers
and game handlers must obey the same contract; the library cannot preempt arbitrary Lua or
prove that a provider is honest. Measure and report violations after control returns.

## Patterns and operation contract

| Pattern | Planned use |
| --- | --- |
| Reactor / state machine | Advance DNS, socket readiness, connect, handshake, retries, shutdown, transfers and quorum work in bounded steps. |
| Asynchronous completion / Observer | Return an admission `Result` containing a handle, or an existing feature's handle with explicit admission failure; report completion through its status or a `CompletionObserver` on the owner update. |
| Adapter / Strategy | Inject non-blocking resolver, storage, HTTP, console and platform implementations; reject unsupported capabilities explicitly. |
| Bounded producer-consumer / backpressure | Bound each queue, bytes, concurrency, retries and per-update work; reject or defer admission without blocking. |
| Snapshot / versioned staging | Spread capture and validation across updates while preserving one consistent world revision and atomic publication. |
| Supervisor / generation fence | Detect failed workers asynchronously, reject stale completions and retry only when the feature's safety contract permits. |

`Result.ok` for an asynchronous operation means **accepted**, not bound, sent, committed
or completed. Its `value` is the documented handle. Existing APIs returning a handle directly
expose admission failure on that handle rather than hiding it. `handle:status()` is a read-only
snapshot; `handle:result()` returns the terminal `Result` or `nil` while pending.
`handle:onComplete(observer)` registers a `CompletionObserver` and returns
without waiting. Deliver completion at most once per accepted registration through the owning update,
including when an observer registers after completion; registration never invokes it inline.
Reserve bounded delivery capacity at registration and release it on delivery or disposal;
when capacity is full, return a failed `Result` instead of losing an accepted notification.
Retain the terminal result until handle disposal. Immediate admission errors are returned directly; later errors are
available on the handle and through the feature's documented error/health events.
The implemented low-level factories are `Result.success(value?)` and
`Result.failure(code)`. The envelope rejects normal assignment; it does not deep-copy or
freeze its payload. Stable failure codes contain at most 64 lowercase ASCII identifier
bytes. These value objects have no independent logger; the producing component reports
failures. As with other Lua objects, direct raw/metatable manipulation is outside the API.
Cancellation requests future work stop, but cannot undo already sent bytes or committed
effects. Deadlines advance from the injected clock in `update`, without sleeping or
spinning. An uncertain durable commit remains pending or unknown until proved; cancellation
or timeout must not claim it was aborted. Exactly-once external effects are not implied.

For example, `server:start()` and `metrics:start()` return an admission result containing
a lifecycle handle. Drive their respective `update(dt)` while starting; only its successful
terminal result means the listener is ready. `server:stop()` and `metrics:stop()` similarly
initiate shutdown and return handles. Keep driving updates through completion. A failed
or expired drain reports its unresolved work and preserves fencing and durable state;
it must not manufacture a safe leave or silently discard committed work.

Behaviour bind/activate/deactivate/unbind/state-reaction methods obey the same non-yielding
bounded contract. They may request supported asynchronous resources after commit, never
wait on them or use a coroutine as persistent gameplay state. Revoke activation owners
immediately, cancel only owned work, and fence late completions by entity/world/activation
and applicable authority/session/content generations. External cleanup may stay pending
without keeping an old binding eligible; report failures and retain bounded cleanup
ownership. See [Entity behaviours](Behaviours.md).

For example, the game can observe startup without pausing its frame:

```lua
local started = server:start()
assert(started.ok, started.error)
local startup = started.value
local reported = false

function love.update(dt)
    server:update(dt)
    local result = startup:result()
    if result and not reported then
        reported = true
        if result.ok then
            game:onServerReady(server)
        else
            game:onServerStartFailed(result.error)
        end
    end
end
```

`server` and `game` are game-supplied objects in this example. An observer object can
replace the status check; neither approach blocks.

## Required backends

| Boundary | Non-blocking contract and unavailable behavior |
| --- | --- |
| UDP / TCP | Numeric addresses and verified non-blocking socket operations, zero-timeout readiness checks, finite per-update byte/operation budgets. Report `would_block` or enqueue within bounds; no hidden name lookup. |
| DNS | Use an injected asynchronous resolver with bounded requests and deadline, or accept a numeric address. Without one, a hostname fails explicitly; never call synchronous `socket.dns.toip`, including at startup or in a worker. |
| File, cache and journal | Use an injected genuinely asynchronous storage adapter with bounded chunk operations and completion notifications. LÖVE filesystem calls and worker placement alone do not prove this capability. If unavailable, reject the requested feature/profile explicitly; memory-only operation remains available when explicitly selected. Durability additionally needs a proven asynchronous barrier and the selected failure model. |
| HTTP, TLS and telemetry | Use a non-blocking HTTP/TLS state machine or compatible injected asynchronous adapter. Console output also needs a non-blocking sink; no direct `print`/`io.write` fallback from library runtime. Failed or full telemetry queues drop and count only where that feature permits. |
| Logging adapters and formats | Capture typed safe records only on emission; format/write on bounded telemetry updates. Inject class-based async stream/file providers, including rotation/close metadata work. Independent destination queues never backpressure gameplay; partial writes, failed flushes and unknown delivery remain explicit. See [Logging](Logging.md). |
| Kubernetes and external providers | Token/certificate reads, DNS, HTTP watches, authentication and any durable backend use these same asynchronous capabilities, with bounded queues and explicit degraded/failure status. |
| Workers and channels | Only use a scheduler, channel and completion/reclamation APIs whose operations satisfy this contract. No `Channel:demand`, `Thread:wait`, blocking socket/HTTP/filesystem call, positive-timeout poll, sleep, or busy-spin loop. A host reactor may schedule work on readiness/timers without a library thread waiting; otherwise that worker configuration is unsupported. |
| World/root provisioning and STI resources | Constructor validates bounded local registries only. `start`/`update` incrementally prepare configured roots/content and reserve system registrations; unavailable parser/store/native capabilities fail the lifecycle handle before admission. An empty basic root requires no STI runtime or file access. Final activation remains a bounded non-yielding commit. |

Do not silently substitute blocking startup DNS, `love.filesystem`, synchronous HTTP,
stdout, a blocking worker, or a weaker storage profile. Verify platform-specific socket,
channel and backend behavior rather than inferring it from an API name or thread boundary.
Native operations that cannot be split must have bounded inputs and be measured; reject or
redesign those that cannot meet the feature's work budget. Optional unsupported features
fail explicitly and do not prevent an otherwise supported standalone configuration.

### LuaSocket TCP

LuaSocket TCP supports non-blocking I/O: create sockets explicitly and call
`settimeout(0)` before connect, accept, send or receive, including on each accepted
socket. Drive a bounded TCP/HTTP reactor from `update`, using numeric addresses and
zero-timeout readiness checks. A connect timeout can mean **in progress**; a send/receive
timeout can include partial data, which must be retained with its offset and resumed on a
later update. Handle EOF and other errors explicitly. Never enable a blocking close/linger.

Readiness is a hint, not proof of a successful connection or successful next I/O. Verify
connection completion and pending socket errors using an API validated on the target
LuaSocket version/platform; if that cannot be done reliably, reject that backend.
LuaSocket documents false writable readiness on Windows and that listener readability
does not guarantee an immediate accept. Bound `select` socket counts and work, handle
spurious readiness and `timeout`, and never loop until ready within one update.
`settimeout(0)` does not make hostname resolution or high-level HTTP helpers asynchronous.
Use an injected async resolver for names and a non-blocking HTTP state machine rather than
assuming `socket.http.request` is safe.

See the LuaSocket [TCP reference](https://lunarmodules.github.io/luasocket/tcp.html) and
[`socket.select` reference](https://lunarmodules.github.io/luasocket/socket.html#select);
verify the version actually shipped by each supported LÖVE/LuaJIT target.

## Consistency, saturation and lifecycle

- All queues, pinned versions, buffers, handles and work slices have configured limits and
  documented overflow. Large schema builds, captures, restores, compression, hashing and
  fan-out must use bounded incremental work or be explicitly rejected before admission.
  Atomic commands and commits remain bounded in-memory critical sections; they do not
  perform I/O or suspend. Game callbacks are cooperative, not preemptible.
- Checkpoint capture pins a tick-consistent revision and uses bounded copy-on-write or
  equivalent versioned staging to encode it over updates. Reserve version/queue capacity
  before capture; on exhaustion fail or abort explicitly and release pins, never publish a
  mixed snapshot. Validate a restore incrementally into staged state and publish atomically.
- A cluster partition can make a transaction or strong read **unavailable** indefinitely.
  Return an unavailable result or a bounded pending handle; preserve durable reservations
  until the decision is proven. This sacrifices availability, not thread responsiveness.
- Workers use bounded messages and generations. Stop admission, request cancellation and
  observe exit through non-blocking status/completion; never join synchronously. Fence late
  results and retain resources until safely reclaimed. Bound quarantined workers and refuse
  restart with degraded health when that bound is reached. A platform unable to guarantee
  safe non-blocking ownership transfer/reclamation cannot enable that worker path.

## Resource reservations and workflow budgets

R011-R020 in the [risk register](RiskResolutionPlan.md#runtime-resources-and-lifecycle)
make boundedness compositional. Charge owner and shared host/process budgets before
retaining bytes, elements, Lua/native overhead, encoded copies, handles, pinned revisions,
backend queues or quarantines. Include conservative declared provider overhead; unsupported
unknown costs cannot be treated as zero. Roll back reservations on precommit rejection,
not obligations after commit.

Every workflow owns one deadline, admission reservation and bounded attempt budget.
Nested retries consume it and never reset its deadline; transport retry bounds remain
separate but consume the same aggregate work/byte capacity. Unknown durable outcomes outlive
an expired caller workflow as retained records, not an implicit new request.

Qualify each provider operation, including open/resolve/flush/rotate/close. Asynchronous
append alone does not qualify a blocking lifecycle. Determine the largest indivisible
callback/native unit and reject excessive supported inputs before invoking it. Timing a
callback reports an overrun after return; it does not preempt or undo it.

Capture admission reserves pinned-version bytes and has a finite age/work allowance.
Exhaustion aborts the uncommitted capture and releases pins; health exposes the age of the
last usable recovery cut. Quarantine exhaustion refuses unsafe restart and reports when
host process replacement is required. Cancellation never authorizes buffer reuse until
termination/reclamation is proved.

Every asynchronous example must inspect terminal handle results before reporting readiness
or persistence and dispose retained terminal results when no longer needed. Register one
update/lifecycle owner for shared providers; borrowers do not double-pump or close them.

## Verification

Add deterministic tests with never-completing resolver, storage, HTTP, quorum and worker
doubles: calls return admission or explicit failure, updates and unrelated entities progress,
and queues/work stay within exact limits. Exercise pending startup, completion, deadlines,
late results, cancellation, full queues, snapshot consistency, drain failure and unavailable
strict transactions without relaxing durability. Trap forbidden blocking APIs in library and
worker paths, test zero-timeout polling and numeric-address-only behavior, and run supported
platform backend conformance tests with a watchdog. Check LuaJIT and LÖVE separately.
Watchdogs and scheduling measurements provide evidence, not proof of hard real-time behavior.
See [Testing](Testing.md) and [Threading](Threading.md).
