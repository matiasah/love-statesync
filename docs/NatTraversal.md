# Manual UDP hole punching

> **Status: deterministic controller implemented; real NAT provider qualification is a
> support-profile integration.** The optional module, probe marker and provider model selection exist.

A game may attach an optional `ManualPunchController` to a server and explicitly
coordinate a direct UDP connection through a NAT. The game supplies the
rendezvous/signaling mechanism and authorizes target addresses; the controller sends a
bounded set of probes from the **same UDP socket** used by the normal client/server
connection. The client participates too. A server cannot generally open a usable path
through an unknown client's NAT by acting alone.

This is not automatic discovery, a matchmaking service, a relay, router configuration,
UPnP, PCP or NAT-PMP. It preserves the server-authoritative game model; it does not
introduce a peer-to-peer game mesh. The ordinary direct-connect path remains unchanged
when the optional feature is unused.

```text
          game-provided signaling / observation service
          ^                                  ^
          | exchange candidates outside lib  |
  server UDP socket -- NAT A       NAT B -- client UDP socket
          |                                  |
          +<------- bounded UDP probes ----->+
          +<------ client ConnectRequest ----+
```

## What the game supplies

1. A started server and a client configured for punching, on compatible UDP address
   families. The controller prepares the client socket and keeps the actual game sockets
   open throughout the attempt.
2. A trusted way to exchange each side's candidate IP address and UDP port, plus consent
   and timing information. Candidates might be provided manually, or obtained from a
   game-operated UDP observation service and delivered over the game's authenticated
   signaling channel. The library does not operate either service.
3. Authorization for the exact target and observer addresses **before** calling the
   local API. A peer's request or an observation datagram is untrusted input, not
   permission to send traffic to its claimed address.

A public address observed from a TCP signaling connection, a browser, a different UDP
socket or a different process does **not** establish the mapping of the game socket.
The optional observation probe below lets a game-operated service observe the source of
the actual socket. The service returns that candidate out of band; it is still only a
candidate, not proof of identity, authorization or reachability.

## Planned API

The optional `traversal/` module owns the class-based `ManualPunchController`,
`PunchAttempt` and `ObservationSend`. Set `punch = true` to attach the default controller,
or supply a controller instance. Without either, the module is not loaded and normal
connections behave as before. Construction/attachment sends no packets. Runtime operations
return a `Result`; asynchronous handles expose non-blocking status, completion and
cancellation as described in [Non-blocking execution](NonBlocking.md).

| Method | Contract |
| --- | --- |
| `ManualPunchController:new(options?)` | Construct an unattached controller with bounded options; do not bind or send. |
| `Server:new({ punch = true })` / `Client:new({ punch = true })` | Attach the default controller, exposed as `server.punch` or `client.punch`. Alternatively pass a `ManualPunchController` instance; without either, the field is `nil`. Constructors never bind. |
| `owner:attachPunchController(controller)` | Attach one controller to a server or client, including a running server, and return a `Result`. Reject an already attached controller, a second controller or an unsupported transport; never silently replace one. |
| `owner:detachPunchController()` | Cancel controller work, detach it and return a `Result`; preserve a running server socket or a client socket in use by a connection attempt/connection. |
| `server.punch:openFor(host, port, options?)` | Begin a bounded probe schedule for one game-authorized client candidate on a started server. Return a `Result` containing a `PunchAttempt`; accepted means scheduled, not connected. |
| `client:connect(host, port, { punch = true })` | Prepare/reuse the normal client socket, send bounded probes and begin the ordinary handshake asynchronously. Return the usual initiation `Result`; observe the normal connection/join events for the outcome. |
| `punch:probeObserver(host, port, tag)` | Optionally submit one observation probe to an explicitly authorized service; prepare the client socket if needed. Return a `Result` containing an `ObservationSend`. `tag` is a caller-provided 16-byte, non-secret correlation value. |
| `punch:status()` / `punch:localAddress()` | Report preparing/ready/failure; after readiness, return a `Result` containing the confirmed bound local address/port. A wildcard bind is not an externally advertised candidate. |
| `observation:status()` / `observation:cancel()` | Report queued, locally sent, failed or cancelled; a local send is not confirmation that the service received or accepted it. |
| `attempt:status()` / `attempt:cancel()` | Report queued/probing/finished, cancellation or explicit failure and local send counts; cancel future probes idempotently. Sending a probe does not mean a path is reachable. |

Only one owner may attach a controller at a time. Attaching a second or reusing one
already attached elsewhere fails without replacing the existing controller. Attaching
to a started server uses its existing client-facing UDP endpoint, never the cluster
socket; a server controller attached before start becomes ready once that endpoint is
started. Unsupported transport capability fails explicitly; a failed attachment or start
must not leave partially bound resources. Detaching cancels pending work, releases an
idle client-prepared endpoint, completes its handles as cancelled and sets the owner's
`punch` field to `nil`. It does not stop an established connection. A client handshake
depending on the detached controller is explicitly cancelled, not silently downgraded.
Worker sends already in flight cannot necessarily be recalled; completion reports must
not be applied to a detached or replacement controller.

`Client:new()` still binds nothing. An observation request or punched `connect` prepares
the normal socket as needed and reuses it; a worker may complete preparation asynchronously.
Drive `client:update(dt)` while idle for an observation, and during connection as usual.
Queued work waits for readiness within a deadline; it never opens a replacement socket.
An active connection or conflicting attempt is rejected explicitly. Synchronous failures
return a failed `Result`; later bind, send or deadline failures are reported through the
handle or normal client error events and health, never silently downgraded to direct
connection. Getters do not advance work. A `connect` without `punch = true` remains the
ordinary direct path. When no controller is attached, a punched `connect` fails explicitly.

Server example, with game-owned admission providers and a candidate supplied through
the game's signaling:

```lua
local sync = require("statesync")
local server = sync.Server:new({
    port = 22122,
    admission = { cookieAuthenticator = hostCookieAuthenticator, secureRandom = hostSecureRandom },
    punch = true,
})
local started = server:start()
assert(started.ok, started.error)
-- Continue server:update(dt); started.value reports final startup success or failure.
```

Only after that handle succeeds, and the game supplies `clientHost` and `clientPort`
through its own signaling, initiate the probe:

```lua
local attempt = server.punch:openFor(clientHost, clientPort)
assert(attempt.ok, attempt.error)
```

Alternatively, attach a configured controller to a running server that has none:

```lua
local ManualPunchController = require("statesync.traversal.ManualPunchController")
local attached = server:attachPunchController(ManualPunchController:new())
assert(attached.ok, attached.error)
```

For a game-operated observer, explicitly call
`server.punch:probeObserver(observerHost, observerPort, serverTag)` before exchanging
candidates; check its returned result and local send status.

Client counterpart, on the other process:

```lua
local sync = require("statesync")
local client = sync.Client:new({ punch = true })
-- The game supplies serverHost and serverPort through its own signaling.
local connecting = client:connect(serverHost, serverPort, { punch = true })
assert(connecting.ok, connecting.error)
```

If obtaining candidates via the game-operated observer, the client likewise calls
`client.punch:probeObserver` before exchanging candidates; it prepares the same socket
automatically. The game coordinates overlapping server and client probe windows; the
client starts its ordinary handshake while they are active. Retries tolerate imperfect
timing and lost datagrams; no synchronized wall clocks are required. The server observes success through its normal
connection/join events, and the client through its normal connection/join state. A probe
handle's `finished` only means its bounded schedule ended.

## Wire and socket contract

The planned fixed routing envelope reserves kind `2` with token-length bits zero:
`0x2D`. Sending the one-byte datagram `2D` to the candidate is an inert punch probe.
For the optional game-owned observation service, send exactly `2D` followed by the
caller-supplied 16-byte tag. The service may match that tag to its own pending request
and report the UDP source address over the game's signaling channel. The tag is visible
on the network, is not a credential and must not contain secrets; the service is
responsible for safe correlation, and the game must not trust the tag alone.

Existing planned endpoints already silently drop reserved/unknown kinds. They continue
to drop every kind-2 datagram without a reply, connection/session allocation, address
validation or interpretation of its payload, whether this feature is enabled or not.
No inbound probe starts a punch, changes a candidate, advances a handshake, validates a
path or proves peer identity. Reserve kind 2 for this inert use in the envelope version;
do not reuse it for another wire message. Compatibility with older implementations that
silently drop reserved kinds must be tested, not assumed for arbitrary third-party peers.

The `Endpoint` provides a narrowly scoped internal auxiliary send that permits only these
fixed payloads, applies its existing global budgets plus the punch-specific budgets, and
uses the same `Transport` and bound UDP socket as handshake traffic. The optional module
does not import `socket`, take ownership of the socket or bypass endpoint admission.
The LÖVE socket worker must preserve this property through its bounded channel; worker
queueing is not proof of an actual send.

If a socket closes, is rebound/reopened, changes address family or the network changes,
cancel dependent attempts with `mapping_invalidated`. An identical local port after
reopen does not prove that the external mapping survived. Obtain fresh candidates and
start a new attempt explicitly. On timeout, cancellation or server/client shutdown,
stop timers and release only attempt-owned state; do not close a server's running socket
or a client's socket already used by a connection. After a successful handshake, normal
connection keep-alives and path-validation rules apply; neither guarantees a NAT mapping
will persist.

## Bounds, errors and security

Initial configurable targets, subject to measurement, apply per UDP endpoint:

| Limit | Initial value / behavior |
| --- | --- |
| Active work | At most 32 attempts and pending observation sends together, and at most one active schedule per exact target. Reject excess with `busy`. |
| Probe schedule | At most 20 one-byte probes over at most 5 seconds, initially spaced 250 ms apart. Updates and global budgets may defer/drop probes; never exceed the caps. |
| Punch egress | Token buckets with sustained 50 punch/observation datagrams per second, burst 10, and 4 KiB UDP payload per second, burst 1 KiB; the stricter ordinary endpoint/global budget also applies. |
| Input | Numeric, supported-family unicast address with a valid nonzero port; reject unspecified, multicast and broadcast targets and unsupported scoped addresses. Loopback/private addresses require explicit game authorization, useful for local fixtures and LANs. |
| Work | Bound pending sends, attempts, per-update work, observation requests and age. Fail or report `busy`, `would_block`, `socket_error`, `cancelled`, `timeout` or `mapping_invalidated` explicitly. |

Probe traffic is locally authorized **outbound initiation**, not a response to an
unvalidated packet. It is an explicit, rate-limited exception to the rule that
pre-validation egress is only a bounded reply. Incoming probes never trigger outbound
traffic. Existing challenge/reply anti-amplification limits, protected-admission
capability checks, session authentication, packet authentication when configured, and
all connection quotas remain unchanged. Do not silently downgrade any of them because
the game supplied a candidate or a probe arrived.

Attempt options may tighten the configured limits, never bypass them. Advance deadlines,
token buckets and retries only through the endpoint owner's `update` and injected `Clock`.
If budgets prevent the scheduled sends before the deadline, report an explicit timeout or
budget error with actual send counts; do not report the operation as fully sent.

The application must verify that signaling and observer destinations are appropriate;
there is no safe inference that a reported IP belongs to the intended player. Do not
accept punch instructions from an unauthenticated peer, reflect its arbitrary target,
scan ports, or send unbounded retries. Do not log correlation tags, addresses,
credentials or payloads as telemetry attributes. Record only bounded aggregate attempt,
probe, timeout and error counts through [Telemetry](Telemetry.md#metrics). A completed
probe schedule is not recorded as a successful connection.

## Limitations and verification

R086 retains direct manual traversal, not a universal reachability promise. Publish the
tested NAT/address-family matrix and bounded terminal outcomes. A socket/network change
invalidates its candidates and requires explicit fresh signaling; a reused port does not
restore the old mapping. Games needing broader reachability supply a separately supported
host/relay strategy, not an infinite retry loop or inferred peer identity.

NATs can use endpoint-dependent mappings or filtering, rotate mappings, block UDP, fail
hairpinning, or sit behind carrier-grade/multiple NATs. A mapping observed toward the
game's service may differ from the mapping toward the actual peer even with the same
socket. IPv6 can still be filtered by firewalls. This design does not predict ports or
guarantee connectivity. A timeout is not a diagnosis of a particular NAT type.
If it fails, the game may offer operator-configured port forwarding, a reachable hosted
server, or its own separately designed relay; none is silently provisioned by this
feature. See [RFC 5128](https://www.rfc-editor.org/rfc/rfc5128.html#section-3.3) and
[RFC 4787](https://www.rfc-editor.org/rfc/rfc4787.html).

Add deterministic Busted NAT-model tests for endpoint-independent mappings with
endpoint-dependent filtering: a one-sided attempt fails, overlapping probes and the
normal handshake succeed, and both use the same local socket identity. Cover
endpoint-dependent mappings that prevent success, expired/stale candidates, filtering,
loss/reordering, port reuse, same-NAT hairpin limitations, both address families,
invalid inputs, rate caps, send failure, restart/rebind, cancellation, stale handles,
and protected admission. Assert an inbound probe alone does not allocate or produce a
reply; neither a probe nor an observer report establishes a session.

The explicitly selected `NatTraversal` integration suite also uses actual UDP sockets
and isolated Linux NAT-router fixtures, without Internet access, to verify supported
mapping/filtering cases and the expected failure case. It is supplemental to deterministic
and ordinary loopback tests and follows the resource, capability, readiness and exact
cleanup rules in [Testing](Testing.md#nat-traversal-acceptance). No Docker fixture or
runtime behavior exists yet.
