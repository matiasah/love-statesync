# Cluster

> **Status: plan.** These are the last and most demanding layers; see [Roadmap](Roadmap.md).
> Names such as `Player` are demo code.

**Clustering is optional.** A single `Server` is a complete, supported deployment and the
default. Nothing in this document is required to run a game, and none of it is loaded unless
a server is given a `cluster` option or joins a cluster at run time.

When one server is not enough, several servers, called **zones**, share all world instances. Each
entity has at most one authorized **managing** zone: the zone permitted to run its updates.
An entity can temporarily have no manager during a handoff, failure, or unavailable quorum.
Other zones hold **replicas** of every entity in every world. Designated backups additionally meet takeover
requirements; a general replica alone is not a durability guarantee.
Managed does not mean unreplicated; it means "this zone is in charge of simulating it".

This document covers the shared model. Companion documents cover the dynamic parts:

- [Cluster membership](ClusterMembership.md): how a server joins a running cluster,
  synchronizes with the others, and leaves.
- [Cluster failover](ClusterFailover.md): what happens to a zone's managed entities when it
  goes down, and how they are distributed over the zones that remain.
- [Cluster loss and recovery](ClusterRecovery.md): committed removal versus suspicion,
  fenced whole-slot absorption, parked state, authoritative reconnection synchronization
  and forty failure/return scenarios.
- [Load balancing](LoadBalancing.md): measured slot placement, selectable modes and
  objectives, safe handoffs and operational limits.
- [Kubernetes cluster provider](KubernetesCluster.md): optional workload-owner discovery
  and ServiceAccount/JWKS peer authentication.

## Standalone and clustered servers

```lua
-- standalone: the default
local server = sync.Server:new({
    port = 22122,
    admission = { cookieAuthenticator = hostCookieAuthenticator, secureRandom = hostSecureRandom },
})

-- clustered: the same server, plus a cluster option
local server = sync.Server:new({
    port = 22122,
    admission = { cookieAuthenticator = hostCookieAuthenticator, secureRandom = hostSecureRandom },
    cluster = {
        secret = clusterPeerSecret,             -- static provider's admission credential
        authenticator = hostClusterAuthenticator,
        controlBackend = durableConsensusBackend,
        ticketSigner = separatelyProvisionedTicketSigner,
        linkBind = { host = "10.0.0.2", port = 23122 },
        linkAdvertise = { host = "10.0.0.2", port = 23122 },
        seeds = { { host = "10.0.0.1", port = 23122 } }, -- first zone uses bootstrap = true
        partitioner = sync.cluster.GridPartitioner:new({
            columns = 8, rows = 4, width = 8192, height = 4096,
        }),
        backups = 1,                                        -- replicas kept for failover
    },
})

-- or later, at run time
server:joinCluster({
    secret = clusterPeerSecret, authenticator = hostClusterAuthenticator,
    controlBackend = durableConsensusBackend, ticketSigner = separatelyProvisionedTicketSigner,
    linkBind = privateBind, linkAdvertise = privateAdvertise,
    seeds = seeds, partitioner = partitioner,
})
```

These examples use the static-seed/shared-secret provider. Addresses and provider names
are illustrative deployment inputs. Other providers may discover private endpoints or use
different peer credentials without changing the cluster protocol.

| Property | Guarantee |
| --- | --- |
| Not loaded | Without clustering, `cluster/` is never required. |
| No hidden cost | The packet, schema, session, world, and replication layers contain no cluster branches. The cluster layer observes them through the same events and interfaces a game could use. |
| Same game code | Entity classes, operations, and systems do not change. An entity's role can become `ghost` (a replica) or return to `authority` (managed), and code that cares can check `entity:role()`. |
| Same client API | Client code does not change. A clustered server additionally gives its clients a list of fallback endpoints and stable entity identities; see [Moving clients](#moving-clients). |

## Cluster provider interface

The optional cluster layer depends on neutral provider capabilities, not on a specific
orchestrator. A provider composes discovery, peer authentication and a secure-link factory;
it does not replace the cluster membership, world replication or fencing protocol.

| Capability | Contract |
| --- | --- |
| `prepare(context)` | Start bounded provider resources and validate required capabilities; return an asynchronous result or explicit failure. |
| `discover()` | Deliver a bounded, refreshable candidate set with private endpoints and opaque expected identities; signal stale/unavailable state. Candidates are not committed members. |
| `authenticate(link, candidate, context)` | Establish a mutually authenticated session principal and bind it to the secure link, cluster identity and fresh connection epoch; return an asynchronous result or explicit failure. |
| `health()` / `close()` | Report bounded status/reasons; cancel watches, retries and credentials and release owned resources. |

Methods are planned interface contracts; exact handle names may change. Providers must
bound work and resources, avoid blocking the game frame, respect separate endpoints and
preserve per-packet authentication/replay checks. Discovery results are hints: a valid
provider session is necessary but never sufficient to grant membership or management.
Common join checks and the configured durable consensus backend remain authoritative.

The static provider uses configured seeds and a host-supplied keyed proof. The optional
Kubernetes provider uses parent-resource discovery and ServiceAccount/JWK verification;
see [Kubernetes cluster provider](KubernetesCluster.md). A new provider may use other
mechanisms without changing the core. Mixed provider types interoperate only when they
explicitly support a common authenticated protocol and policy; fail rather than silently
downgrade. The credentials used to sign client resume tickets are a separate capability.

## Public and private endpoints

Each networked game server has two **separate UDP endpoints**, with distinct port numbers:

```text
                  public / client network
          clients ------------------------------+
                                                |
                                     public client UDP port
                                                |
                               +----------------v---------------+
                               |          game server           |
                               | public client endpoint         |
                               | private cluster endpoint       |
                               +----------------+---------------+
                                                |
                                   private cluster UDP port
                                                |
          other zones <-------------------------+
                  private virtual / container network
```

| Endpoint | Traffic | Bind and advertised address |
| --- | --- | --- |
| Client | Client sessions, world replication, client file transfers and redirects | `port` is the client UDP port. The game/deployment configures an externally reachable client address where needed. |
| Cluster | Authenticated zone links, membership/control, replicas, handoffs and cluster file transfers | `cluster.linkBind` is the private UDP bind address/port; `cluster.linkAdvertise` is the address/port reachable by other zones. `cluster.seeds` contains cluster addresses only. |

- No client session or redirect is routed through the cluster endpoint; no cluster packet
  is dispatched by the client endpoint. The endpoints have separate sockets, connection
  state, protocol domains, queues, admission limits and metrics. Neither is a fallback for
  the other if bind, admission, or a link fails.
- Cluster bind host defaults to loopback for local development; configure its UDP port
  explicitly. A multi-host deployment must explicitly configure its private bind and
  advertised addresses. Reject identical client
  and cluster UDP port numbers even on different interfaces, including on dynamic join.
  Bind/port conflicts fail startup or join explicitly; failed dynamic joining leaves the
  already-running standalone client endpoint intact and closes only newly opened resources.
- Reject wildcard cluster binds by default. Some container networks require binding a
  wildcard inside the container: an explicit unsafe/wildcard opt-in is allowed only with an
  operator-provided network isolation policy. The library cannot prove firewall, NAT, IPv4,
  IPv6, host networking, port publishing, or container orchestration isolation; configuring
  an RFC1918 address or a virtual network alone is not proof of privacy.
- The deployment restricts cluster ingress/egress to authorized peers using private
  interfaces, firewall/security-group rules or network policies; it must not publish the
  cluster UDP port on a public load balancer. Containers on different hosts need a private
  routable overlay/VPC or equivalent, not merely separate local Docker networks. Validate
  actual reachability and policy externally, including IPv6 and accidental host-port maps.
- Separate sockets isolate application queues and budgets, not shared host CPU, network
  bandwidth, or all kernel resources. Public floods may still impact cluster progress;
  operators must provision and monitor those shared resources.
- Authenticate every cluster link and subsequent control/data packet using a host-supplied
  vetted keyed authenticator, securely provisioned keys, and replay checks. A private
  network or initial shared-secret handshake alone is not packet authentication. Fail
  cluster start/join if the required capability is missing; never fall back to checksums.
  Use a vetted encrypted tunnel or encrypted transport adapter where confidentiality is
  required; network separation alone does not encrypt server-only entity state.
- All library-owned cross-process cluster traffic uses the cluster endpoint. A host-supplied
  consensus/storage backend may need its own infrastructure connections; configure and
  protect those separately on the private network, never through the client endpoint.
- Advertise only explicitly configured **client** addresses in client fallback/redirect
  messages. Cluster seeds, bind addresses, membership links, credentials, and internal
  topology must not be sent to clients. Zone membership distributes private cluster
  endpoints only to authorized members. A bind address is not assumed to be reachable
  externally, especially with container NAT or load balancers.
- If a zone has no configured client-facing advertised endpoint, omit it from client
  fallbacks and explicitly fail any redirect to it. Do not silently use its cluster address
  or a wildcard bind address as a client destination.
- Standalone mode never opens the cluster endpoint. Same-process thread deployments can
  use in-process channels instead of a network port; the public client endpoint remains
  separate. Cross-process or cross-host zone links use the separate UDP endpoint.

## Topology

```text
                            +---------------------+
                            |    Cluster view     |   view id, members,
                            | (same on all zones) |   partition map
                            +----+-----------+----+
                                 |           |
              +------------------+           +------------------+
              |                                                 |
   +----------v-----------+        ZoneLink         +-----------v----------+
   |        Zone 1        |<=======================>|        Zone 2        |
   |                      |   connection layer,     |                      |
   |  World               |   cluster schema,       |  World               |
   |   manages:  A B C    |   authenticated link    |   manages:  D E      |
   |   replicas: D E      |                         |   replicas: A B C    |
   |                      |   views, heartbeats     |                      |
   |  Replicator          |   ghosts and backups    |  Replicator          |
   |   -> clients         |   handoff               |   -> clients         |
   |   -> Zone 2          |   forwarded operations  |   -> Zone 1          |
   +----^------------^----+                         +----^------------^----+
        |            |                                   |            |
     client 1     client 2                            client 3     client 4
```

## Concepts

| Concept | Meaning |
| --- | --- |
| Zone | One server (a process or a `love.thread`) that takes part in a cluster. |
| Manage | To run an entity's updates under a valid exclusive grant. At most one zone is authorized; there may be none while recovery waits. In the entity API this is the `authority` role. |
| Replica | A read-only copy of an entity on a zone that does not manage it (`ghost` role). |
| All-world replica | A read-only replica of every live entity on every game server, including server-audience attributes, regardless of client world or interest. |
| Backup replica | An eligible complete, tick-atomic copy kept so the entity can be taken over if its manager fails; it may share storage with the all-world replica. |
| Slot | The unit of management partitioning: a world-qualified cell or bucket of keys. Entities belong to slots; slots are assigned to zones. |
| Partition map | Each slot's current owner or explicit unavailable assignment, ownership epoch, backups and recovery reference. A staging candidate/donor is not an owner. |
| View | One agreed version of the cluster: a view id, the member list, and the partition map. |
| Coordinator | The member that proposes the next view. |
| Zone link | A connection between two zones, using a distinct cluster endpoint and keyed packet authentication; it may reuse the connection-layer implementation. |
| Handoff | A planned move of an entity's management from one live zone to another. |
| Takeover | Recovery of a whole slot from an eligible complete cut, followed by a separately committed fenced grant and activation; not automatic promotion on removal. |
| Redirect | Moving a client's connection to another zone. |

## Partitioning

A partitioner maps an entity to a **slot**. The partition map then says which zone manages
that slot, or why it is unavailable, and which zones back it up. Because zones own slots
rather than fixed regions,
the map can change while the cluster runs: a joining zone is given slots, a leaving zone
gives them up, and a failed zone's slots recover independently or remain parked. Elective
load balancing moves
whole slots under the same fenced handoff; it does not split a slot or move a client
session implicitly. See [Load balancing](LoadBalancing.md).

```text
   view 7: two zones                          view 9: zone 3 has joined

   +-----+-----+-----+-----+                  +-----+-----+-----+-----+
   | 1   | 1   | 2   | 2   |                  | 1   | 3   | 3   | 2   |
   | [2] | [2] | [1] | [1] |      ------>     | [2] | [1] | [2] | [3] |
   +-----+-----+-----+-----+                  +-----+-----+-----+-----+
   | 1   | 1   | 2   | 2   |                  | 1   | 3   | 3   | 2   |
   | [2] | [2] | [1] | [1] |                  | [3] | [2] | [1] | [1] |
   +-----+-----+-----+-----+                  +-----+-----+-----+-----+

   each cell is a slot: the managing zone, then [the backup zone]
```

| Partitioner | Slot | Suits |
| --- | --- | --- |
| `GridPartitioner` | A cell of a fixed grid using explicit game-configured extent/cell parameters | Large continuous spaces |
| `KeyPartitioner` | A hash bucket of a group key (room, instance, match) | Many separate rooms |
| `StaticPartitioner` | A game-defined `Partitioner` method's result | Hand-authored worlds |

- Partitioners use the same neutral inputs as interest policies: a class's locator, its
  group, its class, and world-instance id. Identical coordinates in different worlds do not
  collide. A no-op transform supplies no implicit coordinate: a grid partitioner needs an
  explicitly configured unlocated/key policy or rejects assignment, never silently places
  the entity at the origin. Slot identity remains stable during a world transfer; optional repartitioning
  follows as a separate committed handoff after the membership change. A retained slot's
  original world qualifier identifies its allocation, not the entity's current membership;
  replication and authorization always use the current membership revision.
- A border has a margin, so an entity must move clearly into another slot's zone before a
  handoff starts, which prevents oscillation.
- Entities joined by parenting belong to their root's slot and always move together; see
  [Transforms](Transforms.md#replication).
- Optional physics spaces add affinity across their interacting bodies, anchor and nested
  spaces. Initial support co-locates each complete group in one slot or rejects it rather
  than dropping cross-zone collisions; see [Physics](Physics.md#clustering-recovery-and-transactions).
- Every zone must be configured with the same partitioner definition. It is compared when a
  zone joins.

Grid extent is a partitioner contract, not dimensions obtained from `World.map`. Loading,
moving or replacing an environment entity must not silently alter the partition definition
or slot identity; any definition change needs the versioned repartition/migration protocol.
Content-sharing roots remain separate entities. Assembly associations alone do not force
co-location, while actual transform/physics dependencies retain the affinity rules above.
All-world replicas retain declared environment/member state, not STI/native objects;
takeover rebuilds supported resources from exact content revisions without respawning
template members. See [environment recovery](Maps.md#transfers-clustering-and-recovery).

## Replicas between zones

Configured world/root identities are allocated once by committed cluster bootstrap and
adopted by joining/recovering servers. Constructor configuration must match the compatible
world/class/mapping/system manifest; a zone never creates another designated root merely
because it starts. Root-contributed authoritative systems follow the root's fenced manager,
while server-wide systems run once per local Server and are not implicit cluster leaders.
See [world provisioning](Worlds.md#provisioning-recovery-and-lifecycle) and [Systems](Systems.md).

Zone-to-zone replication reuses the replicator. Every game server receives every entity
regardless of its world; world and client interest filters never restrict this stream.

```text
   Zone 1 replicator
      |
      +--> client peers        policy: the game's interest policy
      |                        audiences: all, owner, others
      |                        delivery: unreliable state, ordered lifecycle
      |
      +--> each game zone      policy: all entities from all worlds
      |                        audience: zone (includes server attributes)
      |                        ordered membership/lifecycle + state deltas
      |
      +--> designated backup   tick-atomic backup batches and eligibility state;
                               may share storage with the all-world replica
```

| Replica kind | Contents | Delivery | Purpose |
| --- | --- | --- | --- |
| All-world replica | Every entity and replicated attribute, including `server` audience, owner, and world membership | Ordered lifecycle/membership and eventual state | Cross-world visibility on each game server |
| Backup replica | Complete eligible slot copy, including owner and parent links | Ordered batches, each applied as a whole | Takeover; see [Cluster failover](ClusterFailover.md) |

- A replica is created, updated, and removed by spawn, state, and despawn traffic, as a
  client mirror is. Its attributes are read-only on the holding zone.
- A zone sends its replica to a client session only if it is in that session's active world and
  passes interest, audience, and authorization checks.
- Replicas may share underlying storage, but an ordinary all-world mirror is not automatically
  an eligible backup or strict data voter.
- Zones exchange a **cluster manifest** on link-up that also describes server-audience
  attributes. Zones must run the same schema hash; a mismatch refuses the link.
- Control authorization is decided by the current entity manager, not an eventually
  consistent ghost. Cached serving-zone hints cannot authorize execution; forwarding,
  fenced handoff and crash invalidation follow [Entity control](Control.md#cluster-durability-and-failure-boundaries).

## Handoff

A handoff moves management between two live zones. A completed healthy handoff preserves
the sealed transfer state. This is not a blanket zero-loss promise for failures: ordinary
asynchronous state can lose changes after its last recoverable copy, and nonreplicated
local fields are not transferred. Strict committed state keeps its separate durability
guarantee under the configured data-quorum failure model.

Load-driven slot handoff must seal and cut over the **entire slot** under one committed
management grant, even when staging uses multiple bounded batches. If the underlying
handoff cannot prove that boundary, postpone the move rather than manage a partial slot.
See [Load balancing](LoadBalancing.md#planning-and-execution).

```text
   Zone A (manages the entity)                          Zone B (holds a replica)
        |                                                      |
        |  partition map schedules transfer to B               |
        |                                                      |
        |-- HandoffOffer(globalId, epoch + 1, full capture, -->|
        |               owner session, pending operations)     |  validate, reserve
        |                                                      |
        |<-- HandoffAccept(globalId, epoch + 1) ---------------|
        |                                                      |
        |  freeze; seal final revision; secure recoverable     |
        |  transfer state; commit grant through control log    |
        |-- HandoffCommit(globalId, epoch + 1) --------------->|  verify grant and
        |  role -> ghost                                       |  recover; then update
        |  operations still arriving for the entity            |
        |-- forwarded to B ----------------------------------->|
        |                                                      |
        |  optional separate client redirect decision         |
```

| Risk | Handling |
| --- | --- |
| Two managers | A committed ownership grant carries an epoch and cluster incarnation. Data logs and side-effect recipients fence stale tokens; ordinary contact with a majority is not a grant. |
| Offer lost or refused | A keeps managing. The offer times out and may be retried after a delay. |
| Commit lost | Query the durable transfer decision. A timeout cannot undo a transfer that may already be committed. |
| A zone fails during a handoff | Recover the committed transfer barrier, final revision, and reservations. Resume only the manager named by the recovered grant; use takeover if no transfer committed. |
| The new manager fails right after a handoff | The previous manager retains its complete copy until the new manager reports the entity in its own backups. If that retained copy remains eligible and control can grant ownership, it can be promoted back; concurrent failures can still leave no recoverable copy. |

During a healthy handoff the pause includes final synchronization and ownership commit.
There is no one-round-trip bound under failure. Clients retain mirrors while recovery waits.
The control log orders the grant; a committed control record by itself does not durably
store entity state. Before committing a handoff, make the sealed transfer state recoverable
under its selected ordinary or strict profile. If the required grant or transfer state
cannot be proved, do not promote: report the slot unavailable and recover under that
profile. A fixed member list does not remove the need for durable control agreement or
fencing. For ordinary state, a crash before the sealed barrier may lose changes newer than
the last recoverable backup; report actual recovery lag where known.
Strict slots transfer their committed log, receipts, outbox, and prepared transactions, not
just attribute columns; see [Cluster transactions](ClusterTransactions.md).

Behaviour instances, listener handles and services do not travel with the slot. Revoke
source authority activations under the same fencing boundary before enabling replacements;
destination bindings read installed state and reconstruct local resources without replaying
gameplay creation. Attachment/application compatibility must match in addition to wire
schema. Timers use transferable declared progress, not comparisons between zone-local
clocks; see [Entity behaviours](Behaviours.md).

Handoffs happen for three reasons: an entity moved into another zone's slot, a slot was
reassigned to another zone (a **slot transfer**: every entity in it is handed off in
batches), or a zone is leaving.

## Identity across zones

- Inside a zone, an entity has a compact net id; see [Entities](Entities.md#identity).
- Across zones and worlds, it is identified by a stable **global id**, including a
  non-reused deployment incarnation and creator identity. It exists in standalone mode and
  never changes when world membership or management moves.
- A zone receives its **zone id** when it joins. Zone ids are never reused within a
  cluster's lifetime, so a global id stays unique after its creator has gone.
- A healthy management handoff changes the role of existing local entity handles in place:
  a reference already held in a game-server Lua state remains usable for the same live
  entity, on both old and new managers and unaffected replica servers. The old manager
  becomes a read-only replica and the new manager becomes authoritative. A live-entity
  rebaseline reconciles handles by global id rather than replacing them. Despawn still
  invalidates handles; process loss/restart creates a new Lua state and cannot preserve old
  Lua references. No pointer is shared across servers or Lua states.
- Each zone maps global ids to its own local net ids. State and operations sent to clients
  use local net ids only.
- A clustered server adds the global id to the spawn and baseline records it sends to
  clients. A client uses it for one thing: recognizing the same entity when it moves to
  another zone, so its mirror is updated in place instead of being despawned and respawned.

## Moving clients

These mechanisms apply to single-session connections. Group redirects and cross-server
failover require a separately designed group-capable protocol and otherwise fail
explicitly; see [Multiple sessions](MultiSession.md#protocol-and-lifecycle).

| Mechanism | How | Status |
| --- | --- | --- |
| Redirect | The old zone sends `Redirect(address, ticket)`; the client reconnects to the new zone with the ticket and receives a baseline. | First version |
| Fallback endpoints | A clustered server tells its clients the client-facing addresses of the other zones and keeps the list current. If a client's zone stops answering, it tries the others with its resume ticket. | With failover |
| Gateway | Clients stay connected to a gateway that relays to zones, so a zone switch needs no reconnect and zone addresses stay private. | Later, optional |

Redirect reuses the reconnect path described in [Session](Session.md#redirect). Mirrors are
matched to the new baseline by global id, so the switch does not flicker.

## Operations across zones

- A client calls a server-run operation on an entity that is a replica in its zone: the zone
  checks the active-world epoch and authorization, then forwards it with caller identity.
  The manager rechecks current world, revision, and authorization at dispatch.
- Server code calls a client-run operation on a replica: allowed only from the manager; the
  call travels with replication to the holding zones and on to their clients.
- Immutable admitted entity-associated cluster events can outlive despawn without
  reviving an entity; see [Typed events](Events.md#entity-associated-events-after-despawn).
- **Cluster services** are services whose operations run on other zones, for game-level
  coordination such as global chat or matchmaking.
- Critical changes across managers use [recoverable cross-slot transactions](ClusterTransactions.md),
  rather than chaining remote calls. Ordinary operations and ghosts remain eventual.

## Deployment modes

| Mode | Zones are | Link transport |
| --- | --- | --- |
| Single zone | One server | none |
| Threads | `love.thread`s in one process, each with its own Lua state and socket | `love.thread` channels |
| Processes | Separate LÖVE or LuaJIT processes on one or more hosts | UDP |

The same zone code runs in all three. Thread mode is the cheapest way to use more than one
CPU core from a single LÖVE executable, but threads in one process fail together, so it adds
capacity and not availability.

## API summary

| Member | Description |
| --- | --- |
| `server:joinCluster(options)` | Loads the cluster layer and joins. Also done by `start` when the `cluster` option is set. |
| `server:leaveCluster()` | Hands everything off and leaves; see [Cluster membership](ClusterMembership.md#leaving). |
| `server.cluster:state()` | `"standalone"`, `"connecting"`, `"syncing"`, `"active"`, `"leaving"`, `"fenced"` |
| `server.cluster:view()` | The current view: id, members, partition map |
| `server.cluster:members()` | Iterates members with their state and load |
| `server.cluster:assign(slots, zoneId)` | Asks the coordinator to move slots; all safety and capacity checks still apply in every balancing mode. |
| `server.cluster:removeMember(zoneId, options)` | Trusted conditional removal request; completion proves the exact admission's removal committed, not physical termination or complete slot recovery. See [Cluster recovery](ClusterRecovery.md#apis-defaults-and-operational-visibility). |
| `server.cluster:recoveryStatus(options?)` | Bounded authorized paged recovery snapshot: current cuts/epochs, stages, blockers, known lag and aggregate slot outcomes. No work advances in the getter. |
| `server.cluster:declareSlotLost(slot, options)` | Explicit conditional ordinary-profile loss admission; never an automatic timeout fallback or an escape from strict/prepared obligations. |
| `server.cluster:forceBootstrap()` | Operator action after a permanent loss of the majority; see [Cluster membership](ClusterMembership.md#operating-a-cluster) |
| `server.cluster.events` | `joined`, `left`, `memberJoined`, `memberSuspected`, `suspicionCleared`, `memberLeft`, `memberDown`, `viewChanged`, `slotsChanged`, `promoted`, `slotParked`, `slotRecovered`, `slotLost`, `fenced`; local notifications, not typed remote events or durable receipts |

## Limits

The initial supported topology retains complete all-world replicas (R004/R061/R074).
Admission uses measured dataset/change-rate capacity, per-observer costs, designated
backups/data logs and temporary recovery peaks. A partial replica is not a scaling mode.
Publish the tested N-server envelope and largest movable affinity group; reject a group
that fits no eligible manager rather than split interacting physics.

Failure-domain qualification distinguishes process, host and actual storage dependencies.
Thread zones/shared volumes do not become independent copies through different zone ids.
The advertised redundancy profile must be established before admission and maintained by
placement; never silently downgrade an already selected guarantee.

Retained slot allocation qualifiers survive origin-world retirement while live entities,
history or obligations name them. Their bounded directory pins/tombstones are distinct
from current world membership and authorization (R038).

- Queries can consult replicas; native physics collisions never span zone simulations.
- Zone links require private deployment policy and authenticated packets; encryption is
  separately supplied when needed. Kubernetes bearer-token admission additionally requires
  a confidential, mutually authenticated secure link. A compromised trusted member remains outside the
  cluster's Byzantine threat model; see [Security](Security.md).
- All zones must run the same schema hash, so a schema change means replacing the cluster's
  zones rather than upgrading them one at a time. Compatible rolling upgrades are an
  investigation, not a supported path; see [Schema](Schema.md#cluster-schema-upgrade-investigation).
- Membership and failover have their own limits, listed in their documents.
- Every game server holds every world's entities; capacity and link traffic grow with the
  full dataset and server count. Witnesses are control-only and are not game servers.
