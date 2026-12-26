# Server-wide, world and root-contributed systems

> **Status: implemented for the standalone release profile.** Systems are class instances
> with phased server/world schedulers and generation-fenced registration removal.
> The default server provisioning contract is in [Worlds](Worlds.md).

Systems have explicit scheduling scopes. A server-wide system runs once per local server
fixed tick, not once per world. A world system runs once for its world. An extensible
[STI world entity](Maps.md#extensible-sti-world-entity-classes) can contribute world systems
without changing the server or World implementation.

Entity [behaviours](Behaviours.md) provide named decisions and local resource ownership.
They do not form another scheduler: continuous processing remains a system, and opted-in
state reactions use a normal runtime-owned world-system slot.

## Classes and APIs

| Class / API | Contract |
| --- | --- |
| `System:update(world, dt)` | Existing world-system subclass method; phases `input`, `simulate`, `postSimulate` on authority. Client phases remain separate. |
| `ServerSystem:update(server, dt)` | New distinct role base; phases `beforeWorlds` or `afterWorlds`. Receives the server, not a fictitious combined World. |
| `Server:new({ systems = { ... } })` | Ordered constructor list of fresh `ServerSystem` subclass instances. Duplicate names/instances or invalid phases fail configuration. |
| World configuration `systems = { ... }` | Ordered list of fresh `System` instances for that configured world. Do not share one mutable instance across worlds. |
| `StiWorldEntity:createSystems(context)` | Return a bounded ordered list of fresh world `System` instances for the root provisioning lifetime; the default returns an empty list. Context identifies server, world and root. |
| `server:addSystem(system)` | Return an admission `Result` containing a server-system registration handle; validate base, phase, unique name and quotas before acceptance. |
| `server:removeSystem(handle)` | Return a `Result`; stop future invocations at the next safe scheduler boundary. A removed handle cannot remove another registration. |
| `world:addSystem(system)`, `world:removeSystem(handle)` | Existing world-system registration APIs; cannot register a `ServerSystem`. |

`System` and `ServerSystem` are separate bases so `update` never ambiguously receives either
a World or a Server. Their instances use the normal class constructor/options pattern:
name, phase and explicit dependencies. Systems may compose reusable helper objects, but a
world system is not reused as a server system by guessing its `update` signature.

Each registered system receives its own protected scoped logger through constructor/
registration binding before execution. Root contributions have distinct handles as well.
Shared pipeline/site descriptors do not mean shared mutable system context, and systems
cannot choose formats: [Logging](Logging.md#library-configuration-and-component-ownership)
establishes one game-selected library format with a text default.

The constructor registry includes configured system definitions/instances; runtime additions
are allowed only for compatible local logic and cannot register new entity/schema/world
definitions. Runtime system changes are local scheduling operations, not replicated game
state or a way for clients to install code.

## Ordering and time

For each fixed tick admitted by the bounded server catch-up loop:

1. Apply pending registration removals/additions at the safe boundary.
2. Run server `beforeWorlds` systems in registration order.
3. Visit active configured worlds in constructor order. For each, run world `input`,
   `simulate` and `postSimulate` in that order, including its explicitly configured physics
   step at the documented simulation boundary.
4. Run server `afterWorlds` systems in registration order.
5. Seal/fold tick changes for replication. Network flushing/export intervals remain outside
   individual system invocations.

Within one world phase, constructor systems precede root-contributed systems. Contributions
follow the root's declared list order; later runtime additions append. Removing and
re-registering obtains a new position. No dependency solver, automatic parallelism or
topological ordering is implied. A server system needs no world to exist in order to run;
retired/unready worlds are skipped, not replaced with the default world.

If that execution view declares state-observing behaviours, its single
`BehaviourDispatchSystem` occupies the final constructor-system slot in server/offline
`postSimulate` or client `present`. It precedes root contributions/runtime registrations in
that phase and cannot be removed/reordered by a game's registration handle. Changes during
or after its snapshot wait for its next invocation. Worlds/views without observing
attachments install no such system; no system is allocated per entity or per behaviour.
Lifecycle callbacks and direct operation delegation retain their post-commit/handler
boundaries rather than waiting for this slot. See
[behaviour scheduling](Behaviours.md#scheduling-and-state-observations).

All systems in one server tick receive the same tick id and fixed `dt`. The server does
not invoke `ServerSystem:update` per world or per network send. Bounded catch-up can run
several ticks in one render/update call; a frame with no fixed tick runs none of these
simulation systems. Getters do not advance systems. `beforeWorlds` writes are visible to
that tick's worlds; `afterWorlds` observes the worlds already visited in this local tick.
There is no simultaneous global tick across zones.
The local server advances its clock one tick at a time during catch-up. If a system fails,
the failed tick may already have applied changes and is not replayed; later unrun ticks
remain accumulated. The caller must handle the partial failure before resuming.
Recursive `server:update` calls return `false, "server_in_use"` without accumulating
time or advancing a tick; an unexpected exception releases the guard before propagating.

Changes requested while a scheduler is iterating do not rewrite its active list. Newly
accepted systems first run on a later tick; removal of a currently executing system takes
effect after its invocation returns. Owner retirement marks its registrations ineligible
before the next invocation and releases them safely. None of this preempts Lua code.
For a server-driven tick, the server and every configured world capture their scheduler
boundaries before any server or world system runs. A registration or removal requested
by another owner during that tick takes effect at the next fixed-tick boundary.

## Scope, ownership and root contributions

Server-wide systems can coordinate matchmaking, world admission or resource scheduling
through explicit APIs and bounded registry iteration. They must still respect authority,
reservation, world membership and permission checks. Iterating every world is deliberate
game work, not permission to mutate a remote zone's ghosts.

A root's contribution factory runs during authoritative provisioning, with a staged root
handle, before gameplay activation. It must not yield, register systems directly, perform
I/O or mutate unrelated state. The provisioning owner validates and reserves its returned
registrations, then activates them with the root. A factory error fails provisioning
without leaving partially installed systems. A required provisioning failure keeps startup
admission closed.

Those systems are **world-scoped and root-owned**, not automatically restricted to the root's
children. A game can explicitly query root/member identity when it wants that restriction.
The configured root contributes once per authoritative provisioning lifetime; client
`onSpawn`, baseline replay, mirror scope entry and importing another same-content environment
must not install duplicate systems. Contributors cannot introduce server-wide systems through
a root: put those in the Server constructor's `systems` list or `server:addSystem` so
ownership is unambiguous.

Registrations retain their owner identity and generation. Root retirement/replacement
removes only its own registrations; constructor world systems and unrelated roots survive.
Content-only reload keeps the designated root and its contribution registrations; it does
not rerun `createSystems` unless an explicitly validated new provisioning lifetime begins.
The designated world root cannot be ordinarily transferred or despawned while its world is
live; follow [World provisioning](Worlds.md#construction-time-world-configuration).
Ordinary non-designated environment roots may use explicit game-owned system registrations,
but do not automatically invoke the designated-root factory.

World retirement removes its systems and contributed resources under existing bounded
cleanup rules. Shutdown stops new registrations first, ceases scheduling at a safe boundary,
and reports unfinished asynchronous resources through the existing drain handle. Borrowed
providers are not implicitly closed. System instances, registration handles and arbitrary
local caches are not serialized.

Recovery reinstantiates configured system classes using the same stable configuration keys
and rebinds them to restored roots/members; it does not rerun gameplay spawning. Stateful
logic that must survive restart stores that state in declared entities/session state or a
supported durable backend, not only in a system field. A changed ordering/configuration
needs explicit recovery compatibility validation before resuming.

## Failure, transactions and bounds

Each invocation is an existing error-isolation boundary: report system scope, configured
name, phase and optional sanitized stack locations through its scoped logger/bounded
diagnostics; continue unrelated systems
and worlds. Repeated failures remain visible. Ordinary writes completed before an exception
are not rolled back; a failed system is never automatically retried inside the same tick.
Configured critical-health policy may stop admission/fence affected simulation, but must
not silently hide failure or claim a successful tick.

Global cluster fencing suppresses gameplay `ServerSystem` invocations and world gameplay
phases as well as root/behaviour authority. Bounded networking/control recovery, health and
cleanup run outside that gameplay scheduler. Reconnection does not resume a system until
current grants, reconciled state and its readiness gates permit it; per-slot failure need
not fence unrelated authority. See [Cluster recovery](ClusterRecovery.md).

`System.atomic = true` remains one world's managed mutation scope.
`ServerSystem` cannot opt into a fictitious server-wide atomic scope; reject `atomic = true`
at registration. It can explicitly submit separate bounded world commands or an eligible
cross-slot transaction, retaining their real failure/isolation boundaries. Native physics,
files, network effects and arbitrary Lua fields are not rolled back by a system wrapper.

Bound total server/world/contributed registrations, name/metadata bytes, pending scheduler
changes, creation/cleanup work and per-system application workloads. World-count and
entity-iteration limits still apply to server systems. Report elapsed work after a callback
returns; the library cannot safely interrupt an infinite game loop. No worker may mutate
the schedulers or world stores directly.

Server-wide means once **per Server instance**, including each local process/zone. It does
not elect a cluster-global singleton. Distributed tasks need the established authority,
leadership/fencing and idempotency contracts; a replica-only root must not create another
authoritative simulation just because its configuration exists on every zone.

Constructor world systems are instantiated per server and operate only on local authority
as their policies require. Root-contributed authoritative systems instead follow the
designated root's management/fencing epoch: handoff stops the source registration before
the destination enables its replacement. A ghost may rebuild local presentation/resources
but cannot run a second authoritative contribution. If the contribution needs exclusive
access to members managed elsewhere, co-locate a supported group or explicitly route
work through the established authority/transaction paths; root membership is not authority.

## Example

```lua
-- Illustrative game code; the class API and scheduler are planned.
local AdmissionSystem = sync.Class.define("AdmissionSystem", sync.ServerSystem)

function AdmissionSystem:update(server, dt)
    self.coordinator:updateAdmissions(server, dt)
end

local server = sync.Server:new({
    systems = {
        AdmissionSystem:new({
            name = "admission",
            phase = "beforeWorlds",
            coordinator = admissionCoordinator,
        }),
    },
})
```

The coordinator is a game-provided object with bounded methods, not a library callback
or a bundled matchmaking implementation. World/root configuration and extension examples
are in [Worlds](Worlds.md) and [STI world entity classes](Maps.md#extensible-sti-world-entity-classes).

## Verification

R039/R079 require a multi-server fixture with identical system configuration. A
ServerSystem runs once per local Server tick, not once per cluster, and provides no
cross-world atomicity. It must not infer ownership from an eventual ghost or the designated
root's authority over its own slot. Global protected work needs an explicit fenced service/
intent owner; arbitrary external effects cannot be made singleton by registration order.

Move root authority and fence a member during execution, then verify root contribution
counts, local server counts and no duplicate protected global effect. Strong cross-manager
reads use their supported transaction boundary rather than comparing independent ticks.

See [system scheduling acceptance](Testing.md#system-scheduling-acceptance): exact invocation
counts, constructor/world/contribution ordering, registration races, errors, cleanup,
recovery and per-server versus cluster-global behavior must be tested separately.
