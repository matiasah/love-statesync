# Packet layer

> **Status: fixed routing-prefix helper implemented; packet runtime planned.**
> Bootstrap bodies, negotiation, transport and connected message handling do not exist yet.
> Profiled layouts and endpoint examples below remain design targets.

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
--- bind(host, port) -> Result
--- send(datagram, address) -> Result
--- receive() -> datagram?, address?      -- nil when nothing is pending
--- close()
```

### UdpTransport (LuaSocket)

| Aspect | Design |
| --- | --- |
| Socket | `socket.udp()` (or `udp4`/`udp6` by option), `settimeout(0)`, one unconnected socket per endpoint using numeric addresses with `sendto`/`receivefrom`. Client peers share the client socket; clustered servers use a separate socket and port for zone links. Platform operations must satisfy the non-blocking adapter contract. |
| Polling | `receive()` is called from `update` until it returns nil or the finite per-frame budget is spent. No positive-timeout poll, sleep or busy-spin is allowed. |
| Datagram size | LuaSocket's `receivefrom()` reads at most 8192 bytes by default and fails with "Message too long" beyond that. The transport always passes an explicit size and the library never sends more than its MTU, so oversized datagrams are foreign traffic: they are dropped and counted. |
| Addresses | An `Address` is an immutable `ip`, `port`, and a precomputed string key for table lookups. |
| Errors | `"timeout"` means empty. Other errors become `Result` failures, are counted, and never raise. Errors that reflect one unreachable peer are ignored; if the socket itself is unusable it is reopened with backoff, and connections continue because they are keyed by connection id. |
| Time | Inject `Clock`/`GuardedClock` with a qualified source. Explicit native adapters use LÖVE `getTime` or LuaSystem `monotime`; see [clock provider limits](NonBlocking.md#explicit-native-sources-and-qualification-limits). LuaSocket `gettime()` is wall time, not an authority/deadline clock. A guard cannot turn it into one. |

Receive work is bounded by packet, byte, and elapsed-work budgets after socket read; the OS
queue may drop traffic before Lua sees it. Do not promise protection from saturated links or
per-peer fairness on one full socket queue. See [DDoS protection](DDoSProtection.md).

### Other transports

- `MemoryTransport`: an in-process network for tests, listen servers, and bots. Delivery is
  driven by a virtual clock so tests are deterministic.
- `NetworkConditioner`: wraps any transport and applies seeded delay, jitter, loss,
  duplication, reordering, and bandwidth caps. It is the basis of the reliability specs and
  of `net_fakelag`-style debugging.
- `ThreadedTransport` (LÖVE adapter): moves the socket to a `love.thread`; see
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
No endpoint uses the helper yet. The following connected header and frame specifications
remain planned rather than implications of prefix classification.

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

The default one-session profile preserves this framing. Explicitly negotiated
multi-session framing uses a versioned session-qualified envelope or bound stream for
each session-scoped frame, including fragments; reassembly and sequence namespaces
include the session slot. Connection-scoped control is explicitly distinguished. Count
the additional fields against the MTU and negotiate all slot/stream capacities; never
reinterpret an unqualified message as another session. See [Multiple sessions](MultiSession.md).

## Handshake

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

## Fragmentation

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
