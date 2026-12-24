# Game-defined session state

> **Status: implemented for the standalone release profile.** Sequenced snapshot application,
> privacy views and bounded retained state exist; distributed replay remains separate.

A game may define typed attributes associated with a client session: for example a display
name, score or balance. The state belongs to the **session**, not the networking `Client`
class, an entity, or a particular world. It remains available through world switches and
ordinary reconnects while that session survives. A separate world entity can represent an
avatar and move or despawn independently.
One connection may optionally host multiple independent sessions; state and audiences
remain per session, not per connection. See [Multiple sessions](MultiSession.md).

The server is authoritative. The game defines the schema; clients receive only fields
authorized for them and cannot directly change server state. This is not an account system,
persistent database, or proof that a peer's claimed identity is genuine.

```text
 game-defined SessionStateClass       one server-owned record per session
 +---------------------------+        +-------------------------------+
 | name, score, money, ...   +------->| validated values and revision |
 +---------------------------+        +---------------+---------------+
                                                      |
                                     per-observer audience filtering
                                                      |
                       +------------------------------+------------------+
                       |                                                 |
                 owning session                                   other sessions
           owner + all fields                               all fields, if opted in
```

## Declaration and API

```lua
-- Game code. Names and values are examples, not built-in game concepts.
local sync = require("statesync")
local T = sync.types

local PlayerSession = sync.SessionStateClass:new("PlayerSession")
    :attribute("name", T.string8, { audience = "all" })
    :attribute("score", T.uint32, { audience = "all", default = 0 })
    :attribute("money", T.uint32, { audience = "owner", default = 0 })

local server = sync.Server:new({
    sessionStateClass = PlayerSession,
    -- Other required server options, including admission, are omitted here.
})

-- Once a peer is joined, server game code can update its record.
local result = peer.state:set("score", 10)
assert(result.ok, result.error)
```

The server explicitly configures one state class shared by its sessions; a server without
one does not allocate or replicate session-state records. Each admitted session gets its
own record initialized from validated schema defaults. The game may update it after
admission; values set in a `peerJoined` listener replicate **after** the initial defaults,
so clients may briefly see those defaults. No game-specific fields are built in.
An omitted default uses the wire type's documented zero value.
To provide values before the initial snapshot, the game can configure an optional
`SessionStateInitializer` instance. It runs after authentication for a new session; it
does not run again on resume or overwrite a recovered record.

| API | Planned contract |
| --- | --- |
| `SessionStateClass:new(name, options?)` | Define or look up a named class in the selected schema; `options.schema` selects a non-default schema. Definitions are interned by kind/name and frozen with the schema. |
| `class:attribute(name, type, options?)` | Declare a unique typed attribute and return the class. Options include `default` and `audience`. Invalid or duplicate declarations fail before runtime. |
| `Server:new({ sessionStateClass = class })` | Enable one game-defined state class for this server. Validate the class, schema and limits before accepting sessions. |
| `Server:new({ sessionStateInitializer = initializer })` | Optionally configure a `SessionStateInitializer` subclass instance to supply initial values before join; requires `sessionStateClass`. |
| `SessionStateInitializer:initialize(request)` | Decide on the owner update with `request:accept(values?)`, `request:reject(reason)` or `request:defer()`. The request exposes the authenticated identity and bounded deadline; supplied values override schema defaults after validation. |
| `peer.state` | The server-owned record for that session, or `nil` if the feature is not configured. |
| `peer.state:set(name, value)` | Validate a declared field and submit the update on the authoritative owner; return a `Result`. Invalid type, unknown field, stale record or unavailable authority fails explicitly. |
| `peer.state:get(name)` | Return a `Result` containing the authoritative declared value, or an explicit failure for an invalid name or stale handle. |
| `localSession.sessionState` | A read-only view of this session's own record, or `nil` when not configured or before its initial snapshot. `client.sessionState` is the single-session alias. |
| `localSession.sessionStates:get(ref)` | Return an authorized read-only view for this observing session's reference, or `nil` if it is not visible. The collection includes its own view. |
| `localSession.sessionStates:each()` | Iterate this session's authorized views through the bounded class-based iterator contract; iteration never grants access to hidden records. |
| `view.ref` | Read the view's observer-local reference, valid only for the current connection and while the view is visible. |
| `view:get(name)`, `view:canRead(name)` | Return a `Result` containing a visible value, or test visibility. A nonexistent, hidden, or invalidated field cannot expose its value; `get` reports an explicit failure. |
| `localSession.events:on("sessionStateChanged", listener)` | Register an `EventListener` for this session's bounded local change and lifecycle notifications. `client.events` retains its existing single-session behavior. |

```lua
-- Game code; client and presenter already exist.
local SessionListener = sync.Class.define("SessionListener", sync.EventListener)
function SessionListener:onEvent(change)
    self.presenter:sessionChanged(change)
end
local listener = SessionListener:new({ presenter = presenter })
client.events:on("sessionStateChanged", listener)
```

`peer.state` is not a free-form replicated Lua table. Plain fields attached elsewhere to a
peer or client stay local and are not automatically synchronized. Record writes use
`set`, are bounded, validate before publication and never silently succeed on failure.
Client views are read-only; clients request changes through separately declared operations
and server-side validation. A server may authorize a game request, but ownership of a
session alone never permits a client to write a score or balance.

The initializer may use an asynchronously fetched game-owned profile, but must return
promptly and defer rather than wait. Identity is only as trustworthy as the configured
authenticator. Validate and publish all supplied fields together before the initial
snapshot; unknown fields or invalid values fail the join without a partial record.
Missing decisions, errors, deadline, disconnect or cancellation fail explicitly and
fence late or duplicate completions. A deferred result is applied only on the server owner
update. An immediate decision is staged until `initialize` returns normally; if it raises,
fail without publishing the record. Bound pending initializations, retained bytes and work; an unavailable backend
cannot silently substitute empty or default values after initialization was requested.

Initially accept bounded codec values that do not contain live entity references; an entity
reference would otherwise reintroduce world scope and lifetime into a session record.
Reject reserved API-member names and unsupported or unbounded types at schema freeze.
Structured values use owned immutable representations or defensive copies so in-place
mutation cannot bypass validation, visibility or dirty tracking.

## Visibility and replication

| `audience` | Who receives the value |
| --- | --- |
| `owner` | Only the session that owns the record. **Default** when omitted. |
| `all` | Every authorized connected session, including sessions in other worlds. This is an explicit opt-in to cross-world disclosure. |
| `server` | Server only; absent from client manifests and payloads. |

The declared audience is frozen with the schema. `all` is suitable only when the game
intends a session-wide roster; it does not inherit entity interest or active-world filters.
For world-specific visibility, use a world entity instead. Authorization and lifecycle
checks can only narrow an audience, never broaden it. The server filters before encoding,
and rechecks staged sends when a recipient's authorization or a subject's lifecycle changes.
Bytes already sent cannot be recalled.
Audience filtering is not transport encryption: without an authenticated and protected
transport, on-path observers can read or tamper with traffic; see [Security](Security.md).

Do not expose a subject to other clients before it has joined or after its session ends.
A temporarily detached session retains its record and remains visible until expiry or
explicit removal, subject to authorization. Do not send a remote record or even its
reference when it has no visible fields. The owning client can receive its own record
during join. Credentials, resume tokens, connection ids and server-only identity data are
never session-state references or implicit attributes.

Each observing session uses bounded opaque references local to its current connection and
its session slot. A reference
is not an account identifier or authority, is invalidated on reconnect, and cannot resolve
another session or connection's records. Never reuse a reference within that session's
connection binding; negotiate
enough reference capacity or fail/reconnect explicitly before exhaustion. Rebuild views
from an authorized snapshot on reconnect.
Games that need to associate a public record with an avatar or account must define and
authorize that association explicitly; this API does not expose a hidden world or identity
for convenience.

After schema binding, the client receives an audience-filtered initial session-state
snapshot and the applicable world baseline before `joined`. Incremental catch-up covers
writes concurrent with the snapshot; do not report join completion with missing accepted
state. On resume, rebuild the authorized session snapshot before `resumed`. Session-state
updates continue independently of world-switch mirror removal, and use connection
generation and record revisions rather than world-switch epochs.
Session-state support is a negotiated protocol capability. If a server configures it and
the peer cannot bind or support the required wire format and capacities, fail the join
explicitly rather than silently dropping the record.

Use the existing codec and connection primitives with bounded session-record lifecycle and
per-observer pending masks: ordered reliable create/remove records, revision-checked state
updates, ack-driven re-dirtying or an equivalent loss-tolerant mechanism. A reordered or
stale update cannot overwrite a newer value or resurrect a removed view. On scope loss,
invalidate and remove the view and queued unsent values; a retained handle fails rather
than pointing at a different session. Change events are immutable snapshots with `kind` (`created`, `changed` or `removed`),
`ref`, revision and a bounded list of changed visible field names; they contain no hidden
values. On removal the reference is invalid and the game removes any presentation it owns.
Listeners execute on
`client:update` and errors are reported. Snapshot/change queues, per-record fields,
per-observer views, staging bytes, fan-out and per-update work are bounded; refuse
admission, backpressure or resynchronize explicitly when limits prevent safe progress.
An `all` field can create quadratic aggregate fan-out as the client count grows; enforce
per-observer and global budgets and measure its cost rather than assuming it is free.

## Lifetime and persistence

[Cluster loss/rejoin](ClusterRecovery.md#clients-controls-events-and-local-resources)
recovers session authority/state separately from entity absorption, including sessions
owning no entity. A returning node's stale session cache is not authoritative, and its
entity cut cannot prove session recovery or a ticket's current world/control permissions.

| Event | Contract |
| --- | --- |
| World switch | Keep the same authoritative session record and client session view; do not destroy it with world mirrors. |
| Disconnect / resume | Keep the record while the session is retained. The reconnecting client rebinds and receives a fresh authorized snapshot. |
| Session end | Destroy the record, invalidate handles, and notify authorized observers. A later new session starts with defaults unless the game restores its own data. |
| Process restart / zone failover | Memory-only state has no survival guarantee. Never silently replace a missing resumed record with defaults or claim it was restored; fail resume explicitly or use a compatible recovery mechanism. |

Cluster migration or restart recovery of a configured session state requires a compatible
session-record recovery mechanism that captures this state and session identity together,
reestablishes one fenced authority, and reports unavailable or stale recovery explicitly.
Ordinary asynchronous backups may restore an older captured revision; they do not promise
zero loss. If those capabilities are unavailable, reject the requested recovery rather than
silently manufacturing a record. Account persistence, reauthentication and any durable
balance ledger remain the game's responsibility.

Session-state writes are not part of `world:atomic`, entity transactions, entity checkpoints,
or durable operation guarantees. Reject `set` inside an atomic or durable scope rather
than allowing an untracked side effect. Do not treat a successful `set` as a durable balance
commit or an atomic update with an entity. A game needing those guarantees must use a
separately supported durable game-owned source of truth; a transactional session-state
integration would need its own design.

## Verification

Treat session state as an authorized projection, not the durable account ledger (R084).
Critical balances/inventory use the supported game-owned durable source; refresh the
projection after its commit and reconstruct it after failure. Test a crash between source
commit and projection update without repeating the business effect or presenting defaults
as recovered values. World-transaction membership is not acquired through a shared schema.

Add focused Busted specs for custom classes, default values, invalid declarations and
writes, owner/all/server filtering, invisible records, connection-local references and
read-only client views. Exercise initial snapshot and concurrent changes, loss/reorder,
observer departure, world switch, detach/resume, session expiry, stale handles and queued
revocation. Test snapshots and change events under bounds, listener errors and slow
recipients without blocking unrelated work. Verify missing recovery state fails explicitly,
and test any supported cluster recovery against its fencing and declared loss profile.
