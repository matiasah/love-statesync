# Atomic state changes

> **Status: partial local implementation.** `AtomicScope` and `World:atomic` provide
> a limited staged-write path. The full mutation, lifecycle and failure guarantees
> described below remain planned; see [phase 5a](Roadmap.md#phase-5a-atomic-mutation-scopes).

An exception boundary keeps the update loop alive, but cannot undo half a handler's writes.
Transactions solve that problem for library-managed state without imposing database costs on
every movement update. Ordinary methods keep their current immediate-write behavior.

This document defines local atomicity. [Durable operations](DurableOperations.md) adds crash
recovery; [cross-slot transactions](ClusterTransactions.md) adds agreement between managers.
Neither stronger guarantee is implied by a local commit.

## Mutation pipeline

```text
  method or system
        |
        v
  +-------------------+
  | MutationScope     |  staged writes, read versions, effects, result
  +---------+---------+
            |
            v
  +-------------------+     failure     +-------------------+
  | validate and seal +---------------->| discard the scope |
  +---------+---------+                 +-------------------+
            |
            v
  +-------------------+
  | commit gate       |  immediate locally; journal/quorum when requested
  +---------+---------+
            |
            v
  +-------------------+
  | atomic apply      |  columns, lifecycle, owner, dirty masks, receipt
  +---------+---------+
            |
            v
  hooks, replication, results, outbox delivery
```

## API

| API | Contract |
| --- | --- |
| `world:atomic(command)` | Runs an `AtomicCommand` instance's non-yielding `execute(tx)` method in a mutation scope and returns a structured `Result`. |
| `tx:abort(code, message?)` | Marks the scope aborted. The final result is failure even if the command continues. |
| `Operation:atomic()` | Invokes this operation's handler inside a scope automatically. |
| `System.atomic = true` | Wraps one invocation of this system, not the whole server tick. |

Command methods may return one bounded result value (or no value); network/durable operations
add their declared result-schema validation. Nested atomic calls share the
outer scope; any inner failure aborts it. Independent nested commits are not supported.
Programmer definition errors still raise; command errors are reported once at the enclosing
error boundary and returned as failures, never converted into success.

```lua
-- Demo code: these entity names and fields are not library components.
local TransferCommand = sync.Class.define("TransferCommand", sync.AtomicCommand)

function TransferCommand:execute(tx)
    if self.source.count < self.amount then
        tx:abort("insufficient")
        return
    end
    self.source.count = self.source.count - self.amount
    self.destination.count = self.destination.count + self.amount
end

local result = world:atomic(TransferCommand:new({
    source = source, destination = destination, amount = amount,
}))
```

## What is rolled back

| Managed resource | Staged behavior |
| --- | --- |
| Attributes, including structured values | Reads see the scope's own writes. Values are copied or exposed through tracked containers; mutating an alias cannot bypass staging. |
| Spawn and despawn | Reserve identities without publishing them. Aborted spawns invalidate their handles; identities are not reused under an old handle. |
| Ownership, parent changes, and dependency links | Validate the complete resulting graph and ownership state before committing anything. |
| Dirty masks, change versions, public events, and hooks | No changes escape before commit. Hooks run after every committed write is applied. |
| Outbound operations | Capture validated intent and audience policy; enqueue only after commit. Abort sends nothing. |
| Plain Lua fields, globals, files, audio, HTTP, native physics objects and third-party ECS state | Not rolled back. Transactional handlers must not modify them. Use attributes or a post-commit outbox for critical work. |

The method still runs on an ordinary entity, with reads and setters routed through the
current scope. It must not yield, launch nested event-loop work, or call arbitrary external
code with irreversible effects. Direct `rawset` and retained mutable aliases are outside
the supported API; this is a correctness contract, not a Lua sandbox.

In particular, stepping a native physics world or modifying bodies cannot be rolled back by
`world:atomic`. Bindings or steps for durability-protected entities are rejected until an
explicit physics-aware commit and recovery contract exists; see [Physics](Physics.md#clustering-recovery-and-transactions).

Control grant/revoke calls are not implicitly staged in `world:atomic`. Reject them inside
the scope until a dedicated participant exists. Atomic despawn and ownership changes must
invalidate affected grants at the same commit boundary or fail before mutation; see
[Entity control](Control.md#cluster-durability-and-failure-boundaries).

Game-defined [session-state](SessionState.md) writes are also not part of a world mutation
scope or durable entity transaction. Reject them inside those scopes instead of publishing
an untracked side effect.

An environment assembly/replacement may stage ordinary entity state and lifecycle changes,
but content parsing, STI tables, asset loads and native collider construction are not part
of rollback. Prepare them asynchronously and activate only through a supported bounded
entity/physics commit gate; otherwise refuse before mutation. The final atomic apply must
fit its lifecycle/byte/work bounds even when preparation spans many frames. Large assemblies
need independently activatable sections, not an unbounded spawn loop disguised as one
transaction. See [environment lifecycle](Maps.md#lifecycle-and-failure-contract).

Server-wide systems do not gain a cross-world atomic scope by running around all worlds.
Reject `ServerSystem.atomic = true`; explicit per-world commands and eligible cross-slot
transactions retain their own commit boundaries. Provisioning system registration is a
scheduler-owned staged lifecycle action, not an arbitrary side effect permitted inside
`world:atomic`. See [Systems](Systems.md#failure-transactions-and-bounds).

Behaviour action methods execute inside their caller's current mutation scope, if any;
there is no automatic per-behaviour transaction or independent nested commit. Instance
fields, resource subscriptions and service/native effects are not staged managed state.
Do not install listeners, launch asynchronous work or change provider ownership from a
transactional action; express managed intent and reconcile resources after commit.

Reserve required activation/observation capacity before lifecycle commit. Aborted spawns
or transient staged enablement changes run no behaviour hooks and install no resources.
At commit, revoke obsolete activation eligibility before any game hook; bind/activate,
cleanup and opted-in state reactions run afterwards under their documented boundaries.
Their failure cannot undo the committed revision or turn an incomplete native effect into
a rolled-back managed write. See [behaviour lifecycle](Behaviours.md#lifecycle-and-post-commit-ordering).

## Commit and isolation

The sealed apply plan includes every store slot/index, structured value, lifecycle record,
logger/behaviour reservation and outbound-intent entry it will publish (R041-R044).
Qualify that path on each supported store/runtime: no user method/metamethod, yield or
growth-capable mutation without reserved backing belongs inside apply. Preparation failure
releases reservations; unexpected critical failure fences exposure and requires a complete
compatible recovery source, not continuation after an imagined rollback.

Ordinary handler isolation still leaves its earlier immediate writes; automatic retry or
implicit transactions are not introduced. Known unsupported native/control/session APIs
reject inside scopes. Hidden game globals/external effects cannot be sandboxed and remain
forbidden by the extension contract. Separate volatile simulation from protected business
records when their writer/durability requirements differ.

Clustered ownership/visibility changes require a supported
[exposure participant](Worlds.md#visibility-revisions-and-owner-audience-changes).
Reserve and close exposure before the compatible decision, outside critical apply. If the
selected transaction profile cannot coordinate that participant, fail before mutation.

1. Read a stable committed world revision and collect the read versions and proposed writes.
2. Check types, limits, authorization, entity liveness, ownership epochs, graph constraints,
   result encoding, and all required memory/queue capacity before sealing the write set.
3. If any check fails, discard the entire scope. No hooks or dirty bits have escaped.
4. Apply the sealed write set as a non-yielding critical section, using preallocated storage.
   No user method runs during apply. Observers see either the old revision or the new one.
5. Dispatch hooks and buffered effects afterwards. A hook failure is a post-commit error:
   it is reported but cannot reverse a commit already visible to other code.

Local command executions are serial because a world has one Lua state. A scope held while a durable
commit is pending is optimistic: reads/writes are revalidated before prepare, then affected
entities are reserved. Ordinary setters cannot bypass that reservation: assignment syntax
raises a classified `transaction_busy` error at the normal handler/system boundary; explicit
mutation methods return a failure `Result`. Do not silently ignore the write. Unrelated
entities can continue updating.

Unexpected internal failure during the critical apply section fences the affected world
or slot and requires recovery. Continuing from partly applied state is not a valid fallback.
Out-of-memory and process termination are not rollback-safe Lua exceptions; durable mode
recovers them by replay instead.

## Limits and failure handling

- Bound touched entities, read versions, staged bytes, lifecycle changes, command depth,
  outbox entries, and in-flight scopes. Reject before beginning if admission capacity is gone.
- Reject a command method that yields. A long-running Lua method cannot be safely preempted;
  report its duration and keep game logic bounded.
- A version conflict returns `conflict`. Never automatically rerun a command that may have
  touched application state; the caller explicitly retries with fresh reads.
- Rollback covers only uncommitted managed changes. Do not retry an already committed scope
  because a hook or reply delivery failed.

## Verification

Inject failure before sealing and between internal apply steps without exhausting the
real host. Verify ordinary partial-write semantics separately from atomic rollback;
postcommit faults stop exposure and recover idempotently only where a recovery profile
exists. Unsupported standalone recovery is reported, not manufactured.

Focused specs must show that an exception after the first write publishes neither write;
aborted spawn/despawn and parenting leave no dangling handles; buffered operations never
escape an abort; aliases cannot mutate committed structured values; nested failure aborts
the outer scope; and a failing post-commit hook does not undo or duplicate committed state.
The ordinary, non-atomic update path must preserve its existing semantics and cost.
