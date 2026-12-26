# Packet layer

> **Status: L1 datagram transports, bounded network conditioning, routing-prefix,
> connected-header, message/fragment headers, versioned fragment-envelope framing,
> numeric bootstrap offers and profile-width/vector/fragment selection,
> packet-outcome and message-association, round-trip estimator,
> adaptive send-budget, explicit liveness tracking, reliable send/block retention,
> ordered and reliable-unordered receive-retention, fragment reassembly, sequenced filtering, acknowledgement-window helpers, a preselected four-mode established-message path and opt-in fragment send and receive admission implemented; bounded handshake, connection and established-endpoint state owners exist, while bootstrap wire bodies and provider-backed key establishment remain outside L2 primitives.** Bounded in-memory and nonblocking IPv4 UDP transports move opaque
> datagrams. Complete authenticated bootstrap wire negotiation and end-to-end session/runtime
> composition remain planned. Profiled layouts and endpoint examples below remain design
> targets.

The packet layer is two layers working together:

- **Transport** moves datagrams. It knows addresses and bytes and nothing else.
- **Connection** turns datagrams into a session between two endpoints: handshake, sequence
  numbers and acknowledgements, four delivery modes, ordering streams, fragmentation,
  keep-alives, round-trip estimation, timeout, congestion response, and disconnect.

Neither layer knows what the messages mean. Message bodies are opaque byte ranges tagged with
a delivery mode.

## Components

```text
                         upper layers (session)
        send(message, delivery, stream)   ^   onMessage, onConnected,
                      |                   |   onDisconnected, onAcked, onLost
                      v                   |
+----------------------------- Connection ------------------------------+
|                                                                       |
|  SendQueue[delivery][stream]              Channel receive side        |
|     |  priority + budget                    unreliable: pass through  |
|     v                                       sequenced: drop stale     |
|  Fragmenter  (messages > MTU)               reliable: dedupe          |
|     |                                       ordered: OrderingStream   |
|     v                                            ^                    |
|  Coalescer  (fill one packet)               Reassembler (fragments)   |
|     |                                            ^                    |
|     v                                            |                    |
|  PacketHeader.write  <--- AckTracker ---->  PacketHeader.read         |
|     |                     RttEstimator           ^                    |
|     |                     Congestion             |                    |
|     v                                            |                    |
|  Sealer.seal                                Sealer.open               |
+-----|--------------------------------------------^--------------------+
      v                                            |
+----------------------------- Endpoint --------------------------------+
|  owns one Transport; routes datagrams by packet kind and connection   |
|  id; runs the stateless part of the Handshake; enforces peer limits   |
+-----|--------------------------------------------^--------------------+
      v                                            |
+----------------------------- Transport -------------------------------+
|  UdpTransport (LuaSocket)   MemoryTransport   ThreadedTransport       |
|  optional NetworkConditioner: delay, jitter, loss, duplicate, reorder |
+-----------------------------------------------------------------------+
```

## Transport

```lua
--- @class SyncTransport
--- bind(host, port) -> Result<SyncAddress>
--- send(datagram, address) -> Result<integer bytes>
--- receive() -> datagram?, address?, reason?
--- close() -> Result
```

### Implemented datagram API

Import the L1 modules directly from `statesync.transport.*`; there is not yet a facade or
endpoint that composes them. `Address:new(ip, port)` creates an immutable endpoint value.
Its `key` uses a NUL separator, so IPv4 and IPv6-like text cannot collide by concatenation.
The host is limited to 255 visible ASCII bytes. Port zero is accepted only as a bind request;
received and destination ports are nonzero. Address creation does not resolve names or
perform I/O.

`MemoryNetwork:new(options?)` creates an isolated in-process router. Its immutable bootstrap
ceilings are 256 bound endpoints, 1,024 queued datagrams, 1 MiB of queued payload bytes,
255 address bytes, and 16,384 deterministic ephemeral ports; options may lower the endpoint
and queue ceilings. These values come from the `transportEndpoints`,
`transportQueuedDatagrams`, `transportQueuedBytes`, `transportAddressBytes`, and
`transportEphemeralPorts` `Limits` entries. Its 1,200-byte datagram ceiling reuses
`bootstrapDatagramBytes=1200`. Every network reserves a lifetime handle, each bound endpoint
reserves a handle, and each queued datagram reserves an item plus its payload bytes through a
hierarchical `Budget`. A caller-supplied `budget` must declare capacity for the configured
endpoint handles plus the network handle, queued items, and queued bytes. Existing parent
usage or its reservation-count limit can still make individual admissions fail early.
Closing an endpoint or dequeuing a datagram releases its charges; failed cleanup remains
retryable and a closing network refuses new work. When an endpoint close has failed and
remains registered but fenced, sends to it fail with `destination_closing` without queue
admission. If constructor rollback also fails, `MemoryNetwork:new` throws a
`SyncMemoryNetworkConstructionFailure` containing the fenced partial `network`, original
`reason`, and `cleanupError`; `MemoryNetwork.isConstructionFailure(failure)` identifies the
error value and callers can retry `failure.network:dispose()` rather than losing the cleanup
owner. Bind two transports to the same network
and send using the destination's returned address:

```lua
local MemoryNetwork = require("statesync.transport.MemoryNetwork")
local MemoryTransport = require("statesync.transport.MemoryTransport")

local network = MemoryNetwork:new()
local server = MemoryTransport:new({ network = network })
local client = MemoryTransport:new({ network = network })
local serverAddress = assert(server:bind("server", 22122).value)
local clientAddress = assert(client:bind("client", 0).value)
assert(client:send("opaque bytes", serverAddress).ok)
local datagram, source = server:receive()
assert(datagram == "opaque bytes" and source.key == clientAddress.key)
assert(client:close().ok)
assert(server:close().ok)
assert(network:dispose().ok)
```

`MemoryTransport` borrows its network; closing an endpoint unregisters it and releases its
pending queue entries. The network refuses disposal while endpoints remain bound. Enqueue
is synchronous and deterministic: it retains the immutable string reference, and the next
explicit `receive()` dequeues at most one packet. It has no clock, delay, loss, reordering,
or condition simulation. A full destination queue returns `queue_full`; no older packet is
silently evicted. Unknown destinations return `unreachable`.

`UdpTransport:new(options?)` lazily loads LuaSocket (or accepts an injected LuaSocket module
for an embedding adapter). Actual UDP use requires LuaSocket to be installed. The initial
implementation is IPv4-only, accepts numeric dotted-quad addresses (or `"*"` when binding),
does not perform DNS, and configures a zero-timeout socket before calling LuaSocket's
`setsockname(host, port)`. `bind` returns the actual local `Address`, including an
OS-selected port when zero is requested. A missing LuaSocket module returns
`socket_unavailable`; import of the transport module itself remains safe without LuaSocket.
The optional `budget` constructor option borrows a caller `Budget` and reserves two
`handles` (endpoint plus socket) when binding; the reservation remains held through socket
close and any cleanup retry. The transport never disposes the caller's budget. Without
`budget`, the legacy behavior is unchanged and no shared-budget handle admission is made.
An unbound transport holds no budget reservation.

Both implementations default to the existing 1,200-byte bootstrap datagram limit and allow
only smaller configured limits. `send` returns a `Result` with accepted bytes or a stable
failure (`invalid_datagram`, `datagram_too_large`, `invalid_address`, `would_block`,
`queue_full`, `unreachable`, `destination_closing`, or a socket failure). A UDP `bind`
returns `budget_capacity` if the optional two-handle lease cannot be admitted; `close`
returns `budget_release_failed` and retains the lease for retry when its release fails.
`receive` returns
`datagram, address, nil`, `nil, nil, nil` when empty, or `nil, nil, reason` for an observed
failure. Each call performs at most one receive; callers must enforce their own finite
per-update polling budget. UDP reads request one sentinel byte above the configured limit
and discard oversized input. `close` is idempotent after success; a failed UDP socket close
retains the socket and its lease for a later explicit retry. The transport owns its dedicated
logger, closes only its own socket/logger, and exposes copied scalar counters via `getMetrics()`.
Successful send admission means only that the memory queue retained the datagram or the
local UDP socket accepted it; it does not prove remote receipt or application handling.

These APIs do not yet implement a connection endpoint, handshake/admission, anti-amplification,
socket recovery/backoff, reliable delivery, authenticated peer identity, or general scripted faults.
The conditioner is a standalone explicit-pump wrapper, not a connection manager.
`Transport_spec.lua` and `NetworkConditioner_spec.lua` include real IPv4 loopback checks when
LuaSocket is available; these qualify the transport adapters only, not a connection or
end-to-end protocol. The transport layer moves opaque datagrams only.

### NetworkConditioner

`NetworkConditioner:new(options)` wraps a `SyncTransport` and exposes the same `bind`,
`send`, `receive`, and `close` lifecycle plus explicit `update`, `interrupt`, `resume`, and
`setPartition`, `setPeerPartition`, and `getPeerPartition` operations. It borrows a monotonic
`Clock` and a caller `Budget` that declares `items` and
`bytes`; it owns the wrapped transport by default. Set `ownsTransport=false` to borrow that
transport as well. The wrapper owns and retires its guarded clock and diagnostics, but never
disposes the caller's clock or budget. If guarded-clock setup and diagnostic rollback both
fail, construction throws a `SyncNetworkConditionerConstructionFailure` retaining a partial
`conditioner` whose `close()` can be retried.

Queue defaults reuse `transportQueuedDatagrams`, `transportQueuedBytes`, and
`bootstrapDatagramBytes`; callers can configure lower local queue and datagram ceilings.
`maximumWorkPerUpdate` defaults to 32. Each upstream receive poll, upstream send attempt, and deferred queue cleanup consumes one
unit, and each `update()` performs no more than that configured number. Caller `send()`
admissions and `receive()` dequeues are synchronous and do not consume this update budget. Caller-budget reservations charge every retained packet copy as one
`items` unit and its payload length as `bytes`. Inbound packets already removed from the
upstream cannot be restored if queue admission fails; the wrapper reports `queue_full` and
counts the packet as dropped.

The optional `delayMilliseconds`, symmetric seeded `jitterMilliseconds`, `lossPerMillion`,
`duplicatePerMillion`, `reorderPerMillion`, and `reorderWindowMilliseconds` settings use a
private seeded generator; they do not consume or reseed Lua's global random state. Loss
probabilities use integer millionths from 0 to 1,000,000. Reordering advances a selected
packet by at most the configured window. Bounds are finite: configured delay, jitter and
reorder window each max out at 60,000 milliseconds. These conditions apply independently to
outbound admissions and inbound packets; the default seed is 1.

The optional `outboundDropAboveBytes` and `inboundDropAboveBytes` constructor options
independently discard valid packets whose payload length exceeds the inclusive threshold.
Each is an integer from zero through `maximumDatagramBytes`, defaulting to that maximum.
A zero threshold still admits empty datagrams. Validation and partition checks precede
this rule; the size rule precedes seeded loss, duplication and timing decisions, so it
does not advance their random stream. It retains no packet or queue reservation. Outbound
size loss returns successful local admission, like simulated random loss, not a delivery
guarantee; inbound loss consumes one bounded upstream poll. The saturating
`outboundSizeDrops` and `inboundSizeDrops` counters also increment `droppedDatagrams`;
they are separate from seeded-loss and partition counters. Thresholds never override
the transport's actual datagram size limit.

#### Timed packet loss

`outboundLossWindows` and `inboundLossWindows` are optional independent dense arrays of
1–48 plain `{ start = seconds, finish = seconds }` tables. Times are absolute values in
the conditioner's borrowed monotonic clock domain, not delays relative to construction.
Windows are half-open (`start <= now < finish`), ordered, non-overlapping, and bounded by
the guarded clock horizon; adjacent windows are allowed. The conditioner copies the
configuration and rejects malformed, sparse, metatable-backed, non-finite, reversed,
overlapping or out-of-range windows with `invalid_conditioner_loss_windows`.

The outbound decision uses the guarded sample taken by `send`; inbound uses the single
guarded sample taken at the beginning of that `update` batch. A window drops newly
admitted traffic only; it does not revoke previously queued copies, simulate a directional
partition, or establish a healing barrier. Validation, partition and size rules precede
windows; a window drop consumes no ordinal-script decisions or seeded random rolls.
Outbound loss returns successful local admission without delivery; inbound loss consumes
one upstream poll. Saturating `outboundWindowDrops` and `inboundWindowDrops` also
increment `droppedDatagrams`.

#### Scripted packet loss

The optional `outboundLossScript` and `inboundLossScript` options independently select
finite packet-ordinal loss patterns. Each is a plain table with integer `length` from 1
through 48, integer `mask` from zero through `2^length - 1`, and optional integer `cycles`
from 1 through 1,000,000 (default 1). The least-significant bit is the first decision;
a one drops the packet and a zero passes it to seeded conditioning. The pattern repeats
exactly `cycles` times, after which all later eligible packets pass this rule. Configuration
is copied at construction, and malformed, extra or metatable-backed options fail explicitly.

Each direction counts its own validated packets that pass its partition, size and timed
window rules. Invalid, partitioned, size-dropped and window-dropped packets consume no script decision. Every eligible
packet consumes one decision even if later seeded loss or queue admission fails; callers
must account for that when retrying a rejected send. Script drops retain no queue reservation
and consume no seeded random rolls. A passed decision continues through the existing seeded
loss, duplication and timing rules. Outbound drops return successful local admission, not
proof of delivery; inbound drops consume one update work unit. Saturating
`outboundScriptDrops` and `inboundScriptDrops` counters also increment `droppedDatagrams`.

For example, `{ mask = 5, length = 3, cycles = 2 }` drops eligible packets 1, 3, 4 and 6.

#### Timed delay overrides

`outboundDelayWindows` and `inboundDelayWindows` use the same copied, bounded,
ordered half-open absolute-clock intervals, with a required `milliseconds` integer from
0 through 60,000 on each entry. Invalid declarations fail with
`invalid_conditioner_delay_windows`. At admission, an active timed delay overrides
both the seeded delay/jitter and any ordinal delay override; the ordinal decision still
advances for each eligible packet, including a later seeded loss or queue refusal.
Existing seeded random rolls remain unchanged. After the timed or ordinal delay is chosen,
the existing early-release rule can reduce it. A later window never changes a queued
packet's deadline. `outboundWindowDelays` and `inboundWindowDelays` count selected
timed overrides after seeded-loss filtering, including any later queue refusal; ordinal
delay counters increment only when their override actually applies.

#### Scripted duplication

The optional `outboundDuplicateScript` and `inboundDuplicateScript` use the same copied,
finite `mask`, `length`, and `cycles` format. A set bit requests one extra copy. Their
direction-local positions advance only after validation, partition, size, timed-loss and scripted-loss
filters pass; a seeded drop or subsequent queue rejection still consumes the decision.
After the final cycle they request no further duplicates. Invalid scripts fail construction
with `invalid_conditioner_duplicate_script`.

The existing four seeded rolls still occur in the same order. A script and seeded
duplication selecting the same packet produce two copies total, not three. A seeded loss
discards the packet before duplication, and neither duplication counter advances for that
packet. Otherwise the saturating `outboundScriptDuplicates` or `inboundScriptDuplicates`
counter records the scripted choice before queue admission, including admission refusal;
the existing directional duplicate counter records the combined choice. Both copies are
admitted atomically and charged separately against packet, byte, and pacing bounds. Inbound
admission failure cannot put an already-polled packet back into the upstream transport.

#### Scripted delay

`outboundDelayScript` and `inboundDelayScript` independently accept a plain table
`{ values = { milliseconds, ... }, cycles = 1 }`. `values` must be a dense array of
1–48 integers from 0 through 60,000; `cycles` is optional and ranges from 1 through
1,000,000. Values are copied, consumed in order and repeated for the configured cycles.
They override the fixed delay plus jitter for that eligible packet unless a timed delay
window applies; after exhaustion the normal seeded delay resumes. Zero is a valid
override. Validation, partition, size, timed loss and scripted loss happen first. A seeded
loss, timed delay override or queue refusal still consumes the ordinal decision; only
surviving decisions actually applied increment the saturating directional `ScriptDelays`
counter, before queue admission. The usual four seeded rolls still occur, even though
the jitter value is overridden. Scripted and seeded early release apply afterwards to
the selected delay. Invalid declarations fail with `invalid_conditioner_delay_script`.

#### Scripted early release

`outboundReorderScript` and `inboundReorderScript` use the same finite mask format.
They consume decisions at the same point as duplication scripts, even when seeded loss
or subsequent queue admission rejects the packet. A selected surviving packet receives
the existing `reorderWindowMilliseconds` early-release adjustment. The scripted and
seeded choices combine into one adjustment, with the same four seeded rolls as before.
Only a nonzero effective adjustment increments `outboundScriptReorders` or
`inboundScriptReorders` and the existing directional reorder counter; the counters
advance before queue admission. A zero window or a packet already due immediately
cannot produce an effective reorder. Invalid patterns fail construction with
`invalid_conditioner_reorder_script`.

#### Scripted upstream errors

`sendErrorScript` and `receiveErrorScript` use the same finite mask format but count
upstream **attempts**, not packet admissions. A selected due send attempt fails before
calling the wrapped transport with `upstream_send_failed` and value
`scripted_send_error`; its queued packet, reservation and pacing credit remain available
for an explicit retry. A selected receive poll fails before calling the wrapped transport
with `upstream_receive_failed` and value `scripted_receive_error`; it cannot consume a
datagram or establish an empty-poll healing barrier. Each attempted fault consumes one
update work unit and one script decision, stops that update, increments the existing
directional upstream-failure counter and the saturating `scriptedSendErrors` or
`scriptedReceiveErrors` counter. An empty receive poll counts as an attempt. Queue cleanup,
rate-blocked sends and polls not performed because the work limit was reached consume no
decision. Invalid patterns fail construction with `invalid_conditioner_error_script`.

`sendUncertainScript` uses the same mask but advances only when an upstream send will
actually be called, after any pre-submission scripted rejection. A selected call that
returns a valid success is deliberately reported as `upstream_send_uncertain` after
submission. The wrapper fences further I/O, retains the queued copies and reservations,
and does not refund pacing credit or retry; the receiver may have received the datagram.
Close counts these copies as unsent or unconfirmed, not proof of non-delivery. A genuine
rejection or uncertain upstream result still takes precedence, but consumes the selected
decision. `scriptedSendUncertain` counts only injected uncertainties, not genuine
upstream failures. These are finite ordinal scripts; timed loss windows are configured separately.

#### Directional partitions

`setPartition("outbound", blocked)` and `setPartition("inbound", blocked)` immediately set
independent, all-peer directions on this wrapper; `blocked` must be a boolean. They return a
`Result`, can be called before bind, during interruption, or reentrantly from an upstream
callback, and do not sample the clock or perform I/O. Invalid arguments return
`invalid_partition`. Repeating the current setting is a no-op. Each new blocked transition
advances a bounded, nonwrapping directional generation; an exhausted generation returns
`partition_epoch_exhausted` without changing the setting. Closing/fenced wrappers reject
changes. `getMetrics()` exposes `outboundPartition`, `inboundPartition`, and
`inboundPartitionDraining`.

While outbound is blocked, validated `send()` still samples the guarded clock and returns a
successful local drop without reserving queue space or consuming random rolls or bandwidth
credit. While inbound is blocked, `update()` polls the upstream within its ordinary work
limit and drops each valid received datagram before conditioning. Enabling either partition
immediately invalidates **all** existing conditioner-queued packets in that direction,
including delayed or duplicated copies; healing never revives them. The next `update()`
retires stale heap-head entries, one work unit per entry, regardless of deadline. A direct
`receive()` can instead retire one stale inbound head and returns
`nil, nil, "partition_dropped"`. Reservations remain charged until cleanup succeeds.
A stale entry behind a newer heap head may remain charged until that head is removed, so
backpressure may persist; close can always attempt to retire the whole queue. A failed
release returns `reservation_release_failed` and retains retryable ownership.

When inbound is healed, the wrapper enters a conservative **draining** state: it drops
upstream packets, including packets arriving after healing, until an `update()` poll begun
after the latest partition transition reports an empty upstream. Each poll still consumes
one work unit. A sustained stream can therefore prolong draining indefinitely; no hidden
loop or blocking flush occurs. The barrier prevents packets already waiting in an upstream
queue from simply crossing the partition on healing, but cannot distinguish network packets
that arrive later from packets delayed outside the wrapper. An in-flight outbound upstream
call begun before partition activation may already have submitted its copy; remaining
queued copies are invalidated. An inbound call spanning a partition transition is dropped.

`outboundPartitionDrops` and `inboundPartitionDrops` count deliberately dropped packet copies
and also contribute to `droppedDatagrams`; stale duplicate entries count each undelivered
copy. These controls affect only this wrapper, not the underlying socket or other owners.
A latched clock fault still prevents send, receive and update, even after toggling a
partition; explicit close remains available and retries failed cleanup.

```lua
assert(conditioned:setPartition("outbound", true).ok)
assert(conditioned:setPartition("inbound", true).ok)
-- Later: heal each direction, then pump update until inboundPartitionDraining is false.
assert(conditioned:setPartition("outbound", false).ok)
assert(conditioned:setPartition("inbound", false).ok)
```

#### Peer-selective partitions

`setPeerPartition(address, direction, blocked)` sets one `"outbound"` or `"inbound"`
direction for an exact immutable `Address` host-and-port key. `blocked` must be boolean and
the port nonzero. Equivalent address values match; there is no DNS, wildcard, address-range
or authenticated-identity matching. A provider-supplied source address is not proof of
identity. Packet endpoints are validated and copied into immutable address values before
queueing, so object identity is not retained. The API returns a `Result` and composes with the all-peer flags: traffic is dropped
if either applicable policy blocks it. `getPeerPartition(address)` returns an independent
snapshot with `registered`, `outbound`, `inbound`, and `inboundDraining` booleans. These
per-peer flags do not include the separate all-peer settings.

`maximumPeerPolicies` defaults to `transportEndpoints` (currently 256) and may be lowered
to zero. The first blocked direction for an address reserves one caller-budget `items` unit
and `#address.key` `bytes`; these are logical policy-key charges, not exact Lua heap sizes.
Policy owners and their immutable copied addresses stay reserved until wrapper close, even
after both directions heal. This bounded lifetime retention prevents stale queued packets
from matching a newly reused generation; there is no policy-removal API. A false setting for
an absent peer is a no-op without admission. Local-table, shared-item, shared-byte or
reservation-count saturation returns `peer_policy_capacity` without changing the policy.
Queue entries and policies share the caller's budget, so either can backpressure the other.

Each peer/direction has its own nonwrapping invalidation epoch. A newly blocked transition
invalidates matching queued packets, including delayed duplicate copies, without affecting
other peer generations. Healing cannot revive those entries: normal bounded update/receive
cleanup and retryable reservation release apply as for all-peer partitions. Policy changes
also advance a nonwrapping wrapper-wide peer revision, including heals, so a failed
`partition_epoch_exhausted` or `peer_partition_revision_exhausted` leaves state unchanged.
An in-flight outbound provider call may already have submitted its current copy. A nested
peer change during peer admission returns `peer_partition_in_use`; close and packet I/O
return `conditioner_in_use` while that admission is in progress. Peer changes may otherwise
be requested from provider callbacks.

After an inbound peer is healed, that peer's traffic remains dropped until an upstream
empty poll **begun after the heal** completes without any intervening peer-policy transition
or all-peer inbound generation change. A qualified empty poll satisfies every earlier healed
peer barrier. Unrelated peers continue normally while one peer is healing, except when an
all-peer inbound partition or its drain applies. Since the source address is not known until
the upstream call returns, any peer-policy transition during an in-flight poll conservatively
drops that returned datagram even if it belongs to another peer; an empty poll spanning such
a change does not satisfy a barrier. Poll and clock failures never satisfy it. Continuous
traffic may indefinitely prevent the empty poll. The barrier cannot identify packets delayed
outside the upstream queue and is not a physical-network partition guarantee.

Peer owners are retired in insertion order during `close()`, after queued packets; a release
failure returns `peer_policy_cleanup_failed` and retains remaining reservations for retry.
An unexpected admission/commit failure fences the wrapper and retains any staged reservation
for close. `getMetrics().peerPolicies` counts committed live owners and `peerPolicyPending`
signals a staged cleanup obligation.

```lua
assert(conditioned:setPeerPartition(peerAddress, "inbound", true).ok)
assert(conditioned:setPeerPartition(peerAddress, "inbound", false).ok)
-- Pump update until conditioned:getPeerPartition(peerAddress).value.inboundDraining is false.
```

Optional independent payload-byte caps are configured with the pairs
`outboundBytesPerSecond`/`outboundBurstBytes` and
`inboundBytesPerSecond`/`inboundBurstBytes`. Omit both values in a pair for no cap in that
direction; providing only one is invalid. Rates are positive integer bytes per second, at
most `sequenceValue` (281,474,976,710,655); bursts are integer bytes at least as large as
`maximumDatagramBytes` and at most `transportQueuedBytes` (currently 1,048,576). Invalid
configurations fail construction before wrapper ownership is acquired. With neither pair,
existing behavior is unchanged.

Each cap is an independent token bucket, initially full to its burst. Only `update()` refills
byte credit, after a valid guarded clock observation and up to the configured burst, even if
later upstream work fails; fractional credit uses Lua numbers. A due outgoing copy consumes its payload length immediately before
upstream submission; each duplicated copy is charged separately. Deliberate outbound loss
consumes no bytes. A definite upstream rejection refunds its byte credit, while an uncertain
submission consumes the credit and fences the wrapper. When outbound credit is insufficient,
the packet remains budget-owned and queued, inbound polling may still proceed, and the
successful update's `outboundBandwidthBlocked` is true. One such blocked update increments
`outboundBandwidthDeferrals`; exhaustion of the work budget can stop an update before it
checks the next packet.

Refill saturates before multiplying when the elapsed time can fill the burst; otherwise the
product remains below the bounded missing credit. High-rate timing is nevertheless limited
by the precision of the supplied clock and Lua numbers, particularly at large clock values;
this is not a guarantee of sub-clock-resolution spacing.

The inbound cap applies when a due copy is returned from `receive()`, not when `update()`
polls the upstream. Each returned duplicate consumes its own payload length. A due packet
without sufficient credit stays budget-owned at the head of the queue, and `receive()`
returns `nil, nil, "bandwidth_limited"` and increments `inboundBandwidthDeferrals`. The
caller must advance the clock and call `update()` before retrying; `receive()` does not
sample time or refill credit. Both directions use deadline order and can exhibit head-of-line
blocking. Empty datagrams cost zero bytes, but remain subject to packet and update-work
limits. The two fixed-size gate records are wrapper metadata, not extra queue reservations.

These are application-payload pacing controls, not physical-link or OS ingress bandwidth
limits: they exclude IP/UDP overhead, upstream queues, intentionally lost packets and
traffic outside this wrapper. In particular inbound datagrams have already reached the
upstream before the delivery cap applies; queue saturation can therefore still drop them.
Interrupted time may refill credit at the next successful update after resume, never above
the burst. A clock fault latches and prevents further pacing or delivery; close remains
available to release all reservations.

```lua
local conditioned = NetworkConditioner:new({
    transport = transport, clock = clock, budget = budget,
    outboundBytesPerSecond = 12000, outboundBurstBytes = 2400,
    inboundBytesPerSecond = 6000, inboundBurstBytes = 1200,
})
-- Drive conditioned:update() and conditioned:receive() from the host's finite update loop.
```

`send()` means the wrapper admitted the configured outcome: a loss may therefore return a
successful local result without reaching the upstream transport. Otherwise outbound packets
are sent only by `update()`, whose successful value reports work consumed, queue occupancy,
interruption and work-budget exhaustion. `update()` also polls for inbound packets within
the same finite work limit; `receive()` never polls and yields only packets whose scheduled
time is due at the most recently sampled clock value. Interrupting retains queued ownership
and absolute deadlines; resuming does not reset them. `close()` drops and accounts for
undelivered queued copies, releases their budget reservations, disposes the clock guard, and
closes the owned upstream. Failed queue, clock, logger or upstream cleanup remains fenced
and retryable. The focused specs cover seeded jitter/reordering/loss/duplication, bounded
work and accounting, interruption/reentrancy, cleanup retries, and real UDP loopback.

Deadlines beyond the guarded clock's `clockSeconds` horizon are refused with
`deadline_out_of_range`, before queue-budget admission. For inbound packets already removed
from the upstream this is a reported drop; a deadline exactly at the horizon is permitted.

A genuine upstream send failure result is reported as `upstream_send_failed` and leaves the
event queued for a later explicit `update()`, relying on the transport contract that a failure
did not accept the datagram. An exception, malformed result, or success with an unexpected
byte count is instead `upstream_send_uncertain`: the upstream may already have submitted the
datagram. The wrapper fences all further I/O and never retries that event or its remaining
duplicate copies; callers must explicitly `close()` and independently reconcile delivery.
Similarly, a throwing or malformed bind is `upstream_bind_uncertain` and fences the wrapper
rather than attempting to bind again. A valid bind failure that leaves the upstream outside
`new` also fences the wrapper, preserving the original failure result. On any such fence,
close retries retain the queue charges and, if owned, the upstream until cleanup succeeds.
With `ownsTransport=false`, close leaves upstream recovery and disposal to its caller.
`droppedOnClose` counts unsent or unconfirmed queued copies, not proof that an uncertain
submission was not delivered.

Unexpected internal admission, clock or update exceptions return
`conditioner_operation_failed` and fence the wrapper for explicit close. A staged queue
entry and its reservation remain owned even if insertion fails after admission; cleanup
exceptions return `conditioner_cleanup_failed` and can be retried. These safeguards cannot
recover from process termination or an out-of-memory condition that prevents the runtime
from recording ownership or reporting a result.

### UdpTransport (LuaSocket)

| Aspect | Current implementation |
| --- | --- |
| Socket | One unconnected IPv4 socket per transport, `settimeout(0)`, numeric dotted-quad addresses and `sendto`/`receivefrom`. Uses `udp4()` when available, otherwise LuaSocket's `udp()`. IPv6, dual stack and shared client/cluster endpoint composition are not implemented. |
| Polling | One `receive()` call performs at most one nonblocking socket read. The caller must enforce the finite per-update packet/work budget; no positive-timeout poll, sleep or busy-spin is used. |
| Datagram size | Default maximum is 1,200 bytes. Sends above the configured limit are refused; reads explicitly request one sentinel byte above the limit, and oversized payloads/errors are dropped and counted. The connection MTU/profile is not implemented. |
| Addresses | `Address` is immutable and bounded; the UDP adapter accepts IPv4 literals only and does not resolve host names. |
| Errors | `"timeout"` means empty. Other observed socket errors become stable receive/send failures and are counted. The adapter does not reopen a failed socket, classify peer reachability, or retry. |
| Time | This adapter owns no clock or deadline and does not use LuaSocket's wall-clock `gettime()`. |

The adapter bounds each call to one read and at most 1,201 requested bytes by default; it has
no elapsed-work budget or automatic socket recovery. The OS queue may drop traffic before Lua
sees it. Do not promise protection from saturated links or per-peer fairness on one full
socket queue. See [DDoS protection](DDoSProtection.md).

### Other transports

- `MemoryTransport`: implemented in-process network for tests, listen servers, and bots.
  Delivery is deterministic and driven by explicit `send`/`receive` calls; endpoint and
  queued-payload ownership are charged to the network budget. No virtual clock or simulated
  link conditions are present.
- `NetworkConditioner`: implemented bounded wrapper for seeded delay, jitter, loss,
  duplication, early-release reordering, per-direction payload-byte pacing and all-peer
  or address-specific directional partitions, plus finite ordinal loss, duplication,
  delay, early-release, upstream-error and post-submission uncertainty scripts.
  Advanced fault profiles remain planned.
- `ThreadedTransport` (LÖVE adapter): planned; moves the socket to a `love.thread`; see
  [Architecture](Architecture.md#threading-and-process-model).

## Packet format

The receiver must identify a connection **before** it knows that connection's layout. A
small versioned routing envelope is therefore the irreducible common language, not a
hardcoded connected-packet header:

```text
 handshake:  [envelope byte][fixed bootstrap fields ..............]
 connected:  [envelope byte][routing token][profiled header][frames][tag]
                                   |
                                   +-- lookup connection -> select its profile
```

In the implemented routing envelope, byte bits 0–3 contain magic `0xD`, bits 4–5 contain kind
(`0` bootstrap, `1` connected, `2` inert manual-punch probe, `3` reserved), and bits 6–7 contain the token-length
code. Connected codes `0..3` mean 4, 8, 12, or 16 bytes; bootstrap uses zero. Thus its
envelope byte is `0D`, and connected envelope bytes are `1D`, `5D`, `9D`, `DD`.
Kind `2` with zero token-length bits is `2D`: endpoints silently drop it without response
or allocation, including when manual punching is disabled. See
[Manual UDP hole punching](NatTraversal.md#wire-and-socket-contract).
The token itself is selected/generated at accept and its length must equal the profile.
The endpoint indexes connections by token length and token bytes; it performs a bounded
lookup, then decodes and authenticates the rest using that connection's profile. Unknown
tokens are normally dropped. After bounded size checks, verify the sealer before dispatching
any profiled fields or frames; checksum verification alone is not authentication. The common
byte and token-length codes are fixed by the envelope version; a later envelope must use a
disjoint recognizable prefix, not a negotiated field that cannot yet be decoded. A token
is only a routing hint, never a credential.

### Implemented routing-envelope API

Import `statesync.connection.RoutingEnvelope` directly. This is a stateless class-method
helper, not an endpoint or a resource-owning runtime component; it has no logger, clock,
connection registry, per-datagram state or implicit optional dependencies.

`RoutingEnvelope.inspect(bytes, offset?, length?)` returns exactly five values:
`kind, tokenOffset, tokenLength, payloadOffset, reason`. Coordinates are absolute one-based
positions in the borrowed string. Defaults select the whole string. The helper neither
retains the input nor creates a token substring, result envelope, connection or response.
The eventual transport/endpoint must separately bound and admit received datagrams.

| Prefix | Result |
| --- | --- |
| `0D` | `"bootstrap", nil, 0, offset + 1, nil` if the complete selected slice is at most 1200 bytes. |
| `1D`, `5D`, `9D`, `DD` | `"connected", offset + 1, tokenBytes, offset + 1 + tokenBytes, nil`, with respectively 4/8/12/16 complete token bytes inside the selected slice. |
| `2D` | `nil, nil, nil, nil, "inert_probe"`; ignore remaining contents and silently drop without responding. |
| Other byte | `nil, nil, nil, nil, "invalid_envelope"`, including reserved kinds and nonzero bootstrap/probe token-length bits. |

Malformed input type fails `invalid_datagram`; invalid/nonfinite/fractional/out-of-range
coordinates fail `invalid_envelope_slice`. Empty slices and incomplete routing tokens fail
`truncated_envelope`. Adjacent bytes outside a slice cannot complete a token.
Bootstrap slices over the immutable `Limits.bootstrap():get("bootstrapDatagramBytes")`
ceiling of 1200 bytes
fail `bootstrap_too_large`; unrelated bytes outside the selected slice do not
count. Prefix success does **not** prove a body/header/tag is present or valid:
`payloadOffset` may point one byte past the slice. Callers must still validate complete
bootstrap bodies or look up the connection and verify its selected protected packet
before interpreting profiled fields. This helper provides neither lookup nor verification.

`writeBootstrap(writer)`, `writeConnected(writer, token)` and `writeProbe(writer)` return
`true` or `false, stickyWriterReason`. They accept an already admitted fresh `ByteWriter`,
preflight the entire prefix and write the fixed byte plus any binary token.
Malformed token types/lengths and insertion after existing bytes/pending bits reject
semantically as `invalid_value`, with no prefix mutation. Existing writer lifetime/capacity
errors remain explicit. Tokens may contain any bytes; a correctly sized string is not
proof of uniqueness, identity or authentication. There is no implicit token generation.
The caller appends the body/tag and finalizes; separately cap a complete outbound
bootstrap at 1200 bytes, for example by using a 1200-byte writer. These helpers neither
build/validate the body nor send packets, pad probes, allocate replies or implement
anti-amplification accounting.

Focused cases cover all 256 initial bytes, exact token/payload coordinates, every partial
token length with neighboring bytes present, the exact bootstrap ceiling, malformed
slices, binary-token golden bytes and unchanged output on complete-prefix rejection.
Actual prefix construction plus inspection has a fixed 10,000-cycle/4 KiB isolated warmed
Lua-heap fixture on both byte backends. Cold owners, final output strings, token extraction,
native/RSS, connection lookup, authentication and whole-frame JIT churn remain separate.
No endpoint uses the helper yet. Connected and message header encoding are available
separately as described below; complete message frames and connection handling remain planned.

The connected header is generated from a canonical profile, in this order:

```text
 [kind:K][flags:F][packetSeq:P][ack:P][ackBits:A][zero padding]
```

Consecutive fields are packed least-significant bit first, then padded to a byte boundary.
`K`, `F`, `P`, and `A` are profile values, not constants. `ack` is the highest packet
admitted for acknowledgement; bitmap bit n acknowledges `ack - 1 - n`. A required
`ackValid` flag distinguishes an initial packet with no acknowledgement; in that case
`ack` and `ackBits` are zero. Other flags and packet-kind assignments are defined by the
selected protocol version and feature set. `tag` length and algorithm come from the selected
sealer, not an arbitrary width; the sealer authenticates the envelope, token, header and
payload as associated/protected data when authenticated mode is selected.

### Implemented connected-header API

`statesync.connection.PacketHeader:new({ budget = budget, kindBits = K, flagBits = F,
packetBits = P, ackBits = A, ackValidBit = bit })` creates a bounded codec for one
caller-selected profile. The acknowledgement flag position is zero-based and must be
selected by the protocol version; this codec does not assign flag meanings or negotiate
a profile. It reserves `1 + 2 * ceil(A / 8)` budget `items` for the owner and two
bitmap buffers, owns a diagnostic logger, and borrows the budget and parent logger.

`header:write(writer, kind, flags, sequence, ackWindow)` appends a complete header to a
byte-aligned `ByteWriter`. The acknowledgement window must have exactly the selected
width. The caller supplies other flags with the acknowledgement-valid bit clear; the
codec sets it from the window. It validates all inputs and the complete output capacity
before writing. `header:read(reader)` returns
`true, kind, flags, sequence, ackValid, ack`, or `false, reason` with the reader's sticky
failure and its cursor restored. `getAckByte(index)` reads a zero-based bitmap byte
after a successful parse; failed parses invalidate the previously decoded bitmap.
`header:getAck()` reads the last valid header's acknowledgement, and `getAckWidth()`
reads the configured bitmap width.
Padding must be zero, an absent acknowledgement must have zero sequence and bitmap,
and set bits cannot refer to negative packet sequences. `dispose()` fences the codec
and releases its owned resources; failed cleanup is retryable.

This helper neither authenticates a header nor decides whether its kind, other flags,
acknowledged packets, or source are authorized. Do not act on its decoded values until
the selected packet-protection and connection checks succeed. The helper does not frame
messages, generate a routing token, establish a connection, or provide replay protection.

### Message frames

A data message frame uses a profiled type id, padded to a byte boundary, then its profiled
delivery fields and body:

```text
 unreliable   typeId:T                                     body
 sequenced    typeId:T  stream:S  streamSeq:Q              body
 reliable     typeId:T  messageId:R                        body
 ordered      typeId:T  stream:S  messageId:O              body
 fragment     typeId:T  blockId:B  index:I  count:C        fragment data
```

The type-id field is byte-aligned independently; adjacent delivery fields are packed and
then zero-padded. `T`, `S`, `Q`, `R`, `O`, `B`, `I`, and `C` come from the profile.
Fragment metadata also identifies the original message and its delivery identity in a
versioned fragment envelope; fragments carry reliable delivery and are bounded before
reassembly. Delivery mode is a type property, not an extra per-frame flag. A compiled body
format is self-delimiting; see [Codec](Codec.md). Control message formats are known before
manifest binding. All padding bits must be zero. No per-packet profile descriptor is needed:
one validated immutable profile governs both directions until disconnect.

#### Implemented message-header API

`statesync.connection.MessageHeader:new(options)` borrows an `items` budget, reserves one
item and owns a diagnostic handle. Options contain explicit pairs of width and semantic
maximum: `typeBits`/`typeMaximum`, `streamBits`/`streamMaximum`,
`sequencedBits`/`sequencedMaximum`, `reliableBits`/`reliableMaximum`, and
`orderedBits`/`orderedMaximum`. Width ranges match the profile table below; every maximum
must fit its field. These supplied values are not negotiation or schema validation.

| Method | Contract |
| --- | --- |
| `write(writer, mode, typeId, stream, id)` | Append the type and delivery fields with separate zero padding, after validating all fields and whole-header capacity. Stream is required only for sequenced/ordered; ID is absent only for unreliable. |
| `readType(reader)` | Parse the byte-aligned type and its padding, rejecting values above the selected maximum. Failure restores the type-phase cursor and leaves the reader error sticky. |
| `readDelivery(reader, mode)` | After resolving the type's mode from the bound schema, parse its delivery fields and padding. Failure restores the delivery-phase cursor, not the previously consumed type field. |
| `dispose()` | Fence the helper and release its owned logger and item; failed retirement can be retried. |

Supported `mode` values are `"unreliable"`, `"sequenced"`, `"reliable"` and `"ordered"`.
The helper does not resolve message types or modes, validate the body or a whole packet,
encode fragment envelopes, authenticate input, or implement delivery. The caller must
authenticate and authorize the packet, resolve the type against the active binding, and
reject the whole packet on any failed phase before admitting messages or acknowledging it.

#### Implemented fragment identity fields

`statesync.connection.FragmentHeader:new({ budget = budget, blockBits = B,
blockMaximum = maximumBlock, indexBits = I, indexMaximum = maximumIndex,
countBits = C, countMaximum = maximumCount })` owns one budget item and a logger.
`B` is 8–48 bits; `I` and `C` are 1–32 bits. Explicit semantic maxima must fit
their widths, and the count maximum must be positive.

`write(writer, block, index, count)` writes the three fields least-significant-bit first
and pads them together to a byte boundary. It preflights the complete extent and requires
`0 <= index < count`. `read(reader)` returns `true, block, index, count`, rejecting
truncation, invalid ranges, zero count and nonzero padding while restoring the phase
cursor on failure. `dispose()` retires the codec with retryable cleanup.

These are only the profiled block/index/count fields following a separately resolved
fragment type. The caller must enforce the negotiated fragment-count and block-size
limits and validate the versioned parent-message identity, geometry, payload, packet
authentication and all other packet frames. This codec does not define or parse the
complete fragment envelope, negotiate a profile, or establish a connection.

#### Implemented fragment parent envelope

`statesync.connection.FragmentEnvelope:new({ budget = budget, fragments = fragmentHeader,
messages = messageHeader, maximumBytes = blockLimit, maximumFragments = countLimit,
maximumFragmentBytes = fragmentLimit })` borrows the two selected profile codecs and owns
one metadata item and a logger. Its standalone version-one encoding follows the outer
fragment type with the profiled fragment identity, a version byte `1`, the original
profiled type and delivery fields, a four-byte little-endian total parent length, a
two-byte little-endian nominal fragment length, and the exact fragment data slice.
Only reliable and ordered parents are allowed. The declared count must equal
`ceil(totalBytes / fragmentBytes)`, and the final slice must have the corresponding
remaining length. The caller must include the version, parent fields and six geometry
bytes in the fixed overhead passed to `FragmentProfile.solve`.

`write(writer, block, index, parentType, mode, stream, id, parentBytes, fragmentBytes)`
preflights the entire envelope and copies only the selected slice of the borrowed parent.
`begin(reader)` parses the identity and returns the parent type; after resolving that
type's delivery mode, `finish(mode)` validates the rest and returns the parent identity,
geometry and the data's absolute offset and length in the reader's input. These offsets
borrow the input: consumers must separately admit any retained copy. `abort()` rejects an
unresolved type and rolls back the reader. Malformed or truncated envelopes restore the
original cursor and leave its error sticky. The reader and both codecs are exclusively
borrowed during a pending parse, and the caller must keep the reader's complete input
accounted until `finish()` or `abort()` releases it. Changing the reader invalidates the parse. `dispose()`
refuses pending reads and supports retry after cleanup failure.

This framing does not authenticate packets, resolve the parent type, allocate blocks,
compare metadata across fragments, suppress completed-parent duplicates, negotiate the
profile, or acknowledge packets. The connection must perform those gates and pre-admit
all reliable packet obligations before publishing or acknowledging any fragment.

The default one-session profile preserves this framing. Explicitly negotiated
multi-session framing uses a versioned session-qualified envelope or bound stream for
each session-scoped frame, including fragments; reassembly and sequence namespaces
include the session slot. Connection-scoped control is explicitly distinguished. Count
the additional fields against the MTU and negotiate all slot/stream capacities; never
reinterpret an unqualified message as another session. See [Multiple sessions](MultiSession.md).

## Handshake

The current low-level `Connection` owner applies its configured timeout from the start
of the attempt through both requesting and responding, including late challenge and
accept transitions. `Handshake` checks a client's echoed challenge, selected version,
capability bitmap, and numeric profile against its staged offer; an identical duplicate
accept is idempotent. It owns bounded, detached transcript records, but they are not
authenticated and do not validate field-specific ranges or the complete profile.
These owners do not implement the bootstrap wire exchange or authenticate a
server-side response; the following protocol remains the target contract.

The low-level client `Handshake:beginRequest(offer, hello)` accepts `protocolId`,
`minimumVersion`, `maximumVersion`, a 32-bit `capabilities` bitmap, and a dense
`profile` array of 1–32 `{ minimum, maximum, ceiling, required? }` numeric records.
`required` defaults to zero. `accept(selection, routingToken)` takes a 32-bit
`features` bitmap and the same number of `{ width, ceiling }` selected `slots`. Each
choice must fit the original offer and its local requirement. This checks numeric
constraints only; callers must still validate version-specific slot meanings, security
policy, and the authenticated negotiation transcript. Server-side acceptance requires
the caller to validate the peer offer and selected profile. Each handshake reserves
385 items and 2,800 bytes; it does not send packets.

The handshake is stateless on the server until the client proves it can receive at its
claimed address. It follows the cookie pattern used by Quake 3, DTLS, and netcode.
Protected admission requires an injected vetted MAC and secure-random provider; fail startup
if selected without one. A checksum or random connection id is not a substitute.

```text
   Client                                                    Server
     |                                                          |
     |-- ConnectRequest(protocolId, version, profile offer, --->|   no state kept
     |                  clientNonce)                            |
     |   padded so the reply is never larger than the request   |
     |                                                          |
     |<-- Challenge(clientNonce, cookie) -----------------------|   cookie binds offer
     |                                                          |
     |-- ChallengeResponse(cookie, echoed offer, -------------->|   cookie verified
     |                     clientNonce, hello)                  |
     |   hello = opaque bytes from the session layer            |   -> onConnectRequest
     |                                                          |
     |<-- Accept(connectionId, selection, accept) --------------|   Connection created
     |   or Reject(reason)                                      |
     |                                                          |
     |==================== Data packets ========================|
```

- `hello` and `accept` are opaque to this layer. The session layer uses them for the schema
  hash, resume token, and credentials; see [Session](Session.md).
- `ConnectRequest` carries the **range** of protocol versions the client supports and a set
  of capability flags. The server answers with the newest version and the capabilities both
  sides share, so builds that differ slightly can still talk. The versioned bootstrap
  encodes the game `protocolId` as a fixed little-endian `uint32`; it is not derived from
  or resized by the connected profile.
- The fixed-format bootstrap carries an ordered capability/limit vector. Bind the complete
  canonical offer to the stateless cookie and echo it in the response. After cookie
  validation, the server combines the offer with its frozen schema, configured operational
  maxima and required security features, then selects a complete profile before creating
  the connection or sending manifest/connected traffic.
- `Accept` carries the selection and routing token; the client validates the full
  selection against its original offer, configured limits and supported version before
  installing it. A duplicate accept is idempotent. Do not spend unbounded profile-search
  work or allocate connection state for unvalidated offers.
- The cookie binds the offer on the server and proves return routability, but does not
  authenticate `Accept` or by itself prevent an on-path downgrade. Authenticated
  packet/session configurations must bind
  the complete negotiation transcript to authenticated key establishment; checksum-only
  mode provides no on-path integrity guarantee. Authentication must finish before
  application data or an authenticated profile is trusted; a cookie is not authentication.
  Until then, a validated selection is provisional and permits only bounded handshake/control
  work. Key establishment uses the fixed bootstrap or versioned post-cookie control, and
  its authenticated finish covers the offer, selection, version and routing token; it must
  not depend on receiving application traffic.
- The bootstrap protocol version defines a bounded, fixed-order registry of at most 32
  profile slots. Each numeric offer slot contains one-byte minimum/maximum widths and a
  little-endian `uint64` maximum accepted semantic value; each selected slot contains a
  one-byte width and `uint64` agreed maximum. Fixed feature, token-length and sealer
  capability sets use dedicated bootstrap bitmaps rather than treating keys or 128-bit
  routing tokens as Lua numbers. Reserved slots/bits are zero. Width ranges promise support
  for every width in the range. Numeric values above the version's supported exact range,
  unknown required features, malformed or noncanonical fields are rejected.
- Handshake messages are single datagrams, not dependent on fragmentation or the negotiated
  layout. The version fixes maximum sizes for the vectors, cookie and opaque `hello`/
  `accept`, and requires each complete bootstrap datagram to fit within 1200 bytes; fail
  configuration/startup if a required credential or offer cannot fit. Pad a request only
  as needed for its challenge and enforce all admission budgets. Large credentials or
  manifests require a separately bounded post-cookie exchange, not bootstrap allocation.
  Before schema binding only fixed control types on stream 0 are accepted.
- Rotate cookie secrets on a timer, retaining the previous key for the configured cookie
  lifetime. Expired handshakes must obtain a fresh challenge.
- MAC-bind address including port, nonce, protocol/version, issue time and key id. Bound
  validity, charge verification work, and do not allocate connection state before validation.
- For any unvalidated address, send at most one reply per received datagram, no larger than
  its UDP payload; no accumulated unvalidated credit. Global egress caps also apply.
  Unknown or unsafe-to-reply traffic is dropped silently.
- A cookie proves return routability, not client identity or authenticated data packets.
  Established-session priority and replay resistance require a separately keyed packet
  authenticator and secure key establishment. See [DDoS protection](DDoSProtection.md).
- Handshake packets are retried on a timer with backoff until answered or until
  `connectTimeout`.
- `Reject` carries a reason code (`full`, `version`, `banned`, `auth`, `shutdown`, ...).
- A duplicate `ChallengeResponse` for an existing connection re-sends `Accept` instead of
  creating a second connection.

## Connection state machine

```text
              connect()                      Challenge
  +--------------+     +--------------+    received   +--------------+
  | disconnected +---->|  requesting  +-------------->|  responding  |
  +------^-------+     +------+-------+               +------+-------+
         |                    | connectTimeout               | Accept
         |                    v                              v
         |             +--------------+               +--------------+
         +-------------+    failed    |               |  connected   |
         |             +--------------+               +---+------+---+
         |                                                |      |
         |   disconnect() or Disconnect received          |      | no packet for
         |   +--------------+                             |      | idleTimeout
         +---+ disconnecting|<----------------------------+      v
         |   +--------------+                             +--------------+
         +------------------------------------------------+  timed out   |
                                                          +--------------+
```

The server side has `connected`, `disconnecting`, and `timed out` only; earlier states are
held in the cookie.

## Delivery modes

The two requested axes, reliability and ordering, give four modes. The mode is chosen per
message type in the schema.

| Mode | Reliable | Ordered | Behavior | Typical use |
| --- | --- | --- | --- | --- |
| `unreliable` | no | no | Sent once. May be lost or arrive out of order. Duplicates are filtered by packet sequence. | Effects, voice, anything superseded quickly |
| `sequenced` | no | yes | Sent once. A message older than the newest delivered on its stream is dropped. | Latest-value streams, input |
| `reliable` | yes | no | Resent until acknowledged. Delivered on arrival, exactly once. | Independent events |
| `ordered` | yes | yes | Resent until acknowledged. Delivered exactly once, in send order, per stream. | Operations, lifecycle, chat |

### Ordering streams

Ordered and sequenced messages belong to a **stream**, also called an ordering channel.
The same stream can carry different message types, sharing one sequence per connection,
direction and delivery mode. Different streams have independent sequence spaces. A blocked
ordered stream does not block delivery on another, though both still share connection
bandwidth and congestion. `sequenced` is unreliable and discards older arrivals; it does not
provide reliable ordering. Mixing `ordered` and `sequenced` on the same numeric stream id
does not order them relative to each other.

- Stream 0 is reserved for connection/session control. Named application streams receive
  other ids at schema freeze; names never appear on each message.
- A message type chooses a named stream, or uses `orderBy = "entity"` with a preallocated
  pool. The hash pool can collide: colliding entities share ordering and can block each
  other. Games requiring independent channels must declare distinct named streams; the
  library never silently hashes or merges explicitly distinct names.
- Assign each direction its own sequence state. Reconnect starts a new connection and new
  sequence state; an application requiring crash/reconnect guarantees uses the separate
  confirmed/durable request contracts.

### Negotiated wire profile

The server freezes the schema and supplies a **requirements vector** to the packet layer.
Some requirements derive from the highest assigned schema id, including reserved values;
others must be configured from expected runtime capacity and lifetime. Counts and highest
ids are not interchangeable. In a dense zero-based space, `N` entries need to represent
`N - 1`; sparse ids need their actual maximum. The client offers supported ranges, feature
sets and semantic maxima. The server chooses the smallest mutually supported width able to
represent each required maximum, except where an explicit security or algorithm policy
requires more. Every choice and agreed maximum is validated on both sides.

| Profile field | Width/capability in this version | Requirement source |
| --- | --- | --- |
| Packet kind `K`, flags `F` | 1–8 bits, 1–16 bits | Highest kind and flag bit assigned to required protocol features; version fixes their meaning. |
| Routing token | 4, 8, 12 or 16 bytes | Configured security/collision floor and offered lengths; generate a unique live token. |
| Packet sequence/ack `P` | 8–48 bits | Configured maximum packet sends per direction in one connection, including control and retries. |
| Acknowledgement bitmap `A` | 8–128 bits | Configured packet reordering/loss horizon and both peers' support; not derived from stream count. |
| Message type `T` | 4–32 bits | Highest message-type id, including reserved bootstrap control types. |
| Stream `S` | 5–24 bits | Highest declared named stream or reserved entity-pool slot, including control id 0. |
| Sequenced `Q`, ordered `O`, unordered reliable `R` | 8–48 bits each | Maximum sends per direction in each respective sequence namespace over the connection's lifetime. |
| Fragment block `B`, index `I`, count `C` | 8–48 bits for block; 1–32 bits for index and count | Lifetime block count and maximum fragments per block, derived from block size, minimum allowed datagram size and fragment header size. |
| Entity class and net-id references, generation | 1–32 bits each | Highest class id from schema; configured maximum allocated net id and per-slot reuse generation. |
| Entity exposure revision | 1–48 bits | Configured maximum non-reused visibility/ownership-policy revision; binds private state to coherent authorization metadata. |
| Optional world reference | 1–32 bits | Configured maximum distinct world bindings per connection, including reserved values; only if that feature is negotiated. |
| Optional session-state reference | 1–48 bits | Maximum non-reused observer-local session references over the connection lifetime; required only when session state is configured. |
| Optional local-session slot | 1–48 bits | Maximum non-reused admitted session slots over a shared connection; required only when multi-session is negotiated. |
| Integrity tag | Chosen supported sealer and its defined tag length | Explicit policy and provider; do not select a shorter or weaker algorithm merely to save bytes. |

The `uint64` bootstrap representation does not imply Lua doubles can represent arbitrary
64-bit integers. This protocol version caps numeric profile values at `2^48 - 1` and uses
exact arithmetic/limb operations rather than assuming LuaJIT bit operations are wider than
32 bits. Opaque routing tokens and stable identities are byte strings, not Lua numbers.
The cap is on the largest encoded value, not necessarily on the number of zero-based
values it represents. Implementations may support narrower subsets and must advertise them
honestly.

The fragment-count calculation depends on the selected datagram size, token, sealer and
other headers. The initial canonical solver (R021) operates as follows:

1. Validate offered finite ranges/maxima and freeze the configured security provider/policy.
   Never search weaker protection choices for a smaller header. Choose the smallest common
   routing-token length meeting that policy and the largest common datagram ceiling within
   both configured ranges; validate the common minimum path size as well.
2. Select the smallest common supported width meeting each independent required maximum,
   including acknowledgement horizon and exposure/reference lifetime capacities. Tie-break
   equal encodings by the protocol's fixed field order, never offer/table iteration order.
3. Start fragment index/count widths at their smallest supported values. Compute the largest
   mandatory header with exact alignment at the minimum path size, its usable payload and
   the ceiling fragment count for the agreed block bound. Increase only index/count widths
   as needed and recompute; neither width may decrease.
4. Stop at a valid fixed point or fail `unsupported_wire_profile`. Each change advances a
   finite offered width, so work is bounded by the offered width-list lengths, not their
   cross-product. Reject insufficient payload/count capacity rather than silently shrinking
   a required semantic maximum. Both peers validate the resulting canonical vector.

#### Implemented numeric width selection

`statesync.connection.ProfileWidth.select(localMinimum, localMaximum, localCeiling,
remoteMinimum, remoteMaximum, remoteCeiling, required)` chooses one numeric field width.
Both width ranges are contiguous subsets of 1–48 bits, each advertised semantic ceiling
must fit its own maximum width, and `required` is the actual highest required value, not
a count. Invalid offers return `nil, "invalid_profile_width_offer"`; incompatible offers
or an unrepresentable requirement return `nil, "unsupported_wire_profile"`. Success
returns the smallest common width representing `required` and the minimum of both
semantic ceilings and the selected width's representable maximum. Selection uses at
most 48 exact-integer iterations and is symmetric in the two offers.

`statesync.connection.ProfileVector:new({ budget = budget, slots = count })` selects
1–32 ordered independent numeric slots. It reserves `1 + 4 * count` metadata items,
preallocates published and staging arrays, and owns a logger. `select(localOffers,
remoteOffers, requirements)` accepts exact dense plain arrays; each offer is a plain
`{ minimum = bits, maximum = bits, ceiling = value }` record and each requirement is
the highest required semantic value. It applies the numeric selector above to every
slot, publishing the vector only when all slots succeed. Failure returns `false,
reason, slot?`, retaining any previous selection unchanged. `get(index)` reads a
published width and ceiling, or refuses if the vector is not ready, the index is
invalid, or the selector is closed. `dispose()` releases owned resources with retryable
cleanup. Selection does not retain input tables and inspects at most 32 entries per
vector and three keys per offer.

`statesync.connection.ProfileOffer:new({ budget = budget, slots = count })` owns
1–32 active numeric offer slots and reserves `1 + 6 * count` metadata items. A caller
constructs local offers with `set(index, minimum, maximum, ceiling)` and reads slots
with `get(index)`; `getStatus()` returns the fixed count and whether all slots are set.
`write(writer)` writes each slot in order as one minimum-width byte, one maximum-width
byte and an eight-byte little-endian semantic ceiling. The ceiling is at most 2^48−1,
so its two high bytes must be zero. The complete byte-aligned extent is preflighted
before writing. `read(reader)` validates every slot and the high bytes before atomically
publishing any of them; on malformed or truncated input it preserves the previous offer,
restores the input cursor and leaves the reader error sticky. Neither operation handles
reserved slots, outer bootstrap fields, authentication or whole-datagram validation.
The version-specific caller must parse any reserved zero slots separately and verify
field-specific ranges, length, protocol version and supported features.

`ProfileVector:selectOffers(localOffer, remoteOffer, requirements)` applies the same
atomic independent-slot selection directly to two complete `ProfileOffer` owners;
their slot counts must match. These offers are mutable and borrowed only during the call.
The selector copies numeric results, not references to the offers.
`write(writer)` writes each selected slot as one width byte and an eight-byte
little-endian semantic ceiling. `verify(reader)` compares an encoded selection exactly
with a previously computed numeric vector, requiring zero high bytes. A mismatch or
truncation restores the cursor and leaves the reader error sticky. This exact comparison
is appropriate only when the verifier has independently computed the same requirements;
it does not authenticate the input or prove the rest of the negotiated profile.

`ProfileVector:readOffered(reader, originalOffer, requirements)` instead validates a
received numeric selection against the client's complete original offer and its local
required maxima, without assuming the client knows the server's requirements. Every
selected width must be within the offered range, and each selected maximum must fit
the width and offered ceiling while meeting the local requirement. The entire vector is published
only after all slots pass. Malformed or truncated selection bytes restore the reader
cursor with a sticky error and preserve any previously published vector. This does not
establish that the selection is canonical against the server's requirements, validate
version-specific field meanings or authenticate the negotiation transcript.

`statesync.connection.FragmentProfile.solve(options)` computes the fragment index/count
fixed point for a selected minimum datagram size. The plain options table contains
`blockBytes` (1–262,144), `datagramBytes` (1–1,200), `fixedBytes`, `blockBits` (8–48),
`minimumPayload`, `maximumFragments` (1–1,024), and `localIndex`, `remoteIndex`,
`localCount`, `remoteCount` records using the numeric offer format above, with widths no
greater than 32. `fixedBytes` must cover **every** mandatory datagram byte except the
packed block/index/count identity: envelope, token, connected header, message type,
versioned parent identity/geometry, any other mandatory fields and protection tag.

The solver starts at the smallest common widths, computes
`payload = datagramBytes - fixedBytes - ceil((blockBits + indexBits + countBits) / 8)`,
and increases the index and count widths until both represent `count - 1` and `count`.
Success returns `indexBits, countBits, count, payload, indexMaximum, countMaximum`;
invalid declarations or infeasible payload/count/ranges return `nil, reason`. It never
reduces the required block or silently exceeds the offered semantic ceilings. The loop
has at most 64 iterations. The caller must compute the true largest mandatory fixed
extent and independently validate the complete selected profile and provider policy.

The caller must validate version-specific field width ranges and complete the full
profile, including acknowledgements, features, security providers and MTU. These helpers
neither parse a complete bootstrap message nor authenticate or bind a profile.

Include the
largest mandatory control/fragment header plus at least one payload byte in the MTU check;
never accept a profile in which bootstrap control, retransmission or fragmentation cannot
make progress. The smallest individual field widths are not a promise of the smallest
overall packet when encoding choices interact. Fragment index represents `0..count-1`;
the count field represents the count itself. Path-MTU step-down cannot go below the
negotiated minimum; if the path needs less, fail/reconnect with a compatible profile rather
than overflow the fragment count or silently truncate.

The profile negotiates capacities and encoding, not an allocation entitlement. Both sides
also enforce local per-stream, per-connection and global queue, window, work, reassembly
and memory limits. Activate declared stream state lazily after quota checks and retain its
sequence/deduplication state until disconnect. The default `maxStreams` remains 4096
**including control**; raising it does not reserve a reliable window for every id.

#### Scalable stream identifiers

The server calculates `requiredStreams`: one control stream plus every distinct named
application stream and every reserved entity-pool slot. The selected stream width represents
the largest assigned id. For example, 4,000 named application streams plus control need
4,001 ids, so `S = 12` if both peers and their configured limits permit it and no pool is
reserved. The default limit permits 4,095 names plus control when there is no pool.

If a particular profile chooses a 16-bit ordered counter, its delivery header is 3 bytes at
`S = 5` and 4 bytes at `S = 12`, excluding type, body and packet overhead. For stream 3 and
sequence `0x1234`, those bytes are `83 46 02` and `03 40 23 01`, respectively. A different
counter width changes those sizes too.

The immutable codec's packed unsigned fields now reproduce both delivery-field vectors
through actual compiled plans on both byte backends. This qualifies those byte layouts
only; the connection/profile solver, bootstrap slot registry, negotiation and transport
remain unimplemented. See [implemented codec plans](Codec.md#implemented-primitive-types-and-format-plans).

For a complete illustrative connected packet with `K=3`, `F=4`, `P=16`, `A=32`, an
8-byte token and a 4-byte checksum, the total packet framing overhead excluding message
frames is 1 + 8 + ceil((3 + 4 + 16 + 16 + 32) / 8) + 4 = **22 bytes**. This insecure
checksum-only example excludes UDP/IP headers; it is not the recommended public security
profile. A 16-bit packet counter permits at most 65,536 packet sends in each direction,
including keep-alives and retransmissions.

#### Lifetime, exhaustion and compatibility

Packet, ordered, sequenced, reliable-unordered and block counters start at zero in their
own documented connection/direction namespace and **never wrap or reuse a value within
that connection**. Choose each width from a configured lifetime send budget, not from
concurrent queue size alone; reserve enough remaining numbers to drain/disconnect and
initiate a fresh connection before exhaustion. If reconnect cannot complete in time, stop
sending and report `profile_capacity`, rather than reuse an id or claim delivery. Windows,
reorder bounds and bandwidth are separately bounded. A profile does not make sequence
space unlimited.

Compute the admission stop threshold from maximum outstanding messages/fragments, their
remaining permitted retransmissions, and mandatory control/drain traffic. All sends consume
the reserve, including probes/keep-alives; a percentage heuristic is not sufficient.
Expose remaining capacity and drain state. If the configured lifetime cannot fit this
reserve plus usable work, reject the profile before connecting (R022).

For example, reserving 8,640,000 packet sends per direction (100 per second for 24 hours,
including keep-alives and retries) requires `P = 24` when supported. This is a count budget,
not a 24-hour guarantee: bursts can exhaust it sooner. Class and message-type maxima come
from the frozen schema; live-entity capacity, distinct-world-binding capacity, packet rates,
connection lifetime, window and block limits need explicit configuration rather than
guessing from the current number of entities or worlds.

Entity slots may be recycled only with their separately negotiated generation, despawn
barriers and stale-reference rules; retire a slot before generation exhaustion. An optional
compact world reference maps to the full stable, incarnation-qualified world id via an
acknowledged control definition before use. Do not reuse a world reference within the
connection; reject new bindings at its configured lifetime cap. Stable world/entity/cluster
identities and authority epochs are not replaced by these compact connection-local handles.
If an entity id allocated later cannot fit a peer's profile, refuse to expose it on that
connection and report the capacity failure; reconnect with sufficient capacity or fail the
relevant admission. Do not claim that peer has a complete view after omitting the entity.

At freeze/start reject invalid schema counts or configured requirements. During handshake,
reject with `unsupported_wire_profile` or a specific capacity/security reason if either
peer cannot support the complete profile, MTU, feature set or required maxima. Before
address validation a safe reply may be impossible, in which case the peer sees a timeout.
Never truncate, alias, clamp or silently weaken a guarantee.

Profiles and schema mappings remain fixed on a connection. A runtime request beyond an
agreed bound fails explicitly. If a larger schema is needed, deploy it on a new or restarted
server and reconnect/redirect; larger operational limits likewise require a new connection.
No live width switch is planned. A future protocol could add a versioned barrier and
stale-packet design. New semantics, bootstrap fields or envelope rules require a protocol
version change; negotiation cannot make an old implementation understand an unknown field.
Authenticated connections bind the transcript and a fresh connection epoch/key; checksum
mode cannot guarantee rejection of replayed traffic across token reuse.

### Implemented receive acknowledgement window

`statesync.connection.AckWindow` is a standalone bounded packet-identity primitive, not
an endpoint or reliable delivery implementation. Construct it with
`AckWindow:new({ budget = budget, width = bits, maximum = maximumSequence })` and
optionally `logger`. The bitmap width is an integer from 8 through 128, including
non-byte-aligned widths; `maximum` is a non-wrapping integer through 2^48-1. It reserves
`width + 2` budget `items` for the owner and fixed identity slots and owns a dedicated
logger. It borrows the budget and parent logger.

| Method | Contract |
| --- | --- |
| `classify(sequence)` | Classify a sequence as new, duplicate, stale or invalid without changing the acknowledgement state. |
| `record(sequence)` | Returns `true, "new"` or `true, "duplicate"` for a valid sequence inside the current horizon. Returns `false, reason` for an invalid, stale or closed window; refusal does not mutate it. |
| `getAck()` | Returns `valid, highest`, with `false, 0` before any admission, or `nil, "ack_window_closed"` after retirement begins. |
| `getWidth()` | Returns the configured bitmap width, or `nil, "ack_window_closed"` after retirement begins. |
| `getByte(index)` | Returns one zero-based, least-significant-bit-first bitmap byte, with unused high bits zero; invalid indices or a retired window return `nil, reason`. |
| `dispose()` | Fences the window, releases its logger and slots, then releases accounting; failed cleanup raises and can be retried. |

After packet authentication, the caller classifies its sequence before processing frames
and suppresses duplicate or stale packet delivery. For a new packet, it must validate
the packet and retain **all** its new reliable contents before calling `record`. Serialize
classification, staging, commit and recording without another packet changing the window.
No verification, retention, packet parsing, sender ACK processing,
retransmission or connection is implemented by this primitive. Sequences older than the
highest admitted value minus the bitmap width return `packet_out_of_window`; the caller
must not deliver them as new unreliable traffic. The highest value itself and each bit
only report admission, not handler execution or durable commit. Once a bit leaves the
window it cannot be recovered. The owner must negotiate an appropriate horizon and handle
packet sequence exhaustion without wraparound. `AckWindow_spec.lua` checks exact bits,
gaps, duplicates, stale refusals, bounded admission and repeated circular reuse.

### Reliability algorithm

Reliability is per message, not per packet (the approach of yojimbo and Gaffer on Games):

1. Each ordered message gets a contiguous profile-width `messageId` in its stream's send window,
   independent per connection and direction. Reliable-unordered messages instead use a
   separate connection-and-direction-wide id space and negotiated width; they have no stream
   ordering. Sequenced-unreliable messages have their own per-stream, per-direction
   counter and width. Assign ordered ids only at the irreversible send-queue admission
   point, and retain admitted messages until acknowledged or the connection fails.
2. A message may be placed in several packets over time. The connection remembers the
   complete identity (mode, stream when applicable, and id) of every carried message.
3. When a packet is acknowledged, each complete unfragmented message it carried is released.
   For a fragment, acknowledge only that `(blockId, index)`; retain the logical parent and
   its ordered/reliable identity until every fragment has been acknowledged. A partial
   block acknowledgement never releases the parent.
4. A message that is still unacknowledged after the retransmission timeout is eligible to be
   placed in the next packet. The timeout is derived from the smoothed round-trip time.
   `maxReliableRetransmissions` counts retries after the original transmission.
5. The receiver deduplicates within the matching id space using a sliding window and, for
   `ordered`, holds out-of-order messages until the gap closes. An unordered id cannot
   create a gap in an ordered stream.
6. If the send window fills, the queue policy applies; see [Buffering](Buffering.md).

Because acknowledgements apply to whole packets, a receiver acknowledges a packet only
after it can retain all new reliable frames it carries. A rejected packet is never
represented by `ack` or a set `ackBits` bit, even when later packets are acknowledged.
Accepted retransmissions are deduplicated.

Fragment retention is part of that acknowledgement promise (R023). A new fragment is ACKed
only after its bytes and bounded block/deduplication metadata are retained. The final
fragment additionally reserves complete-message queue admission before ACK. Keep earlier
ACKed fragments while waiting; no live-connection timer or queue policy may evict them.
Deduplicate by connection/direction/block/index and reject inconsistent block descriptions.
After complete assembly, deduplication retains the parent identity so delayed fragments
cannot dispatch it twice. An ordered block occupies its one parent message position, not a
separate ordered position per fragment.

Packet composition limits the coupling this all-or-nothing admission creates (R024).
Keep essential control separate from bulk batches and bound mixed-stream/session packing.
Known receiver pressure favors smaller independently admissible packets; it never permits
partial ACKs or discarding retained reliable frames.

Acknowledging a packet means the receiver has retained every new reliable frame in bounded
receive state; it does not mean the application handler ran. Ordered delivery never skips a
missing id to unblock a stream. Every admitted reliable message has both a retry-count cap
and a delivery deadline. If either is exhausted, fail the connection with
`delivery_timeout`, fail pending send handles with an unknown delivery outcome, and let the
session layer resume/rebaseline. Do not silently advance that stream or discard only the
missing message while delivering later ordered messages.

Packet, reliable, ordered, sequenced, and fragment-block counters never wrap within one
connection epoch. The negotiated profile must represent the configured maximum lifetime
send count, including retransmissions and control packets. Before exhaustion, stop admitting
new reliable work and return `profile_capacity`; reconnect establishes new sequence state.
The receive side treats any counter outside the negotiated range or replay window as invalid,
not as a wrapped value.

### Packet notifications

For every sent packet, the connection eventually reports exactly one of `onAcked(seq)` or
`onLost(seq)` to the layer above. Replication uses this to resend only state that is still
current, instead of resending stale bytes; see [Replication](Replication.md).

#### Implemented sender packet tracker

`statesync.connection.PacketTracker:new({ budget = budget, capacity = count,
maximumSequence = maximum })` tracks up to 1,024 sent packets and unconsumed outcomes
in fixed storage, borrowing an `items` budget and reserving `4 * count + 1` items.
It owns a dedicated logger and borrows the parent logger. `maximumSequence` is an
exact nonnegative value at most 2^48-1. The tracker neither retains messages nor sends
datagrams, and its accounting covers metadata, not message payloads.

| Method | Contract |
| --- | --- |
| `begin(sequence, sentAt)` | Reserve an outcome slot **before** a transport send; return the slot or `nil, reason`. Sequences must increase and never wrap. The finite nondecreasing time is a caller-supplied monotonic observation. |
| `commit(slot, sequence)` | After complete local transport acceptance, mark that exact pending attempt outstanding. |
| `cancel(slot, sequence)` | After a failed local send, release the pending slot but never reuse its sequence. Stale slot/sequence pairs are rejected. |
| `validateAcknowledgement(header)` | Preflight the authenticated header without publishing outcomes; reject pending sends, unavailable headers and ACKs beyond the greatest transport-accepted sequence. |
| `acknowledge(header)` | Apply the most recently parsed header's acknowledgement and return the number of newly acknowledged outstanding packets. An ACK beyond the greatest transport-accepted sequence fails without changing outcomes. A caller must first authenticate and authorize the packet. |
| `markLost(sequence)` | Resolve one outstanding packet as lost according to the caller's independent loss policy. Pending, absent and already-resolved packets are explicitly rejected. |
| `poll()` | Consume exactly one acknowledged or lost packet outcome with its original sequence and send time, or return an explicit empty/closed reason. A resolved packet retains its slot until consumed. |
| `getCounts()` / `dispose()` | Inspect retained slots or retire an empty tracker. Disposal refuses pending packets, outstanding sends and unconsumed outcomes; cleanup failure is retryable. |

Duplicate and late ACKs cannot create a second outcome. A packet marked lost remains
lost even if a late ACK arrives; its logical messages remain the separate reliability
owner's responsibility. The tracker does not calculate loss, retransmit, verify packet
authentication, process ACK hold times, or claim application handling or commit. Slots
are pre-reserved before I/O, so a full tracker refuses a new send rather than losing its
notification after transport admission.
Only one send attempt may be pending at a time; further reservations and ACK processing
return `packet_send_pending` until it is committed or canceled, preventing an ACK from
passing a transport-accepted packet before the caller records it.

#### Implemented packet-to-message associations

`statesync.connection.PacketReferences:new({ budget = budget, capacity = packets,
referencesPerPacket = count, maximumSequence = maximum })` preallocates associations for
up to 1,024 packets, with 1–32 references each. It reserves
`1 + packets * (11 + 3 * count)` budget items, borrows the budget and owns a logger.
An association contains a connection-local ID-space identity, a message ID and an
optional zero-based fragment index. The
connection must never reuse an identity within the epoch and must keep its identity-to-sender
mapping valid until all references to it have been consumed.

| Method | Contract |
| --- | --- |
| `begin(sequence)` / `add(owner, message, fragment?)` | Reserve a packet slot before submission, then capture each complete message or fragment identity. An omitted index denotes an unfragmented message. Invalid, duplicate or excessive references reject the whole transaction until cancellation. |
| `commit(sequence)` / `cancel(sequence)` | Commit only after transport accepts the entire datagram, or cancel a failed local attempt. A canceled sequence is not reused. |
| `resolve(sequence, outcome)` | Feed exactly one `PacketTracker` outcome (`"acked"` or `"lost"`) after authenticating the ACK or applying the connection's loss policy. A packet without references retires immediately. |
| `poll()` | Transfer one resolved packet reference as `outcome, sequence, owner, message, fragment`; the index is nil for a complete message. Records remain charged until every reference is consumed. The caller must retain and retry any reference whose downstream processing cannot complete. |
| `getCounts()` / `dispose()` | Inspect retained packet records or retire only after every transaction, packet and outcome is consumed. Failed cleanup is retryable. |

Packet submission, tracker commitment, sender-attempt commitment and association
commitment must be coordinated without yielding. All required capacity must be admitted
before transport submission; after acceptance, none may be canceled as if no datagram
was sent. Outstanding references can include multiple attempts for the same message:
an ACK of any one accepted carrying packet retires the message, while later ACKs are
duplicates and losses alone do not retire it. The caller applies each polled outcome to
the matching sender and separately owns connection failure and send handles. A fragment
outcome applies only to its index; the separate block owner described below retains the
parent until all fragment indices are acknowledged. This helper does not connect the
two owners automatically or establish packet authentication.

#### Implemented reliable sender retention

`statesync.connection.ReliableSender:new({ budget = budget, capacity = count,
maximumBytes = bytes, maximumSequence = maximum, maximumRetries = retries })` owns one
non-wrapping reliable-unordered ID space or one ordered-stream ID space. Counts and retry
limits are bounded at 256, retained bytes at 262,144, and IDs at 2^48-1. The owner
reserves `6 * count + 1` metadata items and separately admits one item and the actual
payload bytes per message. It borrows the budget and owns a diagnostic handle.

| Method | Contract |
| --- | --- |
| `enqueue(payload, now, deadline)` | Reserve complete immutable unfragmented bytes and assign a contiguous ID only after successful admission. The absolute deadline must be later than `now`. A missing earlier acknowledgement holds the horizon even when later IDs are acknowledged. |
| `enqueueBlock(block, now)` | Take ownership of an already admitted, pristine `ReliableBlock` and assign it an ID from the same sequence. The block's retry limit cannot exceed the sender's. Its payload counts against the sender's byte ceiling without a second budget charge. The caller borrows the block to schedule and acknowledge individual fragments. |
| `prepare(id, now, timeout)` | Reserve one due send attempt and borrow its payload. The positive timeout must advance the finite clock. The caller must pre-admit a separate packet-to-message association before transport submission. |
| `commit(id)` / `cancel(id)` | Commit only after the entire datagram is accepted, or cancel a failed local submission without consuming a retry. The caller must resolve this pending attempt promptly without yielding; acknowledgement and timeout processing are fenced while it is pending. |
| `acknowledge(id)` | After authenticating an ACK and resolving an accepted carrying packet, retire its sent message. Duplicate acknowledgements are harmless; an unsent message cannot be acknowledged. Failed payload release retains ownership for retry. |
| `completeBlock(id)` | Retire an owned parent only after all distinct fragments have been acknowledged. A failed block cleanup fences further sender work until this method is retried or terminal cleanup is driven. |
| `acknowledgeFragment(id, fragment)` | Apply a verified carrying-packet ACK to the selected fragment. After the last fragment, retire the parent; failed retirement remains retryable through the same call. |
| `checkTimeout(now)` | Scan at most `capacity` slots using a finite nondecreasing clock, including each owned block's bounded fragment check. An absolute deadline or elapsed final-attempt timeout fences the sender with `delivery_timeout`; it never silently discards a message. The connection must drive this for every live sender and fail the whole connection on that result. |
| `getStatus()` | Inspect the oldest retained ID, next unissued ID, retained count and bytes without progressing time. |
| `getAttempts(id)` | Inspect the number of accepted sends for a retained message; cancellation does not increment it. |
| `fail()` / `dispose()` | Terminal failure releases retained bytes with retryable cleanup; normal disposal refuses live messages. The connection owns send handles and must report unknown delivery outcomes before retiring them. |

`maximumRetries` counts retransmissions after the initial accepted attempt. The caller
chooses deadlines and an RTO derived from the connection's estimator, resolves pending
attempts before processing ACKs or timers, and supplies packet associations and fair
scheduling. It must not pass an ID to `acknowledge` merely because an unrelated packet was
acknowledged. For a block, pass authenticated carrying-packet outcomes to
`ReliableSender:acknowledgeFragment`, not `ReliableSender:acknowledge`.
An owned block cannot be independently failed or disposed. The separate association helper
above can retain fragment identities; this sender does not itself implement association
processing, fragment framing or scheduling, send handles,
authentication, an endpoint, or connection-wide failure propagation.

#### Implemented ordered receive window

`statesync.connection.OrderedWindow:new({ budget = budget, capacity = count,
maximumBytes = bytes, maximumSequence = maximum, maximumFragmentParentBytes = limit })`
owns a bounded window beginning at message ID zero. The fragment limit is optional and
defaults to zero (disabled); otherwise it cannot exceed `maximumBytes` and also bounds
unfragmented message sizes so an earlier unfragmented message cannot be blocked by later
traffic. It reserves
`7 * count + 1` metadata `items` for at most 256 slots, or `11 * count + 1` with
fragmentation enabled, and
borrows an `items`/`bytes` budget. Each staged payload reserves one additional item and
its actual byte length; aggregate retained bytes are limited by `maximumBytes`, at most
262,144. The caller must bound and validate the complete packet, authenticate and authorize
its sender, and supply complete immutable payload strings before admitting frames.

| Method | Contract |
| --- | --- |
| `beginPacket()` | Open one packet transaction; no consumer can pop during staging. |
| `stage(id, payload)` | Retain a frame, or report a duplicate; IDs outside the fixed horizon, conflicting retained duplicates, invalid input and insufficient capacity reject the transaction until it is aborted. |
| `stageFragment(id, block, totalBytes)` | Claim the same ordered ID for a fragmented parent and its logical capacity without reserving payload memory; conflicting unfragmented or block identities reject the transaction. |
| `fulfillFragment(id, block, receiver)` | Attach a committed, validated, registry-owned completed receiver with the matching block, ordered mode and parent ID; the receiver is exclusively borrowed until delivery or failure. |
| `commitPacket()` | Publish the complete staged set only after every packet frame has been validated and admitted. |
| `abortPacket()` | Roll back a rejected packet. Failed reservation release fences staging and must be retried before use. |
| `pop()` | Transfer the next in-order ID, payload and payload reservation to an already-admitted consumer. For a fragmented parent, the fifth result is its block ID; retire that block after transfer. A missing or incomplete parent does not advance the stream. |
| `getStatus()` | Return the next ID, committed count, retained byte count and staged count. |
| `getFragmentReservedBytes()` | Return the total logical capacity reserved for staged and committed fragmented parents, separate from actual retained payload bytes. |
| `fail()` / `dispose()` | After terminal connection failure, fence the window and explicitly release retained payloads, with retry on failure; ordinary disposal refuses to discard them. |

IDs do not wrap. IDs below the delivered horizon but no more than `capacity` behind it
are treated as duplicates without retaining old payloads for comparison; older IDs
reject the packet as outside the replay horizon. The future connection must abort on any failed
frame, acknowledge only after all reliable frames and any reassembly/output obligations
have been admitted, and supply a separately bounded ready consumer before `pop()`.
When fragmentation is enabled, later messages cannot consume the logical capacity
needed for a maximum-sized fragmented parent at an earlier unseen ID. A claim reserves
the parent's declared length against the window ceiling, not the budget's payload bytes;
the fragment receiver charges actual bytes as they arrive. Ensure the shared budget also
has room for fragments and temporary assembled output. Fragment receivers remain
registry-owned: remove window and queue references before terminal registry cleanup.
This window alone does not parse fragments, retransmit, generate ACKs, provide
authentication, an endpoint or a reliable-delivery implementation.

#### Implemented reliable-unordered receive retention

`statesync.connection.ReliableReceiver:new({ budget = budget, capacity = count,
maximumBytes = bytes, maximumSequence = maximum, enableFragmentation = true })` tracks one reliable-unordered ID
space beginning at zero. It reserves `8 * count + 1` metadata items for at most 256
identities and delivery slots, or `15 * count + 1` with optional fragmentation enabled
(disabled by default), and borrows an `items`/`bytes` budget. Each staged payload
reserves one additional item and its actual byte length, up to 262,144 aggregate bytes.

| Method | Contract |
| --- | --- |
| `beginPacket()` / `stage(id, payload)` | Open a transaction and retain a complete immutable frame, or recognize an already accepted ID. A bad frame, conflicting staged duplicate or exhausted horizon, delivery queue, bytes or budget rejects the transaction until aborted. |
| `stageFragment(id, block, totalBytes)` | Claim an incomplete parent ID, its logical capacity and a future delivery slot without charging unreceived payload bytes. |
| `fulfillFragment(id, block, receiver)` | Queue a validated registry-owned completed receiver with the matching block, reliable mode and parent ID in its reserved delivery slot. It remains exclusively borrowed until transfer or failure. |
| `commitPacket()` | Publish the whole staged set and advance the deduplication floor across contiguous accepted IDs. Acceptance does not wait for missing IDs; delivery follows packet/frame admission order rather than ID order. |
| `abortPacket()` | Roll back staged payloads without changing accepted IDs. Failed releases retain ownership and fence the transaction for retry. |
| `pop()` | Transfer a queued ID, payload and reservation to an already-admitted consumer. A reassembled parent returns its block ID as the fifth result; retire that block after transfer. |
| `getStatus()` | Read the deduplication floor, committed delivery count, retained bytes and staged count. |
| `getFragmentReservedBytes()` | Read logical capacity reserved for staged, incomplete and queued fragment parents. |
| `fail()` / `dispose()` | Release retained payloads only after terminal connection failure; ordinary disposal refuses live messages. Failed cleanup remains retryable. |

IDs below the floor but no more than `capacity` behind it, or still recorded above it,
are duplicates; older IDs reject the packet as outside the replay horizon. Previous payload
bytes are not retained merely to compare later retransmissions. The fixed delivery queue is
independently bounded even when the deduplication floor advances. The connection must
authenticate and validate complete packets, admit all other reliable frames and output
obligations, then commit all admissions before recording a packet ACK. This helper does
not implement reassembly, authentication, packet ACKs or an endpoint.

#### Implemented packet admission coordinator

`statesync.connection.PacketAdmission:new({ budget = budget,
acknowledgements = ackWindow, maximumOwners = count })` coordinates the existing
reliable-unordered, ordered, sequenced and individual fragment receive owners for one packet. It reserves `1 + 6 * count`
metadata items, with 1–256 owners per packet. It borrows the ACK window and each
participating receiver exclusively until the transaction ends.

`begin(sequence)` classifies the packet without recording an ACK; a duplicate opens no
transaction. After authenticating the packet, the caller validates its complete framing
and uses `stage(owner, id, payload)` for each unfragmented reliable or ordered frame;
for a sequenced frame, pass `nil` for payload and separately admit new output.
For a reliable or ordered fragment, `stageFragmentParent(owner, id, block, totalBytes)`
enlists its parent receiver in the same transaction before staging the fragment receiver.
For a fragment, pass its zero-based index and bytes to its `FragmentReceiver`. Before
committing a packet completing a block, call `prepareFragment(receiver, queue)` with a
bounded `RingBuffer`. It assembles the output and reserves a queue slot holding the
receiver. The queue is exclusively borrowed until commit or abort; consumers must not
inspect or modify it during that transaction. A full queue rejects preparation without
acknowledging the packet. `commit()` refuses a final fragment without assembled output
and a reserved queue slot, and `abort()` removes staged queue slots as well as fragments.
After commit, pop the receiver and attach it with `owner:fulfillFragment(id, block,
receiver)`; after `owner:pop()` transfers it, call `registry:complete(block)` and release
the returned payload lease. Reliable-unordered delivery may transfer later complete
messages while an earlier fragmented parent remains incomplete.
Before commit, use the receiver's borrowed `peekCompletion()` bytes to validate the
complete parent against the selected message codec and abort on invalid input.
Repeated use of an owner consumes only one participant slot. Any refusal fences the
packet until `abort()` rolls back every staged owner; failed rollback must be retried.
After all other packet obligations have also been admitted, `commit()` publishes the
staged owners and records the ACK. A changed borrowed owner or ACK window, or an
invariant failure during publication, requires terminal connection failure;
`abort()` releases any still-staged owners, but already committed owners must be
failed and cleaned up separately. `dispose()` requires no pending transaction.

This coordinator does **not** authenticate packets, parse frames, retain sequenced
payloads, allocate or deduplicate blocks, validate the parent message or provide an
endpoint. Its fragment participant only coordinates an
already selected block and its separately assembled output.
The eventual connection must ensure those other obligations succeed before calling
`commit()`; using it alone does not make fragment ACKs safe.

#### Implemented packet-body receiver

`statesync.connection.PacketReceiver` connects profiled message headers, compiled
body codecs, `PacketAdmission`, and a bounded `RingBuffer` for packet bodies with
unfragmented frames of all four delivery modes. Construct it with a borrowed `header`,
an exclusively borrowed `admission` and `output` queue, an items/bytes `budget`,
`maximumFrames` (1–256), `maximumFrameBytes` (1–1200), and a dense `bindings` array.
Each binding contains `typeId`, `mode` and `codec`. Reliable types also supply a
`ReliableReceiver`; ordered and sequenced types supply their `stream` and respective
`OrderedWindow` or `SequencedWindow`; unreliable types supply neither.
All reliable types must share one receiver; each stream within a delivery mode maps
to exactly one corresponding owner, and an owner cannot represent two streams.
Bindings are copied and remain tied to their borrowed codecs and receive owners.
The receiver reserves `1 + 5 * bindingCount + maximumFrames` items and 1200 bytes
for staged frames and temporary copies; each reliable owner and the output queue
separately admit retained payload. The optional fragment profile reserves 19 more
items, plus two when fragment progress controls are enabled.

After authenticating the whole datagram, checking its routing, packet kind and peer,
the caller passes a `ByteReader` positioned at a bounded packet-body slice and the
validated packet sequence to `receive(reader, sequence)`. The reader owns/accountably
borrows its complete input, not just that slice. The receiver checks the body is at
most 1200 bytes, resolves each type and delivery header, checks streams, and
uses the compiled codec's `skip` to validate each self-delimiting body and padding.
It stages the **complete encoded frame**, including type and delivery fields, so
consumers can resolve it again after `pop()`. Reliable and ordered frames go to their
owners; unreliable and fresh sequenced frames go to the output queue in packet order.
Stale sequenced frames are validated but not delivered. The consumer must independently
admit any retained output before popping it from the queue. If output capacity is full,
the whole packet is refused, rather than silently dropping a frame. No packet ACK is
recorded until every frame has passed and all applicable obligations have been admitted.

`receive` returns `true, "new"` for a committed packet or `true, "duplicate"`
without parsing an already admitted packet. Refusals return `false, reason`; malformed
or unadmitted bodies leave a sticky reader failure and require resetting the reader.
When rollback itself fails it returns `false, "packet_rollback_failed",
originalReason`; call `abort()` until it succeeds before reuse or `dispose()`.
Internal or borrowed-owner invariant failures fence the receiver and require terminal
connection cleanup. The header, coordinator, codecs and receive owners must remain
and output queue must remain live and exclusively borrowed while a receive is active.

After any pending packet rollback succeeds, `fail(maximumWork)` fences the receiver and
incrementally fails its reliable and ordered owners, removes completion-queue references,
fails the fragment registry, and drains undelivered unreliable output. Work is 1–32
transitions per call; owner and registry scans are separately bounded by their capacities.
It returns `true, "pending"|"done", work` or `false, reason, work`; retry cleanup failures.
It does not release payload leases already transferred to a consumer, close borrowed
owners, or dispose the sequenced window. This operation discards undelivered receive
obligations and is appropriate only after terminal connection failure.

To enable fragment admission, supply `fragments = { envelope = envelope, typeId = typeId,
registry = registry, output = completionQueue, reader = bodyReader, writer = headerWriter,
timeout = timeout }`. The reserved `typeId` must not be a bound message type.
Optionally add `progressType` for the distinct reserved fragment-progress control type.
The profile exclusively borrows a `FragmentEnvelope`, `FragmentRegistry`, distinct
completion `RingBuffer`, a body-validation `ByteReader` large enough for the registry's
maximum body, and a frame-header `ByteWriter`. The admission coordinator needs at least
two owner slots. The envelope's limits must fit the registry. `timeout` is a positive
active-time interval. The corresponding ordered/reliable receive owners must enable
fragment parent claims. A fragment packet contains exactly one outer fragment frame;
mixing it with other frames is rejected.

`receive(reader, sequence, now)` defaults `now` to the last observed active time.
The caller must supply nondecreasing compensated active time, authenticate the packet
first, and schedule registry timeout checks when used without the established coordinator. The receiver checks the envelope, bound
type and stream, stages the parent claim and fragment together, validates the assembled
body against its codec, and reserves completion queue space before the final ACK. The
queued receiver contains a complete encoded message frame, matching unfragmented
delivery; the frame including its header is limited to 262,144 bytes. For standalone
use, `dispatchFragment()` resolves and attaches one queue entry to its matching owner,
retaining it if attachment fails. After delivery, use `complete(block)` or bounded
`completeTaken()` scans. The established coordinator runs those scans and dispatches
automatically. With progress controls enabled, it also applies authenticated progress
to the registry, retrying while a block below the floor remains live. A standalone caller
can read `getFragmentProgress()` and must apply the retained floor and schedule cleanup
itself. An empty newly opened block is rolled back on rejection; cleanup
failure requires `abort()` retry. Do not retain the validation reader's old input.

The optional progress frame is exclusive within its packet: the reserved message type,
version byte `1`, and a six-byte little-endian inclusive last completed block ID. The
corresponding floor is that ID plus one, including when it equals 2^48. The receiver
rejects unknown versions, trailing or truncated bytes, out-of-range IDs, and a claimed
new range that is not wholly represented by its retained fragment identities. A valid
range must also contain only fully reassembled blocks. A valid floor is retained before
acknowledging the packet; older floors are harmless. It never
releases live blocks merely because a peer reports progress. This control is valid only
after packet authentication and direction-specific profile selection.

This receiver does not authenticate, route, parse packet headers, apply peer ACKs,
allocate streams, retransmit, or create an endpoint. Its
static mapping allows only one stream per type, so entity-pooled types require a
future dynamic stream resolver rather than this receiver.
Unknown/control types are rejected unless explicitly bound or reserved by the fragment profile.

#### Implemented established-packet receiver

`statesync.connection.ConnectionReceiver` composes an already selected peer, token,
connected-header codec, body receiver and sent-packet tracker. It reserves one budget item
and `#token + 16` bytes for its token and bounded comparison scratch; its borrowed reader
separately accounts the entire datagram. Supply `budget`, `peer` (`Address`), `token`
(4, 8, 12 or 16 bytes), `reader`, `header`, `packets` (`PacketReceiver`), `tracker`,
`dataKind`, `maximumDatagramBytes` (at most 1200), `verifier` and optional `logger`.
The reader, header and body receiver are exclusively borrowed; tracker access must be
serialized with sending. The receive ACK window must match the header bitmap width and
the packet-number limits must fit the selected header. This path accepts only the selected
data kind and the ACK-valid flag. Fragment admission is available only through the
body receiver's explicit profile; other control packets are unsupported.

The host implements `statesync.connection.PacketVerifier` as a class-owned role with
`getTagBytes()` and `verify(datagram)`. The fixed nonzero tag size must fit the selected
datagram. `verify` must authenticate the complete immutable datagram, including envelope,
token, connected header, payload and tag, without retaining its input, blocking or
publishing plaintext early. It returns `true` for authentic input, `false` for a bad tag,
or `nil` for provider failure. A connection exclusively borrows its verifier until cleanup;
`verifier:dispose()` refuses an active borrow. The host is responsible for a qualified
provider, key establishment and negotiated protection. The library supplies no
cryptography or production verifier. This receiver parses the verified payload as plaintext;
it does not decrypt encrypted packets.

`receive(datagram, source, now)` first checks bounded size, exact peer address and routing token,
then verifies the complete datagram. Only after verification does it parse the header,
preflight the peer ACK and admit the complete body. It applies the peer ACK only after body
admission succeeds, returning `true, "new"|"duplicate", newlyAcknowledgedCount`.
Ordinary refusals return `false, reason`; no receive ACK, body delivery or peer ACK is
published for a rejected packet. Provider exceptions or invalid provider results fence
the receiver. If rollback fails, `receive` returns
`false, "packet_rollback_failed", originalReason`; retry `abort()` before disposal.
An internal failure after body publication fences the receiver for terminal connection
cleanup; already-published frames cannot be rolled back. `dispose()` releases only this
receiver's resources and verifier borrow; borrowed owners stay open and cleanup can be
retried. It does not read a transport, negotiate profiles, establish keys, manage
fragment completion lifecycles, implement encryption or supply an endpoint.

#### Implemented established-packet sender

`statesync.connection.ConnectionSender` builds and submits a single already-encoded
packet body on a borrowed bound transport, after the caller has selected a protected
plaintext profile. Supply an items/bytes `budget`, `signer`, `transport`, destination
`peer`, binary `token`, `writer`, connected `header`, receive `acknowledgements`,
sent-packet `tracker`, packet `references`, `congestion`, selected `dataKind`,
`maximumDatagramBytes` (at most 1200), and optional `logger`. The writer and signer
are exclusively borrowed; access to all other owners must be serialized. The tracker
and references must be new and empty, the header and ACK window must agree, packet
limits must fit, and the complete datagram limit must fit writer, transport and
congestion burst capacity. The sender reserves one item plus `2 * maximumDatagramBytes
+ #token` scratch bytes; the writer and other owners account separately.

The host implements `statesync.connection.PacketSigner` as a class-owned role with
`getTagBytes()` and `sign(datagramWithoutTag)`. It must authenticate the complete
envelope, token, connected header and payload without retaining the input or blocking,
returning a fixed-size binary tag or `nil` for provider failure. The selected signer
and verifier must agree on keys, epoch, tag and authentication rules. Packet sequences
are consumed before signing and never reused after a failed attempt. The host supplies
a qualified provider and key establishment; the library provides neither cryptography
nor encryption.

`send(body, references, now)` takes the complete encoded message-body bytes and a dense
array of `{ owner = idSpace, message = id, fragment = index? }` references. It reserves
the packet tracker and each reference before building and signing, then reserves complete
congestion credit before submitting. `true, sequence` means local transport accepted the
datagram, not remote delivery. For a definite `would_block` or `queue_full` refusal,
it cancels the reservations, refunds credit and returns `false, reason`; the packet
sequence is still retired. Other transport failures are conservatively treated as
submission-uncertain: the sender commits tracking and credit, fences itself, and returns
`false, "connection_send_uncertain", sequence`. The owner must fail the connection and
resolve all retained work as unknown rather than assuming the datagram was not delivered.
Signer failure also fences the sender. If transaction cleanup fails, call `recover()`
until it succeeds before `dispose()`; a fenced sender cannot resume sending.

The caller must validate and frame message bodies, ensure references describe exactly the
carried reliable messages, prepare and commit/cancel their own reliable send attempts,
process packet outcomes and references, refill congestion credit, and drive any retries.
This sender does not perform those jobs, negotiate, handle fragmented parent lifecycles,
establish keys, encrypt, or provide an endpoint.

#### Implemented established-message coordinator

`statesync.connection.EstablishedConnection` composes already-selected
`ConnectionSender` and `ConnectionReceiver` owners into an established message path.
They must share the same packet tracker, receive ACK window, peer and routing token;
the tracker, packet references and reliable message send windows must initially be empty.
Supply those owners as `sender` and `receiver`, a bounded body-validation `reader`,
frame `writer`, selected `MessageHeader`, `RttEstimator`, an items/bytes `budget`, and
the dense `bindings` list. A binding supplies `typeId`, `mode`, and compiled body
`codec`; ordered/sequenced bindings also specify `stream`. Reliable/ordered bindings
add their `ReliableSender` and a connection-local numeric `owner` identity. All
reliable-unordered types share one sender and ID space; ordered types on the same stream
share a sender, and distinct reliable spaces must not share an owner. Multiple
sequenced types on one stream share a connection-local sequence counter.
Bindings are copied, and their codecs and all underlying owners must remain live and
exclusively serialized with this coordinator. It reserves `4 + 8 * bindingCount`
items and one maximum-datagram scratch allowance; retained frame and delivery
accounting belongs to the individual send and receive owners.
Optionally supply a borrowed `fragmentEnvelope` using the same message header, together
with a distinct reserved `fragmentType`, to enable explicit fragmented sends. The
envelope and its component codecs must remain live and exclusively serialized with the
connection. Optionally set `fragmentWindow` to 1–256 to track a bounded span of outgoing
block IDs. This reserves that many additional items and refuses further fragmented sends
with `fragment_progress_window_full` until the oldest incomplete blocks are fully
acknowledged. Tracking is disabled by default.
Set `fragmentProgressType` to a distinct reserved type to transmit this floor. It requires
`fragmentWindow` and reserves the largest connection-local owner identity for control
packet references and four additional items. Both peers must explicitly select matching outgoing and incoming
control types; automatic negotiation is not implemented.
Set `cleanupReceive = true` to make terminal `fail` also drive the packet receiver's
bounded receive cleanup. The default is `false`, leaving those borrowed obligations to
the caller as before. Transferred application leases remain the consumer's responsibility.
Set `maximumObservedPackets` to a positive number no greater than the packet tracker's
capacity to retain application-visible unreliable packet outcomes. This reserves
`4 + 4 * maximumObservedPackets` additional items and a connection-local reference owner
one below the largest allowed owner identity; reliable bindings cannot use that owner.
The option defaults to zero.

| Method | Implemented contract |
| --- | --- |
| `enqueue(typeId, body, now, deadline)` | Validate a canonical encoded reliable/ordered body, construct its complete frame, and admit it to the correct bounded send window. Returns the contiguous message ID or `nil, reason`. |
| `enqueueFragmented(typeId, block, now)` | Validate a fresh caller-created `ReliableBlock` containing the encoded body, its fragment geometry and complete datagram size; then take ownership and allocate parent and non-reused block IDs. The body plus its encoded message header must fit the 262,144-byte complete-frame limit. Failed admission leaves the block with its caller. |
| `getFragmentRetirementFloor()` | With `fragmentWindow` enabled, return the first outgoing block ID not yet fully acknowledged, or one past the last issued ID when all are complete. Returns `nil, reason` if tracking is disabled or the connection is unavailable. |
| `send(typeId, body, now)` | Validate and immediately submit one unreliable/sequenced frame. Returns `true, id` for sequenced, `true` for unreliable, or `false, reason`; these modes are not retained for retries. |
| `getNextPacketSequence()` | Return the next candidate sequence without reserving it; another packet send can invalidate it. |
| `claimObserved(owner)`, `releaseObserved(owner)` | Exclusively borrow or release an empty observed channel using an exact caller-owned table identity. A claim and unconsumed results prevent unregistration and disposal. |
| `sendObserved(typeId, body, now, expectedSequence, owner?)` | Send an unreliable frame with a pre-admitted outcome slot. Returns `true, sequence`, or `false, reason, uncertainSequence?`; a stale candidate is rejected before sending. Pass the exact owner if claimed. |
| `pollObserved(owner?)` | Consume one retained `"acked"` or `"lost"` result and its packet sequence. Unconsumed results count against the bound and prevent unregistration and disposal. Pass the exact owner if claimed. |
| `sendKeepAlive(now)` | Submit one empty authenticated packet through normal congestion and packet accounting. Returns `true` only when the transport accepts it; this neither schedules a timer nor proves peer progress. |
| `receive(datagram, source, now)` | Delegate to the authenticated established receiver using the optional nondecreasing active time (default: last connection observation). Accepted data packets, including duplicates, mark an ACK due; empty ACK-only packets do not trigger another ACK. |
| `update(now, maximumWork)` | Refill congestion credit, process packet outcomes and retained references, mark packets lost after the current RTT timeout, send due reliable frames or fragments with estimator backoff, and emit an ACK-only packet if needed. With a receive fragment profile, scan one registry slot each for timeouts and transferred completions, and prioritize at most one completion on alternate updates. `maximumWork` is 1–32 outcome transitions, losses, dispatches or sends; bounded owner/window/fragment scans are additional. Retryable capacity/refund failures are returned explicitly. |
| `abortReceive()` | Retry a receive rollback that previously returned `packet_rollback_failed`. |
| `fail(maximumWork)` | Fence the coordinator and incrementally retire reliable sends and packet accounting with unknown delivery outcomes. When `cleanupReceive` is enabled, also fail and drain undelivered receive obligations. Repeat while it returns `true, "pending"`; cleanup failures remain retryable. The caller must separately fail application handles and, unless opted in, clean receive owners. |
| `dispose()` | Release coordination resources only after retained packet/reference/send obligations and pending ACK work are drained; borrowed owners stay open. Cleanup is retryable. |

For per-view `PendingChanges`, obtain a candidate, reserve its pending slots **before**
encoding and sending, and pass that exact candidate to `sendObserved`. Commit the
reservation on acceptance or uncertain submission; cancel it on a definite refusal.
After a definite refusal, `cancelUnissued` permits reusing the candidate only when the
caller verifies that `getNextPacketSequence()` still returns it and no other sender used
the connection. Otherwise use ordinary `cancel`. Drain and resolve observed outcomes
against the corresponding tracker. A terminal `fail` resolves undelivered observations
conservatively as lost; poll them even after failure before disposal. The connection
does not retain state values, select dirty attributes or establish session authority.
The [replication state sender](Replication.md#established-connection-state-sender) composes
these operations for a caller-authorized, preselected message binding.

`now` and `deadline` use caller-supplied nondecreasing **active time**; the coordinator
does not read a clock. A caller integrating [liveness](#implemented-liveness-tracker)
must enforce its receive-drain barrier and use the compensated time for reliable deadlines,
while independently establishing peer progress. An accepted packet ACK means bounded
receive retention, not application processing. Lost packet attempts are retried under
the sender's retry/deadline limits; exhaustion fences the coordinator and requires
terminal cleanup. A failed ACK-payload release remains retained for retry.
Resolved packet associations carrying fragment indices are applied to the owning
sender's block, with retryable final retirement. The caller constructs the block; the
coordinator frames one selected fragment per packet and retries it on loss.
The tracked fragment floor advances only over contiguous blocks whose individual fragments
were acknowledged and whose local retirement completed, including across independent
message-ID owners. A failed cleanup retains the identity for retry. When explicitly
enabled, progress is sent in authenticated connected packets and retried after the current
retransmission timeout until a carrying packet is acknowledged. A higher floor may be sent
before an earlier one is confirmed; old and duplicate progress is harmless. The receiver
retains the highest accepted floor and retries retirement until all affected completed
output has been transferred. This bounds sender tracking but does not eliminate receiver
backpressure: live output or lost progress can still fill the peer's registry. Without
`fragmentProgressType`, the floor is sender-side evidence only and must be securely
communicated by another protocol.

This is not a complete connection endpoint: the caller still selects and authenticates
the profile and providers, drives the update clock and timeout
policy, and consumes receive owners. It has static type-to-stream mappings, sends one
message or fragment per data packet, does not automatically fragment messages or provide dynamic
entity streams, and does not implement bootstrap, handshake, negotiation, liveness
progress, encryption, or disconnect.

#### Implemented established endpoint router

`statesync.connection.EstablishedEndpoint:new({ budget = budget, transport = transport,
capacity = capacity })` borrows a bound transport and routes datagrams to explicitly
registered, pre-established `EstablishedConnection` owners. Capacity is 1–256; the
endpoint reserves `capacity + 1` budget items. The caller must keep the transport and
connections live and exclusively serialize all reads and endpoint/connection operations.
The routing token selects a candidate only; the selected connection verifies the source
and authentication before acting on protected packet fields. Unknown routes, bootstrap
datagrams, malformed input, and rejected packets are dropped without replies.

| Method | Implemented contract |
| --- | --- |
| `register(connection)` | Borrow an open connection on the same transport, rejecting duplicate tokens, existing registrations and full capacity. |
| `update(now, maximumDatagrams, maximumConnections, connectionWork)` | Retry pending receive rollback, drain at most 1–256 datagrams, then update at most `maximumConnections` registrations in round-robin order. Each connection receives 1–32 work units; bounded slot scans are additional. Returns `true, received, dropped, advanced, drained` or `false, reason`. |
| `unregister(connection)` | Remove a quiescent connection only after pending receive, packet, ACK, and reliable-send obligations have drained or terminal cleanup has finished. |
| `dispose()` | Release endpoint resources after all registrations are removed; the borrowed transport remains open. Cleanup is retryable. |

`now` shares the coordinator's nondecreasing compensated active-time domain. Transport
errors and rollback failures are explicit; a pending rollback is retried before the next
drain. An unexpected internal exception fences further registration and updates, while
allowing registrations to be retired. A registration prevents connection disposal until
removed. `drained` is true only when a transport poll reports no datagram; exhausting
the poll budget returns false, even if the last polled datagram emptied the queue.
It is a point-in-time transport observation, not proof of per-peer packet progress or
an automatic liveness decision. This router does not establish or authenticate peers, negotiate profiles, implement
admission or anti-amplification, integrate liveness, or supply a complete endpoint.

`statesync.adapter.EstablishedEndpointSystem:new({ budget, server, endpoint, clock,
maximumDatagrams, maximumConnections, connectionWork })` exclusively borrows an open
endpoint and schedules its bounded update in the server's `beforeWorlds` phase. The
caller registers pre-authorized connections and supplies a `GuardedClock` in the same
active-time domain as the connection and replication delivery. The limits match
`update`, with `maximumConnections` no greater than endpoint capacity. Direct endpoint
updates and disposal are rejected while the system owns it; registration and retirement
still require serialized access. `getLastProgress()` returns the latest received,
dropped, advanced and drained values, or nils before a successful update.
`getFailure()` exposes a sticky clock, server-lifecycle, endpoint or invalid-progress failure. Remove
the system's server registration before calling its retryable `dispose()`; it releases
only scheduling metadata and leaves connections and transport under caller control.
This adapter is a pump, not bootstrap, authentication, session binding or admission.

#### Implemented unreliable-sequenced filtering

`statesync.connection.SequencedWindow:new({ budget = budget, maximumSequence = maximum })`
tracks one stream's non-wrapping sequenced IDs, reserving one budget item and owning its
diagnostic handle. `beginPacket()` starts a transaction; `stage(sequence)` returns
`true, "new"` only for an ID higher than the highest already committed or staged, and
`true, "stale"` for an older or duplicate ID. An invalid ID rejects the transaction.
`commitPacket()` publishes the staged high-water mark, `abortPacket()` discards it,
and `getHighest()` reads the committed mark. `dispose()` refuses an open transaction
and supports cleanup retry.

The caller supplies separately bounded payload/output admission, authenticates the
packet, and aborts this transaction if any required packet admission fails. Only expose
new frames after the packet's other obligations have committed. Stale frames are not
delivered. This filter does not allocate streams, retain payloads, send messages, or
provide an endpoint.

## Fragmentation

### Implemented reliable block send retention

`statesync.connection.ReliableBlock:new({ budget = budget, payload = bytes,
fragmentBytes = size, maximumFragments = count, maximumRetries = retries,
now = now, deadline = deadline })` retains one nonempty parent message and its fixed
fragment state. It admits `1 + 3 * fragmentCount` items and the parent's actual bytes.
The block is at most 262,144 bytes, the configured fragment limit at most 1,024 and
the retry limit at most 256. The caller chooses and separately owns the parent message ID
and non-reused block ID; construction does not allocate or negotiate either identity.

| Method | Contract |
| --- | --- |
| `prepare(index, now, timeout)` | Reserve one due fragment attempt and borrow the complete parent string plus a one-based offset and length; no fragment string is created. The caller must pre-admit the matching packet association and any output/slice storage. Only one attempt can be pending. |
| `commit(index)` / `cancel(index)` | Commit after complete datagram acceptance, or cancel a failed local submission without spending a retry. Each fragment's first accepted attempt is initial transmission; subsequent attempts consume the shared parent retry budget. |
| `acknowledge(index)` | Mark only a previously sent fragment acknowledged. Duplicates are harmless; `true, "complete"` occurs only once every distinct fragment is acknowledged. |
| `checkTimeout(now)` | Use a finite nondecreasing clock and inspect at most `fragmentCount` records. The deadline, or a due unacknowledged retry after the parent retry budget is spent, fences the whole block with `delivery_timeout`. |
| `getStatus()` | Read the remaining fragment count, total count and consumed retries without advancing time. |
| `getAttempts(index)` | Inspect accepted sends of one fragment for per-fragment retry backoff. |
| `fail()` / `dispose()` | Fence after terminal connection failure; disposal refuses an incomplete live parent and releases ownership only after complete acknowledgement or explicit failure. Failed cleanup is retryable. |

The connection must reserve packet associations before sending, associate each outcome
with its exact parent and fragment index, and fail the whole connection with unknown send
outcomes on a block timeout. It must coordinate this block's message ID with the same
ordered or reliable-unordered sequence space used by unfragmented messages. This block
is a retention primitive, not an integrated send queue, fragment wire envelope,
packet scheduler or endpoint. The caller must promptly commit or cancel a
prepared attempt without yielding, because timeout and acknowledgement processing are
fenced while a local send is pending.
An admitted `ByteWriter:writeBytesSlice(payload, offset, length)` can copy the borrowed
fragment into packet storage without making a temporary substring.

### Implemented bounded fragment identity registry

`statesync.connection.FragmentRegistry:new({ budget = budget, capacity = capacity,
maximumBytes = bytes, maximumFragmentBytes = fragmentBytes, maximumFragments = fragments,
maximumBlockId = maximum })` owns at most 1–256 block identities, including completed
tombstones. It reserves `1 + 10 * capacity` metadata items; each block receiver makes
separate fragment, assembled-output and metadata admissions against the borrowed
items/bytes budget. Use a dedicated child budget for an independent aggregate byte
ceiling. The registry does not close that budget.

`open(description)` validates block and parent IDs, delivery mode and stream, fragment
geometry and the initial active-time deadline. It creates a bounded receiver or returns
the existing receiver when the wire identity and geometry agree. The description uses
`block`, `parentType`, `mode`, `stream`, `id`, `totalBytes`, `fragmentBytes`,
`fragmentCount`, `now` and `deadline`; omitted `stream` is required for reliable
delivery. Conflicting block descriptions and two different retained blocks for the same
parent identity are refused. A completed parent returns `fragment_parent_completed`
instead of creating another receiver. Receivers are borrowed and must be serialized with
the registry; the registry owns their retirement.

After an aborted packet, `discardEmpty(block)` removes a block only if no fragment was
retained and no transaction or completed output remains. After the completion queue
consumer pops a receiver, `getIdentity(receiver)` resolves its block, parent type, mode,
stream and message ID without allocating an identity object. After that
consumer calls `take()`, `complete(block)` retires that receiver and retains its identity
as a tombstone. `completeTaken(maximumWork)` incrementally retires transferred receivers
in a rotating scan and retries failed cleanup without dropping their identities.
`inspect(description)` checks a matching or conflicting retained identity without
creating a block or advancing time. `retireBefore(floor)` advances a monotonic block-ID floor and removes
completed tombstones below it, refusing the entire operation if any such block is live.
The connection must independently establish that this floor is replay-safe; the registry
cannot infer that from packet ACKs. The optional established progress control securely
communicates its sender's contiguous completed floor when both peers explicitly select
the matching authenticated profile. Blocks below it are rejected as stale, not recreated.
Capacity exhaustion refuses new blocks instead of evicting obligations. After terminal
connection failure, repeatedly call `fail(maximumWork)` to retire bounded retained
identities; cleanup failures remain retryable. `dispose()` requires an empty registry.
Before terminal cleanup, the connection must abort pending packet admissions and remove
borrowed receiver references from completion queues.

`checkTimeouts(now, maximumWork)` visits up to the configured capacity of identity slots
in round-robin order using nondecreasing compensated active time. An expired incomplete
block fences the registry without releasing its acknowledged fragments; the connection
must fail and drive terminal cleanup. A pending packet transaction must be committed or
aborted before its block can be checked. The caller must schedule enough work to inspect
every slot promptly.

This identity registry does not parse or authenticate fragment envelopes, check complete
message codecs, coordinate unfragmented parent IDs, choose a replay-safe floor, enforce
deadlines without explicit checks, or provide fragment scheduling or a connection endpoint.

### Implemented single-block fragment reassembly

`statesync.connection.FragmentReceiver:new({ budget = budget, totalBytes = bytes,
fragmentBytes = size, maximumFragments = count, now = now, deadline = deadline })`
retains one block whose fragment offsets and expected lengths are fixed at admission.
The parent is 1–262,144 bytes and the negotiated fragment limit is at most 1,024.
Construction reserves `1 + 6 * fragmentCount` metadata items, but no payload bytes.
Each new fragment reserves one item and its actual received bytes.
At full 1,024-fragment capacity, one block needs at least 1,026 simultaneous reservation
slots for its metadata, fragments and completed output, in addition to the host's other
owners. The default per-budget reservation limit is 1,024, so the caller must explicitly
raise `maximumReservations` and provide sufficient parent-budget capacity.

| Method | Contract |
| --- | --- |
| `beginPacket()` / `stage(index, payload)` | Stage any number of fragments atomically. Duplicate bytes are recognized; inconsistent duplicates, index/length errors or capacity failure reject the transaction. |
| `prepareCompletion()` | Once all fragments are retained or staged, reserve one output item and `totalBytes` before assembling the complete parent. The caller must also pre-admit a separate complete-message queue slot. |
| `peekCompletion()` | Borrow assembled bytes during the pending packet so the caller can validate the complete parent before acknowledging it. The borrow ends at prefix replacement, commit or abort. |
| `prefixCompletion(prefix)` | After validating the body, prepend a nonempty encoded frame header before committing. The resulting frame must be at most 262,144 bytes; the caller must validate the header and release other borrows of the original output before replacement. |
| `commitPacket()` | Publish the staged set. A packet containing the final new fragment cannot commit until complete output has been reserved and assembled. |
| `abortPacket()` | Retire staged fragments and any uncommitted assembled output, preserving previously acknowledged fragments; cleanup failure is retryable. |
| `take()` | After completion, release redundant fragment reservations and transfer the parent bytes and their output reservation. Cleanup failure fences further packet staging and must be retried. |
| `checkTimeout(now)` | Fence an incomplete block at its finite nondecreasing deadline without evicting retained bytes. The connection must fail before terminal cleanup. |
| `getStatus()` / `fail()` / `dispose()` | Inspect progress, retire after terminal connection failure, or dispose only after all owned fragments and output have transferred or retired. |

`prepareCompletion()` performs one synchronous concatenation of at most 1,024 fragments
and 262,144 bytes; it is bounded but not incrementally sliced. The caller must budget that
whole operation before invoking it. During assembly both fragment bytes and the complete
output are charged, so completion can backpressure even after all fragments arrive.
Optional frame prefixing temporarily charges both the original output and the complete
replacement in addition to retained fragments. A failed replacement rejects the current
packet; abort must be retried if cleanup cannot release both reservations. Prefixing
does not validate the supplied header or manage fragment dispatch and lifecycle.
The connection must authenticate and validate each block description and identity, retain
all other reliable packet contents, pre-admit the output queue, and commit all packet
obligations before acknowledging the packet. It must keep completed-parent deduplication
state after `take()`, so delayed fragments cannot dispatch twice. This is one block owner,
not an aggregate reassembly manager, wire envelope, connection or automatic scheduler.

- **MTU.** The default maximum datagram is 1200 bytes, which fits inside the IPv6 minimum MTU
  with headers. It is configurable. If large packets keep being lost while small ones are
  acknowledged, the connection steps its datagram size down and probes upward again later.
- **Blocks.** A reliable or ordered message larger than the space in one packet is split into
  fragments that are each delivered reliably and reassembled before release.
- **Unreliable messages** must fit in one packet. A larger one is a schema error reported
  when the schema is compiled, using the format's size bound.
- **Bounds.** Reassembly is limited by block size, fragment count, concurrent blocks per
  connection, aggregate bytes, and a timeout. Validate the declared count and index against
  `maxFragmentsPerBlock` before retaining a fragment. A block whose fragments do not arrive
  before expiry fails the connection with `delivery_timeout` before its retained bytes are
  released. Report incomplete/unknown delivery, never partial success. Sender retries remain
  within the original parent retry/deadline bounds; there is no silent receiver reset of an
  ACKed block inside the same connection. A peer cannot make the receiver reserve payload
  memory it has not sent data for; admission reserves bounded metadata and actual bytes.
- **Profile feasibility.** A profile must provide at least `minFragmentPayload` bytes of
  fragment data per packet or reduce `maxBlockSize` so its ceiling fragment count fits the
  negotiated `maxFragmentsPerBlock`. Reject an infeasible profile before admitting data.
  The session layer may request a larger baseline block only when both peers negotiate a
  matching fragment-count and aggregate-memory budget; otherwise split the baseline into
  bounded blocks or fail admission explicitly.

## Ping, round-trip time, and timeout

| Mechanism | Design |
| --- | --- |
| Keep-alive | If nothing was sent for `keepAliveInterval`, an empty data packet goes out. Acknowledgements therefore always flow, and both sides see traffic. |
| Round-trip time | Measured from the send time of each newly acknowledged packet, with the receiver's hold time subtracted. Smoothed as SRTT and RTTVAR (RFC 6298 style). |
| Retransmission timeout | `SRTT + 4 * RTTVAR`, clamped to configured bounds. |
| Quality | Each connection exposes `rtt`, `rttVariance`, `loss` (sliding window), `sentBytesPerSecond`, `receivedBytesPerSecond`, and queue depths. |
| Idle timeout | No valid packet for `idleTimeout` moves the connection to `timed out` and emits `onDisconnected("timeout")`. |
| Local stalls | Drain sockets before judging ordinary connection deadlines and compensate those deadlines locally. The remote peer may still time out; ownership leases/progress evidence are never extended. Cluster application dispatch remains behind grant revalidation; see [Resilience](Resilience.md#stall-tolerance). |
| Explicit ping | A timestamped ping/pong pair on the control stream feeds clock synchronization in the session layer. |

### Implemented liveness tracker

`statesync.connection.Liveness:new({ budget = budget, now = now, idleTimeout = idle,
progressTimeout = progress, keepAliveInterval = keepAlive, stallThreshold = stall })`
owns one accounting item and a logger. All times are finite within the bootstrap clock
horizon; intervals must be positive. The supplied time is a guarded monotonic observation.

The connection calls `beginUpdate(now)` before receiving, calls `recordPacket(progress?,
fresh?)` only for fully validated packets, and calls `finishUpdate(true)` after completing
its bounded receive drain. `finishUpdate(false)` refuses to judge deadlines and keeps the
receive phase open. Invalid packets must not be recorded. Valid traffic resets ordinary
idle time, while progress advances only when the caller provides a strictly increasing
counter and independently establishes its freshness. A larger counter in buffered or
replayed traffic alone is not proof of fresh peer progress. The tracker cannot establish
freshness or authenticate packets itself.

Frame intervals strictly greater than `stallThreshold` do not advance ordinary idle time;
they never extend the progress deadline. If no fresh progress is proved within
`progressTimeout`, a long local stall can therefore still trigger `progress_timeout`, even
when the ordinary idle timer is compensated. Once the drain finishes, expiry returns
`idle_timeout` or `progress_timeout` and fences further use. The connection must map the
result to its lifecycle and send-handle outcomes; this helper does not disconnect a peer.

After a successful `finishUpdate(true)`, `getActiveTime()` returns nondecreasing seconds
since construction excluding compensated stalls. Use this same time domain for admission,
retry and delivery deadlines on ordinary reliable-message and fragment owners; do not mix
it with absolute wall-clock observations. It refuses while a receive drain is pending or
after timeout. The connection must still drive each reliable owner and fail the whole
connection when a delivery expires.

`keepAliveDue()` reads whether the current observation is at least one interval after the
last accepted send. After the drain and timeout decision, `recordSent()` records an accepted
datagram at that observation; a rejected send must not reset the timer. Neither method sends
a packet. The established-message coordinator can submit an empty packet through
`sendKeepAlive`, but the caller must provide progress fields, actual clock observations
and work budgets. This helper does not automatically drive retransmission,
prove a drain barrier, or extend authority leases. Disposal releases owned resources with
explicit retryable failure.

### Implemented round-trip estimator

`statesync.connection.RttEstimator:new({ budget = budget, minimumTimeout = minimum,
maximumTimeout = maximum, initialTimeout = initial })` creates a fixed-size estimator
with explicit finite timeout bounds, an owned logger and one reserved budget `item`.
It borrows its budget and optional parent logger.

`observe(sentAt, ackAt, hold?)` applies an explicit monotonic send/ack observation after
subtracting the nonnegative receiver hold (default zero). The hold cannot exceed elapsed
time; invalid, nonfinite or regressing observations return `false, "invalid_rtt_sample"`
without changing the estimate. The first sample sets `SRTT = sample` and
`RTTVAR = sample / 2`; later samples use RFC 6298's 1/8 and 1/4 smoothing factors.
`get()` returns smoothed RTT, variation and `SRTT + 4 * RTTVAR` clamped to the supplied
timeout bounds; before the first sample RTT and variation are nil and the timeout is the
configured initial value. Neither method samples a clock. `dispose()` fences use and
retires owned resources with explicit retryable failure.

`getBackoff(attempts)` doubles the current measured timeout once per previously accepted
attempt, saturating at the configured maximum timeout. The argument is a whole number from
zero through 256; zero is the initial send. `ReliableSender:getAttempts(id)` and
`ReliableBlock:getAttempts(index)` supply the per-message or per-fragment count before
`prepare`; canceled local sends do not spend a retry. The caller must pass the resulting
delay into `prepare`, retain the independently configured delivery deadline, and handle
any timeout failure. An acknowledged message's next independent message starts at zero.

Only newly acknowledged packets should produce a sample, and the connection must validate
the packet and any receiver-provided hold before calling the estimator. This helper does
not identify ACKs, automatically schedule retries, implement stall compensation or provide security.

## Congestion and bandwidth

- Each connection has a **send budget** in bytes per second, enforced by a token bucket. The
  coalescer stops adding messages when the budget or the MTU is reached.
- The budget adapts between a floor and a ceiling: it backs off when loss or round-trip time
  rises and recovers slowly when the link is clean.
- Upper layers ask the connection how many bytes they may write this tick, so replication
  fills what is available instead of queueing blindly.
- Receive-side protection: after socket read, bound global packets, bytes and work; perform
  minimal fixed-header checks, then bounded source-prefix and admission checks. Forged
  sources cannot create unbounded limiter entries.

### Implemented adaptive send-budget primitive

`statesync.connection.Congestion:new({ budget = budget, minimumRate = floor,
maximumRate = ceiling, initialRate = rate, recoveryStep = step, burst = bytes,
feedbackInterval = seconds, now = now })` owns one budget item and a logger.
Rates, step and burst are positive integers no greater than 2^48−1; the initial
rate lies within the floor and ceiling. The feedback interval is positive and all
time values are finite and bounded by the bootstrap clock horizon.

The controller starts with a full burst. `update(now)` refills cached credit at
the current rate using a caller-supplied nondecreasing observation. `get()`
returns cached whole-byte availability and the current rate without reading a
clock. `begin(bytes)` reserves the complete datagram cost from cached credit;
`commit()` consumes it after submission or an uncertain submission and
`cancel()` refunds it only when submission definitely did not occur. Exactly one
send may be pending. Updates, feedback and disposal refuse during that attempt.

`feedback(now, lost, rtt?)` accepts at most one observation per configured
interval. It first refills at the old rate. Loss or an RTT greater than 1.5 times
the lowest accepted RTT halves the rate down to the floor. Otherwise a supplied
RTT increases the rate by one recovery step up to the ceiling. With neither loss
nor an RTT sample the rate remains unchanged; absence of evidence is not a clean
link. Feedback is an aggregate decision supplied by the caller, not a per-packet
callback. The caller must validate authentication, loss and RTT samples, choose
an appropriate feedback interval, and budget all actual datagram bytes.
Clock failure and regression must be handled by the enclosing connection; this
primitive does not own a clock, identify packet outcomes, schedule packets,
apply fairness, or implement an endpoint. Cleanup failure fences use and is
explicitly retryable.

## Disconnect

- `disconnect(reason)` sends several `Disconnect` packets (they are unreliable by nature) and
  enters `disconnecting` for a short linger so late packets are ignored quietly.
- Reasons are stable codes with optional bounded diagnostic text: `quit`, `kicked`,
  `timeout`, `delivery_timeout`, `capacity`, `shutdown`, `protocol`, `flood`, `redirect`.
  Peer-visible text is never used as a metric label or security decision.
- Losing a connection does not by itself end a session; see [Session](Session.md#reconnecting).

## Failure handling

| Situation | Behavior |
| --- | --- |
| The other side forgot the connection (it restarted) | Unknown ids are normally dropped silently. A configured `Unknown` reply is permitted only within the unvalidated per-datagram and global response budgets. The receiver treats it as a hint and starts a fresh handshake; only a successful handshake resets the connection. |
| The other side is alive but its main loop is stuck | Keep-alives carry a progress counter supplied by the layer above; the session layer uses its tick. A peer whose packets keep arriving while that counter stands still for `progressTimeout` is treated as lost. Socket activity, including datagrams queued before a stall, does not prove a healthy peer. |
| Repeated loss of the same message | The retransmission timeout doubles on each resend, up to a cap, and returns to the measured value after an acknowledgement. |
| A reliable message exhausts retries or its delivery deadline | Fail the connection with `delivery_timeout`; fail admitted send handles with an unknown outcome. The session maps sent calls to `unconfirmed`, not to a definite rejection. |
| A sequence/profile counter approaches its negotiated lifetime cap | Stop new admissions and return `profile_capacity`; establish a new connection epoch before further sends. Never wrap or reuse the counter. |
| A fragment count/index is outside the profile, or reassembly cannot fit its bounds | Do not acknowledge the packet or expose partial data; count a protocol/capacity reason and follow the configured abuse threshold. Expiry of an admitted incomplete block fails the connection before freeing retained bytes. |
| The receive buffer overflows during a long frame | LuaSocket in LÖVE 11.x cannot enlarge the operating system's receive buffer, so a stalled main loop can drop arriving datagrams. The layers above tolerate that loss, the socket is drained before timeouts are judged, and servers that expect long frames should use `ThreadedTransport`, which drains continuously. |
| A socket option is unsupported | Unsupported options raise in LuaSocket. Every optional `setoption` is guarded and its absence is reported once. |
| A host name must be resolved | Use an injected asynchronous resolver with a deadline; try returned addresses in order. Without a compatible resolver fail explicitly; numeric IP addresses work without DNS. Never invoke blocking `socket.dns.toip`, including at startup or in workers. |
| Two connections claim the same connection id | Ids are random and checked for uniqueness among live connections when they are issued. |
| A `Disconnect` arrives | Require the right connection id and integrity tag. Spoof resistance additionally requires a keyed packet authenticator; a checksum is insufficient. |

## Defaults (initial values)

All rows below are provisional, configurable starting defaults rather than universal
capacity guarantees. The server/client composition root validates overrides against the
negotiated profile, global limits, path MTU, and the block/fragment feasibility rule; it
rejects an inconsistent configuration before opening admission. Protocol invariants such as
no counter wrap are not configurable.

| Option | Default | Notes |
| --- | --- | --- |
| `maxDatagramSize` | 1200 bytes | |
| `keepAliveInterval` | 0.25 s | |
| `idleTimeout` | 10 s | |
| `connectTimeout` | 5 s | |
| `sendBudget` | 32 KiB/s floor, 256 KiB/s ceiling | Per connection |
| `reliableWindow` | 256 messages per ordered stream; 256 for reliable-unordered | Also subject to per-connection and global caps |
| `maxReliableRetransmissions` | 8 | Exhaustion fails the connection; no message is silently skipped |
| `reliableDeliveryTimeout` | 30 s | Active-time deadline from reliable-message admission; local stalls extend remote deadlines per the stall contract |
| `maxBlockSize` | 256 KiB | Baselines may use a larger value only under the negotiated fragment and aggregate-memory caps |
| `minFragmentPayload` | 256 bytes | Minimum negotiated fragment data capacity; otherwise reduce block size or reject the profile |
| `maxFragmentsPerBlock` | 1024 | Count includes every fragment; profile must satisfy block-size feasibility |
| `maxDatagramsPerFrame` | 512 | Receive budget per `update` |
| `stallThreshold` | 0.5 s | Compensate ordinary local connection deadlines after a longer frame, never authoritative ownership leases |
| `progressTimeout` | 5 s | A peer whose tick counter does not advance for this long is treated as lost |

## API sketch

```lua
local endpoint = statesync.Endpoint:new({
    transport = statesync.UdpTransport:new(),
    protocolId = 0x53594E43,
    clock = clock,
})
endpoint:bind("0.0.0.0", 22122)

-- Each listener is an EventListener subclass instance owned by the application.
endpoint.events:on("connectRequest", requestListener)
endpoint.events:on("connected", connectedListener)
endpoint.events:on("message", messageListener)
endpoint.events:on("disconnected", disconnectedListener)

connection:send(typeId, bytes, "ordered", stream)
endpoint:update(dt)                        -- receive, timers, flush
```

Game code normally uses `Server` and `Client` instead; see [Session](Session.md).
