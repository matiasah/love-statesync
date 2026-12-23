# Entity-backed environments and optional STI import

> **Status: design, not implementation.** This document replaces the earlier one-map-per-world
> integration sketch. `Environment`, `Door`, `Item`, and content fields below are illustrative
> game classes, not new library classes. The generic STI root classes described below are
> the explicit bundled integration exception; concrete gameplay classes remain game-owned.

A **World is a logical simulation, identity and isolation namespace**, not the physical
environment inside it. A game's map, level, building, ship, terrain section, or generated
room is an ordinary entity or composition of entities. It can have a transform, state,
operations, physics and a lifetime like any other entity.

The core must not acquire `world.map`, `World:loadMap`, a current-map identifier, map-derived
world dimensions, or map-change events. A world exists and replicates without any content
loader, spatial component, physics backend, asset service or STI runtime dependency. The
Server composition root provisions its configured root entity separately; World does not
become the root's map object.

## Model and ownership

```text
 World W: ECS namespace and scheduler, not a physical map
 |
 +-- Environment A: game entity, content reference and declared mutable state
 |     +-- Door A: game entity, own state/operations and optional body
 |     +-- Item A: game entity; may detach and outlive A
 |     +-- local render/collision resources: reconstructed, never wire objects
 |
 +-- Environment B: independent entity; may reuse A's immutable content
 +-- other entities: characters, services represented as entities, projectiles

 Optional PhysicsContext: spaces and bindings explicitly associated with W
 Optional import adapter: content -> staged entity/resource construction
 Optional client presenter: entity state + verified content -> local visuals
```

The branches illustrate game-defined composition, not automatic parenting or ownership.
No built-in door/item classes or implicit object tree are required. The basic STI root is
a replaceable integration entity, not a physical-map field on World.

| Concept | Authority and lifetime |
| --- | --- |
| World instance | Owns entity membership, stores, systems and logical tick boundaries. World destruction refuses live entities/references under [Worlds](Worlds.md). |
| Environment root | Game-declared entity with ordinary stable identity, optional spatial transform, content reference/revision and replicated state. Multiple roots may coexist or move independently. |
| Stateful part | Ordinary entity when it needs independent identity, operations, audience, control, physics, persistence or scope. A door's open/locked state and an item's pickup/ownership state live here, not in an STI object. |
| Immutable content | Validated geometry, visual definitions and spawn templates. Shared by content identity; not a save of current gameplay state and never executable network data. |
| Native/render resource | Local adapter-owned or explicitly borrowed object associated with a live entity/binding generation. Rebuildable under the applicable capability; never a network identity. |
| Game assembly registry | Bounded game/adapter bookkeeping for exact root, revision and generated-member identities. It does not replace entity state, authorize calls or live on `World.map`. |

Two roots can reference the same content within one world and still have different doors,
inventories, damage and poses. Two worlds can contain copies of that content without sharing
entity state. A low-level empty World needs no placeholder environment; the Server preset
separately provisions its designated bootstrap root even when it has no content.
Destroying an ordinary root is not destroying its world; the designated root instead stays
pinned until controlled world retirement. Replacing content is not a session world switch.

## Extensible STI world entity classes

The default server composition supplies one **designated bootstrap root per configured
world**. It is an ordinary entity selected from the constructor registry, not the only
environment allowed in that world. The registry associates it with its world for provisioning
and teardown. Clients observe it through ordinary authorized entity replication.

| Class / method | Contract |
| --- | --- |
| `sync.sti.StiWorldEntity` | Base entity archetype/runtime contract for STI-backed provisioning. Defines mapping and world-system contribution methods; its base implementation rejects importing until mapping is provided. |
| `sync.sti.BasicStiWorldEntity` | Concrete default derived from `StiWorldEntity`; maps typed STI object keys through an explicit allowlist into registered game classes and contributes no systems by default. |
| `EntityClass:extend(name, options?)` | Derive a named entity definition in the selected schema with one entity base, inherited fields/operations and overridable methods. Used to extend either STI class without replacing unrelated behavior. |
| `root:mapObject(context, object)` | Return a `Result` containing one entity description or an explicit decorative/ignore disposition; failures carry a stable reason. It must not spawn or register classes. Basic mapping behavior is defined below. |
| `root:createSystems(context)` | Return a bounded ordered list of fresh `System` subclass instances; default is empty. Provisioning registers them once as root-owned world systems. See [Systems](Systems.md). |

These are real inherited entity contracts, not subclasses of an unrelated loader or a
function-valued configuration table. `:extend` fixes inheritance before schema freeze.
Methods can override mapping alone and keep all default content lifecycle behavior.
Inherited attributes/operations cannot be redeclared with conflicting wire types or names;
extend with new uniquely named fields or deliberately introduce a new schema version.
Registration closes over inherited component and operation definitions. Built-in root
templates are instantiated/interned into the chosen schema, including `:extend(name,
{ schema = schema })`; they never attach one schema's mutable definitions to another.
Unrelated user definitions from different schemas are rejected.

The basic root declares `contentId` and `contentRevision` as `optional(string8)` attributes
(at most 255 UTF-8 bytes each) and `assemblyRevision` as `uint32`, all on-change.
Neither content id nor revision is a local
file path or permission token. Content references are absent for an empty root; both must
be present together when an import is requested. Revision zero represents no activated
assembly; committed replacements increment without wrap and fail explicitly at exhaustion.
Counter/string bounds use the declared schema types and limits. Content metadata audience
must match the game's access policy; default public metadata is inappropriate for secret
content. A game can choose a separately declared compatible root contract for other audiences.

By default the basic root is a non-spatial metadata/composition entity. Mapped children can
have spatial transforms and bodies in explicitly configured world-coordinate spaces.
A subclass may add the spatial component before freeze for a movable root/anchor; that
selects the optional spatial capability. Its mapping explicitly chooses local versus world
coordinates and required parent dependencies. No-op roots do not become invisible physics
bodies or place every child at the origin. Physics/resources are instantiated only when
explicitly configured with capable backends.

### Construction-time registration and defaults

`Server:new` captures the entity-class registry and ordered world configurations described
in [Worlds](Worlds.md#construction-time-world-configuration). Every class a mapping can
produce, including custom root subclasses, must already be registered there. The standard
default root definition is inserted explicitly by the composition preset when `worlds`
is omitted. No content object can introduce a class after construction or schema freeze.

The class-only default is available before the optional importer: an unconfigured server
gets one empty basic root, not an implicit file load or hardcoded map. The preset's declaration
and extension logic live in `integration/sti/`, outside core layers, with no `sti`, graphics,
socket, filesystem or physics imports. `adapter/sti/` contains the separately enabled
reader/resource/presentation implementation. This split allows default provisioning without
requiring STI at runtime or making the packet/session layers know about it.

With explicit worlds, each configuration must select its designated `StiWorldEntity`
subclass and immutable mapping/options; different worlds may select different subclasses.
The same class can serve several worlds, but each gets a different entity and fresh system/
resource instances. The configured root is created/adopted during startup before world
admission; its existing identity is restored on recovery rather than spawned again.

### Basic entity mapping

The basic class uses a constructor-configured, immutable `mapping` dictionary:

- The key is the object's nonempty Tiled class, or legacy type when class is absent.
  Conflicting nonempty class/type values are rejected, not selected by accident.
- An entry names a registered entity definition and an explicit allowlist of property-to-
  attribute assignments, typed defaults, and any supported coordinate/body-description
  conversion. Server-owned reserved identity, authority, role and membership fields cannot
  be populated by a remote object property.
- The importer supplies object id, root identity, content revision and coordinate metadata
  in a bounded context. A mapping yields descriptions; the existing preparation/activation
  path validates values against the frozen schema and allocates normal identities.
- Empty untyped decoration produces no gameplay entity. Unknown nonempty class/type,
  conflicting ids, unknown attributes or incompatible values fail preparation unless the
  constructor mapping explicitly marks that type decorative/ignored.
- Freeze/compile validates every allowlisted target against the server registry. A custom
  `mapObject` may choose among registered targets, but every returned description is still
  checked; an unknown class fails that import and cannot register code from content.
- Clients consume replicated children, never run authoritative mapping from content.
  Reload, restore and re-entry reconcile saved member associations/tombstones before any
  creation; they cannot duplicate members or reset mutable state.

The mapping method's success value is either
`{ kind = "entity", class = definition, values = typedValues }` or
`{ kind = "ignore", reason = configuredReason }`; a failure is a normal failed `Result`.
The importer, not the returned value, attaches the validated context's root/revision/object
key. Object input cannot override that identity. Bounded supported resource descriptions
are staged separately through the configured backend, not smuggled into `values` as userdata.
Context contains the immutable mapping configuration, selected world/root and validated
object-local key; methods cannot change it to escape another world's registry.

Property mapping alone does not guess pose or body geometry. For a spatial target, an entry
must explicitly supply a supported `pose` convention: world versus spatial-root coordinates,
positive finite `unitsPerPixel`, and declared position/angle attribute names. The reader
normalizes supported layer offsets/object origins and converts angles to the transform's
degree convention before validation. Missing/unsupported spatial conversion fails preparation
rather than stacking objects at a default origin. Non-spatial mappings need no pose.
Collision settings likewise require explicit supported descriptors and physics capability;
an STI object type is not an implicit body or a physics-space selector.

Games override `mapObject` for alternate property conventions, procedural selection or
custom descriptors. They can override `createSystems` independently for gameplay systems;
neither method replaces authority, quotas, state capture or safe native activation.

### Behaviours on roots and mapped members

Declare named [behaviour attachments](Behaviours.md) on registered root/member classes
before Server construction. Mapping selects an existing class and allowlisted state; it
cannot attach scripts, replace behaviour composition or supply executable configuration
from Tiled properties. A door's interaction behaviour lives on the door, not a root-wide
dispatcher that infers control of every member.

Roots may independently compose behaviours and contribute shared systems. Behaviour
activation never calls `createSystems`; that provisioning factory retains its once-per-
authority-lifetime contract. The basic empty root has no gameplay behaviours or mandatory
presentation dependency. Reused content produces distinct member instances/activation
owners; restore adopts state and rebuilds resources without replaying object spawning.
Content-only reload does not restart unchanged bindings. Changed member state uses the
normal coalesced observation contract; member replacement follows actual entity lifecycle.

### Extension example

```lua
-- Illustrative game definitions; all declarations precede Server construction.
local GameWorld = sync.sti.BasicStiWorldEntity:extend("GameWorld")

function GameWorld:createSystems(context)
    return {
        DoorSystem:new({
            name = "doors",
            phase = "simulate",
            root = context.root,
        }),
    }
end

local objectPose = {
    space = "world",
    unitsPerPixel = 1,
    x = "x", y = "y", rotation = "rotation",
}

local server = sync.Server:new({
    entityClasses = { GameWorld, Door, Item },
    worlds = {
        {
            name = "outside",
            worldEntity = {
                class = GameWorld,
                mapping = {
                    door = {
                        class = Door, pose = objectPose,
                        properties = { locked = "locked" },
                    },
                    item = {
                        class = Item, pose = objectPose,
                        properties = { kind = "kind" },
                    },
                },
            },
        },
    },
})
```

`Door`, `Item` and `DoorSystem` are game-provided definitions/classes; the two entity classes
in this example include compatible spatial attributes. Property mapping
entries use source-property names as keys and declared target attributes as values. The
example provisions an empty root unless content is explicitly supplied through a configured
compatible import source. Supplying content at startup participates in bounded startup
readiness; it does not make `Server:new` do I/O.

The constructor's optional `stiImporter` is an injected `StiAdapter` subclass instance with
its content/resource capabilities. A world entry may specify
`worldEntity.content = { id = contentId, revision = contentRevision }` as its desired
immutable startup source. The importer resolves that logical reference through its
configured server-side reader, never an inbound file path. Without a compatible importer
the requested content fails startup explicitly; omission leaves the root empty.
The basic root's content/revision attributes describe the **committed** assembly, not merely
the pending source; provisioning owns their coherent update. Its `values` option initializes
declared game fields and cannot manufacture a completed import by setting managed revisions.

## Representing state and identity

Use the smallest ordinary entity model that preserves the required behavior:

- Put immutable, decorative geometry in shared content, not one replicated entity per tile.
  A static compound collider can use one root body's multiple fixtures where the backend
  supports it. A root need not have a body merely because its content has colliders.
- Use separate entities for independently mutable/interactable parts. Doors, containers,
  dropped items, destructible sections and moving platforms are examples, not mandatory
  library categories. Keep bounded aggregate state on a root only when the parts genuinely
  share identity, audience, update rate and lifecycle.
- A game-declared optional `entity` reference can record assembly membership. Mark it as a
  dependency only when observing the member actually requires observing the root.
  Membership is not automatically a transform parent, physics-space anchor, controller,
  collision relationship or cascade-despawn rule.
- Parent a member's transform only if its pose should be relative to the root. A picked-up
  or detached item must explicitly update its membership, parent and body-space references
  as required; a later root unload must not destroy it by an old import-list entry.
- Treat a content-local object id as a template key, never as an entity id. Import records
  key it by root stable identity and content revision; live entity ids use normal allocation.
  Duplicate/ambiguous local ids fail preparation. Shared content must never alias instances.
- A content revision referenced by a live root is immutable. Use on-change attributes for
  a revision that may change; `send = "initial"` cannot communicate a later replacement.
  A bounded game format identifies content, version and supported feature set. Unknown
  versions fail explicitly; the core schema does not learn tile or object-layer semantics.

Mutable geometry, collision enablement and destruction must be represented by declared
state or a bounded versioned descriptor that survives capture. Editing an STI table or native
fixture alone is not authoritative state. Restoration applies saved member state and
tombstones before activation; it must not respawn picked-up items from a pristine template.
Procedural content needs a pinned generator version/seed plus all non-recomputable changes,
or a validated immutable generated descriptor; no cross-platform determinism is assumed.

## Physics: environment, frame and collider are different

An environment root may have a body, anchor a space, do both in a valid containing-space
configuration, or do neither. Use [Physics](Physics.md) without a map-specific solver:

| Composition | Correct behavior |
| --- | --- |
| Outdoor terrain and a character that must collide | Put their supported bodies in the same explicitly selected physics space. |
| Door attached to terrain | Give it an independent body and state when it moves; use a supported hinge/joint or explicit kinematic driver. Parenting alone does not create physical attachment. |
| Moving platform in a shared scene | Use supported kinematic/dynamic motion in the shared space; do not move a static body every frame by hidden teleports. |
| Ship with an isolated interior | The ship entity may anchor an interior space. Interior bodies collide with each other, not automatically with bodies in the containing space. |
| Item exiting the ship | Explicitly transfer its body/frame with the existing pose/velocity and dependency rules; do not infer a world switch. |
| Environment with many collision pieces | Use bounded fixtures on supported bodies or several entity/body bindings. One entity still has at most one transform-driving body. |

The combined transform, anchor and joint graph must remain valid and bounded. A root cannot
be a member of its own anchored space. Native bodies belong to a physics space, never to a
map file or to `World.map`. Environment geometry becoming unavailable must not silently
remove authoritative collision or let a client assert that a blocked door is open.

Preparation/replacement stages inactive native objects outside locked callbacks. At commit,
exactly one representation is active. Unsupported geometry, borrowed lifetimes or an unsafe
activation capability cause refusal before mutation; post-commit native uncertainty fences
the affected simulation and reports failure, following the physics contract.

## Spatial queries, interest and authority

The old `maps:gridOptions(map)` world-setup path is retired. Interest and partition strategies
receive explicit neutral configuration from the game. A finite policy extent is a policy
configuration, not a `World` property derived from the first environment loaded. Importing,
moving or removing a root must not silently resize a grid or change cluster slot assignment.

Environment bounds are per-entity facts supplied through the existing bounds/locator
contracts and expressed in synchronized-world coordinates. A very large root may use
authorized group relevance or a game-supplied extent-aware interest policy; a point-locator
radius alone does not prove that the complete terrain is relevant. Independently streamed
sections should be separate entities, not one unbounded all-relevant assembly.

Dependency closure stays within audience/world authorization and per-peer caps. Seeing a
door cannot reveal a hidden environment merely because it names the root. On an unsatisfied
required dependency, withhold/fail the dependent view through the existing replication rules,
not by broadening permissions. Scope exit removes a local mirror/presenter only; it never
despawns the server's environment or authorizes re-importing its gameplay objects.

## Assets and readiness

An entity's content reference is not asset authorization, a file-transfer request or proof
that a client can use the bytes. Keep [Assets](Assets.md) server/world scopes unchanged:

1. The game publishes verified immutable content through an explicitly configured store/
   catalog, or uses trusted locally installed content. No asset service is required for a
   world or for an entity that has no external content.
2. Server-wide/world-wide required bundles remain admission/presentation prerequisites for
   that scope. Mark content required only when every admitted session in that scope may
   receive its names and bytes; do not put secret environment data in a public world bundle.
3. Optional or newly introduced content uses the existing authorized request-batch safety,
   approval and quota rules. A reference never widens the catalog ACL. There is no new
   `environment = root` file-scope option in this design.
4. An already joined session keeps its pinned required bundle. Publishing a new root or
   asset revision does not retroactively change that bundle. The game coordinates explicit
   authorized downloads and per-instance preparation before relying on new presentation.
5. Entity replication may continue while a presenter prepares. Logical replica installation,
   verified bytes, local parsing/resource readiness and game readiness are distinct.
   `joined` does not mean every optional environment renderer or collider exists.
6. If gameplay requires content before input, the server's game policy gates the affected
   control grant/operations until its chosen preparation contract completes, with a deadline
   and failure outcome. A client readiness report is untrusted; server collision and
   authorization remain authoritative. Do not pause all sessions or create a world switch.

Pending loads are keyed by session/world epoch, root handle generation, content revision
and local policy version. On scope exit, replacement, despawn or revocation, cancel the job
and fence late completions. Never install a resource into a reused root handle. Cache entries
may share verified immutable bytes; readiness, mutable state and approval remain per instance/
session. Shared-client sessions do not gain each other's access through that cache.

For world transfer, publish/authorize the destination's necessary content before exposure or
use the existing destination preparation barrier. A resource's old world scope does not move
with its entity. A failed download after a committed transfer cannot restore old-world access.

## Lifecycle and failure contract

The game owns environment assembly and replacement intent. The optional importer only
constructs the exact authorized assembly requested; clients never spawn authoritative
children from downloaded templates.

| Stage | Required behavior |
| --- | --- |
| Prepare | Resolve one immutable revision; validate schema/class bindings, duplicate keys, geometry, dependency closure, authority and quotas. Parse/build in bounded asynchronous batches; retain the old active revision. |
| Stage | Reserve entity/store capacity and inactive owned resources. Staged members do not tick, collide, emit operations or enter replication. A visible staging root, if used by the game, explicitly has no active assembly yet. |
| Validate commit | Recheck root generation/revision, world membership, authority/fencing, dependencies and reservations on the owner thread. A transfer or replacement invalidates stale preparation. |
| Activate | Publish the sealed entity changes at a safe tick boundary using supported atomic mutation/physics gates. Root revision and associated member state switch together on the authority. Never publish a partial assembly as success. |
| Present | Replicate ordinary entities, then build local resources from current state. Cross-entity packet delivery alone is not an atomic visual switch; keep a required assembly hidden until a bounded game-declared readiness barrier completes. |
| Retire | Release only resources and still-associated members named by the sealed retirement policy. Resolve borrowed bodies, joints, dependent spaces and detached/surviving entities explicitly. |

An importer must reject activation before mutation if its final sealed work cannot fit the
configured atomic-commit bound. Large content is split into independently activatable
sections by the game; asynchronous preparation is not permission for an unbounded final
spawn loop. [Transactions](Transactions.md) do not roll back arbitrary STI or physics calls.
Cross-slot atomic replacements require the supported strict coordination path; otherwise
co-locate a bounded group or reject it. Do not label ordinary sequential spawns atomic.

Before activation, timeout, cancellation, invalidation, parse/native-construction error or
budget exhaustion disposes staging and leaves the previous assembly usable. An initial
attempt leaves no half-active assembly. After activation, failures are reported against
the committed revision; cleanup may be retried under bounds, but no silent rollback or
duplicate child creation is allowed. A resource failure cannot undo an unrelated world.

Reload creates a new content revision; it is not "despawn everything in this world."
Default to refusing reload while dependent members, occupants, joints or mutable state
lack an explicit migration/retirement policy. Preserve stable member identities only for
an explicit compatible mapping; removed members follow normal despawn/tombstone rules.
Never reset a live door or resurrect a collected item simply because content was reread.

Repeated preparation/activation uses a bounded request identity and root/revision
precondition. Duplicates within the retained request lifetime return the same handle/outcome.
An expired/unknown attempt must reconcile current authoritative assembly state before retry;
it must not blindly spawn the template again.

External removal of a native or STI object is reported as a local resource fault; it does not
silently delete replicated state. Rebuild from current authority or fail/fence as appropriate.
External entity despawn or transfer invalidates import records by generation; cleanup cannot
delete a later entity that reused a local slot. Ordinary root despawn requires an explicit dependency
policy; transform parenting alone is not an automatic assembly destructor. The designated
bootstrap root additionally uses the world-lifetime pin until controlled retirement.

## Transfers, clustering and recovery

- Moving between environments in the same world is an ordinary game membership/transform/
  physics-space change. It does not change `peer.world`, world epoch or session identity.
- A world transfer moves a validated entity/dependency closure, not "the map." Include
  required children/spaces/joints or explicitly detach survivors. Referencing the same
  content at the destination does not merge environment instances.
- Zone management follows existing slots, authority and physics affinity. Sharing an
  immutable file or being listed in an import registry does not force co-location; bodies
  that interact in a space still obey [physics affinity](Physics.md#clustering-recovery-and-transactions).
- All-world replicas and snapshots carry declared environment/member state, content
  references, stable identities and any required game-declared spawn/tombstone ledger.
  Resource pointers, STI tables and local load status are not serialized.
- Only the authoritative manager creates gameplay members from content. Recovery and
  baseline application adopt restored entities; they do not replay initial spawning.
  Takeover rebuilds supported local resources from the exact declared revision and state.
- A missing content revision, incompatible adapter or unavailable native reconstruction
  capability keeps the affected simulation unready/fenced with an explicit reason. Do not
  substitute the newest file, empty collision or pristine state and claim recovery.
- Content publication/pinning has its own storage retention contract. A world checkpoint is
  not an implicit backup of referenced files; retain every revision required for its supported
  recovery horizon. Durable receipts cannot make arbitrary importer side effects durable.

## Optional STI adapter

STI is one possible game integration, not the expected map representation for every game.
The optional `adapter/sti/` remains outside the stack. The game injects STI or validated data;
the adapter never requires STI from core, sets `World` fields or selects a global map.
Headless authority can consume supported inert content without a graphics module or STI.

### Planned API

These are adapter contracts, not `World` methods. They use the existing `Result`,
completion-handle and subclass-based extension conventions.

| API | Contract |
| --- | --- |
| `StiAdapter:new(options)` | Inject bounded content reader/resource backend, limits and optional local STI integration; validate capabilities without loading content or blocking. |
| `adapter:prepare(root, content, options)` | Return an admission `Result` with a completion handle. Require an authoritative live root, expected world/root revision and request identity. Default factory delegates to the root's `mapObject`; an explicitly injected `MapObjectFactory` subclass may replace translation under the same registry checks. Success yields a staged import plan; no active children are spawned yet. |
| `MapObjectFactory:create(context, object)` | Bounded subclass method returns the same description/disposition `Result` as `root:mapObject`, not immediate world mutation. Context identifies root, content revision and object-local key. Missing/unknown object mappings fail unless explicitly declared decorative/ignored. |
| `plan:activate()` | Return an admission `Result` with a completion handle; revalidate and publish once through supported gates. Completion reports committed revision, generated-member association and any pending cleanup/failure. |
| `plan:dispose()` | Cancel uncommitted preparation or retire local staging under the declared ownership rules; return a bounded completion handle. Disposing a committed plan is not permission to despawn its live assembly. |

The game supplies the root/member classes, content-state mapping and replacement/retirement
policy. A per-instance client presenter, owned by game code or an appropriate adapter,
observes replicated roots/members and binds an injected STI instance without object spawning.
Its construction, updates and disposal must also be bounded; unsupported blocking image or
path loaders are rejected, not hidden behind the import handle. Rendering stays in the game.

The first adapter is descriptor-first (R071): a trusted game integration supplies bounded
inert object/geometry descriptions through the configured reader. Downloaded Lua-format
exports and STI plugins are unsupported initially; never `load`, `dofile`, execute bytecode
or call STI's path loader on remote content. Any later file parser must be incremental,
data-only and qualified against pinned exporter/STI/Tiled versions and positive/negative
feature fixtures before its format is advertised.

Image/tileset dependencies remain authorized assets with separately qualified decode/
resource bounds. An immutable content descriptor records its format/profile version.
Unknown syntax/features, unqualified parsers and blocking image/path loaders fail preparation.
This does not prevent games from extending root mapping or using their own supported
trusted STI integration, and the empty default root still needs no STI runtime or file.

### Example composition

This is a schematic game arrangement, not a runnable API sample:

```text
 Environment entity A -- references content R -- shared immutable cache
 Environment entity B -- references content R -- same bytes, separate state

 authority: prepare A -> validate -> activate A's members
            prepare B -> validate -> activate B's members
 client:    replicate A/B/members -> verify authorized R -> present each instance
 update:    Door A open=true -> normal entity state -> Door A body/presentation
 unload:    retire A under explicit policy -> B and detached items stay alive
```

The empty/basic root, constructor registry and system contributions are available in the
planned core provisioning phases; actual STI parsing/resource import remains Phase 13.
Ordinary entity/spatial/physics composition does not wait for that importer.

## Limits and acceptance

R072-R073 require identity-aware replacement and a bounded sealed activation. Reserve
every entity/store, logger/behaviour, dependency and native-switch entry before activation.
Incremental preparation does not make an unlimited final commit safe. Author oversized
environments as independently activatable sections; an optional game presentation barrier
may wait for a bounded section set without claiming one unbounded authoritative commit.

Persist mappings by root identity/content revision with explicit stable-member migration,
detachment and tombstone rules. Restore adopted member state before resources; never
replay template spawning. Test collected/detached/transferred members across replacement,
failure and takeover, including origin-world retirement with retained slot allocations.
Exact content revisions stay pinned for every supported recovery horizon (R087).

Use [Buffering](Buffering.md) and injected limits for per-instance and global parse bytes,
object counts, member associations/tombstones, staged entity/resource bytes, fixtures/joints,
pending jobs, pinned revisions, preparation age, cancellation cleanup and work per update.
Validate limits before reservation; do not allocate a table per tile or object from an
unchecked content count. Retain committed associations needed for safe cleanup/recovery;
refuse new work rather than evict live identity records.

Required focused tests are listed in
[entity-backed environment acceptance](Testing.md#entity-backed-environment-acceptance).
Phase 13 requires isolated-instance behavior, mutable state restoration, failure injection,
late-completion fencing, no duplicate imports, bounded work and optional-dependency checks.
Real STI/LÖVE integration supplements fake-backend tests and must pin supported versions;
missing integration prerequisites are reported as not run.
