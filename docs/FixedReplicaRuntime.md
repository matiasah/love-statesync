# Fixed-owner replica runtime

## Overview

`statesync.ReplicaServer` and `statesync.ReplicaClient` provide an executable, bounded
**unprotected IPv4-loopback development profile**. Independent servers own disjoint
entity-id ranges, receive validated client-calculated attribute proposals, exchange their
authoritative snapshots over separate sockets, and send every authority's state to their
local clients. Remote replicas are read-only and never run authority behaviours.

This is library code, used unchanged by the [two-server demo](../demo/two-servers).
It is a deliberately narrower supported profile than the target architecture in
[Replication](Replication.md) and [Cluster](Cluster.md), not a claim that all L4/L5
features are implemented.

### Supported contract

- One pre-shared frozen entity class with **public (`audience = "all"`) attributes**.
  Other audiences are rejected at construction, not leaked or silently widened.
- One explicit world incarnation and up to eight disjoint fixed authority ranges.
  Network ids are integers from 1 through 256. At most 32 pre-established clients
  are assigned to a server, each controlling one explicitly assigned live entity.
- All sockets are already bound to `127.0.0.1`. Every peer address is explicitly
  configured. `unprotectedDevelopment = true` is mandatory. Routing addresses are
  **not authentication**; another local process can spoof/inject UDP traffic.
  The profile must not be used for remote/public or hostile deployments.
- Server client traffic and server-to-server traffic use different ports and handlers.
  Each server link accepts only its configured authority's snapshots.
- Client proposals are complete typed snapshots, but only the server's explicit
  `writeAttributes` allowlist can modify authoritative state. A class-based
  `ClientWritePolicy` validates each proposal before a checked atomic mutation.
  The game, not either runtime, calculates movement.
- Complete snapshots fit in one bounded datagram (at most 1200 bytes). Construction
  checks the worst-case schema/range size. Oversized configurations fail explicitly.
  Complete decoded state is staged under the supplied budget before replacing the
  previous snapshot. Late, duplicate, malformed, incompatible-schema, wrong-world
  and wrong-authority snapshots do not change installed state.
- Every source uses strictly increasing uint32 snapshot sequences within its epoch.
  Generations fence id reuse within a stream. Fixed runtime controller assignments use
  generation 1 and do not support reusing a retired assignment.
- Packet loss is repaired by the next complete snapshot, including membership removal.
  There is no packet-ACK interpretation as commit and no timestamp merge between owners.
  A server forwards another owner's accepted frame unchanged; it does not re-author it.

This profile does **not** implement dynamic admission, schema negotiation, session resume,
timeouts/expiry, world switching, interest management, delta bandwidth optimization,
interpolation, durable replication, backup eligibility, failover, ownership transfer or
consensus. When an owner stops sending, its last snapshot remains readable; it is not
proof that the owner is alive. Restart **the whole fixed topology**, with a fresh shared
epoch and newly constructed runtimes; reusing an epoch/sequence space while other runtimes
remain alive is unsupported. Public networking needs the separately specified vetted
authentication/admission integrations.

## API

### `StaticTopology:new(authorities)`

Each entry is `{ id, firstId, lastId }`. Duplicate authority ids and overlapping ranges
fail configuration. `:owner(entityId)` returns the assigned authority.

### `ReplicaServer:new(options)`

Required options:

| Option | Meaning |
| --- | --- |
| `budget`, `world`, `entityClass` | Borrowed bounded accounting, authoritative world and frozen class. |
| `topology`, `authority`, `epoch` | Shared assignments, local authority id and common world incarnation. |
| `clients` | `{ id, address, entity }` entries binding each local controller to a live entity. |
| `links` | `{ authority, address }` entries for every other configured server's replication port. |
| `clientTransport`, `linkTransport` | Borrowed, separately bound loopback transports. |
| `writeAttributes`, `writePolicy` | Explicit attribute-name allowlist and `ClientWritePolicy` subclass instance. |
| `unprotectedDevelopment` | Must explicitly be `true`. |

Methods:

- `update(now, maximum)` polls at most `maximum` datagrams per endpoint. Local resource
  exhaustion is returned as a failure, not counted as invalid peer input. `now` is
  nondecreasing active time; `maximum` is 1 through 256.
- `publish()` captures local live entities and sends the current snapshots to the
  configured links and clients. The game controls cadence. Transport refusals are returned,
  not converted into success.
- `get(id, attribute)` reads local authority or a copied remote replica value.
- `getStats()` returns accepted proposals, rejected datagrams and installed remote snapshots.
- `dispose()` releases owned framing and replica resources, **not** borrowed worlds,
  schemas, policies, budgets or sockets.

Game policy subclasses implement `accept(entity, proposedValues, elapsed)` and return
`true` only for an allowed proposal. `elapsed` is server time since the peer's previous
accepted write. The policy is trusted game code: it must not mutate authoritative state.
Policy exceptions propagate to the host rather than being hidden as invalid network input;
no authoritative writes are staged before policy acceptance.

### `ReplicaClient:new(options)`

Required options are `budget`, `transport`, `server` (the managing server's client
endpoint), `topology`, `epoch`, `id`, `entity` (game-owned local proposal state), and
`unprotectedDevelopment = true`.

- Game code changes its local proposal entity; `send()` publishes its current proposal.
- `update(maximum)` polls bounded snapshots without simulating movement.
- `get(id, attribute)` reads installed replicas, not unvalidated local proposals.
- `getStats()` returns installed snapshots and rejected/stale datagrams.
- `dispose()` releases the client's owned resources, not its borrowed proposal entity.

### `SnapshotStream`

The reusable replication primitive depends on schema/world/codec, **not transport or
cluster modules**. It accepts a frozen public `entityClass`, budget, `epoch`, `authority`,
`firstId`, `lastId` and optional `maximumBytes`.

- `capture(rows, sequence)` encodes sorted `{ id, generation, entity }` rows, including
  empty membership.
- `receive(bytes)` validates and installs a complete frame after the caller has checked
  its authenticated source (or explicitly selected the loopback development profile).
- `get(id, name)` returns a copied value; `getSequence()` reads the installed sequence.
- `dispose()` retires all current and staged resources.

Ownership/admission is supplied by composition. A future L5 owner can use the same
capture/install boundary behind its own committed authority and recovery gates without
introducing cluster imports into the replication primitives. The fixed topology is **not**
a substitute for those gates or an automatic upgrade path to safe failover.

## Running and evidence

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File demo\two-servers\run.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File demo\two-servers\run.ps1 -SmokeTest
```

The demo launches two independent server Lua states/threads and ten independent client
UDP sockets. Each server manages five players. The UI shows both servers and independently
selected client mirrors. Press **Tab** to select a client, **Space** to toggle its autopilot,
and **WASD/arrows** to move manually. Automatic motion also runs solely in client code.

Client ports are `22331`/`22332`; separate replication ports are `22341`/`22342`.
Port conflicts fail startup. The launcher owns and shuts down both server threads.
The smoke test observes all ten players moving in every client mirror, freezes client
movement, then requires **exact x/y convergence for every player in all ten clients and
both servers**. It saves `two-servers.png` under the demo's LÖVE save directory.

Focused deterministic tests are in `spec/statesync/replication/ReplicaRuntime_spec.lua`
and `SnapshotStream_spec.lua`. They exercise loss/reordering, ownership/source boundaries,
policy rejection, atomic malformed-frame handling, generation fencing and staging
exhaustion. The regular full suite and demo smoke runner include this profile.
