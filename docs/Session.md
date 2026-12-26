# Session

> **Status: local primitives and composition roots implemented; network session runtime
> incomplete.** Bounded `Peer`, `Session`, `Dispatcher`, `TickClock`, `Server`, and
> `Client` owners exist, along with local admission, session state and dispatch primitives.
> Manifest negotiation, real network session exchange and the full standalone acceptance
> gates remain open. Names in the examples (`Player`, `Chat`) are demo code.

Local server admission compacts detached peers before reusing capacity, assigns fresh
bounded peer and session IDs, and refuses a group when its entire ID range is unavailable.
`Server:kick` accepts only a peer owned by that server. A configured single-session
authenticator must return a `Result`; accepting the request with a malformed return
does not admit a peer. Local resume accepts only a session belonging to the server;
shutdown closes its admitted sessions and their reconnect state.

The API and examples below describe the target session runtime unless explicitly marked
as local. The current facade and its available exports are listed in
[Schema](Schema.md#definitions-and-bindings).

The session layer turns connections into participants. It negotiates the schema, gives each
remote participant an identity that can outlive its connection, runs the fixed tick, keeps
clocks aligned, dispatches messages to handlers, and handles reconnecting and redirects.

`Server` and `Client` are the composition roots that most games use. They combine this layer
with worlds and replication; see [Architecture](Architecture.md#runtime-object-graph). A
`Server` is standalone by default. Clustering, file transfer, and prediction are added by
options and are otherwise not loaded.
One session per client connection remains the default. An explicitly configured
[group authenticator](MultiSession.md) can authorize a fixed group of independent
sessions over one connection.

### Local constructor cleanup

The current local `Server` and `Client` roots release resources acquired by a
failed constructor. If that rollback fails, construction raises the fenced
root object instead of a string: catch it with `pcall`, resolve the cleanup
failure, and retry `server:stop()` or `client:dispose()`. A failed local world
constructor similarly raises its fenced `World` when cleanup must be retried.
These guarantees do not undo mutations to borrowed objects, such as freezing a
supplied schema. A client disposes an implicitly created memory network, but
never disposes a network supplied by the caller.

## Components

```text
+--------------------------- SessionServer ---------------------------+
|                                                                     |
|  Endpoint (connection layer)                                        |
|     | connectRequest(hello)                                         |
|     v                                                               |
|  Negotiation ---- Authenticator (user subclass)                     |
|     |   accept / reject, manifest transfer, Ready                   |
|     v                                                               |
|  Session table --- sessionId, resumeToken, identity, owned state    |
|     |                                                               |
|     +-- Peer ----- current Connection, state, violations, stats     |
|                                                                     |
|  Dispatcher ------ message id -> codec -> service or operation      |
|  TickClock ------- fixed step accumulator, tick counter             |
|  TimeSync -------- answers pings with the server tick and time      |
+---------------------------------------------------------------------+

+--------------------------- SessionClient ---------------------------+
|  Endpoint -> one Connection                                         |
|  Negotiation ---- schema cache, manifest download, Binder, Ready    |
|  Reconnect ------ backoff, resume token, redirect tickets           |
|  TimeSync ------- clock offset estimate, render tick                |
|  Dispatcher                                                         |
+---------------------------------------------------------------------+
```

## Server and client

```lua
local sync = require("statesync")

-- Demo authentication strategy and observer classes.
local GameAuthenticator = sync.Class.define("GameAuthenticator", sync.Authenticator)
function GameAuthenticator:authenticate(request)
    return request:accept({ name = request.credentials })
end

local PeerJoinedListener = sync.Class.define("PeerJoinedListener", sync.EventListener)
function PeerJoinedListener:onEvent(peer)
    peer.world:spawn(Player, { name = peer.identity.name }, { owner = peer })
end

-- server
local server = sync.Server:new({
    port = 22122,
    admission = {
        cookieAuthenticator = hostCookieAuthenticator, -- host-supplied vetted provider
        secureRandom = hostSecureRandom,
    },
    tickRate = 30,            -- simulation steps per second
    sendRate = 20,            -- state updates per second, per peer
    maxPeers = 64,
    entityClasses = { Player }, -- construction registry; default STI root is added by preset
    authenticator = GameAuthenticator:new(),
})

server.events:on("peerJoined", PeerJoinedListener:new({ server = server }))

local started = server:start()
assert(started.ok, started.error)
-- started.value is a lifecycle handle; accepted does not mean listening.
-- Inspect its status/result or register a CompletionObserver.

function love.update(dt)
    server:update(dt)
end
```

```lua
-- client
local client = sync.Client:new()

local connecting = client:connect("127.0.0.1", 22122, { credentials = "Ana" })
assert(connecting.ok, connecting.error)

function love.update(dt)
    client:update(dt)
end
```

Constructors accept options, and equivalent setters/getters are available where documented:

```lua
local server = sync.Server:new({
    admission = { cookieAuthenticator = hostCookieAuthenticator, secureRandom = hostSecureRandom },
})
server:setPort(22122)                 -- fluent configuration before start
assert(server:getPort() == 22122)     -- configured client-facing port
```

`setPort` validates the same value as the constructor option and returns `server` for
chaining. It does not bind a socket; an invalid value or a change after start is admitted
raises a configuration error.
`getPort` returns the configured value, not an inferred advertised address. A constructor
or setter never silently starts networking. Runtime actions such as `start`, `connect`,
cluster join and world transfer retain their documented result/handle contracts.

### Server API

| Member | Description |
| --- | --- |
| `sync.Server:new(options?)` | Creates a server. Nothing is bound until `start`. |
| `entityClasses`, `schema` options | Capture entity definitions at construction; explicit lists are the complete mapped-class allowlist. See [World configuration](Worlds.md#construction-time-world-configuration). |
| `worlds`, `defaultWorld` options | Declare every initial world and its extensible STI root class at construction; omission provisions one default world with `BasicStiWorldEntity`, without loading content. |
| `stiImporter` option | Optionally inject a compatible importer for explicitly configured per-world startup content; no required source may silently fall back to an empty root. See [STI provisioning](Maps.md#extension-example). |
| `systems` option; `addSystem(system)`, `removeSystem(handle)` | Configure/manage distinct server-wide `ServerSystem` instances. Run once per fixed tick around configured world ticks; see [Systems](Systems.md). |
| World configuration `behaviourServices` | Bounded borrowed game-class dependencies for that world's local behaviour bindings; captured separately from immutable attachment configuration, never sent to clients. See [Behaviours](Behaviours.md). |
| `name` option | Optional immutable monitoring name. A configured Prometheus host validates active-name uniqueness and generates a name if absent; see [Prometheus](Prometheus.md#identity-and-lifecycle). |
| `port` option | Client-facing UDP port, not a cluster link port. Advertise a reachable client endpoint separately for redirects. |
| `setPort(port)`, `getPort()` | Set before start and inspect the configured client port. Setter returns the server; changes after start admission are rejected. |
| `start()` | Initiate bounded schema compilation, configured world/root/system provisioning and transport bind; return an admission `Result` containing a lifecycle handle. Required provisioning must finish before gameplay admission/start success. Drive `update` until the handle succeeds; a later failure is explicit. With an explicitly configured cross-state metrics bridge, unresolved admission reports `metrics_registration_pending` without binding; see [Prometheus](Prometheus.md#host-and-instance-api). |
| `punch` option / `server.punch` | Set `punch = true` for the optional controller, or supply an instance; use `server.punch:openFor(host, port)` with a game-authorized client candidate. See [Manual UDP hole punching](NatTraversal.md). |
| `attachPunchController(controller)`, `detachPunchController()` | Explicitly attach/detach a controller, including on a running server; return a `Result` without changing ordinary socket ownership. |
| `update(dt)` | Advances startup, receives, dispatches, ticks, replicates and drains within budgets. The only place time advances. Continue updates during startup and shutdown. |
| `stop(reason?, options?)` | Initiate draining and return an admission `Result` containing a lifecycle handle; completion reports whether clients, cluster leave and configured checkpoint requirements were resolved. Options: `drain`, `redirect`. See [Resilience](Resilience.md#graceful-shutdown). |
| `world` | The default authoritative world. |
| `worlds` | Constructor-configured world registry, designated-root lookup and entity transfer API; no runtime undeclared world creation. See [Worlds](Worlds.md). |
| `joinWorldPolicy` option; `setJoinWorldPolicy(policy)`, `getJoinWorldPolicy()` | Choose or swap the `JoinWorldPolicy` for new sessions; default to `server.world`. Existing requests keep their original policy. See [Initial join world](Worlds.md#initial-join-world). |
| `sessionStateClass`, `sessionStateInitializer` options | Optionally enable game-defined per-session attributes and asynchronous initialization; see [Session state](SessionState.md). |
| `authenticator` option | Configure the existing `Authenticator` for one session or a `GroupAuthenticator` subclass for all-or-nothing groups; see [Multiple sessions](MultiSession.md). |
| `peers()` | Iterates joined peers. |
| `service(definition)` | Returns the bound service. |
| `kick(peer, reason)` | Ends a session; on a shared connection its siblings continue. The connection closes when no sessions remain. |
| `redirect(peer, address, ticket)` | Redirects a single-session connection. Grouped connections reject individual redirects unless a separately specified group-capable mechanism exists. |
| `files` | File transfer, when enabled; see [File transfer](FileTransfer.md) |
| `health()` | Status (`ok`, `degraded`, `overloaded`, `draining`, `fenced`) and reasons; see [Resilience](Resilience.md#health) |
| `journal()` | Recent significant events with reasons; see [Resilience](Resilience.md#event-journal) |
| `admission` option | Protected public admission uses a host-supplied MAC and secure randomness; see [DDoS protection](DDoSProtection.md#configuration-and-inspection). |
| `requests:status(key)` | Authorized durable outcome lookup, when durability is enabled; see [Durable operations](DurableOperations.md). |
| `events:listen(type, listener, options?)`, `events:publish(type, values, options?)` | Typed event API alongside lifecycle `on`, using `EventListener` instances; no entity is needed. See [Events](Events.md). |
| `checkpoint()` | Initiates a checkpoint with an admission result and completion handle, when a compatible store is configured; see [Resilience](Resilience.md#checkpoints-and-warm-restart) |
| `joinCluster(options)`, `leaveCluster()`, `cluster` | Optional clustering; see [Cluster](Cluster.md#api-summary) |
| `events` | `peerConnecting`, `peerJoined`, `peerDetached`, `peerResumed`, `peerLeft`, `error`, `tick`, `loadLevel` |
| `stats()` | Aggregate counters; see [Telemetry](Telemetry.md) |

### Client API

| Member | Description |
| --- | --- |
| `sync.Client:new(options?)` | Creates a client. |
| `behaviourServices` option | Borrowed local game-class dependencies injected into authorized presentation views; views/activations remain session-specific even if a multi-session client deliberately shares provider objects. Never populated from server code/content. See [Behaviours](Behaviours.md#context-and-dependency-injection). |
| `name` option | Optional immutable local monitoring name. An enabled host validates uniqueness among client instances and generates a name if absent; it is not an account identifier. |
| `punch` option / `client.punch` | Set `punch = true` or attach a controller to enable optional game-coordinated UDP punching; see [Manual UDP hole punching](NatTraversal.md#planned-api). |
| `attachPunchController(controller)`, `detachPunchController()` | Explicitly attach/detach the optional controller and return a `Result`; never replace a live connection socket. |
| `connect(host, port, options?)` | Begins connecting and returns an admission `Result` containing a completion handle; success starts the attempt, not a joined session. Options include legacy `credentials`, `ticket`, or an explicit group `sessions` list; `punch = true` uses the attached controller. Hostnames require a configured async resolver, and unresolved cross-state metrics admission reports `metrics_registration_pending`. See [Multiple sessions](MultiSession.md). |
| `sessions` | Collection of admitted local-session handles; each has its own world, state, service bindings and session-scoped events. |
| `update(dt)` | Receives, applies state, advances the render clock, flushes; also drives explicitly requested punch/observer work while idle. |
| `disconnect(reason?)` | Leaves and disables automatic reconnect. |
| `resync()` | Asks for a new baseline without reconnecting; also triggered automatically by the state audit. See [Resilience](Resilience.md#state-audit-and-resync). |
| `events:listen`, `events:subscribe`, `events:publish` | Typed event listeners, authorized subscriptions/replay, and permitted client publications; independent of entities. See [Events](Events.md). |
| `endpoints()` | The addresses the client will try: the one it was given, plus fallback endpoints sent by a clustered server |
| `world` | Single-session alias for its active world mirror; `nil` before baseline installation or while a committed switch synchronizes. Multi-session access fails with `ambiguous_session`. |
| `sessionState`, `sessionStates` | Own read-only session-state view and visible session-view collection, when configured. Independent of `world`; see [Session state](SessionState.md). |
| `worldTransitionPolicy` option; `worldTransition()` | Configure the headless transition intent and inspect the latest progress snapshot. Default clears old mirrors; see [World transitions](Worlds.md#headless-transition-policies-and-progress). |
| `service(definition)` | Returns the bound service. |
| `state()` | `"idle"`, `"connecting"`, `"negotiating"`, `"downloading"`, `"joining"`, `"joined"`, `"reconnecting"` |
| `health()` | Local status and bounded reasons, including connection progress and known degradation; see [Resilience](Resilience.md#health). |
| `stats()` | Local traffic, RTT and queue statistics; an enabled connection-detail exporter may also provide a local monitoring pseudonym and tracking status. |
| `files` | File transfer, when enabled; see [File transfer](FileTransfer.md) |
| `bindReport()` | What the binder could and could not map; see [Schema](Schema.md#binding-on-the-client) |
| `serverTick()`, `renderTick()` | Estimated server tick and the tick being presented |
| `viewportProvider` option | Game-supplied `ViewportProvider` subclass maps cameras to world bounds for default [viewport-aware rates](Replication.md#viewport-aware-attribute-rates); without it, an unknown camera uses normal rates. |
| `events` | `connected`, `joined`, `reconnecting`, `resumed`, `redirected`, `disconnected`, `worldTransitionStarted`, `worldTransitionProgress`, `worldTransitionFinished`, `sessionStateChanged`, `error` |

Session-specific client APIs above are aliases only when the connection has one session;
multi-session callers use `client.sessions` handles and receive an explicit
`ambiguous_session` for unqualified access. Connection-level APIs stay shared; see
[Routing and compatibility](MultiSession.md#routing-isolation-and-compatibility).
`maxPeers` counts active sessions, `maxSessions` includes retained detached sessions, and
`maxConnections` bounds transport connections independently.

## Peers and sessions

- A **connection** is a network path. It ends when packets stop.
- A **session** is an identity: a session id, a resume token, the authenticated identity, and
  whatever the game attached (owned entities, service state). It ends when the peer leaves,
  is kicked, or stays detached longer than `sessionTimeout`.
- A **peer** is the session layer's handle for a session and its current connection.
- A connection normally has one session. An authorized fixed group may share one
  connection; each peer remains independently scoped and the group authenticates
  atomically. See [Multiple sessions](MultiSession.md).
- An optional game-defined `SessionStateClass` supplies authoritative attributes in
  `peer.state` and audience-filtered client views independently of worlds. Defaults are
  owner-only; see [Session state](SessionState.md).
- A session can receive independently revocable grants for multiple entities in its active
  world. The server remains authoritative; ownership does not confer control. Detach
  closes the local admission gate and starts a manager suspension barrier; resume requires
  revalidation and fresh revisions. See [Entity control](Control.md).
- A server-side `JoinWorldPolicy` assigns each new authenticated session's initial world;
  the default is `server.world`. When enabled, verify applicable server-wide and selected
  world [required assets](Assets.md) before the initial baseline. The join completes only
  after the client installs and acknowledges that filtered baseline. `peer.world` is `nil` until assignment and
  entity inputs are rejected until joining completes. Resume, detached-session identity
  adoption and redirect retain an already assigned world; see
  [Initial join world](Worlds.md#initial-join-world).
- Each assigned session has one active world and a monotonic switch epoch. World transitions
  reject stale inputs and install an authorized destination baseline before client
  presentation is ready; see [Worlds](Worlds.md#client-world-switching-and-isolation).
- Every new connection, including resume and redirect, negotiates its complete wire profile,
  semantic maxima and required security before manifest binding. A session or cached schema
  never carries old connection sequence state or framing into the new one; see
  [Packet layer](PacketLayer.md#negotiated-wire-profile).
- Viewport reports are per-session, untrusted scheduling hints for the current
  active-world epoch. Resume, redirect and world switches require fresh reports; until then
  replication uses normal rates. See [Replication](Replication.md#viewport-aware-attribute-rates).
- Redirect and fallback messages carry only configured client-facing endpoints. Never expose
  private zone links or substitute the server-to-server UDP port for the client port.

```text
                 Accept           manifest bound          baseline done
  +------------+      +-------------+        +-----------+       +-----------+
  | connecting +----->| negotiating +------->|  joining  +------>|  joined   |
  +-----+------+      +------+------+        +-----+-----+       +--+-----+--+
        |                    |                     |                |     ^
        | reject             | bind failed         | connection     |     | resumed
        | timeout            | (strict)            | lost           |     |
        v                    v                     v                v     |
  +-------------------------------------+    +------------------------+   |
  |                left                 |<---+        detached        +---+
  +-------------------------------------+    +------------------------+
                                  sessionTimeout, leave, or kick
```

### Ownership policy

When a peer detaches, each entity it owns follows the class's `whenOwnerDetached` policy:
`"keep"` (default; the entity stays and waits), `"freeze"` (kept, marked dormant), or
`"despawn"`. When the session finally ends, owned entities are despawned unless the game
handles `peerLeft` and reassigns them first.

## Reconnecting

Identity adoption requires a game-verified, normalized stable principal/identityKey
(R082). Commit rechecks that authentication is still live/one-shot and session authority
still matches; cancelled/deadline-expired completions cannot adopt or replace a session.
Address, session slot and client labels are never identity proof. Conformance covers
concurrent login, account linking and the configured replace/reject policy.

Detached sessions and suspended exclusive grants retain accounted per-principal/global
capacity (R085). Expose retention/suspension blockers to authorized inspection; replacement
control waits for authoritative barriers or effective fencing, not local expiry alone.
Serving-zone recovery restores session identity, world/switch epoch, state and credential
rotation separately from entity absorption, including sessions owning no entities (R069).

Reconnection reuses the join path instead of adding a second protocol.

```text
   Client                                                     Server
     |                                                           |
     |  connection times out                 connection times out|
     |  state = reconnecting                 peer = detached     |
     |  mirrors kept, marked stale           session kept        |
     |                                                           |
     |-- handshake, hello(resumeToken, cachedSchemaHash) ------->|
     |                                                           |  token valid,
     |<-- accept(sessionId, new resumeToken, same schemaHash) ---|  session rebound
     |                                                           |
     |   manifest transfer skipped                               |
     |   revalidate required assets for the retained world       |
     |-- Ready ------------------------------------------------->|
     |<== Baseline for the current scope ========================|
     |                                                           |
     |   reconcile mirrors with the baseline:                    |
     |     same net id and generation -> update in place         |
     |     missing from baseline      -> despawn("reset")        |
     |     new in baseline            -> spawn                   |
     |<-- Joined(tick) ------------------------------------------|
     |   event: resumed                      event: peerResumed  |
```

| Aspect | Design |
| --- | --- |
| Retry | The client retries with exponential backoff and jitter until `reconnectTimeout`, then emits `disconnected(reason, false)`. |
| Token | Resume tokens are random, single-use, and rotated on every accept. A token presented from a new address is accepted: the session, not the address, is the identity. |
| State | World and configured session-state views are rebuilt from authorized snapshots. No attempt is made to replay missed deltas; missing authoritative session state fails recovery explicitly. |
| Operations | Calls made for a detached peer follow each operation's `whenDetached` setting; see [Operations](Operations.md#guarantees). |
| Address change | NAT rebinding/network switch requires a fresh challenge before changing paths. A valid connection id is not packet authentication; spoof-resistant migration requires keyed packet authentication. |
| Expiry | After `sessionTimeout` the session ends and the token is void. A later attempt is a new join. |
| Server restart | With checkpoints, the resume token is a ticket signed with a secret that survives restarts, so a restarted server accepts it and finds the session's entities by owner id; see [Resilience](Resilience.md#checkpoints-and-warm-restart). |
| Durable requests | Their admitted principal/namespace/key survives session changes. Restore the optional client pending store, then query/retry the same keys; timeout or a missing reply is `pending`/`unknown`, not proof of failure. |
| Typed events | Local listeners survive reconnect; subscriptions are reauthorized once. Durable replay uses a processing cursor independently of the world baseline; report retention gaps. |
| Another server | For a single-session connection, a separately provisioned cluster ticket signer supports resume on another zone. Multi-session group recovery across servers requires additional group-capable support; otherwise fail explicitly. See [Cluster failover](ClusterFailover.md#clients-of-the-failed-zone). |
| Local stall | Compensate ordinary connection deadlines locally; the remote peer can still expire the session. Never extend ownership leases, and revalidate current cluster grants before queued application work. See [Resilience](Resilience.md#stall-tolerance). |

## Redirect

A server can hand a joined peer on a single-session connection to another server:

1. The server issues a **ticket**: a short-lived signed blob naming the session and target.
2. `Redirect(address, ticket)` is sent on the control stream; the connection then closes with
   reason `redirect`.
3. The client connects to the new address with the ticket in `hello`. The target verifies it
   with the separately provisioned ticket verifier and accepts without calling the game's
   authenticator again.

This is the mechanism zones use to move players in an optional cluster; see
[Cluster](Cluster.md#moving-clients). A standalone server can use it too, for example to send
players from a lobby server to a match server. Multi-session connections reject individual
redirects until a separately specified group-capable transfer is supported; see
[Multiple sessions](MultiSession.md#protocol-and-lifecycle).

## Ticks and time

```text
   server:update(dt)
        |
        v
   TickClock.accumulator += dt
        |
        +--> while accumulator >= step and steps < maxStepsPerUpdate:
        |        tick = tick + 1
        |        world:update(step)
        |        accumulator -= step
        |
        +--> if sendTimer elapsed: replicate and flush
```

- **The server tick is the timeline.** Every state update and every operation carries the
  tick it was produced in.
- **Tick rate and send rate are separate.** A server may simulate at 60 Hz and send at 20 Hz.
- **Catch-up is bounded.** If a frame is long, at most `maxStepsPerUpdate` ticks run and the
  remainder is dropped and counted, so a slow frame cannot cause a spiral.
- **Timer domains are explicit.** Remaining-tick gameplay timers pause with simulation;
  session/authentication/queue/lease deadlines use guarded monotonic elapsed time (R017).
  Dropped simulation time never extends a lease or silently becomes extra gameplay ticks.
- **Clock synchronization.** The client sends timestamped pings on the control stream. From
  the replies it keeps the sample with the lowest round-trip time in a window and estimates
  the offset to the server clock. The estimate is slewed, never stepped, so presentation time
  does not jump.
- **Render tick.** `renderTick = estimatedServerTick - interpolationDelay`. The delay starts
  at two send intervals and adapts to measured jitter; see
  [Replication](Replication.md#interpolation).

## Dispatch

The dispatcher owns one table from message id to a bound entry: codec, target kind (control,
service, entity operation, replication), and handler. For each released message it decodes,
validates, and calls. It is the single boundary where:

- malformed input becomes a counted violation instead of an error;
- handler errors are caught and reported, without affecting the rest of the packet or the
  tick;
- a trace span is opened for traced operations.

Systems, lifecycle hooks, and event listeners are isolated the same way; see
[Resilience](Resilience.md#error-isolation).

## Deadlines and failure handling

Every stage of a peer's life has a deadline, and every way of failing has a defined outcome.

| Situation | Behavior |
| --- | --- |
| A peer stalls in `negotiating`, `downloading`, or `joining` | Each stage has its own deadline on both sides. A server frees the slot of a peer that does not finish; a client retries from the start. |
| Authentication needs a slow external check | `authenticate` may answer later: `request:defer()` returns at once and the game calls `accept` or `reject` when its check completes. A deferred request that is not answered within its deadline is rejected. The update loop is never blocked. |
| `authenticate` raises | The request is rejected with `auth` and the error is reported. |
| The same player connects again without a resume token (the client crashed) | If `authenticate` returns an `identityKey` that matches a detached session, the new connection adopts that session and its entities instead of creating a second one. If the old session is still connected, the game chooses: `replace` (default) or `reject`. |
| A rejection is final | Reasons are classified. `version`, `banned`, `auth`, and a strict bind failure stop automatic reconnection and are reported with `willRetry = false`. `full`, `busy`, `shutdown`, and timeouts are retried with backoff. |
| The server is reachable but frozen | The client watches the server tick. If it stops advancing for `progressTimeout` while packets still arrive, the client treats the link as lost and reconnects or tries its fallback endpoints. |
| The client itself was suspended (a hidden window, a paused device) | On the first update afterwards it discards old interpolation samples, and if the session was lost meanwhile it resumes automatically. |
| A redirect points somewhere unreachable | The client returns to the server that sent it, which still honors the session until the ticket expires. Redirects are limited in number so two servers cannot bounce a client forever. |
| A reconnect storm after a restart | Clients back off with jitter. The server admits joins at a bounded rate and answers the rest with `busy`. |
| Sessions outnumber slots | Detached sessions keep their place within `maxSessions`, which is separate from `maxPeers`, so a returning player is not locked out by newcomers. |
| The bind report has missing handlers in `strict` mode | The client leaves cleanly with nothing half-bound. |

## Listen servers and bots

A listen server is a `Server` and a `Client` in one Lua state joined by `MemoryTransport`.
They share class definitions and use separate bindings, so the same code paths run as on a
dedicated server; see [Operations](Operations.md#how-one-name-is-both-stub-and-handler).
In-process bots are additional clients on the same memory network.

## Configuration

| Option | Default | Side |
| --- | --- | --- |
| `name` | none; an enabled scrape host generates a role-scoped monitoring name | both |
| `tickRate` | 30 | server |
| `sendRate` | 20 | server |
| `maxStepsPerUpdate` | 5 | both |
| `maxPeers` | 32 | server |
| `maxConnections` | `maxPeers` | server |
| `maxSessions` | `maxPeers` plus a reserve for detached sessions | server |
| `joinDeadline` | 20 s from accept to joined, excluding required downloads | both |
| `joinRate` | 10 joins per second | server |
| `sessionTimeout` | 30 s | server |
| `reconnectTimeout` | 30 s | client |
| `bindMode` | `"strict"`; explicit `"lenient"` is development-only | client |
| `checkpoint` | none (`{ store, interval, keep }` to enable) | server |
| `cluster` | none (standalone) | server |
| `overload` | enabled, thresholds from the tick budget | server |
| `auditRate` | a few entities per second per peer | server |
| `schema` | default schema | both |
| `sessionStateClass` | none | server |
| `sessionStateInitializer` | none | server |
| `authenticator` | accept-all single-session authenticator | server |
| `maxLocalSessionsPerConnection` | 1 | server |
| `transport` | `UdpTransport` | both |
| `clock`, `hasher`, `compressor`, `sealer`, `telemetry` | platform defaults | both |
