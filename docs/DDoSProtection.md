# DDoS protection and overload admission

> **Status: plan.** This is a layered availability design, not an implemented mitigation
> service or a promise to withstand an arbitrary attack.

The public LuaSocket UDP endpoint faces spoofed floods, real-source distributed floods,
expensive valid requests, and slow clients. No Lua library can recover bandwidth already
saturated before packets reach the host, or guarantee a fair packet reaches one full OS
receive queue. Deployment-level UDP mitigation and application-level admission are
complementary, not interchangeable.

## Defense layers

```text
 untrusted senders
         |
         v
 +---------------------------+
 | upstream UDP mitigation   |  provider / network operator, outside the library
 +-------------+-------------+
               |
               v
 +---------------------------+
 | host / OS ingress         |  firewall, queue and socket resources, outside Lua
 +-------------+-------------+
               |
               v
 +---------------------------+
 | transport + endpoint      |  bounded reads, cheap checks, global budgets
 +-------------+-------------+
               |
               v
 +---------------------------+
 | address validation        |  stateless MAC cookie, amplification limits
 +-------------+-------------+
               |
               v
 +---------------------------+
 | session admission         |  bounded auth, joins, baselines, per-peer budgets
 +-------------+-------------+
               |
               v
 +---------------------------+
 | operations + services     |  validation, fair scheduling, fan-out and work limits
 +-------------+-------------+
               |
               v
 +---------------------------+
 | game and optional modules |  bounded queues; game-owned business rules and storage
 +---------------------------+
```

The standalone server gets the in-library controls without clustering or a cloud service.
Protected public admission and authenticated packets require capable host-supplied
cryptographic adapters as described below; explicit unprotected loopback development mode
can run without them.

## Threats and limits

| Threat | Primary response | Boundary |
| --- | --- | --- |
| Spoofed UDP/reflection | Silent unknown packets, stateless address validation, per-response and global egress caps | An on-path attacker can still observe traffic; no application control protects a saturated uplink. |
| Distributed packet/byte flood | Upstream filtering, bounded host receive work and global admission | Single-socket Lua processing cannot provide per-client fairness before packets reach it. |
| Real-source or botnet joins | Bounded cookie verification, authentication, sessions and concurrent baseline work | Reachability is not identity; many real attackers can consume limited capacity. |
| Valid-session operations, subscriptions, downloads, or resync storms | Hierarchical request/work/byte/fan-out budgets and bounded queues | Game handlers and external services need their own resource limits. |
| Spoofed established-session traffic | Authenticated packets and replay filtering when configured; upstream filtering | Connection ids, checksums, and source addresses are not packet authentication. |
| Cluster/telemetry/control-plane starvation | Private network separation, reserved budgets, bounded exports and independent liveness | A shared physical link, CPU, or host can still be saturated. |

Threat classification uses observed signals, not certainty: bursts, shared NAT, mobile
networks, and packet loss can look like attacks. Do not ban a source solely for a transient
burst, or claim a verified source address identifies a person.

## Endpoint admission and anti-amplification

Process each received datagram in this order; all stages charge the relevant bounded budget:

1. Enforce per-update packet, byte, and elapsed-work limits immediately after socket read.
   Reject oversize/truncated and invalid fixed headers before parsing messages, allocating
   fragments, decompressing, authenticating, or producing diagnostic text. There is still a
   kernel-to-Lua read/allocation cost; Lua cannot inspect a packet before receiving it.
2. Charge global packet and byte token buckets, then optional bounded source-prefix buckets.
   Pre-validation prefix buckets are coarse abuse controls, not trust or identity. Buckets
   have a fixed entry cap, idle expiry, bounded eviction work, and an aggregate fallback
   when full; do not allocate one unlimited table entry per forged address.
3. Before address validation, accept only bounded single-datagram handshake messages. Never
   reassemble fragments, create a connection/session, do game auth, or build a baseline for
   an unvalidated source. Unknown, malformed, or over-budget traffic is silently dropped.
4. A challenge cookie authenticates the canonical source IP **and port**, client nonce,
   protocol/version, issue time, and key id using a vetted MAC and a secret from a
   cryptographically secure random source. Validation uses constant-time MAC comparison,
   bounded age, current/previous key rotation, and no server-side per-challenge state.
   A return path or NAT port change requires a new challenge; protect both IPv4 and IPv6.
5. Before a path is validated, send at most one challenge, rejection, unknown-connection
   response, or migration challenge per received datagram. Its UDP payload must not exceed
   the triggering datagram's payload. Do not accumulate credit across unauthenticated
   datagrams or addresses. Also cap aggregate unvalidated packets/bytes per second. No reply
   is necessary when a safe bounded reply cannot be sent.
6. Only a valid cookie proves return routability for that address and permits bounded
   connection/admission work. Apply independent concurrency, rate, queue, and timeout limits
   before allocating session state or invoking game authentication. A valid cookie is
   replayable until expiry: deduplicate retries with a bounded live admission record and
   cap allocations/rate. It is not a user credential or a durable identity.

Optional [manual UDP punching](NatTraversal.md) adds only locally authorized, separately
bounded outbound initiation to game-supplied targets. It is not a reply to an unvalidated
datagram; inbound probes are silently dropped and never trigger sends or bypass any of
the above validation and quotas. Its observation and probe traffic also consumes ordinary
endpoint/global egress budgets.

### Cryptography capability and compatibility

The existing checksum-based `Sealer` detects accidental corruption, not forged packets.
A negotiated routing token is a routing hint, not a credential, whatever its length.
Neither an unkeyed hash nor a homemade MAC or pseudo-random Lua generator is acceptable for
cookie secrets.

Define injected `CookieAuthenticator` and secure-random interfaces with explicit startup
capability checks. Use a reviewed, host-supplied cryptographic provider; LuaSocket and
portable LÖVE alone are not assumed to provide one. A public deployment selecting protected
admission must fail startup clearly if the provider is unavailable. An explicitly configured
unprotected development mode may run for trusted local tests, but must report its status and
must never claim spoof-resistant cookies or be silently selected as a fallback. Document
provider requirements and test interoperability before naming any built-in provider.

The planned default for a non-loopback listener is protected admission; lacking a provider
is a startup error. Unprotected mode requires explicit configuration and must reject
non-loopback binds unless an explicit unsafe override is also provided and reported. This
changes startup expectations, not an assertion that LÖVE supplies cryptography.

For source-spoof-resistant established-session scheduling, configure a vetted keyed packet
authenticator/`Sealer` with secure key establishment, per-direction keys and anti-replay
windows. That requires an actual authenticated key-establishment design or a securely
provisioned session key; the cookie is not a confidential session key. If unavailable,
report the degraded mode: checksums/connection ids cannot prove packet origin or protect
keep-alives, acknowledgements, migration, or priority reservations from injection.
Cryptography does not itself prevent a verified malicious peer from flooding.
For explicitly enabled [multi-session connections](MultiSession.md), admission charges
each authenticated session as well as the shared connection and global budgets. Bound group
size, group-authentication work, each session's queues and the aggregate fan-out; sharing
a socket must not multiply a connection's permitted work without limit.

## Configuration and inspection

The composition root accepts an `admission` configuration using existing `Limits` and
injected interfaces. Exact names are illustrative until implemented:

```lua
local server = sync.Server:new({
    admission = {
        cookieAuthenticator = hostCookieAuthenticator,
        secureRandom = hostSecureRandom,
        limits = deploymentLimits,
    },
})

local health = server:health()
local stats = server:stats()
```

`deploymentLimits` specifies finite packet/byte rates and bursts, read/work per update,
limiter-table size and expiry, concurrent/pending auth and baseline jobs, per-peer and
global operation rates, fan-out/output bytes, overload thresholds and cooldowns. Validation
rejects negative, inconsistent or unbounded values with a named startup error. Default
values must be documented and selected against the first published benchmark profile;
operators tune them for their hardware, NAT mix and upstream policy. The service never
infers authenticated identity from a client-provided label. `health()` exposes mode and
reasons; `stats()` exposes aggregated counters and current queue/budget gauges without
requiring an exporter. Operator controls, if provided, run on an authenticated administrative
interface supplied by the host, not as a new public UDP command.

## Fairness and bounded work

Use the existing token-bucket/limits abstractions; configure finite capacities at startup.
Charge **all** applicable levels, not the most permissive one. Credit replenishes on the
injected monotonic clock and is bounded after long stalls.

| Level | Budget examples | On exhaustion |
| --- | --- | --- |
| Endpoint | packets, bytes, handshake responses, receive/decode work per update | Drop/defer within bounded queues; count aggregated reason. |
| Source prefix before validation | packets and challenge responses, fixed-size table | Silently drop; no unbounded per-source state. Shared NATs may share a budget. |
| Validated path / connection | packets, bytes, fragments, message count and pending reliable bytes | Throttle or terminate the offending connection under a documented policy. |
| Authenticated principal, if supplied | sessions, joins, request rate and concurrent expensive work | Refuse/defer additional work; unverified client-provided names are not principals. |
| Operation / service / event | per-peer and global request rate, decoded bytes, work units and concurrent handlers | Reject before executing; bounded retry response only on a validated path. |
| Expensive shared work | baseline/resync, file transfer, compression, authenticator methods, durable admissions and cluster forwards | Bound concurrent jobs, bytes and time spent scheduling; queue only up to a finite limit. |
| Fan-out | recipients and encoded/queued output bytes for events and operations | Reserve/check capacity before execution or reject according to the declared contract. |

`Operation:rateLimit()` remains a per-peer call-rate cap, not a replacement for aggregate
work or output accounting. A scheduler admits bounded work round-robin or with weighted
fair queues across admitted peers; one peer cannot monopolize a dispatch batch. Separate
budgets reserve capacity for established, **cryptographically authenticated** control
traffic, joins, and gameplay only after successful verification. All classes remain capped,
including acknowledgements and keep-alives. A checksum-only endpoint cannot safely assign
trusted priority merely because an attacker guessed a connection id or spoofed an address.

The OS socket queue and pre-verification CPU remain shared. Thus reserved application
capacity is a scheduling objective after receipt and verification, not a guarantee of
delivery under saturation. If verified traffic cannot be separated upstream, report
degraded service; never state that Lua can prevent kernel queue starvation.

Do not invoke a handler merely to measure its cost. Declared admission cost estimates,
payload-size bounds, fan-out limits and concurrency limits are conservative controls; report
actual duration separately. Lua code running on the update thread is not safely preemptible.
Games must keep handlers bounded and use supervised asynchronous services for external work;
moving a blocking call to a worker does not meet the library's non-blocking contract.
External backends require their own quotas, deadlines, circuit breakers, and authentication.

## Overload behavior

An admission controller observes rolling receive/drop rates, verified peer backlog, tick
duration, queue occupancy and optional host signals. Thresholds, cooldowns and budgets are
configured and benchmarked for the deployment; this plan does not invent universal limits.
Use hysteresis and minimum dwell time to avoid rapid mode changes. Manual operator override
is explicit, time-limited, authenticated outside the public UDP endpoint, and observable.

| State | Response |
| --- | --- |
| Normal | Standard bounded per-layer budgets and fair scheduling. |
| Elevated | Lower unauthenticated challenge/join rates and expensive-work concurrency; preserve admitted session budgets where possible. |
| Severe | Shed new joins, nonessential resyncs and bulk transfers first; protect established verified control and game work within their caps. |
| Recovering | Restore limits gradually after sustained healthy signals; clients retry with bounded exponential backoff and jitter. |

Admission/overflow failures return a retryable `busy`/`rate_limited` result only when the
reply is safe for the validated path; otherwise drop silently. A retry delay is bounded and
not a promise that capacity will be available. Never spin in a retry loop, penalize honest
clients for server egress pressure, or use unconditional per-packet logs.

Critical durable requests and prepared cross-slot transactions keep their existing safety
contracts: refuse new admission or report pending/unavailable; do not delete receipts,
drop prepared state, invent aborts, or downgrade durability. Accepted state mutations are
not rolled back because an overload reply was lost.

## Deployment and operations

R012/R013/R090 keep two boundaries explicit. After verification, positive-weight service
and finite reservations provide progress only for the declared feasible workload and
continuing updates; one indivisible callback cannot be preempted. Before verification/
socket receipt, application budgets cannot protect an already full upstream/kernel queue.

Deployment evidence includes legitimate clients sharing prefixes/NATs, actual protected
control verification cost, upstream/host UDP protection and overload loss measurements.
Do not auto-ban addresses or advertise universal availability from a bounded Lua receive
loop. Nested workflow retries share admission/deadline budgets instead of multiplying
load during provider outages.

- Put a UDP-capable DDoS mitigation service, firewall, or network operator in front of
  public servers when the threat warrants it. Verify provider support for this UDP
  protocol, connection migration, source IP preservation, MTU and timeouts. Source addresses
  observed through a proxy must be trusted only over an authenticated integration; otherwise
  cookies and prefix quotas use the actual socket peer address.
- Keep origin addresses private where practical. The required separate server-to-server
  cluster port is private-by-default and must be restricted to authorized networks by
  deployment policy; see [Cluster endpoints](Cluster.md#public-and-private-endpoints).
  Full all-world replication has real bandwidth cost and needs capacity separate from
  public ingress. Separate sockets cannot eliminate shared host CPU/link saturation.
  Never blindly trust an IP header or an unauthenticated proxy claim.
- Configure OS/firewall/socket limits using platform-specific operational guidance. This
  LuaSocket build may not expose socket receive/send buffer-size settings; do not promise
  the library can change kernel buffers or install firewall rules. Upstream and host
  counters are needed to distinguish a quiet endpoint from traffic dropped before Lua.
- Expose bounded, low-cardinality counters for received/dropped packets/bytes, admission
  decisions by stage/reason, budget saturation, active authentication/baseline jobs,
  operation cost/fan-out rejections, and overload mode. No source IP, principal, connection,
  nonce, cookie or request id as a metric label. Sample and rate-limit aggregate logs;
  never log keys, cookies, tokens, raw packets, or payloads.
- Keep metrics/export queues bounded and asynchronous; dropping telemetry increments a
  counter. Support alerting on sustained saturation and a recovery runbook. Do not
  automatically notify providers, modify firewall rules, or block address ranges without
  an explicitly authorized integration and operator policy.

## Verification and rollout

Use an in-memory deterministic network/virtual clock for protocol invariants and a
controlled isolated UDP loopback load harness for real socket behavior. Never direct load
at a third-party system or public service without explicit authorization.

| Acceptance case | Required result |
| --- | --- |
| Random/spoofed sources exceed limiter-table capacity | Fixed memory/entry bounds and bounded work; no connection/session per unvalidated source. |
| Every malformed or unvalidated datagram type | No reply, or one permitted reply with UDP payload bytes no greater than the triggering datagram; global egress cap holds. |
| Cookie tampering, expiry, rotation, address/port change and replay | Invalid/expired cookies rejected; valid retries deduplicated and bounded; no unbounded admission. |
| Flood alongside legitimate clients | At rates within a declared test fixture capacity, verified clients meet measured configured service targets; at overload, drops/degraded health are explicit. Do not claim fairness before the socket. |
| Forged connection id/checksum and address migration | Checksum mode is reported unprotected; authenticated mode rejects invalid tags/replays and validates a new path before routing changes. |
| Malicious authenticated operation, subscription or baseline loop | Hierarchical rate/work/fan-out/concurrency bounds hold; other admitted peers get scheduler turns after verification. |
| Shared NAT and IPv6 prefix bursts | Bounded source state and predictable false-positive behavior; legitimate clients recover after cooldown. |
| Durable/cluster work during overload | No duplicate committed request, lost receipt, lost prepared state, or unsafe membership/fencing downgrade. |
| Saturated logs/exporters and worker failures | Frame work and memory remain bounded; drop/failure counters and health signals remain visible. |
| Unauthorized load-test target | Harness refuses non-loopback targets unless an explicit operator-provided authorization/allowlist is configured. |

Measure packet/byte throughput, CPU time, memory, queue high-water marks, legitimate latency
and acceptance, and recovery time against a published hardware/configuration profile.
Test capacity and thresholds are deployment-specific, not claims about production or ISP
mitigation. Ship cheap ingress bounds with the packet layer, session/operation budgets with
their layers, and optional upstream adapters only after their security contracts are tested.
