# love-statesync

love-statesync is a **server-authoritative state synchronization library** being
built for [LÖVE](https://love2d.org/) games using Lua 5.1 / LuaJIT. A game defines
entities and their state; a server owns and updates those entities, and clients
receive mirrors of the state they are allowed to see.

The library is not a game engine: input, rendering, game rules, and game-specific
entities belong to your game. Worlds are simulation namespaces, not maps; doors,
items, and other interactive environment objects can be entities too.

> **Work in progress:** core utilities, codecs, initial in-memory/UDP datagram transports,
> and parts of logging are implemented and tested. Packet connections, the
> `statesync` facade, `Server`, `Client`, and the entity/world runtime are **not implemented
> yet**. The example below illustrates the planned API and cannot run with the current
> source. See the [roadmap](docs/Roadmap.md) and [test evidence](docs/Testing.md).

## The basic flow

1. Define a game entity with the attributes the server will synchronize.
2. Construct a `Server` with the entity classes it is allowed to create and start it.
3. Spawn an entity in the server's world after startup completes.
4. Construct a separate `Client` and connect it to the server's address.
5. Drive `server:update(dt)` and `client:update(dt)` in their respective processes.
   The client receives an authorized world mirror and uses it for presentation.

The server controls authoritative state. The client does not make server-side
changes by editing its mirror; game input must use declared, authorized
[operations](docs/Operations.md). One standalone server is the intended default;
clustering and other integrations are optional.

## Example: one entity, one server, one client

**Planned API sketch — not runnable yet.** These three game files illustrate the
intended separation, not files included with the library. Server startup and client
connection are asynchronous: an accepted request is not the final result. The host
must keep updating until the returned handle completes.

### Shared entity definition

```lua
-- game/shared/player.lua
local sync = require("statesync")
local T = sync.types

-- A definition is an archetype; the server creates instances in a world.
return sync.EntityClass:new("Player")
    :attribute("name", T.string8, { send = "initial" })
    :attribute("x", T.int32)
    :attribute("y", T.int32)
```

### Server

```lua
-- game/server/main.lua
local sync = require("statesync")
local Player = require("game.shared.player")

-- Game-supplied, vetted admission providers; not bundled by the library.
local admission = require("game.server.admission")

local server = sync.Server:new({
    port = 22122,
    entityClasses = { Player }, -- registered before startup
    admission = admission,
})

local started = server:start()
assert(started.ok, started.error)
local startup = started.value

function love.update(dt)
    server:update(dt)

    if startup then
        local result = startup:result()
        if result then
            assert(result.ok, result.error)
            assert(startup:dispose().ok)
            startup = nil

            local player, reason = server.world:spawn(Player, {
                name = "Ana", x = 120, y = 80,
            })
            assert(player, reason)
            -- Server-side game systems can now update player.x and player.y.
        end
    end
end
```

With no explicit world configuration, the planned server provisions a default world
and an empty basic STI root without loading a map. The game supplies its own
admission providers for protected public networking; see
[security](docs/Security.md) and [admission](docs/DDoSProtection.md).

### Client

```lua
-- game/client/main.lua
local sync = require("statesync")
local Player = require("game.shared.player")
local client = sync.Client:new()

-- Start this client after the server's startup handle succeeds.
local connecting = client:connect("127.0.0.1", 22122)
assert(connecting.ok, connecting.error)
local connection = connecting.value

function love.update(dt)
    client:update(dt)

    if connection then
        local result = connection:result()
        if result then
            assert(result.ok, result.error)
            assert(connection:dispose().ok)
            connection = nil
        end
    end
end

function love.draw()
    -- The world is unavailable until the authorized baseline is installed.
    if client.world then
        for player in client.world:each(Player) do
            love.graphics.print(player.name, player.x, player.y)
        end
    end
end
```

The planned handshake negotiates the server's schema and installs a baseline before
the client can use its world mirror. The game supplies local declarations and handlers
where required; see [client binding](docs/Schema.md#binding-on-the-client) and
[server/client lifecycle](docs/Session.md#server-and-client). For an actual game,
also handle connection failure, shutdown, authentication, and authorization.

## What exists today

The repository currently contains bounded core primitives, codecs and compiled
formats, in-memory and UDP datagram transports, routing-envelope, connected-header,
profiled message/fragment headers, versioned fragment-envelope framing,
numeric bootstrap offers and profile-width/vector/fragment selection
and offer-bound numeric selection validation,
packet-outcome and message associations,
round-trip estimation and retry backoff,
adaptive send-budget, explicit liveness tracking, receive-side
acknowledgement-window, reliable sender/block retention with shared parent IDs, transactional reliable-message receive,
bounded four-mode established delivery, opt-in fragment scheduling, authenticated acknowledged-block progress and receive admission with bounded completion dispatch, timeout checks, optional terminal receive cleanup and a 256-KiB complete-frame limit, and explicit keep-alive sends with host-authenticator send/receive paths,
bounded routing of pre-established connections with explicit receive-drain observations,
bounded connection and handshake state owners with explicit transcript, profile and terminal
state transitions, and a transport-composing established endpoint,
bounded standalone session and world composition owners with peers, fixed ticks, isolated
dispatch, typed entities, checked attributes, snapshot-safe despawn and local operation routing,
systems with server/world phases and generation-fenced removal, behaviours with authority/
presentation contexts, revisioned entity control grants, atomic world mutations, typed event
dispatch, session-state privacy, fixed multi-session groups and a manual-punch coordinator,
immediately available session-state snapshot, confirmed local request and manual-punch
provider-selection methods, and concrete group authenticator construction,
bounded fragment identity tracking and completion lookup, incremental deadline checks and reassembly with pre-ACK validation and optional bounded frame prefixing, packet-level fragment and completion-queue admission coordination, opt-in ordered and reliable-unordered fragment parent claims with identity-checked completion and reserved delivery capacity, and sequenced-filter primitives,
local message, named-type, component, entity-composition, service, operation and event declarations with validated defaults, client-visible component and entity projections, freeze,
per-owner message bindings including opt-in service-operation and event payloads, bounded type-descriptor reconstruction
and standalone message-catalog transfer including optional service/event payload origins and staged remote binding with optional digest verification and required-payload compatibility checks,
and canonical named-stream mapping including standalone catalog transfer,
disabled and bounded local duration tracing, bounded local metrics and history, and structured logging
capture, bounded immediate fan-out with failure fencing, formatters, an asynchronous
memory adapter and a bounded route pump with an optional nonclosing drain. The telemetry
host can drive a borrowed capture and memory-route pump and up to eight borrowed local
metric exporters, including immediate capture and selected or all-local-meter/log flushes;
ordinary log flush is not a metric barrier. Clock retirement fences
observations and supports diagnostic cleanup retry.
Several core, codec and logging owners retain failed cleanup reservations
for retry; failed memory-adapter admission preserves any already-created handle.
These are building blocks, not a working networked game runtime. Consult their feature
documents for supported APIs and lifecycle requirements:

## Demos

Each demo has its own folder, LÖVE entry point, configuration and launcher. The launchers
stage only that demo and the library in a temporary LÖVE application; demo code is not
shared between applications. Run them from the repository root:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File demo\memory\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File demo\threads\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File demo\udp-server\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File demo\udp-client\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File demo\ten-players\server\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File demo\ten-players\clients\run.ps1
```

The memory demo runs a server and client on an isolated `MemoryNetwork`. The threaded
demo uses two LÖVE threads and loopback UDP. The standalone UDP server and client are
separate applications: start the server and then the client in another terminal. Both
UDP examples use port `22122`, so run only one server at a time. These UDP examples
exchange simple demo datagrams rather than state-sync session replication.

The ten-player demo has a separate server and client application. Start the server,
then the clients in another terminal. The client application simulates ten independent
UDP sockets, each with its own mirror; its window shows client 1's view. The server
spawns and moves one authoritative player per client and broadcasts all positions.
This example uses loopback port `22123` and its own simple demo datagrams, not session
replication.

Run every demo's smoke test, including real exchanges between the standalone processes:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\demo-smoke.ps1
```

The memory and threaded launchers also accept `-SmokeTest` independently. The standalone
server and client smoke tests must run together and require their UDP ports to be free.
The original `demo\run.ps1 -Role Threads|Memory|Server|Client` commands remain supported;
without a role the threaded demo runs.

VS Code launch entries are provided for each demo, the threaded smoke test, L3 world/session
selectors and full LÖVE suite.
Use `-Verbose` with `spec\run.ps1` to print individual test names instead of only progress dots:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Spec spec\statesync\world -Verbose
```

The standalone L3 release gate covers authenticated provider interfaces, fixed groups,
session state, operations and receipts, world provisioning, systems, behaviours, control,
atomic mutations, deferred despawn, events and reconnect/time-sync primitives. Real external
providers, NAT topologies and network transport conformance remain support-profile
integrations rather than bundled implementations.

The L3-to-L1 integration matrix runs the world/session/reliability primitives across
conditioned in-memory transports:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1 -Spec spec\statesync\integration\L3L1Integration_spec.lua -Verbose
```

It covers fixed latency and seeded jitter, seeded random loss, duplicate/reorder
conditioning, reliable retry and acknowledgement, partition/resume, full packet/reliable
windows, queue backpressure, idle/progress stalls and bounded RTT retry deadlines.

- [L1 datagram transports](docs/PacketLayer.md#transport): bounded deterministic
  `MemoryNetwork`/`MemoryTransport` endpoints and a nonblocking IPv4 `UdpTransport`.
  UDP requires LuaSocket at runtime; it is loaded lazily. A real IPv4 loopback exchange
  has been tested with LuaSocket. Both can use a shared budget for ownership accounting.
  `NetworkConditioner` adds seeded bounded link simulation, finite scripted loss, duplication,
  delay, early release, upstream errors and post-submission uncertainty, timed loss and delay windows,
  size-dependent loss,
  optional payload-byte pacing,
  and all-peer or peer-specific directional partitions.
  Neither transport provides
  connection framing, reliability, handshake, or peer admission.
- [Core ownership, retryable queues, and rate limits](docs/Buffering.md) and
  [asynchronous completion](docs/NonBlocking.md).
- [Standalone transforms](docs/Transforms.md#implemented-standalone-spatial-transform):
  bounded spatial hierarchies and a no-op value; entity integration remains planned.
- [Codec and compiled formats](docs/Codec.md), including exact constructed-type identity checks,
  bounded array-bound planning, raw byte-slice writes, a bounded local named-composition registry, reusable layout plans and numeric or
  named-boolean flag inputs. Flag reads return numeric masks; flag-free compiled plans
  avoid repeatedly scanning nested declarations for flags.
- [Telemetry](docs/Telemetry.md): a scoped host with optional active memory-route
  logging, bounded multi-meter local history export, local metrics and duration tracing;
  general trace/export barriers, external export and distributed tracing remain planned.
- [Structured logging](docs/Logging.md): the memory-route pump supports bounded flush
  and all-route stop barriers; uncertain delivery has no general recovery. Library-selected
  batch formatting appends records to a caller-owned writer.
- [Current test harness and qualification](docs/Testing.md).

## Documentation index

Feature documents distinguish implemented APIs from plans and acceptance criteria.
Start with the [overview](docs/Overview.md), then follow the area you need:

| Area | Guides |
| --- | --- |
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

The library lives in `src/statesync/`, tests and the LÖVE test host in `spec/`,
documentation in `docs/`, and project checks in `tools/`. The current local test
runner uses LÖVE and Busted:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File spec\run.ps1
python tools\check_docs.py
```

See the [contributor guide](docs/Contributing.md) and
[test setup](docs/Testing.md#harness) for dependencies and platform-specific checks.

## License

[MIT](LICENSE).
