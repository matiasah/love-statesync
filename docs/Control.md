# Server-authorized entity control

> **Status: local grant registry implemented; network enforcement remains planned.**
> Game entities, attributes and operations in examples are not bundled library classes.

The local `ControlRegistry` returns `Result` values synchronously. Revoked or inactive
slots can be reused with fresh revisions; a failed replacement leaves its previous grant
active. Grant identity is read-only and permission maps are returned as independent
snapshots. This does not yet enforce remote session, world-epoch or dispatch authorization.

A server can authorize one client session to control multiple entities, and can revoke
that control independently for each entity. An entity has one controller by default;
the game may explicitly configure shared control. Multiple local users or cameras can
share a single client session, but the server authorizes the **session**, not individual
people behind it. Alternatively, separately authenticated sessions may share one connection
under the planned [multi-session protocol](MultiSession.md); grants remain per session.

The server declares which operations controllers may call and which attributes are locally
predictable. A grant selects a subset of those declarations. The server remains the sole
authority over the true entity state; a client cannot grant itself access or directly
write authoritative attributes.

## Terminology and boundaries

| Term | Meaning |
| --- | --- |
| Session / peer | An authenticated or otherwise admitted participant. Multiple peers may share a connection when explicitly configured. |
| Entity authority | The server or fenced cluster zone that runs authoritative updates. |
| Controller | A session with a live server-issued grant for an entity; not the simulation authority. |
| Owner | The existing optional game association used for owner/others audiences and lifecycle policies. It is not simulation authority and does not grant control. |
| Grant | Server-side record linking a session, entity incarnation and permitted operation/attribute sets to a fresh revision. |
| Camera | Client presentation configuration. A camera is not a grant, controller identity, entity owner or authorization proof. |

For example, the server can give one session a grant for one entity, then grant it a second
entity without removing the first. Another session can receive a different entity. The game
can revoke any grant without changing the others. Such examples do not define bundled
classes or game rules.

```text
  server schema: declared controller operations + predictable attributes
                              |
  server authority: grant / narrow / revoke (per session and entity)
                              |
              +---------------+---------------+
              |                               |
        session A grants                session B grants
        entity 1, entity 2              entity 3
              |                               |
    client A cameras / inputs       client B cameras / inputs
    do not create grants            do not create grants
```

Default control is exclusive **per entity**, not per session. A second grant for a different
session is rejected while an exclusive grant exists. A server-declared shared-control
policy can allow several sessions on one entity with separately bounded grants and
permissions; the game resolves conflicting inputs. Granting access does not change `owner`,
owner-only audiences or a session's active world. The server must separately authorize
visibility of the entity and any attributes needed by a controller.

## Declarations and API sketch

Entity server-run operations must explicitly declare their access mode. `from("controller")`
marks an operation as controller-usable and requires a grant containing it.
`from("owner")` additionally requires the caller to be the owner **and** hold a grant for
that operation; it is also grant-eligible. `from("scope")` is an explicit, separate
non-control interaction permitted to authorized in-scope peers, subject to the game's
validation; it is not grant-eligible. Never use it to bypass a control requirement. There
is no implicit owner or controller authorization. Service operations retain their
independent service access rules.

`predicted = true` declares that an attribute may be changed in a controller's **local
prediction** when prediction is enabled and a live grant includes it. It does not create
a client-to-server attribute write or guarantee a server-side change. Remote authoritative
updates use declared, validated operations; an attribute with `predicted = false` is not
locally writable by a networked client. Grants cannot include undeclared operations,
server-only attributes, attributes outside that peer's audience, or unpredicted attributes.

```lua
-- Demo game declaration. All these APIs are planned.
local sync = require("statesync")
local T = sync.types
local Actor = sync.EntityClass:new("Actor")
    :attribute("x", T.float32, { predicted = true })
    :attribute("health", T.uint8)

Actor:operation("requestMove")
    :runsOn("server")
    :from("controller")
    :param("dx", T.int8)

function Actor:requestMove(dx, call)
    -- The authoritative game handler still validates movement rules.
    self.x = self.x + dx
end

-- Server game logic decides when, to whom, and which permissions to grant.
local ControlObserver = sync.Class.define("ControlObserver", sync.CompletionObserver)
function ControlObserver:onComplete(result)
    if not result.ok then self.reporter:reportControlFailure(result) end
end

local handle = server.controls:grant(peer, actor, {
    operations = { "requestMove" },
    attributes = { "x" },
})
handle:onComplete(ControlObserver:new({ reporter = reporter }))

-- Later: the server revokes this session's access, not other grants.
local revokeHandle = server.controls:revoke(peer, actor)
revokeHandle:onComplete(ControlObserver:new({ reporter = reporter }))
```

| Planned member | Contract |
| --- | --- |
| `server.controls:grant(peer, entity, options)` | Server-only request; validate a bounded subset, session/world state, exclusivity and visibility. Return a completion handle; submission is not a committed grant. |
| `server.controls:revoke(peer, entity)` | Return a completion handle; close the grant at the authoritative manager's serialization boundary and complete only when new uses are blocked. Idempotently report an already-revoked grant. |
| `server.controls:replace(peer, entity, options)` | Return a completion handle; atomically replace one grant with a fresh revision, or leave it unchanged on precommit failure. Every replacement invalidates old revision requests. |
| `handle:status()`, `handle:onComplete(observer)` | Inspect pending/terminal state or register a `CompletionObserver` subclass instance. A terminal `Result` explicitly reports committed success or failure. |
| `peer:controls(entity)` / `entity:controllers()` | Server-side inspection of the current committed grant(s); enumeration uses a bounded iterator object. No cross-session grant details are exposed to clients by default. |
| `client.controls:has(entity, member)` | Local indication based on the latest installed server grant. It may lag revocation and is never server-side proof. |
| `ControlListener` | Observer subclass receives post-commit grant, replacement, suspension and revocation notifications. Client notifications contain only that session's permissions; listener errors are reported and cannot undo a commit. |
| `ControlPolicy` | Optional subclass strategy for server-side eligibility and explicit shared-control rules. Methods are bounded and non-yielding; policy errors fail closed and are reported. |

No client grant/revoke RPC is implied. A game may define a separately authorized request
operation, but its handler must decide whether to call the server API. Freeze validates
access declarations, control-policy configuration and valid predictable attributes.
Runtime grant creation validates the actual subset. No live grant is created by schema
declaration, entity spawn, ownership, a camera or a client request alone.

## Grant lifecycle, ordering and security

1. An entity's current authoritative manager validates session identity, its server-assigned
   active world and switch epoch, entity identity/incarnation and membership revision,
   class-declared permissions, visibility, exclusivity and capacity. Reserve resources
   before committing a grant. No client-supplied peer id or entity id is authority proof.
2. The manager commits the grant at a serial authoritative boundary and assigns an
   incarnation-qualified, never-reused grant revision. Deliver a bounded grant snapshot to
   the session only after its entity mirror is ready. A client cannot act until that
   snapshot is installed. Messages carry the session/world epoch, entity generation and
   grant revision; these are routing and freshness values, not secrets or authentication.
3. Every controller operation/input is validated for direction, type, quotas, live session,
   current active world, entity generation, current grant revision and the individual
   permitted member. Check at ingress where possible, and **again at the authoritative
   manager immediately before dispatch**, including after queueing or zone forwarding.
   The class's `authorize(call)` and game rules can further restrict, never enlarge a grant.
4. Revoke or replacement serializes with execution at that same manager: work already
   executing may finish, but no not-yet-dispatched operation bearing the old revision can
   start after the revocation commit. Successful revocation reports this boundary, not
   guaranteed delivery of a notification or cancellation of effects already committed.
   Deferred/queued input is rejected or discarded with a classified outcome, never applied
   under a later grant. A delayed grant or old client snapshot cannot reactivate it.
5. Entity despawn closes all its grants as part of making it dead, before a recycled id
   can be addressed. Owner reassignment does not automatically grant control; before
   reporting reassignment committed, invalidate the old revisions of grants containing
   owner-gated permissions and remove those permissions. An entity moving out of the
   session's active world loses usable control as specified below. Session termination
   revokes its grants. All transitions use server decisions, not client announcements.

Control notifications are private to the affected session. Order grant/revocation updates
against entity spawn/despawn and world switch epochs, using revision checks even across
different streams. A bounded reliable snapshot/barrier on join or resync replaces local
control state rather than replaying obsolete grants. A stale local UI can display control
briefly after revocation, but the authority rejects its commands. Report grant, denial,
revocation and saturation without exposing private grant lists or payloads.

On session detachment, the serving session gate immediately stops admitting new input and
starts a suspension barrier at each authoritative manager holding its grants. A manager
serializes closure with dispatch; operations already executing may finish, but old-revision
queued inputs cannot start after that manager acknowledges the barrier. Detachment is not
reported as control-suspended cluster-wide until every affected manager has acknowledged or
has been fenced from executing. If this cannot be proved, report suspension as pending and
do not issue replacement control based on an assumed completion.

On resume or redirect, the server revalidates surviving associations,
world/visibility and exclusivity, then issues fresh revisions and a fresh snapshot; nothing
is reactivated solely by a resume token or client cache. The game may revoke suspended
associations while detached. If a valid current manager or revalidation is unavailable,
the session has no usable control. An exclusive suspended association still reserves its
control slot until revoked or the session ends. A fresh session receives no inherited grants.

Ordinary duplicate/lost revocation messages must not change authorization. Old operations
and predicted inputs cannot be replayed after revoke/regrant, despawn/respawn, reconnect,
world switch or manager change. Confirmed/durable requests already admitted under a valid
grant keep their documented commit and receipt semantics: revocation does not undo an
already committed effect. Query/retry of the **same** recorded request follows the existing
principal-bound receipt authorization and never executes it again; a new request needs a
current grant. If a prepared/reserved transaction cannot be safely cancelled, revocation
must wait for its proved decision or report pending/busy, not claim it was cancelled.

## Worlds, scope and cameras

Each session still has exactly one active synchronized world, even with multiple cameras or
controlled entities. Grants in another world cannot be used. Granting control requires the
entity to be authorized for the session; reserve capacity and establish its scope pin before
committing the grant, or fail explicitly. A live grant pins its entity in scope within the active world while its existing
visibility authorization remains valid. It does not widen attribute audiences. If
authorization is withdrawn or the pin cannot be maintained, suspend/revoke control before
removing the mirror; never send private state merely to preserve a grant.

A world move does not automatically switch a session merely because it controls an entity:
the server selects at most one explicit session transition target. A transfer that requests
a switch closes the old-world admission gate and commits the target membership and session
epoch under the existing [world transfer](Worlds.md#client-world-switching-and-isolation)
barriers. Before commit, close each affected manager's control admission and wait for its
barrier or prove it fenced; if a required barrier cannot be proved, fail before membership
mutation. If a precommit failure follows partial closure, reopening requires a proved abort
and fresh authorized grant revisions, not reuse of invalidated revisions. Revoke/suspend
every grant that will not be valid in the destination before new input is admitted.
Remaining destination grants require fresh validation and revisions.
If a transfer leaves a controlled entity behind or moves one without switching the
session, revoke/suspend its now-cross-world grant. Reject before mutation if a required
multi-entity/slot transition cannot meet the existing atomic and fencing requirements.
After commit, a failed destination baseline cannot restore old-world access.

The viewport system already supports a bounded list of cameras, each associated with one
world. Cameras reported by a session must belong to its active world. A camera can follow
a controlled entity, an uncontrolled entity or an explicit point as game presentation
permits; no one-to-one mapping or automatic permission follows. Interest policies may use
multiple authorized viewpoints, but viewport reports cannot expand world or attribute
authorization. Unknown cameras retain normal state rates. A controlled entity may remain
in scope while outside all cameras; default off-screen scheduling still applies unless an
attribute explicitly overrides it.

## Prediction and client attributes

Prediction is optional. Its local writes affect a client presentation/prediction buffer,
not the server's committed columns; they are permitted only for attributes explicitly
declared predicted **and** named by a current local grant. A prediction step or input
operation must separately be authorized. Server validates every input and computes its own
state; client-predicted values are never trusted as authoritative.

Keep bounded prediction histories and input sequences per entity and grant revision, not
one global buffer per session. Revocation, replacement, despawn, world switch and new
session revision stop prediction, discard or quarantine obsolete inputs and reconcile to
the latest authoritative state. The server independently checks revisions even before the
client receives revocation. When several sessions share control, the authority orders and
validates inputs and each client reconciles to the result; deterministic replay or absence
of conflicts is not promised.

## Cluster, durability and failure boundaries

Member return follows [Cluster recovery](ClusterRecovery.md), not restoration of cached
command authority. Reconcile current slot/session fences before dispatching buffered input;
removed admissions and pre-crash control revisions cannot revive through an all-world
baseline. A successor's entity state and a usable freshly validated control grant are
separate readiness facts.

The authoritative manager is the source of truth for each entity's control records. A
serving zone may cache grant metadata for routing and local rejection but must forward
controller commands to the current manager, which revalidates against its committed
records and fencing token at dispatch. A stale all-world ghost or client snapshot cannot
authorize execution. The session gate independently checks active-world and session epochs;
manager-side dispatch must also be ordered against a completed session-gate closure barrier,
not merely an earlier cached check. If the manager or required gate is unreachable, fail
closed for new admission; an unacknowledged remote barrier remains pending until proved
closed or fenced. Grant/revoke completion comes from the manager, not an eventually
consistent ghost.

Healthy handoff includes control associations and current revision barriers in the sealed
handoff state; the new manager uses its new fenced management epoch and issues fresh
usable command revisions before accepting more input. Old-manager commands fail fencing.
On crash/takeover or restart, do not resurrect grants from a possibly stale asynchronous
backup: invalidate old revisions using the new fenced incarnation, and require explicit
server revalidation and fresh grants. If the selected recovery profile cannot prove a
safe incarnation or fencing, the entity remains unavailable. Strict durable preservation
of grant/revocation decisions is **not** implied by ordinary checkpointing or full-world
replicas; it needs a separately specified durable control-record contract.

The balancer may prefer a controller's serving zone, but locality is only a placement
hint. Grant, revocation and dispatch authorization remain independent of placement, and
forwarding remains necessary whenever preferences conflict or a move is unsafe. See
[controller locality](LoadBalancing.md#controller-locality).

Single-world `world:atomic` does not implicitly stage session-control grants. Initially,
reject grant/revoke calls inside mutation scopes and reject coupling them to a protected
durable or cross-slot transaction without a separately designed participant/commit protocol.
Do not roll back or pretend atomicity for an already committed grant because a later game
handler fails. Grant changes and related authoritative game state that must be inseparable
require an explicitly specified atomic participant and recovery contract before release.
An atomic despawn or ownership change can proceed only if the commit gate also closes or
invalidates the affected control grants at the same authority boundary; otherwise reject
it before mutation. Ordinary despawn and reassignment obey the same boundary.

## Resource limits and verification

Detached sessions and suspended exclusive associations remain charged to per-principal
and global reservation caps (R085). Authorized status exposes the blocker without private
grant lists. Expiry/replacement cannot free exclusivity until manager barriers or effective
fencing prove old queued input cannot start. A partial failure remains pending.

Owner-audience changes additionally use the
[visibility gate](Worlds.md#visibility-revisions-and-owner-audience-changes). Revoking control
does not itself change attribute audiences, and granting control cannot widen them. Test
both transitions together with reordered private state and stale serving ghosts (R037).

Bound grants per session and entity, permitted members per grant, pending changes, queued
inputs, snapshots, request bytes, policy work and local prediction history. Reject admission
before allocating or mutation when full; do not silently drop committed revocations.
Record low-cardinality counts and reason codes for grants, revocations, denials, stale
revisions and pending recovery; never publish session identities as metric labels.

Focused deterministic tests must cover:

- One session controlling multiple entities; independent revoke and despawn; exclusivity,
  explicit sharing, partial member grants, owner without grant, and unrelated peers.
- Undeclared operations and attributes, server-only audiences, input range/rate validation,
  client attempts to grant itself access, and no direct authoritative attribute writes.
- Races among queued/forwarded input, revocation, regrant, duplicate/lost/reordered
  notifications, entity id reuse, ownership change, detach/resume and session expiry.
  Assert no operation begins with an old revision after revocation commits.
- A controlled entity outside camera bounds; multiple cameras and multiple controlled
  entities; visibility denial, full scope, world transfer with and without a session switch,
  stale world epochs and independent remaining grants.
- Prediction on two controlled entities with separate histories; revoke and regrant while
  inputs are in flight; shared-control conflicts; convergence to server state.
- Handoff and failure before/after fencing, unreachable authoritative manager, stale
  replicas, post-restart invalidation and no resurrection from asynchronous backups.
  Durable request retries and reserved transactions preserve their separate guarantees.
- Queue/resource saturation, failed admission, listener/policy errors, baseline recovery,
  private control snapshots and bounded per-peer memory/work.
