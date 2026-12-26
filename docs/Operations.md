# Operations

> **Status: network operation integration remains planned.** Local request and dispatch
> primitives exist; the examples below describe the target API.

The local `OperationRequest` owner bounds pending requests and retained receipts together.
After consuming a receipt, call `operationRequests:take(requestId)` to remove it and
free its slot. A full owner refuses new requests rather than silently discarding receipts;
this count limit does not bound argument or result sizes. The local primitive does not
provide network deduplication or durable storage.

An operation is a declared remote call. The declaring side lists its name, typed parameters,
direction, audience, and delivery mode. From that declaration the library derives a message
type, a compiled format, a callable binding object on the sending side, and a dispatch entry on the
receiving side that calls the Lua method of the same name.

Operations explicitly invoke declared remote methods; attributes carry replicated state.
[Typed events](Events.md) separately announce immutable occurrences to zero or more
listeners without targeting an entity method. Neither facility makes arbitrary Lua methods
remotely callable.

Entity operations are scoped to the client's server-authorized active world. The server
validates world and switch epoch both on receipt and at handler dispatch, including after
cross-zone forwarding; see [Worlds](Worlds.md#client-world-switching-and-isolation).
Services and explicitly authorized typed events use their own declared scopes.
Server-run entity operations also require an explicit access declaration; controller
operations require a current server-issued grant. Ownership alone is not a grant. See
[Entity control](Control.md).

Default [viewport-aware rates](Replication.md#viewport-aware-attribute-rates) apply to
`onChange` attribute state, not operations or events. An operation handler can therefore
observe older mirrored attributes when its entity was off-screen; include needed values in
the operation or use a separately specified state-aligned delivery contract rather than
assuming state and calls arrive together.

## Declaring

```lua
-- demo/shared/schema.lua: example game code, not part of the library
local sync = require("statesync")
local T = sync.types

local Player = sync.EntityClass:new("Player")

local moveOperation = sync.Operation:new(Player, "moveTo") -- server calls it, clients run it
    :runsOn("clients")
    :param("x", T.int32)
    :param("y", T.int32)

Player:operation("requestMove")         -- authorized controller calls it, server runs it
    :runsOn("server")
    :from("controller")
    :param("dx", T.int8)
    :param("dy", T.int8)
    :rateLimit(30)

Player:operation("emote")
    :runsOn("clients")
    :param("emote", T.enum({ "wave", "cheer", "sit" }))
    :audience("others")
    :delivery("unreliable")
```

`sync.Operation:new(Player, "moveTo")` creates and registers the same kind of declaration
returned by `Player:operation("moveTo")`. Use one form or the other for a given name;
duplicate operations are errors in both forms. Its `:runsOn`, `:param` and other declaration
methods support fluent chaining.

| Option | Values | Default | Meaning |
| --- | --- | --- | --- |
| `runsOn` | `"clients"`, `"server"` | required | Which side executes the handler |
| `param(name, type)` | any wire type | — | Parameters, in call order |
| `delivery` | `"ordered"`, `"reliable"`, `"sequenced"`, `"unreliable"` | `"ordered"` | See [Packet layer](PacketLayer.md#delivery-modes) |
| `stream` | named stream definition, or `"entity"` | `"entity"` | Named stream or shared entity-hash pool; see [Schema](Schema.md#named-ordering-streams) |
| `audience` | `"scope"`, `"owner"`, `"others"` | `"scope"` | Client-run operations: which peers that see the entity receive the call |
| `from` | `"controller"`, `"owner"`, `"scope"` | required for server-run entity operations | `"controller"` requires a grant containing this operation; `"owner"` also requires ownership; `"scope"` explicitly allows a separately authorized non-control interaction. |
| `rateLimit` | calls per second | from `Limits` | Server-run operations: per-peer token bucket |
| `traced` | boolean or ratio | sampler default | Propagate trace context; see [Telemetry](Telemetry.md) |
| `whenDetached` | `"drop"`, `"queue"` | `"drop"` | What to do with calls for a session that is waiting to reconnect |
| `confirmed` | boolean | `false` | Retry with application receipts while the receiver's session ledger survives; not crash durability |
| `atomic()` | enabled by declaration | off | Stage managed changes and discard them on handler failure; see [Atomic state changes](Transactions.md) |
| `durable(options)` | `"local"` or `"quorum"` profile | off | Persist one committed state outcome and result per request key; implies atomic execution; see [Durable operations](DurableOperations.md) |
| `coalesce(key)` | value | none | An unsent call replaces an earlier unsent call with the same key |
| `overflow` | `"resync"`, `"drop"`, `"disconnect"` | by direction | What happens when the receiver's reliable queue is full |

`rateLimit` is one per-peer input rate, not a global DDoS limit. Dispatcher admission also
charges endpoint, authenticated-principal (when available), operation/global work, pending
queue, and output fan-out budgets. Reserve capacity before expensive work or reject it;
multiple messages in one packet each consume their budgets. See
[DDoS protection](DDoSProtection.md#fairness-and-bounded-work).
When multiple sessions share a connection, each operation is bound to one admitted
session slot and checked against that session's current permissions at ingress and
dispatch. A sibling's owner status, grant or world never authorizes the call; see
[Multiple sessions](MultiSession.md).

`"entity"` preserves ordering for one entity but different entities can hash to the same
preallocated slot and block each other. Use distinct named streams when independent ordering
is required. Named streams can be shared by multiple operation or message types, or chosen
separately. Ordering is independent by connection, session namespace, direction and mode.

## Handlers are methods

The receiving side defines a method with the operation's name. There is no registration call
and no dispatch table to maintain.

```lua
-- client: runs when the server calls player:moveTo(x, y)
function Player:moveTo(x, y)
    self.targetX, self.targetY = x, y
end
```

```lua
-- server: runs when an authorized controller calls player:requestMove(dx, dy)
function Player:requestMove(dx, dy, call)
    self.x = self.x + dx
    self.y = self.y + dy
    self:moveTo(self.x, self.y)          -- reaches every client that sees this player
end
```

Handlers receive the declared parameters in order, followed by a `call` context:

| Field | Meaning |
| --- | --- |
| `call.peer` | The calling peer (server-run operations only) |
| `call.tick` | The sender's tick when the call was made |
| `call.operation` | The operation definition |
| `call.span` | The active trace span, if the call is traced |

The context object is reused between calls. A handler that needs a value later copies it.

### Delegating to a behaviour

A declared entity/component operation may explicitly delegate to
`entity:getBehaviour(name)` and a game-defined action method on that active instance.
Handle lookup failure as a real rejection and recheck activation/game rules before writes.
Behaviour method names are never automatically operation names, and attachment does not
register a second network dispatcher. A local method call neither sends an RPC nor
supplies the caller's permissions.

Existing ingress/dispatch checks, control grants, rate limits and the selected
ordinary/atomic/durable outcome remain the enclosing operation's contract. A behaviour
cannot bypass them or convert a read-only presentation context into authority. Copy any
needed immutable caller/input values before deferring work; never retain the reused `call`.
An expected failed `Result` must be propagated under the handler's existing result/abort
rules, not ignored as success. See [Entity behaviours](Behaviours.md).

## Calling

On the sending side the same name is a callable binding object. Its class-defined `__call`
method accepts the entity followed by the declared arguments; no standalone stub is generated:

```lua
-- server
player:moveTo(100, 200)                              -- declared audience

local moveTo = Player.operations.moveTo              -- the operation object
moveTo:send(player, 100, 200)                        -- same as the line above
moveTo:sendTo(peer, player, 100, 200)                -- one peer
moveTo:sendExcept(peer, player, 100, 200)            -- declared audience minus one peer

-- client
player:requestMove(1, 0)
```

Arguments are passed positionally into the compiled codec object's encoder method. No
argument table is created.
Arguments are validated against the format before the call is queued; a wrong type or an
out-of-range value is a programmer error on the calling side.

## How one name is both stub and handler

The class table is a shared definition. What `entity:moveTo(...)` means is decided by the
**world** the entity lives in, when the schema is bound to that world.

```text
               EntityClass "Player"   (shared, immutable definition)
           +--------------------------------------------------+
           | operations:  moveTo -> clients                   |
           |              requestMove -> server               |
           | methods:     Player.moveTo, Player.requestMove   |
           +------------------------+-------------------------+
                                    |
              +---------------------+----------------------+
              |                                            |
   +----------v-----------------+            +-------------v--------------+
   | binding in a server world  |            | binding in a client world  |
   |                            |            |                            |
   | moveTo      -> SEND stub   |            | moveTo      -> Player.     |
   | requestMove -> Player.     |            |                moveTo      |
   |                requestMove |            | requestMove -> SEND stub   |
   +----------+-----------------+            +-------------+--------------+
              |                                            |
   +----------v-----------------+            +-------------v--------------+
   | binding in a local world   |            | Both bindings can exist in |
   | (no network)               |            | one Lua state, which is    |
   | every operation -> its     |            | how a listen server works. |
   | handler, called directly   |            +----------------------------+
   +----------------------------+
```

- A **server world** sends client-run operations and executes server-run ones.
- A **client world** does the opposite.
- A **local world** (single-player, tests) calls handlers directly, so the same game code
  runs with no network at all.

Bindings are built once, when the schema is bound. Calling an operation does a single
precomputed lookup; nothing is resolved by string at call time.

## From call to handler

```text
   SENDER                                               RECEIVER

   entity:op(a, b)                                      Class.op(entity, a, b, call)
        |                                                         ^
        v                                                         |
   stub: validate(a, b)                                 resolve entity by net id
        |                                               (hold if its spawn has
        v                                                not arrived yet)
   OperationRouter:route(op, entity, target)                      ^
        |                                                         |
        v                                               check permission and rate
   audience -> peers                                    (server-run operations)
        |                                                         ^
        v                                                         |
   codec:write(writer, netId, a, b)   (per profile)     codec:read(reader)
        |                                                         ^
        v                                                         |
   Connection:send(typeId, bytes, delivery, stream) ====> Dispatcher by message id
```

Encode once per group of peers that share the complete relevant profile and compatible
connection-local reference mappings. Profile-independent payload parts may be shared more
widely; do not reuse bytes containing another peer's header or local references.
On receive, bound packet parsing and message counts before handler scheduling. Per-operation
budget checks occur as soon as the type is known; this wire format has no generic message
length prefix, so do not claim a rejected variable-sized message can always be skipped
without bounded decoding or rejecting the remaining packet. A length-framed format would
require explicit protocol versioning.

## Guarantees

No automatic causal-state wait is shipped for ordinary calls (R035). A tick label does not
make state and operation streams arrive together. Occurrences capture required immutable
values; commands validate expected revisions at their authoritative boundary when the game
needs them. Do not add an unbounded wait for an exact historical state that may no longer
exist. Atomic state/effect publication follows its explicit transaction/event contract.

Decode failure in a lengthless variable record rejects the unreadable remainder without
guessing a boundary (R025). Count bounded repair work and verify idle mirrors eventually
repair through the release audit or the connection fails explicitly; transport ACK is not
successful decode/handler completion.

| Situation | Behavior |
| --- | --- |
| Two `ordered` calls on the same entity | Run in call order |
| `ordered` calls on different entities | Not ordered relative to each other |
| A call for an entity whose spawn has not been applied | Reliable calls are held until the spawn arrives, within a bounded count and time; unreliable calls are dropped. Both are counted. |
| A call for an entity that has left the receiver's scope | Dropped and counted; a live control grant pins its entity in authorized scope or is suspended/revoked first |
| A control grant is revoked before a queued call dispatches | Reject the old revision at the authoritative manager; see [Entity control](Control.md#grant-lifecycle-ordering-and-security) |
| A call versus attribute updates | Independent streams. A handler can compare `call.tick` with the mirror's state tick. Holding a call until state for its tick has been applied is planned as an option; see [Roadmap](Roadmap.md). |
| The peer is detached (waiting to reconnect) | `whenDetached`: dropped by default, or queued up to a limit and delivered after the new baseline |
| The entity is dead on the sending side | The call returns `entity_gone` and is counted in every build; it is never converted into a successful no-op. |
| The entity is being handed off to another zone | The call is forwarded to the new manager |

### What "reliable" covers

Reliable delivery is a promise about one connection. It does not, by itself, say what
happened to a call that was in flight when the connection was lost. Each operation therefore
states what it needs.

| Setting | Meaning across a lost connection | Use for |
| --- | --- | --- |
| At most once (default) | A call that was sent but not acknowledged when the link dropped may or may not have run. It is not sent again. The sender is told through the `operationUnconfirmed` event. | Most gameplay calls, where the next baseline corrects the state anyway |
| `:confirmed()` | Retry the same id until an application receipt is obtained, while the receiver's session ledger survives. Retired sequences are rejected, not executed again. Receipt means handler completion, not disk or quorum commit. | Reconnect-tolerant calls that do not require crash recovery |
| `:durable({ profile = "local" })` | Commit the state delta, request receipt, result, and outbox to an intact persistent journal before success | Critical changes on one standalone server |
| `:durable({ profile = "quorum" })` | Commit the same record on a slot data quorum before success; strict cross-slot calls additionally need a durable transaction decision | Critical changes that must survive manager failover |

A server restart or takeover can lose a `:confirmed()` ledger. Keeping only an outcome
attribute does not repair that gap: the retry may apply it twice. Durable mode commits
deduplication and state together; see [Durable operation outcomes](DurableOperations.md).
The guarantee is one committed managed-state outcome, not exactly-once arbitrary effects.
Timeouts return pending/unknown rather than implying failure; clients query or retry the
same key. External effects require an idempotent recipient or explicit compensation.

### When a peer cannot take more

A burst of reliable calls to a slow peer must not grow without bound, and must not
disconnect a peer that did nothing wrong.

| Option | Behavior when the peer's reliable queue is full |
| --- | --- |
| `:coalesce(key)` | A call that is still unsent replaces the earlier unsent call with the same operation, entity, and key. Use it for "latest value wins" notifications. |
| `overflow = "drop"` | The call is dropped and counted. For effects that are not worth queueing. |
| `overflow = "resync"` (default for client-run operations) | The peer's queued calls are discarded and it receives a new baseline, which restores state without replaying events. |
| `overflow = "disconnect"` (default for server-run operations) | The sender is flooding; it is disconnected with `flood`. |

These discard/coalescing policies apply only to ordinary event traffic. Confirmed calls
remain in their bounded pending-request ledger until a terminal receipt or expiry. Durable
receipts, prepared transactions, and outbox entries are never erased by resync, timeout, or
coalescing. If capacity is exhausted, reject admission of new work explicitly.

### Atomic handlers

Ordinary handlers retain immediate-write behavior: an error does not undo earlier writes.
Opt into `:atomic()` to stage attributes, spawn/despawn, ownership, and outbound intent,
discarding all of them on handler failure. This does not roll back plain Lua fields or
external calls. Durable handlers imply atomic scopes and release effects only after commit.
See [Atomic state changes](Transactions.md) for the complete boundary and examples.

## Validation and permissions

Every server-run call from a client is treated as hostile input:

1. The message id must name a server-run operation. A client cannot invoke a client-run
   operation or an unknown id.
2. The body must decode completely and exactly within limits.
3. The entity must exist and be in the caller's scope.
4. The caller must satisfy the explicitly declared `from`. A `"controller"` or `"owner"`
   operation requires a live grant containing it, checked again at the authoritative
   manager just before dispatch. `"owner"` also requires the owner association. An
   optional `authorize(call)` method on the class can add game rules.
5. The caller's token bucket for the operation must have a token.

A failure never reaches the handler. It is counted, attached to the peer's violation score,
and may disconnect the peer; see [Security](Security.md).

## Services

A service is a named group of operations that is not attached to an entity: chat, match
state, lobby actions. It is declared and bound the same way, without a net id on the wire.

```lua
local Chat = sync.Service:new("Chat")

Chat:operation("say"):runsOn("server"):param("text", T.string8):rateLimit(2)
Chat:operation("line"):runsOn("clients"):param("from", T.string8):param("text", T.string8)

-- server
function Chat:say(text, call)
    self:line(call.peer.name, text)              -- to every joined peer
end

-- client
function Chat:line(from, text)
    print(from .. ": " .. text)
end

client:service(Chat):say("hello")
```

`self` in a service handler is the service bound to that server or client. Service
operations work before any entity exists, which also makes services the first user-visible
milestone of the session layer.

## Errors

- A handler that raises does not take down the update loop. The error is caught at the
  dispatch boundary, reported through the `error` event and telemetry with the operation and
  peer, and counted. The local log may include a traceback; the remote caller receives only
  the stable public outcome code, never the traceback, stack locals, or arbitrary error text.
- Declaring an operation twice, declaring a parameter after the schema is frozen, or calling
  an operation that this side does not send, raises immediately.
- Runtime failures return a `Result` or an operation receipt; they do not throw through
  `update` and do not return a success-shaped fallback.

| Code | Category | Retry rule | Remote detail |
| --- | --- | --- | --- |
| `invalid_declaration`, `schema_frozen`, `wrong_direction` | Local programmer/configuration error | Fix the declaration/call; do not retry unchanged. | Local only |
| `invalid_arguments`, `unknown_type`, `trailing_bytes` | Invalid message | Never retry the same bytes; count as a protocol violation under [Security](Security.md). | Stable code only |
| `unauthorized`, `entity_gone`, `stale_epoch`, `stale_grant` | Rejected at receiver validation | Do not retry until authority or game state changes. | Stable code; no hidden entity or audience details |
| `busy`, `rate_limited`, `queue_full` | Admission/backpressure | Retry only when marked retryable, with bounded exponential backoff and jitter. | Retryable flag and bounded retry hint |
| `unconfirmed` | Connection ended after send; handler may or may not have run | Query/retry with the same key only when the operation is confirmed or durable. | Outcome is explicitly unknown |
| `delivery_timeout` | Transport could not confirm a message before its bounded retry/deadline policy failed the connection | A send admitted to the reliable transport is `unconfirmed`; do not infer handler rejection. | Stable transport reason; see [Packet layer](PacketLayer.md#failure-handling) |
| `profile_capacity` | A new send cannot be admitted without reusing a negotiated counter | Reconnect/re-negotiate, then retry only if the operation's own retry semantics permit it; the rejected send was not admitted. | Stable capacity reason; no sequence value is reused |
| `pending` | Accepted but no terminal result is known yet | Query or retry the same request key; timeout is not failure. | Request handle/key |
| `handler_failed` | Handler raised before a committed result | Ordinary non-atomic writes may already have occurred; atomic work is discarded. | Generic code; details remain local |
| `committed(result, revision)` | Declared result and managed state committed | Do not issue a new key to repeat it. | Only fields in the declared result schema |

`Operation:returns(...)` is the bounded result schema for confirmed/durable request-response
operations. It is included in the manifest and validated like parameters. Ordinary
fire-and-forget operations do not acquire a reply implicitly. A receipt means precisely the
level declared by the operation: handler completion for confirmed calls, or the configured
local journal/data-quorum commit for durable calls. Queue admission, packet ACK, and handler
start are not receipts.

## Planned later

- **State-aligned delivery.** Hold a client-run call until the mirror has applied state for
  the call's tick.
- **Group audiences.** Send to a named group of peers (team, room) declared through the
  interest policy.
