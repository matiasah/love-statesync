# Security

> **Status: plan.**

A game server listens on a public UDP port and runs code in response to bytes from
strangers. This document states what the library defends against, what it leaves to the
game, and the rules every layer follows.

For the detailed layered availability design, operational limits, and acceptance cases, see
[DDoS protection](DDoSProtection.md). It distinguishes upstream protection from work that
can be bounded inside the library.

## Trust boundaries

```text
        untrusted                         trusted, but verify              trusted

  +------------------+             +---------------------------+     +--------------+
  |  any UDP sender  |  datagrams  |  authenticated client     |     |  server      |
  |  (spoofed source +------------>|  (a session)              +---->|  game code   |
  |   is possible)   |             |  may be modified or buggy |     |  and state   |
  +------------------+             +---------------------------+     +------+-------+
                                                                            |
  +------------------+             +---------------------------+            |
  |  the server, as  |  manifest,  |  client game code         |<-----------+
  |  seen by a client+------------>|  must not be exploitable  |   state, operations
  |  (may be hostile)|  state,     |  by a malicious server    |
  +------------------+  files      +---------------------------+

  +------------------+
  |  other zones     |  separate private endpoint, authenticated links
  +------------------+
```

The client must also distrust the server: players join community servers, and the schema,
state, and files a server sends are input like any other.

## Threats and defenses

| Threat | Defense | Layer |
| --- | --- | --- |
| Spoofed connection floods | Stateless address-bound MAC cookies before admission, requiring a capable cryptographic provider; bounded global and prefix budgets. | Connection |
| Reflection and amplification | Before path validation, each safe reply is no larger than the datagram that triggered it; global reply budgets apply. Unknown traffic is normally silent. | Connection |
| Hole-punch target abuse | Only local game code may authorize exact targets; bound initiations and observer probes, ignore inbound probes, and retain the normal handshake. See [Manual UDP hole punching](NatTraversal.md#bounds-errors-and-security). | Optional traversal, deployment |
| Packet injection into a session | A vetted keyed packet authenticator with secure session keys and replay checks when configured; a routing token and checksum alone are not authentication. | Connection |
| Forged local-session routing | Bind each slot to an independently authenticated session; recheck session, world and grant at dispatch. A slot is not a credential, and one shared client process can inspect all bytes it receives. See [Multiple sessions](MultiSession.md). | Session, Connection |
| Datagram floods | Bound packets/bytes and receive work after socket read; upstream/host mitigation protects resources before Lua. | Transport, Connection |
| Malformed packets | Every read is bounds-checked. Decoding returns a result and never raises. Lengths are checked against limits before memory is reserved. | Codec |
| Crashing the receiver with text | Strings are validated as UTF-8 when decoded, because LÖVE raises when it draws invalid text. | Codec |
| Poisoning arithmetic with NaN | Non-finite numbers are rejected on write and on decode. | Codec, World |
| Planting a schema under another identity | Clients hash the manifest they received and never trust an announced hash. | Schema |
| Forged "connection unknown" replies | The reply only triggers a fresh handshake; the connection is dropped only if that handshake confirms it. | Connection |
| Memory exhaustion | Fragment reassembly, ordering buffers, pending calls, queues, strings, arrays, and file sizes are bounded. | All |
| Replayed packets | Sequence windows reject duplicates and stale packets. Resume tokens and tickets are single-use and expire. | Connection, Session |
| Calling operations without permission | Server-run entity operations require explicit access declarations, current scope and, for control, a server-issued member-specific grant rechecked by the authoritative manager immediately before dispatch. Ownership alone is not a grant. | Session, World |
| Stale or forged control | Validate session/world epochs, entity generation and grant revision; suspend on detach, invalidate on revocation/restart, and never trust cached ghosts or client claims as authority. | Session, Cluster |
| Tampered values | Types and ranges are enforced by the codec. Game rules (speed, cooldowns, line of sight) remain the game's job, on the server. | Codec, game |
| Information leaks | Attributes have audiences. Data a peer may not see is never serialized for it, rather than sent and hidden. Interest management limits what is sent at all. | Replication |
| Client-associated state leaks or forgery | Session-state fields default to owner-only; explicit `all` crosses worlds. Filter before encoding, use connection-local non-secret references, reject client writes, and never expose credentials. See [Session state](SessionState.md). | Session |
| Cross-world state leak or forged transfer | Server policy assigns the initial world; validate world/switch epoch, target membership and authorization at ingress and dispatch. Filter baselines and recheck staged sends; never trust a client destination. See [Initial join world](Worlds.md#initial-join-world). | Session, Replication |
| Code injection through the schema | Manifest data is compiled into bounded codec object plans, never executable Lua; see [Codec](Codec.md#compiled-codec-objects). Manifest size and counts are bounded. | Schema, Codec |
| Content-driven class/authority injection | STI mapping resolves only constructor-registered classes and allowlisted typed attributes; reject reserved identity/authority/world fields, executable content and unsupported factory output. Root contributions are local configured methods, never code received in a file. See [STI mapping](Maps.md#basic-entity-mapping). | Integration, Schema, World |
| Hostile downloads | Client-local classification, grouped approval for suspicious content, bounded quarantine/validation, and inert data handling; do not treat a server's digest or type claim as authentication or proof of safety. See [Required assets](Assets.md). | Transfer |
| Cross-world asset leak | Send only authorized server and assigned-world catalogs; recheck authorization before serving queued chunks, including on switches and revocation. | Transfer, Session |
| Path traversal | Treat peer names as logical keys, use locally generated temporary names and require a contained store resistant to symlink escape. | Transfer |
| Malformed entity hierarchy | A mirror validates received parent references: a cycle, an excessive depth, or a no-op/non-spatial parent leaves the entity detached and is counted. | Spatial |
| Forged or oversized viewport reports | Treat dimensions and camera bounds as untrusted hints; bound parsing, area, frequency and classification work. They never broaden scope, permissions or attribute audiences. | Replication |
| Abusive physics requests | Authority validates and budgets bodies, shapes, forces and transfers; native handles and executable definitions are never accepted from clients. Anchor dependencies cannot bypass world or audience privacy. | Optional physics |
| Session hijack | Resume tokens are random, rotated, and bound to a session. Where they are signed tickets (warm restart, clusters), they expire, carry a counter, and are verified with a secret that never leaves the servers. | Session |
| Rogue zone | Joining requires mutually authenticated, authorized provider identity, a matching schema hash and partitioner, and a join rate limit. Static mode can use keyed proof; Kubernetes mode uses verified workload identity over a confidential authenticated link. | Cluster |
| Client access to cluster messages | Separate ports, sockets, protocol handlers and credentials; private network/firewall policy is configured and checked by the operator. Authenticated zone packets still require MAC/replay verification. | Cluster, deployment |
| Stale or isolated zone | Committed grants and persistent incarnation/slot/epoch fencing tokens gate protected writes; timed leases require explicit clock assumptions. | Cluster |
| Forged cluster control | Views, handoffs, and backup batches are accepted only on authenticated zone links. | Cluster |
| Secrets or injected records in logs | Apply declared scalar privacy/type/size policy before capture, journals and every adapter; never log credentials/tickets/headers/message bodies/arbitrary errors. Escape control characters, keep static file paths and reject private format/sink fallback. See [Logging](Logging.md#canonical-record-and-privacy). | Telemetry, diagnostics |
| Scrape endpoint abuse or exposure | Optional separate TCP listener, loopback by default, bounded HTTP and snapshot work; connection detail is separately opt-in, quota-limited and pseudonymous. Restrict access with operator-managed network controls and an authenticated TLS proxy when needed. | Telemetry, deployment |

### Residual risk and required capability

The [risk resolutions](RiskResolutionPlan.md#sessions-assets-and-network-boundary) choose
qualified established host/native providers, not an in-library cryptographic or consensus
implementation (R051/R081). Explicit unprotected development is memory/loopback only;
remote production fails startup/negotiation without its required protection, key,
randomness/replay and confidentiality capabilities. Qualification records pin actual
provider/runtime/platform versions and selected failure assumptions.

All initial numeric wire types reject non-finite values without an opt-in (R029).
Owner/policy audience revocations follow
[revision-bound exposure](Worlds.md#visibility-revisions-and-owner-audience-changes),
including unsent caches and eventual serving replicas; local ghost filtering alone cannot
establish fresh authorization. Bytes validly sent before revocation cannot be recalled.

Account identity semantics, upstream protection and actual physical failure domains remain
game/operator responsibilities with explicit deployment evidence (R061/R082/R090).
Declared-safe log strings still require provenance review; type/name checks are not a
proof that arbitrary game text contains no secret (R094).

The mitigation column is not a guarantee that the threat is eliminated. The remaining risk
and external dependency for each threat class are explicit:

| Residual risk | Required owner/capability |
| --- | --- |
| A saturated upstream link or kernel receive queue can drop legitimate traffic before Lua can schedule it fairly. | Operator-provided UDP DDoS mitigation, firewall/host capacity, and measured deployment budgets. |
| Checksum-only packets can be forged on path; UDP is readable unless a suitable sealer protects it. | A reviewed keyed packet authenticator, secure key establishment and replay protection; a separate cipher/sealer for confidentiality. |
| A session identity is not an account or a human identity. | Game-owned authentication, authorization policy and credential lifecycle. |
| A server can send hostile state or malicious data files to a client. | Client-side bounds, local asset policy/quarantine, and game-owned handling; the library cannot make an untrusted game server safe. |
| An authorized zone can still be compromised or misconfigured. | Operator-controlled private network, distinct credentials, per-packet authentication, least privilege and key rotation. |
| A durable guarantee cannot outlive a store that lies about flushes or loses its required quorum. | A storage/consensus provider whose durability capabilities are verified for the stated failure model; fail startup when it cannot meet the selected profile. |
| Valid server-authorized inputs may still be abusive or unfair according to game rules. | Server-side game validation, cooldowns and business-level audit; library limits do not detect cheating. |

## Violations

Violations are classified before scoring so normal game decisions are not mistaken for
protocol attacks:

| Class | Examples | Response and score |
| --- | --- | --- |
| Unvalidated traffic | Bad envelope, invalid/expired cookie, unknown token, invalid packet authenticator | Drop before session allocation; charge fixed endpoint/prefix work and egress budgets. Do not retain an unbounded per-address score. |
| Protocol violation | Truncated/noncanonical body, invalid enum, impossible id/generation, replay outside the accepted window | Reject the message; add the configured violation weight and emit a low-cardinality reason counter. |
| Authorization denial | Missing/revoked grant, wrong world epoch, audience mismatch | Reject before handler execution. Count and rate-limit repeated denials, but do not penalize one expected stale request as malformed input. |
| Capacity/backpressure | Per-peer queue, handler, baseline, or global budget exhausted | Return `busy`/`rate_limited` only on a validated path; record saturation. This is not a protocol violation by itself. |
| Game handler failure | Handler throws or returns an application rejection | Isolate and report locally; do not disclose the traceback or game-specific state to the peer. |

For admitted sessions, the score is a saturating bounded counter with configured decay and
per-reason weights. Thresholds are deployment configuration selected against the published
test profile; they are not universal defaults. Reaching the threshold disconnects that
session with a stable reason code. Do not automatically ban an IP address: multiple players
may share it, and source addresses can change. Every decision is counted and recorded in
the bounded local journal with session pseudonym, reason, and action, never packet contents,
credentials, tokens, or arbitrary peer text. Crossing the score threshold does not bypass
durable-operation, outbox, or prepared-transaction retention rules.

## What the library does not provide

| Not provided | Consequence | What a game can do |
| --- | --- | --- |
| Encryption | Traffic can be read on the path. LÖVE and LuaSocket ship no cipher. | Supply a `Sealer` backed by a native library, or accept plaintext for non-sensitive games. |
| Strong client packet authentication by default | A checksum and connection id are not cryptographic authentication. | Supply a keyed packet authenticator with securely established session keys and replay checks; separately authenticate users through `Authenticator:authenticate`. |
| Account system | The library identifies sessions, not people. | Implement `authenticate` against the game's own service. |
| Cheat detection | The server is authoritative, which removes whole classes of cheats, but the library does not judge behavior. | Validate in handlers; keep sensitive state in `server` or `owner` audiences. |
| TLS or authentication for the built-in telemetry HTTP endpoint | LuaSocket in LÖVE 11.x has no TLS; local users may also reach a loopback listener. | Protect scrape access using a trusted authenticated TLS proxy/network controls; see [Prometheus](Prometheus.md#collection-http-and-lifecycle). Export OTLP to a suitably protected collector; see [Telemetry](Telemetry.md#otlp-exporter). |
| Protection from a hostile zone | Authorized zones are trusted participants and may misbehave; network isolation is not proof of identity. | Restrict private links, use keyed per-packet authentication/replay checks, and protect keys like root credentials. |
| Guaranteed DDoS availability | Lua cannot recover saturated upstream bandwidth or ensure fairness in a full kernel receive queue. | Use UDP-capable upstream and host mitigation; benchmark configured capacity. |

These limits are stated in the README so nobody assumes otherwise.

## Rules for contributors

1. Anything read from a socket is hostile until validated, including on the client.
2. Decoders return results. A Lua error raised by network input is a bug with a test.
3. Check the limit, then allocate. Never allocate from a length field first.
4. Never build a file path, a format string, or source code from received text.
5. Compare secrets in constant time and never print them.
6. A new message type needs: a direction check, a size bound, a rate limit, and a fuzz case.
7. Rejecting is silent toward the sender wherever a reply could be used for amplification
   or probing.
