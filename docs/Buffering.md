# Buffering and flow control

> **Status: implementation started.** Accounting primitives, local sequences, token buckets,
> bounded slot pools, a fixed FIFO and completion ownership exist. The in-memory transport
> has its own bounded datagram queue; connection and replication queues remain planned.

The shared `core.Limits` value primitive and bootstrap no-output logging bounds are
implemented. `Limits:new(values)` copies 1–90 ASCII-named nonnegative integer bounds,
each at most 2^48−1. `get` rejects unknown names; `has` tests declaration. `toTable`
returns an independent copy; `with(overrides)` creates a new profile and rejects unknown
override names. Profiles and their nested indexes reject ordinary mutation.
`Limits.bootstrap()` returns immutable bootstrap ceilings, not a mutable game-wide
configuration. Hierarchical scalar accounting is implemented as described next;
selected codec/native/RSS workloads have focused evidence, not universal accounting.
The connection and replication queues described below remain planned; see
[Packet layer](PacketLayer.md#transport) for the implemented in-memory datagram queue.
The standalone receive [acknowledgement window](PacketLayer.md#implemented-receive-acknowledgement-window)
reserves fixed identity slots; it does not retain frames or implement connection queues.
The local [message declaration registry](Schema.md#implemented-local-message-declarations)
uses fixed message, field and logical-byte reservations; its frozen stream map has separate
admission. Bootstrap ceilings are 256 messages, 64 fields per message, 64 bytes per
identifier and 262,144 logical declaration bytes.
Each local component declaration separately reserves `2 + 5 * maximumFields` items,
while its names, type signatures and encoded explicit defaults consume the schema's
existing declaration-byte limit. Encoding a default also borrows a separately admitted
temporary writer, whose failed retirement remains retryable through the schema.
Each local entity declaration reserves
`3 + 20 * maximumFields + min(maximumComponents, 64) + maximumOperations`
items. Its resolved positional format, including inherited type signatures, is charged
against the same byte limit before any schema freeze is published. A distinct client-visible
projection format, needed when server-only fields exist, is also charged before publication.
Each local operation separately reserves `2 + 4 * maximumFields` items and charges its
semantic names, explicit stream and parameter signatures to the declaration-byte limit.
Each local service reserves two items; its operations have separate admissions.
Each local typed event reserves `2 + 5 * maximumFields` items and charges payload names,
explicit stream names, signatures and encoded defaults to schema declaration bytes.
Each schema-local named type reserves four items; its name and canonical named signature
consume the schema's configured declaration-byte capacity.
Each explicitly declared schema stream separately reserves two items and charges its
name plus one byte against declaration capacity. The frozen stream map has separate
name and byte admission.
Local message binding pre-admits one item plus seven per included message, then owns
separately budgeted codec plans. Each progress call compiles at most `schemaBindWork=32`
definitions; incomplete or failed bindings do not publish their staged plans. Opt-in
service-operation and event payloads count towards the same bound and ID limit.
The [reliable sender retention](PacketLayer.md#implemented-reliable-sender-retention)
reserves fixed window metadata and actual admitted payload bytes; acknowledgements retire
individual messages but cannot advance past a missing earlier ID.
The [packet association owner](PacketLayer.md#implemented-packet-to-message-associations)
pre-admits bounded reference slots and keeps resolved records until their outcomes are polled.
Packet admission reserves `1 + 6 * maximumOwners` items for participant and
completed-fragment queue bookkeeping; each completion queue separately reserves its slots.
The fragment identity registry reserves `1 + 10 * capacity` items; its block receivers
charge their own metadata and actual staged, retained and completed bytes to the borrowed
budget. Use a dedicated child budget when an independent aggregate limit is needed.
The [packet-body receiver](PacketLayer.md#implemented-packet-body-receiver)
reserves fixed mapping/staging slots, 19 additional items when fragment admission is
enabled, and a 1200-byte temporary-frame allowance; its borrowed output queue and reliable
receive owners account retained frames separately.
The [established-packet receiver](PacketLayer.md#implemented-established-packet-receiver)
reserves one item and the token length plus 16 scratch bytes; its borrowed bounded reader
accounts the entire datagram separately.
The [established-packet sender](PacketLayer.md#implemented-established-packet-sender)
reserves one item plus twice its maximum datagram size and the token length for transient
signed bytes; its borrowed writer, packet tracker and association owner account separately.
The [established-message coordinator](PacketLayer.md#implemented-established-message-coordinator)
reserves `4 + 8 * bindingCount` items and one maximum-datagram scratch allowance. Its
reliable send owners independently reserve each retained frame and its receive owners
independently account admitted delivery payloads.
The [established endpoint router](PacketLayer.md#implemented-established-endpoint-router)
reserves one item plus one per configured connection slot; it borrows transport and connection
owners, which retain their own accounting.
The [reliable-unordered receiver](PacketLayer.md#implemented-reliable-unordered-receive-retention)
separately bounds its deduplication horizon, staged/queued delivery slots and payload bytes.
The [reliable block sender](PacketLayer.md#implemented-reliable-block-send-retention)
charges its complete parent payload and fragment state until all fragments are acknowledged
or the owning connection has failed.
The [fragment receiver](PacketLayer.md#implemented-single-block-fragment-reassembly)
charges received bytes individually and reserves a second complete-output buffer before
committing a final fragment. Its consumer queue requires separate admission.
The [adaptive send-budget primitive](PacketLayer.md#implemented-adaptive-send-budget-primitive)
reserves one metadata item and bounds datagram-byte credit by its configured burst; it does
not reserve packet storage or represent a connection queue.
The [liveness tracker](PacketLayer.md#implemented-liveness-tracker) reserves one metadata
item and stores no packets or peer progress history beyond its latest accepted counter.
The [numeric profile-vector selector](PacketLayer.md#implemented-numeric-width-selection)
reserves `1 + 4 * slots` metadata items for at most 32 ordered slots; a rejected selection
does not publish a partial vector. The companion bootstrap offer reserves `1 + 6 * slots`
items for its published and staged fields; packet buffers are accounted separately.
The [type descriptor decoder](Schema.md#implemented-wire-type-descriptor-decoder) reserves
result capacity before accepting input and transfers that reservation with a completed
type. Descriptor node count and progress transitions are separately bounded.

## Implemented accounting primitives

`Budget:new({ limits = Limits:new({ bytes = 1024, items = 16 }),
parent = optionalParent, maximumReservations = optionalCount, logger = optionalParentLogger })`
constructs a dedicated accounting scope with its own derived logger. Child dimensions
must exist in the parent and cannot exceed its ceilings. A child uses its accounting
parent's logger unless an explicit logging parent is supplied.

`budget:reserve({ bytes = 100, items = 1 })` returns a `Result` whose `value` is an immutable
`Reservation`. Admission checks every requested dimension and every ancestor before
charging anything. Sibling usage competes under the shared parent. Empty/malformed
requests, unknown dimensions, resource exhaustion, metadata exhaustion and counter
exhaustion fail explicitly with no accounting change. Zero amounts still consume one
reservation slot. `reservation:isActive()` is read-only; `release()` is idempotent and
cannot release a later admission. Owner-local ids never wrap.

`getUsage(name)`, `getActiveReservations()` and `getLimits()` inspect local-plus-descendant
usage and immutable local ceilings. `dispose()` refuses with `budget_in_use` while
children or accounting remain, rather than freeing their obligations; a retired scope
rejects new work with `budget_closed`. Release physical/native resources before releasing
their accounting. Tokens are immutable capabilities reported by their owning Budget,
not independent runtime logging owners. Do not construct them separately.

Bootstrap metadata caps are 4,096 live budget nodes, depth 8, 256 direct children,
and 65,536 active reservations per Lua state. Each node additionally caps its entire
subtree (default 1,024 at a root, inherited by children). `maximumReservations` can
reduce/raise the root count within the state ceiling; a child cannot exceed its parent.
Each profile has at most 90 dimensions, each reservation request at most 64, and each bound/amount is at most
2^48 - 1. Constructor/overload failures are explicit, not unbounded waiting.

This is allocating lifecycle/preflight accounting: admitted tokens, request copies and
result envelopes have explicit allocation cost. It is not yet a pooled hot-path queue
reservation backend, a native-memory measurement, or an implementation of all queues.

### Non-reusing local sequences

`core.Sequence:new({ budget = parentBudget, first = 0, maximum = maxId,
logger = optionalParent })` admits one `items` slot before deriving its dedicated
logger. `first` defaults to zero; `maximum` defaults to 2^48−1. Both are exact
nonnegative integers, `first <= maximum`. Invalid declarations/admission fail before
publishing an owner; logging initialization failure releases the slot unless rollback
fails, in which case construction throws the fenced owner for disposal retry.

| Method | Implemented contract |
| --- | --- |
| `take()` | Returns one integer or `nil, reason`. Zero is a valid identifier. |
| `takeRange(count)` | Returns inclusive `first, last` or `nil, nil, reason`. The positive integer count may be at most 2^48; the entire range is admitted atomically in constant work. |
| `peek()` | Returns the next identifier without issuing it, or `nil, reason`. |
| `getRemaining()` | Returns the number of unissued values, including zero after exhaustion; `nil, "sequence_closed"` after retirement. |
| `dispose()` | Idempotently closes this owner and releases its slot/logger, not borrowed parents. Never reopens or reclaims issued IDs. Cleanup failure raises `sequence_disposal_failed` and retains remaining ownership for retry; recursive cleanup raises `sequence_in_use`. |

Malformed range counts fail `invalid_sequence_count`. An exhausted namespace fails
`sequence_exhausted`; an oversized batch while a smaller tail remains instead fails
`sequence_range_unavailable`. Both leave the counter unchanged. Retired allocation and
inspection fail `sequence_closed`. There is no reset, wrap, decrement or return-ID API.
A zero-based maximum of 255 represents **256** values; the full maximum of 2^48−1
similarly permits the exactly representable count 2^48. Counts are not highest IDs.

These are local owner-scoped values, not global entity identities, durable epochs, lease
proofs or a reconnect protocol. Two independent owners can issue equal values; their
session/world/generation namespaces must distinguish them. Disposing/replacing an owner
does not prove a new connection may reuse its old namespace. Protocol owners still need
capacity admission and drain/reconnect policy before exhaustion, rather than wrapping.

The fixed 10,000-range/4 KiB Lua-heap fixture includes owner dispatch, passive inspection
and atomic progression after fixed short warm-up batches. No resource token, result
envelope or array is created per issued identifier. The slot accounts for cold metadata,
not the identifiers or any corresponding jobs, queued payloads or native resources.

### Bounded slot pools

`core.Pool:new({ budget = parentBudget, capacity = slots, logger = optionalParent })`
admits `capacity + 1` logical `items` in one cold reservation and derives a dedicated
logger. Capacity is a positive integer no greater than the bootstrap `poolItems=65536`
ceiling; it does not default to that ceiling. Cold initialization creates the full free
stack, private slot records, exact owner-local identity index and immutable reusable
slot capabilities. Metadata creation precedes the final external logger acquisition;
initialization failure releases unpublished admission. As elsewhere, a provider owns
resources it acquires but never returns.

| Method | Implemented contract |
| --- | --- |
| `acquire()` | Returns `slot, generation` or `nil, nil, reason`, without allocating a token, result or payload per loan. |
| `release(slot, generation)` | Returns a shared `Result`; only the exact original capability and current captured generation can return a borrowed slot. |
| `getCapacity()` | Stable originally reserved slot count, including after retirement. |
| `getAvailable()` | Passive free-slot count; `nil, "pool_closed"` after cleanup starts. Advisory storage count, not a loan or generation-availability promise. |
| `getInUse()` | Passive outstanding loan count. |
| `dispose()` | Refuses outstanding loans; otherwise fences admission, retires owned logging and then releases accounting. Idempotent after success. |
| `slot:getIndex()` | Stable one-based index for separately owned record arrays or struct-of-arrays storage; remains readable after retirement. |
| `slot:isBorrowed(generation)` | Passive eligibility check for that captured generation only; does not issue, renew or reveal a replacement generation. |

Slots are reusable; **loans are not**. Capture both return values from `acquire` and retain
the scalar generation unchanged through the loan. Generations increase owner-wide from
1 through 2^48−1, never wrap/reset, and fail `pool_generation_exhausted` afterwards even
when free slots remain. Equal indices/generations from another pool confer no permission.
Full admission fails `pool_exhausted` without consuming a generation. Reuse is LIFO;
neither fairness nor a durable/cross-process identity is implied.

Foreign/forged capabilities fail `invalid_pool_slot`; malformed generation domains fail
`invalid_pool_generation`; stale, wrong-current-generation and duplicate returns fail
`stale_pool_lease`. These failures leave live loans and the free stack unchanged.
Capabilities are not inspected through arbitrary supplied metamethods.
Busy disposal fails `pool_in_use` without revoking valid outstanding loans.
Cleanup reentrancy also fails `pool_in_use`. A throwing diagnostic cleanup returns
`pool_disposal_failed`, keeps admission closed (`pool_closed`) and retains the reservation
for explicit retry; a refused reservation release is handled the same way. If constructor
rollback cannot release its reservation, construction throws the fenced pool owner for
explicit disposal retry. Successful retirement clears capability-to-owner references so a
retained old slot does not pin the retired owner/logger graph.

This is a **slot allocator**, not an object factory, payload cache, native arena, deferred
reclaimer or automatic object-reset API. The owning feature separately admits and
preallocates actual record/SoA storage, bounds bytes and work, and proves no asynchronous
user retains a record before returning its slot. Clear payload references and retire
native resources **before** `release`; generations fence library loans, not arbitrary
external references to caller-owned mutable records. Metadata admission is not a deep-heap
measurement, and the 65,536-slot ceiling is not a qualified cold-frame latency claim.

```lua
local slot, generation, reason = pool:acquire()
if not slot then
    -- Report or propagate this finite admission refusal; do not overwrite a live record.
    return nil, reason
end
local index = slot:getIndex()
records[index] = preparedRecord -- separately admitted caller-owned storage
-- Once every borrower has finished, clear before return:
records[index] = nil
local released = pool:release(slot, generation)
if not released.ok then return nil, released.error end
```

Focused identity/lifecycle tests include a real fixed 10,000-cycle two-concurrent-slot
acquire/return probe with the shared isolated warmed-path 4 KiB Lua-heap guard.
Construction, payloads, active diagnostic output, native/RSS and whole-frame JIT-cache
churn are outside that measurement. No packet/message/snapshot owner uses this pool yet.

### Bounded rate admission

`core.TokenBucket:new({ budget = parentBudget, clock = qualifiedClock,
capacity = burstTokens, rate = tokensPerSecond, logger = optionalParent })` requires
positive integer capacity/rate, each at most 2^48−1. It reserves one `items` slot
before deriving dedicated bucket and guarding-clock handles. The underlying `Clock`
is borrowed, must satisfy the nonblocking role, and is never disposed by this owner.
Failed initialization retires admitted ownership and throws a stable failure code.
If rollback itself fails, construction instead throws the fenced `SyncTokenBucket`
owner; retain it and retry `dispose()` explicitly. It never becomes a usable partial
bucket or silently loses a charged reservation. An enclosing owner must retain that
nested cleanup capability, as the active logging capture owner does.

| Method | Implemented contract |
| --- | --- |
| `update()` | Samples the guarded source once, applying finite nondecreasing seconds and bounded refill. Returns `true` or `false, reason`. Call from the owning update before processing rate-controlled work. |
| `tryConsume(cost)` | Consumes the entire positive integer cost or returns `false, reason, retryAfterSeconds?`. It never samples time, waits, queues, allocates a receipt, borrows future tokens or partially consumes a cost. |
| `getAvailable()` | Returns cached whole tokens or `nil, reason`, without sampling/refilling. Advisory availability is not an admission or reservation. |
| `dispose()` | Returns a shared `Result`. Closes admission and releases owned guard, logger and slot, not the underlying source. Idempotent after success. |

Construction does not sample time. Before the first successful `update`, admission and
availability fail `token_bucket_uninitialized`. That first update makes one full burst
available; it does not credit idle time from an invented construction timestamp.
Later updates retain fractional tokens and cap replenishment at capacity, even after
large jumps. Repeated/equal observations add no credit. Reads/consumption between
updates cannot refill, so one frame's packet loop does not repeatedly call a host timer.

Malformed/zero/fractional/out-of-ceiling costs fail `invalid_token_cost`; a valid cost
larger than this burst fails permanently with `token_cost_exceeds_capacity`.
Insufficient currently cached credit fails `rate_limited` without consuming the remaining
tail. Only this failure includes `(cost - cachedTokens) / rate` as an advisory seconds
duration, relative to the **last sampled observation**. It is not a wall-clock deadline,
promise, queued retry or reserved capacity; update and retry under the normal work limits.
There is no zero-cost admission, refund, reset or negative-debt API. Accepted work burns
its cost even if a later send fails or is cancelled.

Regressing, malformed, retired or throwing clock sources fail `clock_failed`, including
if the initial burst was not yet used. The fault stays latched even if the source later
looks healthy; construct a deliberately owned replacement generation, not a time clamp.
Calls during clock observation/cleanup refuse with `token_bucket_in_use`, preventing
recursive observation, double spending and disposal inside a provider callback.
Retired admission/update/availability fail `token_bucket_closed`.
Cleanup failure returns `token_bucket_dispose_failed`, leaves admission closed and
retains the still-owned slot for an explicit disposal retry. Accounting is released only
after all preceding owned-resource retirement succeeds.

Refill uses Lua numbers in qualified clock seconds, retaining ordinary floating-point
time/credit precision. This is bounded traffic/work rate admission, **not** an authority
lease, durable quota ledger, hard real-time enforcement or timer-resolution guarantee.
The item accounts for cold metadata, not payload bytes, queued jobs or native allocations.
No endpoint uses it yet. Future owners must combine rate gates with separate queue/byte/
work admission, finite global and peer classes, fair scheduling and bounded retry policy.

Focused tests include exact fractional progress, no partial spend, initial observation,
burst saturation, source faults, reentrancy, construction rollback and cleanup retry.
A fixed 10,000-cycle/4 KiB warmed Lua-heap probe includes the actual update, guarded
clock observation and weighted admission; it is not native-memory or throughput evidence.

### Primitive codec-plan admission

Immutable primitive types and `Format` definitions are cold caller-owned declarations,
with at most 64 fields, bounded signatures and checked cumulative bit arithmetic.
Enum declarations additionally cap value count at 4,096, each UTF-8 name at 64 bytes and
the type descriptor at 65,535 bytes; excess metadata is a declaration failure, not
silently truncated or exempted from the enclosing format-signature ceiling.
Named numeric flags reuse bounded enum-name capture with their own `flagNames=48` ceiling;
values are exact packed masks, not table allocations or unbounded name dictionaries.
Quantized declarations capture exactly three finite scalars, clamp policy, a derived
0–48-bit width and a fixed 27-byte semantic descriptor. Exact endpoint reconstruction
and conservative floating-point separation fail at declaration, before codec admission;
there is no unbounded grid table or per-code metadata. Direct/compiled quantization
materializes only Lua numbers and reuses the existing packed whole-field preflight.
See [quantized scalar support](Codec.md#implemented-quantized-scalars). This does not
account for game-created values or qualify arbitrary decimal grids/native/RSS behavior.
Nullable scalar/enum/flag descriptors include their child in that same ceiling. Exact bit-context
measurement and nonreserving packed-capacity preflight include marker/internal padding;
failed child parsing rolls back only scalar cursor/cache state, never validity or input bounds.
Bounded recursive arrays add aligned canonical count prefixes, but no terminal barrier.
Their maximum is at most 65,535; all array/struct/optional layers count toward depth 16.
Each field and entire positional format is capped at 65,536 maximum logical decoded
containers/value slots (`1 + maximum * childItems` for an array), including zero-bit
children. This is a declared expansion bound, **not automatic retention admission**:
array reads intentionally allocate explicit-n tables and native children retain snapshots.
Features must separately admit/own decoded retention before calling them; reader input
reservations and codec plan slots do not cover it. `getMaximumDecodedItems()` on types/
formats supports that planning, not deep byte measurement. Validating skips allocate no
array tables/snapshots. Complete failed array fields restore cursor/cache including count/
alignment progress, without reopening validity or slices. See [arrays](Codec.md#implemented-bounded-arrays).
Named structs reuse bounded ordered Format declarations, adding semantic property names
and one decoded map container to the child-item sum. Name-sensitive descriptors remain
within the type ceiling; the enclosing positional signature remains independently bounded.
Struct reads allocate caller-owned maps, including empty zero-bit maps; array expansion
therefore counts their containers even when no child payload bytes exist.
Precompiled child entry points and validating skips create no decoded map per operation.
See [named structs](Codec.md#implemented-named-structs) for exact shapes and alignment.
`FormatCompiler` admits one `items` slot; each returned primitive codec reserves one
owner plus one logical plan slot per field from the same hierarchical Budget.
Unavailable capacity returns `codec_capacity_unavailable` before publication.
Constructor/logger failure rolls back unpublished plan slots. The current compiler has
no hidden/unbounded cache: every successfully returned codec has independent ownership.

Transferred codecs remain admitted after compiler disposal; the caller explicitly retires
them. Cleanup failure fences that owner and retains its slots until a successful retry.
Logical slots do not measure deep Lua heap, reserve encoded/decoded payload bytes or promise
RSS return. Byte owners retain their separate fixed storage/input admissions.
The implemented storage/message and binary-content ceilings are 262,144 bytes. A full-size
output/input pair reserves 524,288 logical bytes and at least 262,145 items, before compiler/
plan slots. Metadata and content ceilings are not storage grants. Prefixes count toward the
message: one four-byte-prefixed binary field fits at most 262,140 content bytes.
Actual full-size cold-storage/two-distinct-snapshot fixtures separately cap measured Lua heap,
process RSS and reported-high-water growth at 8 MiB per backend; these are finite workload
observations, not deep logical accounting or a negotiated host profile.
Explicit native typed plans reuse the per-reader/writer eight-byte workspace admission;
their immutable definitions own no workspace/logger. Full scalar materialization remains
caller-owned decoded retention, not free storage covered by the scratch reservation.
The compiled lifecycle fixture separately preadmits 20,002 scalar slots/160,016 bytes and
keeps it charged through byte-owner retirement. No native snapshot is a scratch alias.
Intrinsic format maximums are not storage grants. Whole-message preflight checks actual
values plus existing writer/header alignment before any compiled field changes storage.
See [implemented codec plans](Codec.md#implemented-primitive-types-and-format-plans)
for exact sizing, finite failures and the still-pending cache/profile/native-memory gates.

### Capacity-reserved FIFO

`RingBuffer:new({ budget = parentBudget, capacity = itemCount, maximumBytes = byteCount,
logger = optionalParent })` requires a live Budget with `items` and `bytes` dimensions.
It reserves the full capacity once before initializing reusable slots (at most 65,536).
Constructor initialization failure releases that accounting before raising an explicit
declaration error. If rollback cannot release accounting, it instead throws the fenced
queue owner so the caller can retain it and retry disposal. The dedicated logger is
derived from the supplied parent or Budget.

`push(value, bytes)` returns a shared admission Result, never evicts an admitted value,
and does not allocate a new resource token or result per item. Nil is invalid; false is
a valid payload. Costs are finite nonnegative integers and cannot undercharge string
length. Opaque object costs remain the owning component's responsibility; this is not
deep-memory introspection. Slot and byte overflow leave the queue unchanged.
`peek`/`pop` return `value, bytes`, nil when empty, or `nil, nil, "queue_closed"` after
retirement. `getCount`/`getBytes` inspect current queued use, whereas the parent Budget
retains the entire reserved capacity. Pop clears the retained item reference.
`peekAt(index)` returns the same value/cost tuple for an occupied one-based FIFO-relative
slot, without rotation, consumption, reference copying or cursor advancement. It follows
logical order across physical wraparound. Empty/out-of-range/noninteger/type-invalid
indices return `nil, nil, "invalid_queue_index"`; retirement returns `queue_closed`.
The bounded structured [log history](Logging.md#implemented-structured-history) uses
this read port rather than accessing ring internals or destructively rotating the FIFO.

`dispose()` refuses with `queue_in_use` until explicitly drained, and also rejects
recursive cleanup. It fences access before retiring diagnostics and releasing capacity.
If cleanup fails it returns `queue_disposal_failed`, retains the outstanding reservation
and permits explicit retry; it never closes the parent Budget/logger.
Managed array reclamation still follows Lua GC; accounting is not a native/RSS claim.
The focused warmed scalar-cycle fixture fixes a 4 KiB Lua-heap growth ceiling over 10,000
push/pop cycles. It does not qualify caller-created values, native memory or elapsed time.

### Completion delivery capacity

The implemented `CompletionQueue` reserves `handles` and `observers` counts plus an
`items`/`bytes` FIFO reservation once. Pending observer registration already consumes
delivery capacity; terminal completion cannot lose accepted notifications to ordinary
queue contention. Queued cancellation retains that capacity until reclamation, preventing
tombstone churn from over-admitting. Counts remain charged through callback return.
Updates process only a bounded initial batch, including cancelled entries. Pending jobs
and notification-bearing terminal handles prevent teardown. Terminal payload/native
byte costs remain feature-owned and separately reserved, not inferred from opaque queue
references. See [completion ownership](NonBlocking.md#implemented-completion-ownership).

### Local lifecycle notifications

The implemented local `EventEmitter` captures at most 64 names and reserves its fixed
argument-record/FIFO capacity plus listener capacity at construction. For capacity Q and
listener limit L it holds `2Q + 1` Budget `items`, L `listeners`, and zero FIFO bytes.
Publisher-owned referenced payloads still require their own retained-resource admission;
the local queue borrows them, never infers their deep/native size or freezes them.

Defaults/ceilings are Q=1024, L=1024 and min(128,Q) initial occurrences per update.
Full admission fails unchanged, with no eviction. Current dispatch heads and revoked
listener snapshot records remain charged through callback return. New publications wait
for a later update; listeners added during dispatch begin with the next occurrence.
Drain before retiring the owner. Failed cleanup, including reservation-release refusal,
fences admission and retains accounting for explicit retry. Reentrant disposal is refused,
including during constructor rollback, which hands off the owner if cleanup fails.
See [local event contracts](Events.md#implemented-local-lifecycle-emitter) for the exact
API, limits, fault codes and borrowing distinction from future typed events.

Between a game call and a socket, and between a socket and a handler, data waits in several
places. This document lists every one of them, why it exists, how large it may grow, and what
happens when it is full. No queue in the library is unbounded.

## Where data waits

```text
  SEND PATH                                           RECEIVE PATH

  operation call / state encode                       Transport.receive
          |                                                  |
          v                                                  v
  +------------------+                               +------------------+
  | 1 SendQueue      |  per delivery mode            | 7 Receive budget |  datagrams
  |   and stream     |  and stream                   |   per frame      |  per update
  +--------+---------+                               +--------+---------+
           |                                                  |
           v                                                  v
  +------------------+                               +------------------+
  | 2 Reliable window|  sent, waiting for ack        | 8 Reassembler    |  fragments
  +--------+---------+                               +--------+---------+
           |                                                  |
           v                                                  v
  +------------------+                               +------------------+
  | 3 Fragment queue |  blocks being sent            | 9 Ordering buffer|  out-of-order
  +--------+---------+                               +--------+---------+  messages
           |                                                  |
           v                                                  v
  +------------------+                               +------------------+
  | 4 Coalescer      |  one packet being filled      | 10 Pending calls |  operations
  +--------+---------+                               +--------+---------+  before spawn
           |                                                  |
           v                                                  v
  +------------------+                               +------------------+
  | 5 Token bucket   |  bytes per second             | 11 Interpolation |  state samples
  +--------+---------+                               |    buffer        |  by tick
           |                                         +--------+---------+
           v                                                  |
  +------------------+                               +--------v---------+
  | 6 Transport      |  socket or thread channel     | 12 Input buffer  |  server side,
  +------------------+                               +------------------+  per peer
```

Two more hold work rather than bytes: the per-peer **pending masks** in replication (changes
not yet sent) and the **detached queue** (operations for a session that is reconnecting).

## Bounds and overflow policy

| # | Buffer | Bound | When full |
| --- | --- | --- | --- |
| 1 | Send queue, unreliable and sequenced | Messages and bytes per connection | Drop oldest; count |
| 1 | Send queue, reliable and ordered | Messages and bytes per connection | Decided per operation: resync the peer, drop the call, or disconnect a flooding sender; see [Operations](Operations.md#when-a-peer-cannot-take-more) |
| 2 | Reliable window | 256 messages per ordered stream; 256 for reliable-unordered, plus peer/global message and byte caps; retries and lifetime are bounded by [PacketLayer](PacketLayer.md#defaults-initial-values) | New reliable sends stay in the bounded send queue or fail explicitly; once admitted they remain until acknowledged or connection failure |
| 3 | Fragment queue | Blocks per connection, bytes per block | `send` fails with a `Result`; never truncated |
| 4 | Coalescer | One MTU | Remaining messages wait for the next packet |
| 5 | Token bucket | Bytes per second | Lower-priority traffic waits; control, keep-alives and acknowledgements have reserved but finite budgets |
| 6 | Threaded transport channels | Datagrams and bytes per direction | Drop/count excess receives; report full sends as failure or backpressure. |
| 7 | Receive budget | Datagrams per update | The rest stay in the OS buffer until the next frame |
| 8 | Reassembler | Concurrent blocks, block bytes, fragments per block, aggregate bytes and age; see [PacketLayer](PacketLayer.md#fragmentation) for fragment-count/profile feasibility | Drop and count incomplete/over-limit blocks; never deliver partial data |
| 9 | Ordering buffer | Messages per stream | Messages beyond the window are not accepted and will be resent |
| 10 | Pending calls | Calls per entity, total, and age | Drop oldest; count |
| 11 | Interpolation buffer | Samples per attribute | Overwrite oldest |
| 12 | Input buffer | Inputs per peer | Drop oldest; the simulation repeats the last input when empty |
| — | Pending masks | One mask per view | Cannot overflow: changes merge by bit |
| — | Detached queue | Calls and bytes per session | Drop oldest; count |
| — | Transfer window (optional module) | Bytes of credit granted by the receiver | The sender waits for credit; nothing is dropped |
| — | Transfer queue (optional module) | Concurrent and queued transfers per peer | Further requests are refused with a `Result` |
| — | Asset catalogs and pinned revisions | Entries, metadata bytes, retained snapshots and concurrent transitions per peer/world and globally | Reject oversized bundles or new revisions with `busy`; never silently replace a pinned revision. Security revocation stops future access. |
| — | Asset quarantine and cache | Per-file/session/world/global compressed, expanded, temporary and cached bytes, plus concurrent work | Refuse or backpressure before reservation; evict only eligible unpinned cache entries and fail explicitly if required data cannot fit. |
| — | Asset approval and validation | Pending requests, item/display bytes, deadline, validation work and retries | Reject excess, expire and cancel stale decisions, or fail validation; never publish partial or unapproved data. |
| — | Optional entity-content import/presentation | Per-root and global pending jobs, parse bytes/objects, staged entity/resource bytes, fixture/joint counts, live member/tombstone associations, pinned revisions, preparation age and cleanup work per update | Reject before reservation or cancel uncommitted staging with an explicit result; preserve the active assembly. Fence stale completions by world epoch/root generation/revision; never evict live associations or substitute partial geometry. See [Environments](Maps.md#limits-and-acceptance). |
| — | Constructor provisioning and system registrations | Server-global world/configuration/class counts and descriptor bytes; per-world mapping entries, root contributions, system instances/names, pending scheduler mutations and cleanup work | Reject invalid/over-cap constructor state before startup; fail provisioning without opening gameplay admission. Refuse excess runtime registrations explicitly; retain owner/generation associations until safe removal. See [Worlds](Worlds.md#construction-time-world-configuration) and [Systems](Systems.md). |
| — | Behaviour bindings and state reactions | Attachment/config depth/count/bytes; active bindings and activation-owned handles per world/session and globally; pending observation masks/bytes, lifecycle depth, teardown backlog and dispatch work | Reserve before required lifecycle commit/activation; refuse excess without partial installation. Coalesce only current-state masks, retain admitted pending masks fairly, revoke owners before cleanup and never evict a live activation or durable cursor. See [Behaviours](Behaviours.md#compatibility-failures-and-limits). |
| — | Backup stream (optional cluster) | Batches not yet acknowledged by a backup zone, by count and age | Async backups may be replaced/re-baselined. Strict data commits wait or refuse admission if their quorum cannot retain the record. |
| — | Join queue (optional cluster) | Pending join requests at the coordinator | Further requests are refused with `busy` |
| — | Failure evidence and removal control | Per-member latest observations/probes, report age/bytes, pending conditional requests and per-update work | Coalesce stale evidence, reject over-cap work explicitly and re-probe when needed; never drop committed removal/grant records or treat missing reports as votes. See [Cluster recovery](ClusterRecovery.md). |
| — | Recovery/rejoin staging and status | Concurrent attempts, per-slot/global baseline/history/quarantine bytes, cut-vector entries, retries/deadlines, inspection snapshot count/bytes/cursor age/page sizes and total transfer work | One rejoin attempt per process; fair shared caps with handoff/repair. Restart superseded cuts boundedly or fail admission. Expire inspection pins explicitly; backpressure before staging and retain strict/prepared/event obligations. Full stores never justify wiping them or claiming partial readiness. |
| — | Slot transfers (optional cluster) | Slots moving at once, entities per batch | Remaining slots wait their turn |
| — | Rebalance plans and reservations | Candidate evaluations, advice count/age, pending moves, per-zone/global staging bytes and per-tick work | Reject or defer before handoff; invalidate stale advice. Retain reservations needed by prepared or unresolved decisions until recovery. |
| — | Checkpoint (optional) | Pinned version bytes, concurrent captures and incremental work per update | Reject before admission or abort explicitly on exhaustion; release pins and never publish a mixed snapshot. |
| — | Async operations and completions | Queued jobs, bytes, observer registrations, deadline age and per-update work | Reject admission/registration or report explicit failure; preserve terminal outcomes and durable reservations. |
| — | Worker quarantine | Worker count, in-flight operations and retained bytes | Refuse unsafe restart and report degraded health until non-blocking reclamation is confirmed. |
| — | Logging sites/context and capture | Component/site/rule registrations, descriptor/context keys/bytes, scalar values, privacy/validation and rate-limit work | Reject invalid/excess declarations or emissions explicitly; filter before copying, never stringify arbitrary objects or queue secrets. See [Logging](Logging.md). |
| — | Logging routes, formatters and output | Per-route/global pending records/bytes/age, reserved error capacity, encoding scratch/batches, backend buffers, in-flight handles, retries, inspection pins and shutdown watermarks | Independent partial fan-out and explicit newest-unadmitted rejection; count expiry/unknown delivery, isolate failures without recursive logging, and retain operation ownership until reclaimed. Memory history separately overwrites oldest with visible gaps. |
| — | Optional log files and rotation | File count/size, owned archive/temporary bytes, metadata work and append/rotate/close operations | Fail/back off explicitly on storage/retention errors. No blocking fallback, unrelated file deletion or durable/audit success claim. |
| — | All peers together | Total bytes queued across every connection | The peers with the largest queues are resynced first, then disconnected, until the total is back under the limit |
| — | Mutation scopes | Entities, read versions, staged bytes, buffered effects | Refuse the new scope or abort before prepare; do not publish partial changes. |
| — | Durable request ledger and outbox | Pending requests, receipt bytes, effect entries | Refuse new admissions; preserve live receipts and committed effects. |
| — | Prepared cross-slot state | Participant count, reserved entities, durable bytes | Reject prepare before voting yes. After prepare, retain until a proved decision; a timeout alone cannot release it. |
| — | Event listeners and dispatch | Handles, queued occurrence bytes, listener invocations per update | Refuse new registrations/publications or defer dispatch, reporting saturation. |
| — | Event subscription and replay | Credit, pending bytes, retention bytes/age | Apply the declared ordinary overflow policy, or report `replay_gap`; never fake subscriber acknowledgement. |
| — | Entity-associated cluster events | Pending occurrence bytes, recipients, tombstones, deduplication entries and retry work | Refuse before acceptance or backpressure; retain admitted work until acknowledgement or explicit reported cancellation. Crash-safe retention requires the configured durable profile. |
| — | World transitions | In-flight groups, baseline bytes, input count and transition age | Reject before commit on admission failure; after commit report/retry destination baseline, never restore old-world access. |
| — | Transition progress and preparation | Per-client latest snapshot, retained lifecycle events, provisional scopes/reservations, metadata bytes, deadlines and per-update work | Coalesce progress, reserve finite lifecycle capacity and report saturation; revoke/expire provisional access and release reservations. Never discard an authoritative commit. |
| — | Initial world selection | Pending requests, retained policy generations, request age and per-update work | Reject excess or expired joins; reject an unsafe policy swap with `busy`. Release cancelled requests and fence late completions. |
| — | Game-defined session state | Records and fields, pending initializers/bytes/deadlines, per-observer views/pending masks, snapshot and catch-up bytes, retained revisions, session-reference lifetime and per-update fan-out | Refuse or backpressure admissions, cancel stale initializers, resynchronize slow observers, or explicitly fail on capacity exhaustion; never leak hidden fields or claim incomplete snapshots. |
| — | Multi-session connections | Group count, credential bytes and authentication deadlines; active sessions and slots; per-session reliable state, baselines, queued bytes and connection/global aggregate work | Reject the whole group before admission when capacity is unavailable; fairly backpressure per-session work under shared caps, fence stale slots and report failures. |
| — | Entity control | Grants per session/entity, members per grant, pending changes, queued inputs and snapshot bytes | Refuse grants before mutation when full; retain committed revocation barriers, reject stale queued input and report unavailable/pending recovery. |
| — | Viewport reports and classification | Viewports and report bytes per peer, report frequency, cached views, and per-update/global classification work | Reject malformed/excess reports, keep at most the newest pending report, expire stale hints, and use normal scheduling while classification is unknown. |
| — | Optional physics contacts and transfers | Contact events/bytes, pending transfer groups, staged reconstruction bytes and per-tick work | Refuse transfers before mutation when full; on native contact overflow report a gap and pause at the safe boundary until explicitly resolved. |
| — | All-world replica catch-up | Per-slot retained history, baseline bytes and server lag | Rebaseline and mark syncing/degraded or reject/remove the server; never silently omit worlds or claim complete readiness. |
| — | Admission and source-prefix limiters | Fixed table entries, per-stage packets/bytes, idle age | Silent pre-validation drop and aggregate fallback when full; do not allocate per forged source without bound. |
| — | Authentication, baseline and operation work | Concurrent jobs, queued jobs, decoded bytes and fan-out output | Refuse/defer within bounds; preserve committed receipts and prepared state. |
| — | Optional cluster-provider discovery/authentication | Cached candidates, API pages/events/bytes, JWKS keys/bytes, credential size, concurrent fetches and reviews | Mark discovery stale or reject admission; reauthenticate before expiry, never bypass quotas or fabricate membership. |
| — | Prometheus registry and bridges | Active server/client instances, bounded names/series/buckets, snapshot bytes, per-state pending snapshots and separate lifecycle-control capacity | Reject registration or replace an older complete pending snapshot; report failures and expire stale instance samples, never merge identities. |
| — | Optional connection-detail metrics | Tracked connections per instance and host, new-label rate/burst, reserved series and response bytes, bounded admission work | Leave excess connections untracked without disconnecting them; retain aggregate metrics, report coverage and saturation, and admit waiting connections within the budget. |
| — | Prometheus HTTP scrape | Concurrent connections, header/request/response bytes, deadlines and per-update work | Refuse or time out excess clients; reject oversized responses before `200`, and report interrupted writes rather than claiming completion. |
| — | Manual UDP punching | Active attempts and observation sends, one schedule per target, probe counts/deadlines, per-endpoint packet/byte buckets and per-update work | Reject excess or report an explicit send/deadline failure; never let incoming probes create work or evade endpoint/global budgets. |

Bounds live in `core/Limits.lua` and can be overridden at the relevant server, client or
application-host scope. Per-peer
limits alone are not enough: many slow peers, each within its own limit, could still exhaust
memory together, which is what the all-peers row prevents.

Content import queues belong to the explicitly configured adapter/game assembly owner;
client resource queues belong to the per-session presenter, with additional host-global
caps for shared caches/backends. They are not queues for a `World.map`. Parse/object counts,
entity counts, bytes, native-object counts and work/time budgets are distinct limits, not
interchangeable units. Cancellation retains bounded cleanup work until resources are
released or an explicit cleanup failure is reported. The non-yielding activation has its
own strict member/byte/work cap: large prepared imports cannot bypass it.

Stream identifier capacity does not reserve queue memory. Allocate per-stream state lazily
after validating that the id was declared, enforcing active-stream, outstanding-message
and byte limits for both the peer and all peers together. Each activated stream's minimal
sequence/deduplication state remains until disconnect; do not reset or evict it on idle
and accidentally accept stale messages. If the cap cannot admit another stream, surface
backpressure or reject/close according to policy; do not silently merge streams or advance
an ordered receive window. Reserve finite control capacity separately so saturation cannot
prevent a bounded error or orderly disconnect. Since acknowledgements are per packet,
admit and retain all new reliable frames in a datagram before acknowledging that packet;
if any cannot be retained, do not acknowledge it. Retransmitted frames already accepted
must still be deduplicated.

For ordered sends, apply any configured drop/refusal before assigning a sequence id.
Once admitted and assigned, a message remains until acknowledged or the connection fails;
resync or overflow must not erase it and leave an unfillable gap.

Resync/drop policies never erase confirmed pending-request ledgers, durable outcomes,
prepared transactions, or committed event outbox entries. They have independent admission
limits and retention contracts; see [Durable operations](DurableOperations.md) and
[Events](Events.md).

## Send scheduling

Each flush builds packets for one connection in this order:

```text
   1. acknowledgements                 packet header, within control budget
   2. control stream (stream 0)        schema, baseline markers, session control
   3. reliable resends that are due    oldest first
   4. lifecycle and operations         ordered and reliable queues, by stream
   5. state records                    by replication priority, within the byte budget
   6. unreliable operations            if space remains
   7. file transfer chunks             within the transfer share of the budget
```

- Reliable traffic is served before state so that spawns arrive before their updates.
- State has a reserved finite share under the admitted service assumptions; a reliable
  burst cannot consume that reservation. This is not a guarantee under unavailable
  network capacity, stopped updates or an infeasible workload.
- File transfer has its own, smaller share once a peer has joined, so a download slows down
  instead of degrading gameplay. Before the peer joins it may use the whole budget.
- Replication asks the connection for the remaining budget **before** encoding, so state that
  cannot be sent this tick is never serialized.

The list describes class precedence, not permission to exhaust every later class (R013).
Use positive-weight byte deficit service across admitted peers/classes after their finite
reservations. Validate burst/work credit against a maximum indivisible admitted unit,
retain bounded credit between turns, and expose oldest eligible age. The corresponding
view-unit policy is [replication fairness](Replication.md#priority-and-budget).

Count queues, pools, metadata, native/backend buffers and shared references against both
local and host budgets (R011). Do not combine many individually legal queues into an
unaccounted process peak. Separate essential control from pressure-prone mixed reliable
packets where practical; packet ACK still requires all new reliable frames retained
(R024). No overflow policy evicts an acknowledged incomplete fragment inside a live
connection; its deadline fails the connection before reclamation.

## Coalescing

Messages are small; packets are expensive. The coalescer packs as many messages as fit into
each datagram, in schedule order, and writes one header for all of them. A message that does
not fit starts the next packet. Small sends are held until the next flush, at most one send
interval, unless the caller requests an immediate flush.

## Receive ordering

```text
   arriving on stream 3:   id 7   id 9   id 8   id 12   id 10   id 11
   delivered to dispatch:  7      .      8, 9   .       10      11, 12
                                  ^held         ^held
```

The ordering buffer holds only what arrived early. It never waits on an unreliable message,
and a stalled stream does not delay other streams.

## Backpressure

Backpressure flows upward as numbers, not exceptions:

| Signal | Source | Consumer |
| --- | --- | --- |
| `connection:budget()` | Token bucket and congestion state | Replication, to size the state pass |
| `connection:queued(delivery)` | Send queues | Game code and telemetry, to detect a slow peer |
| `send` returning a failed `Result` | Full reliable queue (when configured not to disconnect) | The caller |
| `peer.saturated` | Budget below the minimum state share for several sends | Interest policy, which may shrink the peer's scope |

A peer that cannot keep up degrades in a defined order: fewer state updates per entity, then
a smaller scope, then disconnect with `flood` if reliable traffic cannot drain. A server that
cannot keep up degrades in its own defined order; see
[Resilience](Resilience.md#overload-control).

## Jitter and input buffers

- The **interpolation buffer** is a jitter buffer for state. Its target depth is the
  interpolation delay from [Replication](Replication.md#interpolation).
- The **input buffer** is a jitter buffer for client inputs on the server. Its target depth
  grows when inputs arrive late and shrinks when they arrive early. The server tells each
  client how full its buffer is, and the client nudges its input send timing to match.

## Memory reuse

- Byte buffers, message records, sent-packet records, and fragment tables come from pools
  and are returned when acknowledged or expired.
- Queues are ring buffers or intrusive lists, not tables that are rebuilt.
- A datagram becomes a Lua string exactly once, at the transport boundary.

See [Performance](Performance.md) for the allocation rules these follow.
