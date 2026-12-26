# love-statesync

**Server-authoritative state synchronization for [LÖVE](https://love2d.org/) games,
written in Lua 5.1 / LuaJIT.**

Define your game's entities and shared state, let servers own authoritative values,
and present that state on clients. love-statesync provides the synchronization building
blocks; your game owns input, rendering, movement and game rules. A world is a simulation
namespace, not a map, and entities can represent players, doors, items or other stateful
objects.

**Start here:** [Simple example](#simple-example) · [Demo showcase](#demo-showcase) ·
[Documentation](#documentation-index) · [Development](#development)

## What exists today

The library is under development. World/session owners and a working
[fixed-owner replica runtime](docs/FixedReplicaRuntime.md) and a partial `statesync`
facade are available; automatic session/cluster replication remains planned.
Library code uses the canonical `statesync.core.Class`, `statesync.Server`, and
`statesync.Client` modules.
Local fixed-group admission stages authenticated members before publishing their peers;
networked group admission remains planned.
Local admission reclaims detached peer slots and fences exhausted identity ranges;
servers cannot kick another server's peers. A configured local authenticator must return
a `Result` as well as deciding its request; malformed returns refuse admission.
Local resume rejects sessions owned by another server, and shutdown closes its sessions.
`Server:new()` can create a local server with an implicit budget and schema. On
`stop()`, it retires the schema it created and its owned budget; borrowed resources
remain the caller's responsibility. If an outstanding schema binding or budget
reservation prevents cleanup, release it and retry `stop()`.
If constructing a local server or client fails, it rolls back acquired resources.
When rollback itself fails, the constructor raises the fenced owner so the caller
can retry `stop()` or `dispose()` respectively. The client also retires its own
in-memory network; a supplied network remains borrowed.
The [baseline staging primitive](docs/Replication.md#staging-a-client-baseline) can
atomically prepare an isolated multi-entity replica store and apply bounded buffered
changes and ordered spawn/despawn records before publication; it is not yet connected to
session or transport replication.
After publication, caller-authorized ordered spawn and despawn updates can be applied
through `Client:applyReplicaSpawn` and `Client:applyReplicaDespawn`; the world remains
read-only and these methods do not authenticate or route messages. `BaselineRecord`
can also encode and apply profile-bound live lifecycle records to its published receiver.
It can also buffer profile-bound encoded state records for bounded catch-up.
Its disposal is retryable if resource cleanup fails.
A standalone profile-bound `StateRecord` codec can encode selected client-visible
changes and apply complete records to a replica store; callers still provide framing,
authentication and packet ticks.
A standalone entity catalog reconstructs client-visible attributes, resolved operation
contracts and stream mappings with input-bounded descriptor admission; it is not a
complete manifest or network negotiation.
Authoritative worlds retain their schema until disposal and reject entity classes from
another schema.
Server-driven ticks capture all world scheduler boundaries before running systems, so
cross-owner registrations take effect on the next tick. Catch-up advances one tick at a
time and retains unrun ticks after a system failure; it does not roll back a failed tick.
Recursive `server:update` calls are rejected while a tick update is active.
`BaselineRecord` encodes one profile-bound entity and stages an authenticated record
into a baseline receiver. `ReplicationBaselineSender` and `ReplicationBaselineReceiver`
can transfer such records over caller-authorized ordered established frames; admission
and authentication remain the caller's responsibility.
A client can explicitly install a completed borrowed baseline with `joinBaseline`;
this local-only operation exposes a read-only world view and performs no network admission.
`BaselineSnapshot` can pin caller-selected entities at one world boundary and encode
their records incrementally, including across writes and despawns. Selected entities
detach composite value aliases and reserve value ownership until retirement. Session
coordination remains unfinished. `BaselineCoordinator` can register caller-authorized
session catch-up views before pinning a snapshot and fence capture on session closure;
detach/resume also invalidates the old view. It does not authenticate sessions or route
packets. Attribute-free entities can participate with a zero-slot change tracker.
`BaselineCoordinatorSystem` can schedule that capture after world ticks for an
admitted local session and optionally enqueue it through a caller-authorized ordered
sender and observe its reliable acknowledgement horizon. With a caller-authorized state
sender it can also schedule changes and process packet outcomes after that horizon.
An optional bounded application-confirmation barrier prevents scheduled state sends
until the caller verifies that the client applied the baseline.
`EstablishedEndpointSystem` can drive a caller-authorized endpoint before world ticks,
using bounded polling and the same guarded clock as delivery. The caller still handles
admission, lifecycle and client-side baseline completion. Change trackers cannot be
disposed while packet outcomes remain.
`EntityViews` provides bounded per-session network identities and keeps them reserved
through ordered despawn acknowledgement. A confirmation-gated baseline system can activate
matching reserved views; lifecycle framing and routing remain caller-owned.
Nullable entity values and explicit native-integer
defaults are preserved through local entity storage. Local operation-request capacity
includes retained receipts, which callers release with `operationRequests:take(id)`.
Server catch-up supplies a fixed tick duration to systems and visits configured worlds
in constructor order. The local control registry reuses revoked slots and preserves
existing grants when replacement fails. Grant permission maps are detached snapshots;
network grant enforcement remains planned.
The low-level connection owner enforces one handshake deadline across request and
challenge response, including late transitions. Its separate handshake state owner
checks the client's echoed challenge, offered protocol range, capabilities and numeric
profile, and accepts identical duplicate selections idempotently. Neither owner
implements or authenticates the bootstrap wire exchange.
After a successful disconnect, the client can reconnect and install a fresh view; failed
cleanup must be retried first. Caller-owned transports remain open across disconnects.
`applyStateRecord` applies caller-authenticated records to that view without exposing its store.
Established connections can retain bounded unreliable-packet outcomes for application
change tracking. `ReplicationStateSender` connects authorized state records to those
outcomes, and `ReplicationStateReceiver` applies authorized frames to an installed client
baseline. It can also queue established state frames into an authorized staging baseline
and switch to the exact subsequently installed view, including state received while
catch-up is running. `ReplicationFanout` can be registered as a world system to mark
caller-authorized recipient trackers from bounded dirty-change snapshots. Session
admission, negotiation, scope selection and automatic view routing remain
unimplemented.
The runnable demos below distinguish local lifecycle examples, transport demonstrations
and library-backed replication. See the [roadmap](docs/Roadmap.md) and
[testing guide](docs/Testing.md) for detailed status and evidence.

## Simple example

Start with [one server, one client and one moving entity](demo/memory/main.lua).
With [LÖVE 11.5](https://love2d.org/) on your `PATH`, run this from the repository root:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File demo\memory\run.ps1
```

![One server, one client and a player moving around the local world.](docs/images/memory.gif)

### The basic flow

1. Define a shared entity class and freeze its schema.
2. Start a server and spawn an entity in its world.
3. Join a client, then drive both owners from the game loop.
4. Update authoritative state and draw the entity.

The following excerpts use the **implemented in-memory demo API**. Budget, schema and
transport construction, error handling and cleanup are shown in the
[complete demo](demo/memory/main.lua), not repeated here. This local example joins the
client to the **same world object**; it does not demonstrate a networked replica.

### Shared entity definition

```lua
local T = require("statesync.codec.WireTypes")

local Player = schema:entityClass("Player")
    :attribute("x", T.float32, { default = 0 })
    :attribute("y", T.float32, { default = 0 })
assert(schema:freeze())
```

### Server

```lua
local Server = require("statesync").Server

local server = Server:new({
    budget = budget, schema = schema, transport = serverTransport,
    port = 22122, tickRate = 30, maximumPeers = 1,
})
assert(server:start().ok)
local session = assert(server:join({ name = "Player" }))
local player = assert(server.world:spawn(Player, { x = 120, y = 80 }))

-- Game code changes authoritative state through checked attributes.
assert(player:set("x", 160))
```

### Client

```lua
local Client = require("statesync").Client

local client = Client:new({
    budget = budget, schema = schema, transport = clientTransport, tickRate = 60,
})
assert(client:connect("client", 22122).ok)
assert(client:join({ name = "Player" }, server.world).ok)

function love.update(dt)
    server:update(dt)
    client:update(dt)
end

function love.draw()
    love.graphics.print("Player", player:get("x"), player:get("y"))
end
```

For independent network mirrors rather than shared local state, try the
[two-server demo](#two-servers-ten-client-controlled-players) and read the
[replica runtime guide](docs/FixedReplicaRuntime.md).

## Demo showcase

Each demo has its own LÖVE entry point and launcher under [demo/](demo/).
The PowerShell launchers stage the demo and library in a temporary application.
UDP demos use loopback only; run examples that share a port separately.

### Two servers, ten client-controlled players

![Ten client-controlled players moving in both server views and independent client mirrors.](docs/images/two-servers.gif)

Two server threads each manage five clients. All movement is calculated by the clients;
servers validate proposals, exchange authoritative snapshots over separate UDP links,
and send all ten players to every client. The window compares both server views and
an independent client mirror from each server.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File demo\two-servers\run.ps1
```

**Controls:** Tab selects a client, Space toggles its autopilot, and WASD/arrows move it
manually. Escape exits.

**Source:** [Client application](demo/two-servers/main.lua) ·
[Server worker](demo/two-servers/server_thread.lua) ·
[Shared model](demo/two-servers/model.lua)

This uses library-backed replication with fixed owners, a public pre-shared schema and
explicitly unprotected loopback endpoints. It is not production cluster admission,
dynamic membership or failover; see [supported scope](docs/FixedReplicaRuntime.md).
Ports: `22331`/`22332` for clients, `22341`/`22342` for server links.

### More demos

The [in-memory example above](#simple-example) is the smallest starting point.
Expand each demo below for a recording and its launch commands.

<details>
<summary>Threaded UDP: separate server/client Lua states in one application</summary>

![A client mirror receiving a moving player from an independent UDP server thread.](docs/images/threads.gif)

The [threaded demo](demo/threads/main.lua) exchanges demo datagrams between two
independent Lua states using loopback port `22122`.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File demo\threads\run.ps1
```

</details>

<details>
<summary>Separate UDP applications: one server and one client</summary>

![The standalone UDP client displaying the server's moving player.](docs/images/udp.gif)

Start the [server](demo/udp-server/main.lua), then the [client](demo/udp-client/main.lua)
in a second terminal. These are separate applications using loopback port `22122`.

```powershell
# Terminal 1
powershell -NoProfile -ExecutionPolicy Bypass -File demo\udp-server\run.ps1
# Terminal 2
powershell -NoProfile -ExecutionPolicy Bypass -File demo\udp-client\run.ps1
```

</details>

<details>
<summary>Ten players: one server and ten independent client mirrors</summary>

![Ten server-controlled players moving in client one's mirror, with all ten clients connected.](docs/images/ten-players.gif)

The [server](demo/ten-players/server/main.lua) moves ten players, while ten independent
[client sockets](demo/ten-players/clients/main.lua) receive their positions.
The client window shows client 1's mirror. Start the server first; this demo uses
loopback port `22123`.

```powershell
# Terminal 1
powershell -NoProfile -ExecutionPolicy Bypass -File demo\ten-players\server\run.ps1
# Terminal 2
powershell -NoProfile -ExecutionPolicy Bypass -File demo\ten-players\clients\run.ps1
```

</details>

The GIFs are four-second recordings of the running demos, not simulated illustrations.

The threaded, separate-application and ten-player examples use simple demo protocols,
not the library's full replication runtime. Use the two-server example to explore the
implemented replica compositions.

VS Code launch configurations are available in [.vscode/launch.json](.vscode/launch.json).
For automated demo checks, including the two-server convergence check, see
[testing](docs/Testing.md#fixed-owner-replica-runtime).

## Documentation index

Start with the [overview](docs/Overview.md). Feature guides label implemented APIs,
planned behavior and acceptance criteria separately.

| Area | Guides |
| --- | --- |
| Getting started | [Overview](docs/Overview.md), [fixed-owner replica runtime](docs/FixedReplicaRuntime.md), [test setup](docs/Testing.md#harness) |
| Architecture | [Layers](docs/Layers.md), [architecture](docs/Architecture.md), [object model](docs/ObjectModel.md), [threading](docs/Threading.md) |
| Game state | [Entities](docs/Entities.md), [behaviours](docs/Behaviours.md), [systems](docs/Systems.md), [worlds](docs/Worlds.md), [entity-backed environments and STI](docs/Maps.md) |
| Interaction | [Operations](docs/Operations.md), [control](docs/Control.md), [events](docs/Events.md), [atomic state](docs/Transactions.md), [durable outcomes](docs/DurableOperations.md) |
| Client and server | [Sessions](docs/Session.md), [session state](docs/SessionState.md), [multiple sessions](docs/MultiSession.md), [replication](docs/Replication.md) |
| Protocol | [Schema](docs/Schema.md), [codec](docs/Codec.md), [packet layer](docs/PacketLayer.md), [buffering](docs/Buffering.md), [non-blocking execution](docs/NonBlocking.md), [manual UDP punching](docs/NatTraversal.md) |
| Spatial and content | [Transforms](docs/Transforms.md), [physics](docs/Physics.md), [assets](docs/Assets.md), [file transfer](docs/FileTransfer.md) |
| Operations and safety | [Security](docs/Security.md), [DDoS protection](docs/DDoSProtection.md), [resilience](docs/Resilience.md), [performance](docs/Performance.md), [logging](docs/Logging.md), [telemetry](docs/Telemetry.md), [Prometheus](docs/Prometheus.md) |
| Clustering | [Cluster overview](docs/Cluster.md), [membership](docs/ClusterMembership.md), [failover](docs/ClusterFailover.md), [loss and recovery](docs/ClusterRecovery.md), [load balancing](docs/LoadBalancing.md), [cross-slot transactions](docs/ClusterTransactions.md), [Kubernetes](docs/KubernetesCluster.md) |
| Project | [Roadmap](docs/Roadmap.md), [testing](docs/Testing.md), [contributor guide](docs/Contributing.md), [200-item audit](IMPROVEMENT_AUDIT.md), [100-risk resolutions](docs/RiskResolutionPlan.md) |

## Development

The library lives in [src/statesync/](src/statesync/), demos in [demo/](demo/),
tests and their LÖVE host in [spec/](spec/), and guides in [docs/](docs/).

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File spec\demo-smoke.ps1
python tools\check_docs.py
```

See the [contributor guide](docs/Contributing.md) and [testing guide](docs/Testing.md)
for dependencies, focused selectors and verification requirements.

## License

[MIT](LICENSE).
