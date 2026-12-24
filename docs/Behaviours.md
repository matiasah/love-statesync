# Entity behaviours

> **Status: implemented for the standalone release profile.** `Behaviour` and the
> APIs below provide declared, authority/presentation activation and state dispatch.
> Gameplay names are game/demo examples, not bundled entity or behaviour classes.

An entity combines identity, typed state and declared operations. A **behaviour** is a
named, reusable class instance that makes decisions or reacts for that entity. A **system**
processes work across entities. This hybrid preserves the small replication-oriented ECS
without requiring a game to put all reusable logic in entity inheritance or one giant
world system.

## Responsibilities and scope

| Mechanism | Owns | Does not imply |
| --- | --- | --- |
| Component | Reusable state/operation declarations and existing composed entity methods | A per-entity runtime object or automatic ticking |
| Behaviour attachment | Immutable name, class, role, configuration and observed fields | Downloaded code, a new network identity or new attribute storage |
| Behaviour instance | Entity-scoped decisions and disposable local resources | Durable gameplay state in ordinary Lua fields |
| `WorldExtension` | One component-level observer/index per world | One extension instance per entity |
| World `System` | Ordered, bounded processing of entity sets | Authority over every entity it can query |
| `ServerSystem` | Once-per-local-server coordination | A cluster singleton or cross-world atomicity |

Use behaviours for interactions, rules and reactions. Prefer systems for movement, large
sets of timers, physics coordination and other continuous/bulk work. An existing game ECS
may keep that work itself and use thin synced entities; behaviours are not mandatory.

No automatic per-behaviour `update`, `fixedUpdate`, coroutine runner, state-machine engine,
ability framework or behaviour-tree scheduler is part of the initial design.

## Declarations and APIs

| API / class | Contract |
| --- | --- |
| `EntityClass:behaviour(name, BehaviourClass, options)` | Fluent declaration of one named attachment. Requires a `Behaviour` subclass, explicit role and bounded immutable options. Declared before Server construction or client binding. |
| `EntityClass:replaceBehaviour(name, BehaviourClass, options)` | Explicitly replace an inherited attachment before capture/freeze; preserve its name, role and declaration position. Supply a complete replacement configuration and revalidate requirements. Unknown/non-inherited names fail; ordinary duplicate declarations never replace implicitly. |
| `Behaviour:new({ context = context, config = config })` | Runtime-owned constructor for a fresh entity/activation instance. The inherited constructor retains read-only `context` and immutable `config`; subclass constructors preserve that contract and do no I/O. Games do not manually install instances. |
| `Behaviour.requiredComponents` | Bounded immutable list of component definitions required by the class, including inherited requirements. Resolve against the entity archetype before admission. |
| `Behaviour.version` | Each concrete class declares a nonempty semantic-version identifier of at most 255 UTF-8 bytes before capture. It participates in application/recovery compatibility, never substitutes for a pinned compatible build. |
| `entity:getBehaviour(name)` | Return the currently active local instance, or `nil, reason`: `unknown_behaviour`, `behaviour_inactive`, `behaviour_failed`, or `entity_gone`. It never constructs, activates or advances an instance. |
| `BehaviourContext:isActive()` | Non-mutating eligibility check for this exact activation, including current role, entity/world lifetime and enablement. Not proof of a caller's gameplay permission. |
| `BehaviourContext:checkActive()` | The same check as an explicit `Result`, retaining its stable failure reason. Use at local action entry points and deferred completions. |
| `BehaviourContext:getService(name)` | Return an explicitly injected game-owned class instance, or `nil, service_unavailable`. No global lookup or fallback to another world/session. |
| `onBind(context)`, `onActivate(context)` | Optional non-yielding instance methods for dependency/resource setup; no gameplay creation replay. |
| `onDeactivate(reason)`, `onUnbind(reason)` | Optional non-yielding instance methods for bounded cleanup. Runtime invalidation precedes these methods. |
| `onStateChanged(changes)` | Optional, opt-in post-commit state reaction; see scheduling below. Not an event history or an RPC. |

Attachment options are:

| Option | Contract |
| --- | --- |
| `role` | Required: `"authority"` or `"presentation"`. No implicit `"all"` or owner-authority mode. |
| `config` | Default empty immutable value record. Bound depth, entries and bytes; allow finite scalars and data-only records/arrays, not functions, userdata, entity handles or mutable provider instances. |
| `enabledBy` | Optional declared boolean attribute, default no semantic disable predicate. Must be available to the execution side and `send = "onChange"` if client-visible. |
| `observes` | Default empty ordered set of declared attribute names for `onStateChanged`. A nonempty set requires that override. Validate availability to the role; duplicates/unknown names fail. |

The attachment name is a separate namespace, not an entity method or field. Names use the
schema's identifier rules. Inherited attachments keep base declaration order; new ones
append. Extending an entity class inherits attachments without sharing mutable instances.
Replacing one changes application behaviour compatibility even if wire fields do not change.

Capture the server attachment descriptors, class references, requirements and configuration
with its constructor entity registry. Client-local attachments are captured before connection
binding. Start/bind validates them before gameplay admission; editing source tables later is
not a supported hot-reload mechanism. Schema metadata holds inert descriptors without
importing `world/`; the per-world binder validates the actual `Behaviour` base and resolves
runtime methods. No source generation or function-valued factory is introduced.
Copy bounded descriptor/configuration containers at capture and expose immutable values;
retaining mutable aliases or only guarding new Lua table keys is insufficient. Required
component references must belong to the owning schema.

### Context and dependency injection

`BehaviourContext` exposes the entity's generation-safe handle, the bound world, attachment
name, execution role, activation cause, and a fresh neutral `owner` handle for that activation.
Presentation contexts additionally identify their local session/view when one exists;
neither an owner token nor a view identity grants network permissions.
The cause distinguishes `spawn`, `scope`, `enable`, `authority`, `transfer` and `recovery`.
It is not a trusted gameplay command. Context checks also read current pending-scope values
where ordinary managed reads do; staged disable cannot be bypassed inside that scope.

The runtime also supplies the attachment's dedicated scoped logger as `context.logger`;
the `Behaviour` base stores it as protected `logger`. It is not an optional game service or
a shared mutable class field. Source role/world/attachment context stays local and safe;
the [library-wide format](Logging.md#library-configuration-and-component-ownership),
default text, cannot be overridden by an attachment. Release its handle after bounded
cleanup; previously captured records keep their original context.

Optional world configuration `behaviourServices = { name = instance, ... }` supplies a
bounded named dependency view. Low-level `World:new` accepts the same option. The composition
root snapshots names and object references; behaviour configuration never serializes them.
These are game-owned class instances with application-defined interfaces, not callbacks.
Validate required dependencies during binding; absence is reported, not silently replaced.
Providers are borrowed unless their own API explicitly transfers ownership. The library
does not call an arbitrary service's gameplay methods or infer its interface.

`Client:new({ behaviourServices = services })` supplies the client-local borrowed dependency
map for its authorized mirror views. A multi-session client deliberately shares these
provider objects, not behaviour instances or session authority; providers receive explicit
view context where needed. None is automatically copied from the server or closed on a
single session's scope exit.

Server and client views have separate contexts, services and instances, even in one Lua
state. Shared providers are an explicit game decision and must enforce their own world and
session isolation. `world/` does not import session, event, presentation or platform modules
to discover services. Optional facades are injected by the composition root.

## Example composition and explicit delegation

```lua
-- Illustrative game declarations, made before Server construction.
local DoorState = sync.Component:new("DoorState")
    :attribute("locked", T.bool, { default = false })
    :attribute("interactionEnabled", T.bool, { default = true })
    :attribute("requestedOpen", T.bool, { default = false })
    :attribute("closeTicksRemaining", T.uint32, { audience = "server" })

local DoorInteraction = sync.Class.define("DoorInteraction", sync.Behaviour)
DoorInteraction.version = "1"
DoorInteraction.requiredComponents = { DoorState }
-- Lifecycle, action and onStateChanged methods are supplied by the game.

local Door = sync.EntityClass:new("Door")
    :with(DoorState)
    :behaviour("interaction", DoorInteraction, {
        role = "authority",
        enabledBy = "interactionEnabled",
        observes = { "locked" },
        config = { allowLockedOpening = false },
    })
```

`DoorInteraction` supplies game-defined methods under the lifecycle/action contracts here.
A client can separately attach a presentation subclass to its local `Door` declaration
before binding; it does not need the authority implementation or its server-only fields.
The server does not install client presentation code by sending an attachment name.

Use this explicit flow rather than automatic method injection:

```text
declared requestOpen operation
  -> existing ingress and dispatch authorization
  -> Door:requestOpen(..., call)
  -> getBehaviour("interaction"), handling nil/reason explicitly
  -> behaviour:tryOpen(call), rechecking activation and game rules
  -> validated declared state changes
  -> DoorSystem processes eligible requested state in simulate
```

The entity operation handler remains the single network entry point. Method composition
does not select a behaviour by coincidentally matching `requestOpen`. Local action methods
should return explicit `Result`s for expected denials; an atomic handler must propagate
failure using its documented abort/error contract rather than ignoring it. Do not retain
the reused operation `call` context; copy only needed immutable identity/input values.

## Authority, enablement and prediction

An authority attachment runs only for local `authority` or offline `local` entities under
the current management grant. Server ghosts never activate it. Ownership, scope, membership,
parenting and a root's authority do not confer authority over another entity.

A presentation attachment runs only in an explicitly composed local presentation view,
normally a client's authorized mirror. Dedicated servers do not instantiate it merely
because they store ghosts. Offline presentation requires explicit composition. Its managed
state access is read-only, including in an offline/listen-server Lua state; use a
presentation-restricted entity/context view and preserve that capability through handles.
Behaviour method invocation cannot turn a read-only view into a writable authority handle.
This is an API correctness boundary, not a sandbox for malicious game Lua.

Requesting gameplay from presentation/input still uses an explicit authorized operation
binding. Local presentation does not create permissions or make the sender authoritative.
Prediction is deferred to a separate integration with `PredictionStep`, grants and
reconciliation in Phase 12. Do not run authority behaviours on clients as a shortcut.

`enabledBy` changes logical availability through declared state. No attribute means always
semantically enabled, subject to role/lifetime/readiness. Local suspension, activation
failure and resource readiness are different from replicated enablement. Disabling does not
despawn the entity or remove its schema components. There is no initially supported generic
`setEnabled` that silently chooses between local and authoritative state.

Both `getBehaviour` and an action method's activation check must refuse disabled/revoked
work immediately, even before deferred cleanup. Cached instances are not a bypass. Ordinary
setters still enforce current authority, reservations and types; caller-specific game rules
remain the action method's responsibility. The library does not wrap arbitrary Lua method
calls or grant authority to code merely because it inherits `Behaviour`.

## Lifecycle and post-commit ordering

Instances are local bindings, not durable identities. Their identity is the entity's stable
id/generation plus attachment name and non-reused activation generation. Never recycle an
exposed instance/context to represent another entity or activation.
Retire an exhausted generation space with `capacity_exhausted`; counters never wrap.

The lifecycle is:

```text
unbound -> bind -> activate -> active -> revoke -> deactivate -> unbind
                      |
                      +-> reported failure -> owned cleanup
```

Only eligible attachments need runtime instances. Disabled/other-role declarations consume
bounded metadata, not one idle Lua object per entity. Re-enablement may create a fresh
instance; callers cannot rely on instance fields or object identity surviving it.

1. Preflight bounded lifecycle/observer/owner capacity before committing a spawn or other
   managed transition that needs it. Staged entities never bind/activate or receive events.
2. At commit, install coherent state and revoke obsolete activation tokens/index eligibility
   before any game hook. No user method runs inside atomic apply.
3. Run teardown for ended bindings in reverse attachment order while required entity state
   is still readable, then the existing entity lifecycle hook. A transferred binding's
   old context is for cleanup only, not for new mutations in its former world.
4. Bind/activate newly eligible attachments in declaration order after the entity hook.
   Recheck liveness, generation, world and role before and after each method; a hook may
   have disabled/despawned the entity. Public lookup exposes only successful active instances.
5. Dispatch opted-in state reactions at their normal system slot, never recursively from
   a property setter or atomic apply.

For fresh spawn use `onSpawn`; mirror scope entry uses the same entity hook but a `scope`
behaviour cause. Enable/disable alone has no synthetic entity spawn/despawn hook. Local
world transfer tears down old-world bindings and rebuilds destination bindings around
`onWorldChanged`, preserving entity identity, not behaviour object identity. Zone authority
changes similarly use `onRoleChanged`. Unchanged eligible bindings do not restart on an
unrelated ownership or attribute change.

Terminal cleanup uses reasons `disabled`, `authorityLost`, `scope`, `destroyed`, `reset`,
`worldSwitch`, `transfer`, `recovery`, `shutdown` or `failed`, as applicable. Invalidation
is idempotent and immediate; non-blocking external cleanup may finish later under its own
handle. Cleanup errors do not skip other attachments or make an old activation valid.
If activation was entered and fails, run its deactivation cleanup; if binding was entered,
run unbinding cleanup even when binding failed. Runtime-owned registrations are revoked
independently of whether a game cleanup method returns successfully.

`onActivate` rebuilds resources/observations from installed state. It must not reset health,
grant loot, recreate STI members or repeat a one-time event. Initial gameplay values belong
in validated spawn/import data or an explicit command. Recovery restores a committed
revision first, then binds/activates with cause `recovery`; it does not replay `onSpawn`,
old state notifications, operations or gameplay creation. Post-commit failures cannot undo
the committed entity. Required startup behaviour activation failure prevents readiness;
later failures are visible through diagnostics/health rather than an implicit respawn.
Successful activation means local setup completed, not that every requested asynchronous
resource is ready. Verified content, native resources and game readiness retain their
separate gates; a behaviour must not report them complete merely because it queued work.

A removed server's reconnection invalidates old activation owners before accepting new
application work. It pulls successor state under the
[authoritative synchronization protocol](ClusterRecovery.md#synchronization-protocol);
locally newer fields/timers never merge into the survivor. Full rejoin creates fresh handles
and bindings even for the same stable entity id. Old completions/notifications stay fenced,
no gameplay creation is replayed, and former authority is not automatically returned.

## Scheduling and state observations

Reuse world `System` scheduling, not a second scheduler or per-instance clocks. For a world
whose local execution declarations include observing attachments, one runtime-owned
`BehaviourDispatchSystem` occupies the final constructor-system slot in server/offline
`postSimulate`, or client `present`.
It therefore precedes root contributions and later registrations in that same phase.
No dispatch system is installed in a view without observing attachments. It is not
removable/reorderable through game registration handles.

Lifecycle setup/teardown remains a post-commit boundary and does not wait for this slot.
Direct operation delegation runs at the operation handler's existing dispatch point. Typed
event listeners run at their hub's documented update point; they do not acquire a new
ordering relationship with replication or physics.

`observes` compiles to attribute masks and reverse indexes. After complete committed
authority changes or a coherent mirror apply, merge affected bits into at most one pending
mask per binding, plus bounded snapshot storage reserved for dispatch. There is no state
callback for the initial snapshot: activation reads it.
`onStateChanged` receives a read-only, invocation-lifetime view of the changed names and
latest applied revision, not old-value pointers or a promised list of every intermediate
write. Presentation uses `entity:latest(name)` when it needs authoritative received values
rather than an interpolated column. Sampling alone does not produce logical state changes.

At dispatch, snapshot the pending binding list/masks. New changes during dispatch wait
until its next invocation, including recursive mutations by a reaction. Recheck activation
before each call. Call once per pending binding in enqueue order; changes after its slot,
including later root `postSimulate` contributions, wait until the next tick. Cross-entity
order inherits enqueue/store ordering and is not a deterministic-replay promise.
The snapshot freezes notification eligibility, not world state: each call reads the current
coherent committed revision. Its change view identifies the snapshot's changed names and
the current revision; a newer value may already be visible even when its newly changed name
is queued for the next invocation. No old-value/revision snapshot is implied.
Bound work per invocation and retain undispatched masks fairly; never discard an admitted
notification merely to meet the budget. Coalescing represents current state, not an
occurrence history: use typed events when individual edges matter.

Continuous work remains a normal named `System` with an explicit phase and bounded query/
active set. Do not install one system per entity in `onActivate`. Root contributions are
already provisioned once under [Systems](Systems.md); behaviours do not invoke
`createSystems` on scope entry, recovery hooks or every activation.

## Events, resource ownership and deferred work

Behaviours are not `EventListener` subclasses. A game-defined `EventListener` subclass
explicitly delegates to an active behaviour. This preserves single inheritance and the
entity-independent hub; there is no string convention that automatically subscribes methods.

`context.owner` is a neutral core lifetime handle. Pass it as the existing
`hub:listen(..., { owner = context.owner })` option for activation-owned listeners. The hub
checks owner validity before invoking a listener and releases the registration on owner
invalidation, even if game cleanup raises. `world/` never imports `event/`; the hub consumes
the core handle and composition roots inject facades.

Local registration is not a network subscription. Acquire/dispose network subscriptions
explicitly and only when owned, or borrow a game-managed shared subscription without
closing it. Recovery/reconnect reauthorizes them under [Events](Events.md); it must not
duplicate listeners, rewind a durable cursor or automatically republish old occurrences.
Entity-associated historical events can outlive a behaviour and reach independent listeners;
they never recreate its live instance. Listener disposal is not proof of durable processing.

Each asynchronous request captures the entity generation, bound world/epoch, activation
generation and, where applicable, management/session/content revision. Cancel owned work on
deactivation where supported and always fence late completion before side effects.
Completion observers are class instances. Never retain a pooled callback context, yield
from a hook, pump nested world/hub updates, or use an untracked coroutine as a persistent
gameplay task. Resource setup cannot synchronously deliver a queued hub occurrence or an
asynchronous completion inside activation.

## Persistent state, timers and state machines

Persist gameplay modes, cooldowns, charges, random-generator state when required, and timer
progress in declared attributes under their proper audience/durability profile. Runtime
objects may cache only reconstructible values. `server` audience hides state from clients;
it does not itself make the state crash-durable.

For the first timer implementation use declared **remaining simulation ticks**, consumed by
a bounded system only while its authoritative gameplay rule is active. Disabled simulation,
process downtime and handoff gaps do not consume those ticks. For a door, keep motion mode
(`closed`, `opening`, `open`, `closing`), lock status and `closeTicksRemaining` separate.
Each timer follows its driving rule/system's explicit enable predicate; disabling an
unrelated interaction or presentation attachment does not implicitly pause timers/physics.
The fixed tick duration is part of recovery/handoff application compatibility; a change
requires an explicit timer-state migration, not reinterpretation of the stored count.
On reaching zero, commit the state transition once; recovery of zero must not repeat a
reward/event independently of its committed receipt/outbox.

Absolute deadlines require a declared timeline/epoch and an explicit restore/handoff
mapping. Do not compare one zone's local tick or monotonic process clock to another's:
there is no simultaneous cluster-global tick. Real-world/offline-expiring cooldowns need a
separately supported durable time policy, not `os.time` in a behaviour. Tick arithmetic
must remain within exact representable bounds and fail before exhaustion.

State machines initially use typed enums/orthogonal flags and ordinary class methods.
Validate transitions at one explicit entry point. Physics intent, native mutation and its
failure boundaries still belong to the supported physics binding; an atomic logical
transition does not atomically change native geometry.

## STI roots and imported members

An STI mapping chooses a constructor-registered entity class with fixed behaviour
composition. It may populate allowlisted typed attributes such as lock status; it cannot
name Lua modules, attach scripts, replace behaviour classes or provide executable filters.
Two imports of the same content receive distinct behaviour contexts and mutable state.

An extensible root can declare its own behaviours and independently contribute shared
systems. Member interactions remain on their member entities. Root lifetime, root authority
and assembly membership do not implicitly activate/control every member. Content-only reload
does not restart unchanged bindings; reconcile actual spawned/removed/changed member state.
The empty basic STI root declares no gameplay behaviours or mandatory presentation services.

## Compatibility, failures and limits

Attachments are trusted **local execution declarations**, not new wire schemas. No behaviour
id space or behaviour message is introduced. Attribute/operation changes keep their existing
schema/version rules. The client manifest never downloads behaviour classes/configuration
or server-only attachment requirements. A name-only generic client remains a data view.
Client-required local behaviours validate against the received fields/components before
`Ready`; a missing required dependency fails binding rather than being silently disabled.

Server attachment keys/order, class semantic versions, roles, data configuration and
requirements join the application/recovery compatibility digest, alongside systems/worlds.
Pure attachment changes do not pretend to change wire layout or prove method-body
equivalence. Pin compatible application builds; live composition replacement and rolling
mixed-behaviour cluster upgrades are unsupported.

Catch each lifecycle/state reaction at its documented boundary; delegated action failures
belong to the enclosing handler/system/listener, not another automatic retry boundary.
Report class/attachment/role/stage and optional bounded sanitized stack locations through
the component logger, never private state or arbitrary exception text.
A failed bind/activation becomes unavailable and its owner is revoked; continue unrelated bindings.
Do not retry it every tick. A new validated activation boundary may attempt again.
State-reaction exceptions are reported without replaying that invocation; earlier ordinary
writes remain, while explicitly atomic managed work follows [Transactions](Transactions.md).
Repeated/critical failures remain visible to health policy; do not silently claim readiness.

Bound attachments per class, descriptor depth/bytes, total active bindings, owner/listener
counts, pending observation masks/bytes, lifecycle depth, teardown backlog and dispatch work
per world/session and globally. Reserve observer storage before activation, coalesce only
current-state masks, and reject/refuse before mutation when capacity is unavailable.
Never evict a live activation, durable cursor or unresolved resource to admit another.
Game methods cannot be safely preempted; report over-budget time after return.
See [Buffering](Buffering.md) and [Performance](Performance.md).

## Engine concepts adopted and deferred

| Source | Adopt | Deliberately exclude initially |
| --- | --- | --- |
| [Unreal Actor Components](https://dev.epicgames.com/documentation/en-us/unreal-engine/components-in-unreal-engine) | Composable entity-scoped behaviour and explicit registration/activation | Its full Actor/scene-component hierarchy; automatic per-object ticking |
| [Unity Entities](https://docs.unity3d.com/Packages/com.unity.entities@1.3/manual/concepts-systems.html) | Separate typed state and world-scoped bulk systems | Its storage/runtime implementation, job system and automatic discovery |
| [Godot scene organization](https://docs.godotengine.org/en/stable/tutorials/best_practices/scene_organization.html) | Focused reusable parts and injected dependencies | A universal scene tree that merges transform, lifetime and network authority |
| [Bevy schedules](https://docs.rs/bevy/latest/bevy/ecs/schedule/index.html) | Explicit scheduling and controlled deferred work | General dependency solving and parallel execution |

These are design inspirations, not compatibility promises. Dynamic composition, prediction
behaviours, general state-machine/ability/effect/tag frameworks, behaviour trees and
coroutine workflows need separate measured use cases, capability contracts and phase gates.
They are not prerequisites for the standalone core.

## Implementation sequence and verification

R017/R077-R078 preserve the distinction between committed state, local setup and playable
resource readiness. Startup-required activation failure keeps admission closed; later
failure revokes resources and reports health for explicit supervised repair. Repair uses a
fresh activation and installed state, never another spawn/loot grant or an implicit
transaction rollback.

Remaining simulation ticks pause under dropped catch-up/inactive simulation; monotonic
session/lease deadlines do not. State reactions remain coalesced latest-state views, not
every gameplay edge. Demonstrate rapid toggles and changes during dispatch alongside typed
occurrences for edges and the selected durable profile when an edge must survive failure.

Phase 3 stores inert attachment descriptors without importing runtime classes. Phase 5
validates/freezes local authority bindings, lifecycle and the normal-system dispatcher;
Phase 5a proves abort/post-commit boundaries; Phase 6 adds client binding and coherent mirror
reactions; Phase 6a proves world moves; Phase 8/8a proves recovery under the chosen durability
profile. Phases 14/16 additionally prove fencing/takeover. Phase 12 may separately design
prediction integration; its existence does not make predicted behaviours supported.

Required focused fixtures and failure cases are in
[behaviour acceptance](Testing.md#entity-behaviour-acceptance). No runtime tests exist yet;
documentation checks cannot establish correctness or performance of this planned runtime.
