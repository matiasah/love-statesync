# Multiple sessions per connection

> **Status: implemented for the standalone release fixed-group profile.** Fixed group authentication
> and independent local session handles exist; versioned connection multiplexing remains provider/runtime work.
> The default remains one session per client connection.

The standalone implementation currently uses the separate `groupAuthenticator` server
option. Its `GroupAuthenticator` is an independent role whose concrete subclasses must
override `authenticate(request)`; `Server:joinGroup` invokes that override or a concrete
`authenticateGroup(request)` override synchronously. It requires an accepted request
containing exactly one verified identity per member. It shallow-copies each identity record
before passing it through the configured single-session authenticator, if any; nested values
are not copied. All member authentication and initialization runs before the group peers
are published; rejection leaves no group peers or occupied peer slots. Initializer failures
and pending decisions do not silently admit default-valued state. This local staging does
not roll back game-provider side effects. The unified authenticator API and
connection-level behavior described below remain planned.

One `Client` can optionally carry a fixed group of independently authenticated local
sessions over one UDP connection. Each session has its own server-side `Peer`, identity,
session state, control grants, world and visibility. The transport, packet header, packet
acknowledgements, congestion budget and socket are shared. This reduces repeated connection
overhead, not the cost of each session's authentication, state or authorization.

```text
 +-----------------------+                      +------------------------+
 | Client / one socket   |---- one connection ->| Server connection      |
 |   local session 1     |                      |   Peer 1 / world A     |
 |   local session 2     |                      |   Peer 2 / world B     |
 +-----------------------+                      +------------------------+
```

By default a single credential produces one session and existing one-session APIs keep
their meanings. Multi-session use requires explicit server configuration and a client
request. The group is established at connection time: adding or voluntarily removing a
local player requires reconnecting the group. Server-side kick, revocation or expiry of
one session may still terminate that session without removing the others; its slot cannot
be reused for a new player on the same connection. Closing or losing the connection affects
every remaining session.

## Authentication and admission

The server uses the existing `authenticator` strategy. A normal `Authenticator` keeps its
single-session `authenticate(request)` contract and the existing default behavior. To
support a **whole requested group**, a game subclasses `GroupAuthenticator`, which inherits
`Authenticator`, and implements `authenticateGroup(request)`. It verifies every requested
identity and authorizes its session. Client-supplied names, slot indexes and asserted
identities are untrusted; the authenticator returns server-verified identity data, not
functions or executable code received from the client.

| API | Planned contract |
| --- | --- |
| `Server:new({ authenticator = authenticator })` | Install an `Authenticator` instance. To admit multiple sessions, supply a game subclass of `GroupAuthenticator`; there is no second authentication option. |
| `maxLocalSessionsPerConnection` server option | Bound requested and admitted sessions on one connection; default `1`. A group deployment explicitly raises it and supplies a group authenticator. |
| `GroupAuthenticator:authenticateGroup(request)` | Override this bounded group method and decide with `accept`, `reject` or `defer`; run on the server owner update and never wait. |
| `request.members`, `request.deadline` | Immutable bounded ordered credential descriptors and deadline; values are sensitive and must not be logged. |
| `request:accept(identities)`, `request:reject(reason)`, `request:defer()` | Return a `Result`. Acceptance supplies exactly one verified identity result per requested member in order; the game authenticator is responsible for authenticating each one. |
| `Client:connect(host, port, { sessions = members })` | Request a nonempty bounded ordered list of `{ credentials = ... }` descriptors. Do not combine with the legacy single `credentials` or `ticket` options. |
| `client.sessions:get(index)`, `client.sessions:each()` | Access or iterate the stable local-session handles for the current admitted group; indexing does not confer authority. |
| `localSession:state()`, `localSession.events` | Inspect that session's own join/reconnect state and subscribe to its lifecycle notifications. |
| `localSession.world`, `localSession.sessionState`, `localSession.sessionStates` | Per-session world mirror and audience-filtered session-state views. |
| `localSession:service(definition)`, `localSession:resync()`, `localSession.files` | Bind operations, baseline recovery and asset access to this session. Per-session transition and viewport APIs are likewise bound to the handle. |

```lua
-- Game code; localVerifier verifies all credentials without blocking.
local GameGroupAuthenticator = sync.Class.define("GameGroupAuthenticator", sync.GroupAuthenticator)
function GameGroupAuthenticator:authenticateGroup(request)
    local verified = self.verifier:verify(request.members)
    if not verified.ok then
        return request:reject("auth")
    end
    return request:accept(verified.value)
end

local server = sync.Server:new({
    authenticator = GameGroupAuthenticator:new({ verifier = localVerifier }),
    maxLocalSessionsPerConnection = 2,
    -- Other required admission settings are omitted.
})

local result = client:connect("127.0.0.1", 22122, {
    sessions = {
        { credentials = playerOneCredential },
        { credentials = playerTwoCredential },
    },
})
assert(result.ok, result.error) -- admission of the attempt, not authentication success
```

Authentication is **all or nothing for the requested group**. If any member is invalid,
denied, expired, duplicated contrary to game policy, missing, or times out, reject the
entire group. No member becomes an admitted peer, publishes its identity or state, obtains
a resume token, consumes an existing detached session, or triggers `peerJoined`. Reserve
all required bounded capacity and validate duplicate/adoption decisions before committing
any membership. Roll back library-owned tentative resources on failure; external side
effects in game authenticators are not automatically transactional. In a group attempt,
individual `peerConnecting` notifications are deferred until group admission commits;
there are no published provisional peers. Existing one-session notification timing remains
unchanged.

An accepted decision is staged until the authentication method returns normally; an exception or
return without a decision rejects and reports the failure. Deferred completion is applied
on the server owner update and is fenced by request generation and deadline. Disconnect,
timeout and shutdown cancel pending work; duplicate or late decisions fail. Authentication
work, credentials, concurrent group requests, group size, admission slots, retries and
per-update work have finite per-connection, principal and global limits.

All-or-nothing applies to group authentication and admission, not to unrelated later
failures: after admission a revoked member is closed independently and other active
members remain. Each admitted session runs its own world selection, asset and baseline
gates; a later failure in one reports that session's result and does not fabricate a
successful join for it. The connection attempt's completion handle resolves only after all
initial sessions have joined or failed; any failure gives an explicit partial/failure result
with per-session outcomes, while already joined siblings remain active. During initial
setup, `client:state()` is `joining` until all sessions resolve; on reconnect it remains
`reconnecting` until they resolve. It then becomes `joined` if at least one joined;
session handles expose the individual states. If none
remain, close the connection. Changing the requested group requires a new connection attempt.

## Routing, isolation and compatibility

The negotiated multi-session capability assigns each admitted local session a bounded,
connection-local slot. Every session-scoped message, including entity operations, state,
events, asset requests, baseline fragments, session-level acknowledgements, control grants and viewport
reports, identifies its slot in the versioned message envelope or its bound stream.
Control messages that are genuinely connection-wide use an explicit connection scope.
Reject missing, unknown, stale, revoked or cross-connection slots before dispatch. Slots
are routing labels, not credentials; authorize against the server-owned bound session at
both admission and dispatch. Never infer a different slot from a client-provided entity,
world or session identifier.

Entity references, net ids, world/switch epochs, grants, ownership, audiences, event
subscriptions, request ledgers, viewports, session-state views and asset authorization
are session-scoped. A session sees only its authorized data even if a sibling session on
the same connection can access more. Each session has one active world; different sessions
may use different worlds. Keep separate client mirror and prediction contexts even for
sessions in the same world; initial versions do not merge personalized views. Any future
deduplication must preserve each session's filtering, delivery and revocation semantics.

This is a **server authorization boundary, not a local-process privacy boundary**: a
modified client can inspect all bytes legitimately delivered to its shared process. A
session slot, checksum, routing token or shared source address does not authenticate a
player or protect packets. When accounts or permissions require protection against
network attackers, configure authenticated packet transport, replay protection, secure
session keys and verified identity; use confidentiality when credentials or values must
be secret in transit. No per-player cryptographic isolation inside a shared client is
promised: a modified shared process can issue actions as any session it legitimately hosts.
See [Security](Security.md).

On a one-session connection, existing `client.world`, `client.sessionState`,
`client.sessionStates`, `client.files`, `client:service`, `client:resync`,
`client:worldTransition` and viewport interfaces are aliases for that session. On a
multi-session connection these unqualified session-specific accesses fail explicitly with
`ambiguous_session` (a named error for property access, a failed `Result` for actions),
never silently select the first or merge permissions. Use the local
session handles. A connection negotiated as a group retains this rule even if only one
member remains after revocation. Connection-level `client:update`, `client:disconnect`, transport stats
and health remain shared. Session lifecycle/progress notifications are emitted on the
relevant local session and carry its handle when surfaced through the client facade;
the existing single-session event signatures remain compatible.

There is exactly one configured `authenticator`. A regular `Authenticator` handles a
single requested member through its unchanged method; it rejects a larger group rather
than being silently invoked once per member. `GroupAuthenticator` provides the inherited
single-session bridge: `authenticate(request)` wraps the single credential in a one-member
group request, delegates to `authenticateGroup`, and translates the one identity back to
the original single request. The bridge preserves deadlines, deferral, cancellation,
error reporting and one-shot decisions; it does not publish an intermediate result.
It preserves the original credential, verified identity and `identityKey` exactly, including
identity-based adoption semantics. A deferred group decision remains attached to the same
single-session request and deadline; an exception or late decision cannot partially accept it.
Multi-member requests call `authenticateGroup` directly. Thus a game implements only
`authenticateGroup` and can still accept existing single-session clients. A singleton
`sessions` list follows the same single-member behavior as legacy `credentials`.

The base `GroupAuthenticator` is an extension point, not an accepting default. Reject
configuration without the required override or with an invalid group limit. The default
limit of one still permits single-session use of a group authenticator. A server without a
group authenticator or sufficient group capacity rejects multi-session attempts explicitly.
Unsupported profile or feature negotiation fails without silently degrading multiple
identities to one.

## Protocol and lifecycle

- Preserve the fixed, single-datagram, 1200-byte bootstrap and pre-validation
  anti-amplification limits. Negotiate the capability and reserve bounded group work;
  larger credential groups use a versioned, bounded post-cookie control exchange after
  path validation, not enlarged `hello` or pre-validation allocation. Credentials use
  bounded data-only encodings, and require a confidential authenticated channel when
  their secrecy matters.
- Negotiate session-slot capacity and session-qualified stream/reference limits in the
  complete wire profile. Count actual framing toward the MTU. Multiple authorized
  session frames may share a datagram, but each retains its own ordering, reliability,
  limits and visibility; never deduplicate owner-only data across sessions.
- Allocate slots and session/peer identities without reuse within a connection; reject or
  reconnect on exhaustion. Maintain separate sequence namespaces and bounded reliable
  windows per session, subject to connection-wide and global caps. Acknowledging a
  packet requires safely retaining all its newly accepted reliable frames, including
  frames for different sessions.
- On loss, detach all surviving sessions and suspend each grant independently. Resume
  performs bounded all-or-nothing authentication and binding for the remaining group,
  validates and rotates each session's credential/token independently, and only then
  rebinds any. Commit the rotations and bindings together at the authoritative owner.
  Retain a bounded idempotent attempt result so a lost acceptance response can be retried
  without consuming tokens again or creating duplicate sessions. A failed member cannot
  consume or rotate another's token or expose partial membership. A revoked or expired session is not resurrected. Resume restores each
  session's authoritative world and authorized baseline without rerunning world selection.
  An in-memory attempt result does not survive process loss; recovery after a crash requires
  compatible fenced durable group/session state or fails explicitly with an unknown outcome.
- A group shares one remote endpoint. Single-session redirect/failover semantics do not
  automatically transfer a group. Until an explicitly supported group operation can
  validate and transfer **all** surviving session records atomically to the same target,
  individual and group redirects on a multi-session connection return an explicit
  unsupported result, and cross-server failover reports unsupported recovery; existing
  single-session behavior is unchanged.
- Asset downloads may reuse verified cache bytes, but bundle selection, approval, names,
  access and cancellation remain per session. A shared connection or cache does not grant
  one session another's authorization or approval. Headless transition progress and
  viewport reports are per-session; one switch does not clear a sibling's mirror.
- Share packet-level RTT, loss, byte and keep-alive measurements once per connection;
  session counts and per-session work are separate. Do not attribute a whole shared packet
  to every session or export identities as metric labels. Enforce fair bounded scheduling
  per session as well as the connection/principal/global limits.

## Verification

Deployment capability validation rejects grouped redirect/cross-server recovery requirements
until the complete group protocol exists (R083). Use one session per connection when the
existing single-session cross-server guarantee is required. Do not silently split a group,
merge credentials or rotate surviving siblings after a partial group-authentication result.
Test unsupported deployment profiles before gameplay, not only after a serving-zone failure.

Use deterministic Busted and loopback tests for the unchanged one-session path and a
two-session group. Exercise all-or-nothing authentication, deferred/error/timeout handling,
capacity exhaustion, credential limits and unsupported negotiation. Test both sessions in
one world and in different worlds, independent grants, owner-only state/assets, viewports,
events and world transitions, including guessed or stale slots and cross-session net ids.
Simulate loss, reordering and mixed reliable frames; verify bounded work, no partial packet
acknowledgement, explicit legacy-API ambiguity and no unsafe deduplication. Revoke one
session while its sibling continues, then disconnect and resume the surviving group; test
token rotation and failed group resume with no partially rebound sessions. Test unsupported
group redirects/failover and metrics that count one connection without double-counting
packets. Measure overhead; do not claim a performance gain without benchmark results.
