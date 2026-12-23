# Object model

The implemented class bootstrap bounds ancestry at 64 classes, rejects malformed parent
chains, and provides `Class.isInstance`/`Class.assertRole` for identity-based runtime role
checks. Required operations must be class-owned overrides rather than inherited abstract
methods or per-instance callback fields. Core logger/site, event-listener and
completion-observer ports use them.

> **Status: initial bootstrap implemented; most roles planned.** `core/Class.lua` provides
> single inheritance and type inspection; core logger/site, event-listener and
> completion-observer roles also exist. Local `EventEmitter` dispatch is implemented;
> typed EventHub/owner-handle integration and other roles remain target contracts.

All library behavior belongs to classes. Public extensions and internal behavior use
instances of established library base classes and override their methods; standalone Lua
functions, function-valued callbacks, and function-only adapters are not library APIs or
implementation mechanisms. This rule includes private helpers, event dispatch, asynchronous
completion, generated bindings, and codecs. Lua implements methods as functions on class
tables; a method called on its owning object is not a standalone function.

LÖVE, LuaSocket, Lua, and other host runtimes have their own external entry points and
functions. An adapter may implement a platform-required entry point to delegate immediately
to an adapter instance; this boundary is not a library extension API. Lua built-ins and
runtime-internal invocation remain external dependencies, not library-defined callbacks.

## Patterns and contracts

| Purpose | Pattern | Required base and method | Ownership |
| --- | --- | --- | --- |
| Lifecycle and typed events | Observer | `EventListener:onEvent(...)` | Registration retains a listener instance and returns a disposable handle; each event documents its arguments. Typed events supply occurrence and context. |
| One-shot asynchronous result | Observer | `CompletionObserver:onComplete(handle, result)` | A request or transfer handle retains each independently disposable registration until delivery/reclamation; callbacks run only on its owner's bounded update. See the [implemented completion owner](NonBlocking.md#implemented-completion-ownership). |
| Incremental runtime progress | Reactor / State | Feature-owned state machines and compatible asynchronous adapter instances | Bounded updates drive readiness and completion without thread waits; see [Non-blocking execution](NonBlocking.md). |
| Local atomic work | Command | `AtomicCommand:execute(tx)` | `world:atomic(command)` executes once synchronously in a mutation scope. |
| Cross-slot transaction construction | Command | `TransactionCommand:execute(tx)` | The coordinator invokes the command after bounded reads; it never silently reruns it. |
| World systems | Template Method | `System:update(world, dt)` | The scheduler owns the invocation order and error boundary; system instances declare name, phase and atomicity. |
| Server-wide systems | Template Method | `ServerSystem:update(server, dt)` | Separate base and before/after-world phases; runs once per Server fixed tick, not a cluster-global singleton. See [Systems](Systems.md). |
| Entity-scoped decisions/resources | Composition / Template Method | `Behaviour` and its bind/activate/deactivate/unbind methods | Named immutable attachments create local entity/activation instances; no implicit ticking, RPCs or durable instance fields. See [Entity behaviours](Behaviours.md). |
| Extensible STI world roots | Inherited entity / Factory Method | `StiWorldEntity:mapObject(context, object)`, `:createSystems(context)` | Constructor-selected entity subclass; maps only to registered definitions and contributes root-owned world systems once during provisioning. See [Environments](Maps.md). |
| Component world extensions | Observer | `WorldExtension` | A per-world subclass instance observes the associated component's lifecycle and state changes. |
| Authentication | Strategy | `Authenticator:authenticate(request)` | The session invokes an injected instance within admission budgets. |
| Connection group authentication | Strategy | `GroupAuthenticator:authenticateGroup(request)` | `GroupAuthenticator` extends `Authenticator`; its inherited single-session bridge delegates to the game-defined group method. |
| Initial join world | Strategy | `JoinWorldPolicy:select(request)` | The server invokes the configured instance after authentication; the default selects `server.world`. |
| Initial game-defined session values | Strategy | `SessionStateInitializer:initialize(request)` | Optional, server-owned bounded initialization before the initial snapshot; deferred completion never blocks or overwrites a resumed record. |
| World transition intent and preparation | Strategy / Observer | `WorldTransitionPolicy:intent(context)`, `WorldTransferPreparationPolicy:select(request)`, `EventListener:onEvent(progress)` | Headless intent is client-local; optional pre-commit preparation is server-authorized. Neither bypasses world or asset safety. See [World transitions](Worlds.md#headless-transition-policies-and-progress). |
| Asset classification | Strategy | `AssetSafetyPolicy` | The optional transfer module uses a client-owned policy and bounded validators; decisions cannot override hard safety limits. See [Required assets](Assets.md). |
| Interest, partition, failover and rebalance | Strategy | `InterestPolicy`, `Partitioner`, `FailoverPolicy`, `RebalancePolicy` | Each feature specifies its method and validates its base class. Named built-in options select built-in strategy instances. |
| Interpolation, location and prediction | Strategy | `Interpolator`, `Locator`, `PredictionStep` | Feature-specific methods operate on the declared input and never bypass authority or clock rules. |
| Upload approval and local filtering | Strategy | `UploadPolicy:allow(peer, info)`, `EventFilter:matches(event, context)` | Policies are local objects; remote clients cannot supply executable filters. |
| Content object descriptions | Factory Method | `MapObjectFactory:create(context, object)` | The optional STI importer invokes a game factory to describe staged members/resources for one root/revision; it does not mutate World immediately. See [Environments](Maps.md#planned-api). |
| Serialization | Strategy | `FormatCodec:write`, `:read`, `:skip`, `:validate` | A bound codec owns a compiled format plan and delegates to typed codec objects. |
| Transport, storage and integrations | Adapter / Strategy | `Transport`, `FileStore`, `SnapshotStore`, `Exporter`, and their feature-specific bases | Inject a subclass instance, not a function or an unrelated table. |
| Component diagnostics | Scoped facade | `Logger:child`, `Logger:site`, `LogSite:emit` | Each runtime component owns a dedicated handle; core role bases/no-op handles avoid upward dependencies. Shared declarations/value objects use their owner, not one logger per field. |
| Diagnostic logging destinations and encodings | Adapter / Strategy | `LogAdapter:writeBatch`, `LogFormatter:format`, `AsyncLogSink` | Bounded routes receive safe records/bytes; sinks are borrowed unless transferred. One `Logging:configure` profile applies library-wide, default text; no component/route format override or arbitrary conversion callback. See [Logging](Logging.md). |
| Schema declarations and values | Builder / Value Object | `Schema`, `EntityClass`, `SessionStateClass`, `Operation`, `Result`, and their documented class contracts | Immutable definitions and values hold data; builders and factories perform construction through class methods. |
| Runtime composition | Facade / Mediator | `Server`, `Client`, `Dispatcher` and their owned components | The facade composes the layers; the dispatcher routes to object methods without owning game behavior. |

These are role-specific base classes, not one universal behavior class. Each base defines
documented signatures, required overrides, errors, lifecycle and resource ownership.
Construction or registration rejects an unrelated object or missing required override
with a named error. Tests and host-supplied providers also subclass the relevant base.
Optional modules own their optional bases; core modules must not import optional modules.
Each concrete class inherits its appropriate role base; the common object and class-factory
bootstrap are the roots of the hierarchy. Static factory methods belong to their owning
class or factory object, including the `WireTypes` factory class exposed as `sync.types`.

## Defining an extension

```lua
-- Illustrative game code; the class API and system base are planned.
local MovementSystem = sync.Class.define("MovementSystem", sync.System)

function MovementSystem:update(world, dt)
    -- Update this system's entities using the supplied world.
end

local registration = world:addSystem(MovementSystem:new({ name = "movement", phase = "simulate" }))
world:removeSystem(registration)
```

`Class.define` is the class factory's method. Library and game-defined subclasses use its
single-inheritance model, provide required constructors and methods, and keep each base's
failure and lifetime contracts. Entity and service operation handlers and entity lifecycle
hooks remain methods: their runtime instances implement the applicable entity or service
base contract. The schema-specific entity/service class hierarchy carries declared
operation contracts; per-world runtime classes preserve those inherited contracts and
install the receiving methods or callable sending bindings without changing the shared
definition. Role-base constructors used by these examples accept their documented named
fields; they must validate and retain required dependencies for the object's lifetime.
Entity component methods use ordered composition, not multiple inheritance: class methods
take precedence, followed by components in declaration order, then inherited base methods.
See [Entities](Entities.md#components-with-behavior).

Named behaviour attachments do not participate in that component-method lookup.
`entity:getBehaviour(name)` provides explicit access; delegated local actions recheck
activation and game rules. A behaviour is not an event listener or a world extension:
compose a separate `EventListener` subclass and use its activation's neutral owner handle.
An entity subclass replaces an inherited attachment only through explicit
`:replaceBehaviour`, not duplicate declarations or multiple inheritance.

Event registrations take listener **objects**, not bare or bound method references.
Command objects own their inputs explicitly; do not capture mutable state in anonymous
closures. Constructors accept the illustrated named fields and retain the supplied objects.
Event dispatch, transaction isolation, operation receipts and durability retain
the behavior in their feature documents; using an object does not add stronger guarantees.

## Internal and generated behavior

Internal helpers are methods on their owning classes. Iteration uses iterator objects with
methods, including an object `__call` method where Lua generic `for` requires a callable
value; the library does not expose a standalone iterator closure. Send-side operation
bindings are callable objects with a class-defined `__call` method, not generated standalone
stubs. Their colon-call syntax and per-world binding semantics stay unchanged.

`FormatCompiler` compiles schema metadata into bounded codec plans and class instances.
It does not generate source chunks, standalone functions, or arrays of function closures.
Pre-existing class methods and typed codec objects perform encoding and decoding. The
previous straight-line source-generation performance assumption is retired; measure the
object-based path and revise performance targets only with evidence. Untrusted manifest
data never becomes executable Lua.

## API stability and versioning

The public API is the documented class constructor, method signature, result/error contract,
and semantic guarantee; callers must not depend on private fields, cache layout, object
identity of internal helpers, or a specific `__call`/iterator implementation. A public
method may move internally without a compatibility break if its documented behavior remains
the same. A change to a wire-visible guarantee requires the protocol/bootstrap version rules
in [Schema](Schema.md), even when the Lua method signature does not change.

Before the first release, publish a library versioning policy that distinguishes API
compatibility from wire compatibility. Until then, every public signature or guarantee
change is treated as breaking, called out in the roadmap decision log, and checked against
the README example, generated API reference, and all registered extensions. Example code is
illustrative unless a document explicitly labels it as a stable runnable fixture.

## Verification

Keep each extension role small and provide a minimal reference subclass with construction,
admission, update, completion, cancellation and ownership examples (R010/R030). Shared
conformance exercises only the selected capabilities, including partial-construction
failure and teardown; a custom type additionally proves bounded read/write/skip behaviour.
Neither class inheritance nor a manifest declaration establishes capability correctness.

- Check every public extension, internal helper, handler, iterator, binding and codec path
  for ownership by a class and the required base-class relationship. Reject bare functions,
  unrelated tables and missing required overrides at the relevant registration boundary.
- Exercise listener disposal, reentrancy, async completion, command errors, transaction
  rollback, policy errors and provider failure without changing their existing guarantees.
- Verify behaviour-role validation, named delegation, inherited attachment replacement,
  read-only presentation views, activation-owner cleanup and no serialized runtime objects;
  see [behaviour acceptance](Testing.md#entity-behaviour-acceptance).
- Run architecture checks on library-owned source, with narrowly documented exceptions for
  adapter-required host entry points. Check generated bindings and codec plans too.
- Benchmark allocations, throughput and frame times for object-based dispatch and codecs
  against the targets in [Performance](Performance.md); targets are not measured results.
