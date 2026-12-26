# Schema

> **Status: local message, named-type, component, entity, service, operation and event declarations, freeze, per-owner message binding, type-descriptor reconstruction
> and canonical named-stream mapping implemented;
> full schema runtime and manifest planned.**

The schema is everything a server can say on the wire: components, entity classes, session
state classes, services, event classes, attributes, operations, and the message types derived from them. The server compiles its
schema into compact ids and byte formats, serializes it as a **manifest**, and sends it to
each client during connection. The client compiles the same codecs from the manifest and
binds names to its own classes and handlers.

This is the same idea as Source's send tables and Colyseus's schema reflection: the wire
format is data, owned by the server.

## From declarations to bytes

```text
  SERVER                                              CLIENT

  game declarations                                   game declarations
  (components, classes,                               (class names, handlers,
   attributes, operations)                             presentation hints)
          |                                                   |
          v                                                   |
  +---------------+                                           |
  |    Schema     |  mutable until frozen                     |
  +-------+-------+                                           |
          | freeze + compile                                  |
          v                                                   |
  +---------------+        Manifest bytes             +-------v-------+
  | SchemaCompiler+--+   (bootstrap format,           |    Binder     |
  +---------------+  |    compressed, hashed)         +-------+-------+
                     v                                        |
  +---------------+     ordered control stream        +-------v-------+
  |  BoundSchema  +---------------------------------->|  BoundSchema  |
  |  ids, codecs, |     only if the client's          |  ids, codecs, |
  |  manifest     |     cached hash differs           |  stubs,       |
  +---------------+                                   |  handlers     |
                                                      +---------------+
```

## Definitions and bindings

### Implemented local message declarations

`statesync.schema.Schema` currently supports local **message**, component attribute and
named-type, entity-composition, service, operation and event definitions, not the complete
entity, operation, service or event declaration model. The partial `statesync` facade
exposes `Schema` and `types`; a complete manifest, schema digest and remote-manifest binder
remain planned. For example:

```lua
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Schema = require("statesync.schema.Schema")
local T = require("statesync.codec.WireTypes")

local budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 8192 }) })
local schema = Schema:new({
    budget = budget, maximumMessages = 3, maximumFields = 3,
    maximumBytes = 1024, poolSize = 2,
})
local message = schema:message("Position", "ordered", "updates")
message:field("x", T.int16):field("y", T.int16)
assert(schema:freeze())
local format = assert(message:getFormat()) -- borrowed until schema disposal
assert(schema:getStreamId("updates") == 1)
-- Compile independent codecs from format before using them in separate bindings.
schema:dispose()
assert(budget:dispose().ok)
```

`Schema:new` requires an `items`/`bytes` budget and accepts finite `maximumMessages`,
`maximumFields`, `maximumComponents`, `maximumEntityClasses`, `maximumServices`, `maximumEvents`, `maximumTypes`, `maximumOperations`,
`maximumBytes`, `poolSize`, `maxStreams` and optional `logger`. Defaults are 32 messages,
32 components, 32 entity classes, 32 services, 32 events, 32 named types, 16 operations per owner and resolved entity, 16 fields
or attributes per definition, 65,536 logical bytes, zero entity-pool
slots and 4,096 total streams. Immutable bootstrap limits are `schemaMessages=256`,
`formatFields=64`, `schemaDeclarationBytes=262144` and `schemaIdentifierBytes=64`.
The registry reserves `1 + maximumMessages * (7 + 8 * maximumFields)` items and the
entire configured byte capacity up front. These are logical charges, not exact heap
measurement; the frozen stream map makes its own additional budget admission.

| Method | Implemented contract |
| --- | --- |
| `message(name, mode, stream?)` | Intern a schema-local message by exact UTF-8 bytes. Repeating an identical declaration returns the same object; changing its delivery configuration is an error. Ordered and sequenced messages require a stream name or the `"entity"` selector; other modes require no stream. |
| `message:field(name, wireType)` | Append a distinct UTF-8 field and a qualified immutable wire type. Returns the message for chaining. Duplicate, invalid, over-capacity and post-freeze edits raise errors without adding the field. |
| `stream(name)` | Intern an explicit named stream and return its exact name as a selector. It contributes to the frozen map even when no message uses it. |
| `freeze()` | Validate all message, component, operation, event and resolved entity formats and construct the canonical stream mapping before publishing them. An entity selector requires a nonzero pool. Failure leaves definitions unfrozen; calling it again after success is harmless. |
| `getMessage(name)` / `getMessageAt(index)` | Look up a definition by name or one-based declaration position. The position is **not** a wire ID. `getStatus()` returns count, logical bytes and freeze state. |
| `message:getName()`, `getDelivery()`, `getFieldCount()`, `getField(index)` | Read the declaration's semantic names and qualified types without exposing mutable indexes. |
| `message:getFormat()` | Borrow its immutable frozen positional `Format`; before freeze it returns `nil, "schema_not_frozen"`. Format diagnostic fields use ASCII `f1`, `f2`, and so on; semantic field names remain on the definition. Each binding must independently compile and own its codec. |
| `getStreamId(name)` / `getEntityStreamId(slot)` | Resolve the frozen named or zero-based pool stream without exposing the owned stream-map handle. |
| `dispose()` | Refuse while local message bindings remain; otherwise fence the schema and child definitions, then retire its stream map, diagnostics and reservations. Failed cleanup raises and can be retried. |

Freeze is a bounded synchronous cold operation, not an incremental startup scheduler.
The map has a separate admission, so it can fail even when the schema's fixed reservation
succeeded. If map construction and its rollback both fail, the error is the fenced partial
`StreamMap`; the caller must dispose it before retrying. Do not retain borrowed formats
after disposing the schema. Identifiers use exact UTF-8 byte identity; no normalization
or locale folding is performed.

Explicit streams reject the reserved selector `entity`, intern by name and can be retrieved
again after freeze. They reserve two items apiece and charge the name plus one byte to
declaration capacity. Their count is limited by the bootstrap named-stream ceiling and
the configured stream capacity after the entity pool; the final union with implicitly
referenced streams must also fit. Stream-map admission remains separate and can fail.

### Implemented local named types

`schema:namedType(name, inner)` interns a qualified immutable `WireType.named` value;
equivalent underlying signatures repeat the existing declaration, while a different
signature under the same name is rejected. Named types currently use the codec's ASCII
identifier grammar rather than the wider schema identifier grammar. `maximumTypes`
ranges from 0 to 256 and defaults to 32. Each entry admits four items and charges its
name and canonical named signature to declaration bytes.

`getNamedType(name)`, `getNamedTypeAt(index)` and `getNamedTypeCount()` inspect the
registry. Existing names remain retrievable after freeze. The returned type is borrowed
from the schema; do not retain it after the schema is disposed. These declarations are
not yet a complete custom-type manifest or a remote binding.

### Implemented local component attributes

`schema:component(name)` interns a component by exact semantic name. Existing names
remain retrievable after freeze. `maximumComponents` ranges from 0 to 256; each component
separately reserves `4 + 5 * maximumFields` items and charges its names, type
signatures and explicitly encoded defaults to the schema's configured declaration bytes.

| Method | Implemented contract |
| --- | --- |
| `component:attribute(name, wireType, options?)` | Append a distinct qualified typed attribute. `default`, when supplied and non-nil, is validated and captured as canonical immutable bytes. `audience` accepts `all`, `owner`, `others`, or `server` and defaults to `all`; `send` accepts `onChange` or `initial` and defaults to `onChange`. Other options are explicitly rejected. |
| `getComponent(name)` / `getComponentAt(index)` / `getComponentCount()` | Inspect interned definitions by name or declaration order. Positions are not wire IDs. |
| `component:getName()` / `getAttributeCount()` / `getAttribute(index)` | Read semantic name, qualified type, captured policies and optional encoded default as five returns. An omitted default returns nil. |
| `component:getFormat()` | Borrow its positional `Format` after the entire schema freezes. It includes all local attributes, including server-only ones; it is not a client manifest. |
| `component:getClientAttributeCount()` / `getClientAttribute(index)` / `getClientFormat()` | After freeze, inspect the ordered projection excluding `server`-audience attributes and borrow its positional format. |

The default is measured and encoded by its qualified wire type during declaration;
mutable inputs are not retained. The temporary writer needs separate budget admission.
If its retirement fails, the schema is fenced and thrown as the error value for explicit
`dispose()` retry. No implicit default value is materialized by this declaration API.
The client projection is the union of attributes potentially visible to clients, not
authorization to send every projected field to every client. It preserves declaration order
and reuses the local format when all fields are visible; otherwise the additional format
is charged against the schema's declaration-byte limit before atomic freeze. A fully
server-only component projects an empty format.
These are local declarations only. Other attribute policies, generated replication messages and manifest/binder
integration remain unimplemented; unsupported options fail rather than being ignored.
The schema owns and retires its components, and a failed reservation release is retryable.

### Implemented local entity composition

`schema:entityClass(name, base?)` interns a bounded schema-local entity definition.
`entity:extend(name)` uses the same registry with the current entity as its base;
repeating a name with a different base is rejected. Bases must already belong to the same
schema. `maximumEntityClasses` ranges from 0 to 256.

| Method | Implemented contract |
| --- | --- |
| `entity:with(component, ...)` | Append one or more distinct same-schema components atomically, in the supplied order. At most `min(maximumComponents, 64)` direct component references are retained. |
| `entity:attribute(name, wireType, options?)` | Append a direct typed attribute with the same supported audience/send options as component attributes. |
| `getEntityClass(name)` / `getEntityClassAt(index)` / `getEntityClassCount()` | Inspect declarations by name or local declaration order; positions are not wire IDs. |
| `entity:getName()` / `getBase()` / `getAttributeCount()` / `getAttribute(index)` | Inspect the declaration and its directly declared attributes. |
| `entity:getResolvedAttributeCount()` / `getResolvedAttribute(index)` / `getFormat()` | Inspect inherited, component and direct attributes and borrow their positional format after successful whole-schema freeze. |
| `entity:getClientAttributeCount()` / `getClientAttribute(index)` / `getClientFormat()` | Inspect the ordered projection excluding all `server`-audience attributes and borrow its positional format after successful whole-schema freeze. |
| `entity:getResolvedOperationCount()` / `getResolvedOperation(index)` | Inspect inherited, component and direct operations after whole-schema freeze. |

Freeze resolves base attributes first, followed by direct components in `with` order and
direct attributes in declaration order. Duplicate names and more than `maximumFields`
resolved attributes reject the whole freeze. Operations resolve in the same order and
must have unique names distinct from all attributes and reserved entity members. Each entity reserves
`3 + 20 * maximumFields + min(maximumComponents, 64) + maximumOperations` items; every resolved format is
also charged against the schema's declaration-byte capacity, including inherited fields.
When server-only fields exist, the separate client format is also charged before freeze;
otherwise it shares the local format. The projection preserves visible declaration order
and includes `all`, `owner` and `others` fields. It is the union of possible client-visible
fields, not authorization to send every field to every client: per-recipient filtering
remains mandatory. It does not construct a manifest or replication message.
These are local declarations, not live entities, runtime method inheritance, operation
bindings, generated replication messages or a manifest. Local formats include server-only
attributes and must not be sent as a client-visible manifest.

### Implemented local operation declarations

`component:operation(name)`, `entity:operation(name)` and `service:operation(name)` create owner-local operations;
duplicate names are errors. Each reserves `2 + 4 * maximumFields` items. Names, explicit
stream names and parameter signatures consume schema declaration bytes. Parameter and
operation capacities use `maximumFields` and `maximumOperations` respectively.

| Method | Implemented contract |
| --- | --- |
| `operation:runsOn(side)` / `from(access)` | Select `clients` or `server`; server-run entity operations require explicit `controller`, `owner` or `scope` access, while client-run and service operations reject `from`. |
| `operation:audience(value)` / `rateLimit(rate)` | Select client audience `scope`, `owner`, or `others`, or a positive finite server-side per-peer rate. Direction-inapplicable settings fail freeze. |
| `operation:delivery(mode)` / `stream(name)` | Select a delivery mode and optional stream. Ordered/sequenced entity operations default to `entity`; service operations default to the service name. Unreliable/reliable reject explicit streams. |
| `operation:param(name, wireType)` | Append a distinct qualified positional parameter. |
| `owner:getOperationCount()` / `getOperation(index)` | Inspect direct declarations in order. |
| `operation:getName()` / `getParameterCount()` / `getParameter(index)` / `getPolicy()` / `getFormat()` | Inspect captured properties and borrow the positional parameter format after successful freeze. |

Freeze validates every declared operation, includes its named streams in the canonical
stream map, requires an entity-pool slot for the default entity stream, and rejects
duplicate resolved operations, attribute/operation collisions and the reserved entity
members `id`, `class`, `world`, `owner`, and `transform`. This captures declarations
only: the optional local binding below compiles service-operation payload messages, but
entity operations are not generated. It does not check handlers, enforce access/rates, dispatch
calls, serialize operations into a manifest, or implement other operation options.
Passing `nil` to `from`, `audience`, `rateLimit`, or `stream` clears that selection or
restores its documented default, allowing a failed freeze to be corrected.

### Implemented local service declarations

`schema:service(name)` interns a bounded service declaration; `maximumServices` ranges
from 0 to 256. `getService(name)`, `getServiceAt(index)` and `getServiceCount()` inspect
the registry. A service reserves two items; its operations make separate admissions.
Existing services remain retrievable after freeze. A service operation's default
ordered/sequenced stream is the service's exact name and therefore shares ordering with
any other operation or message explicitly using that same named stream. A service named
`entity` must select another stream explicitly for streamed delivery; service operations
cannot use the entity-pool selector. Service declarations do not establish authorization,
instantiate services, bind handlers or dispatch calls.

### Implemented local typed-event declarations

`schema:event(name)` interns a bounded typed event declaration; `maximumEvents` ranges
from 0 to 256. `getEvent(name)`, `getEventAt(index)` and `getEventCount()` inspect the
registry. Each event reserves `2 + 5 * maximumFields` items and charges payload names,
type signatures, explicit streams and encoded defaults to declaration bytes.

| Method | Implemented contract |
| --- | --- |
| `event:attribute(name, wireType, options?)` | Append a distinct qualified payload attribute. The only supported option is a non-nil `default`, captured as canonical immutable bytes. |
| `event:publishedBy(side)` / `delivery(mode)` / `stream(name)` | Select required `server` or `client` publisher, delivery mode and optional named stream. Ordered/sequenced delivery defaults to the event name; nil clears an explicit stream. |
| `event:getName()` / `getAttributeCount()` / `getAttribute(index)` / `getPolicy()` / `getFormat()` | Inspect payload and policy declarations and borrow the positional payload format after successful freeze. |

Freeze requires a publisher and rejects explicit streams for unstreamed delivery. An
event named `entity` must select another stream explicitly for streamed delivery; the
entity-pool selector is not an event stream. Matching named streams intentionally share
ordering. The optional local binding below compiles event payload messages; this does not implement EventHub, immutable
occurrences, reserved occurrence-member validation, association, durable retention,
authorization, handler dispatch or manifest binding.

### Implemented local message bindings

`statesync.schema.MessageBinding:new({ schema = frozenSchema, budget = budget,
maximumTypeId = maximumId, maximumUnreliableBytes = datagramBodyLimit,
maximumReliableBytes = blockBodyLimit })` creates one **pending** local binding.
It retains the frozen schema and owns a compiler and independent codecs. The supplied
type maximum must cover reserved IDs 0–15 plus all included messages. Body limits are
selected profile limits; the caller must account for the actual headers, protection
overhead, datagram and fragmentation constraints before providing them.

`step(maximumWork)` explicitly compiles at most that many definitions, from 1 through
`schemaBindWork=32`, and returns `"pending", count` or `"ready", count`. Each definition
has at most 64 fields and a separately bounded format; an oversized body or codec
admission failure returns `nil, reason` and permanently fences the incomplete binding.
No compiled entry is available to callers until all declarations succeed. Work is
caller-driven; there is no connection negotiation or automatic scheduler.

Once ready, `getId(name)` assigns IDs from 16 in schema declaration order. `get(id)`
returns a **borrowed** per-binding codec, delivery mode and semantic name.
`getStreamId(id, entitySlot?)` resolves a named stream, or a zero-based entity-pool
slot for `"entity"`; unstreamed messages return `message_unstreamed`. Retire the binding
with `dispose()` before disposing its schema, and do not retain its borrowed codecs
after disposal. A failed cleanup fences the binding while retaining owned resources for
an explicit retry.

Set `includeServiceEvents = true` to additionally compile one message payload per direct
service operation and typed event. IDs remain dense: explicit messages first, followed by
services in declaration order and their operations in declaration order, then events in
declaration order. The combined count is limited to 256 and the supplied `maximumTypeId`.
`getServiceOperationId(serviceName, operationName)` and `getEventId(eventName)` resolve
these separate namespaces. `getOrigin(id)` returns the origin (`message`,
`service_operation`, or `event`), optional service name and semantic name. `get(id)`
returns the operation or event name, which can coincide with another origin's name.

These are positional parameter or payload codecs only. The optional version-three
standalone message catalog can transfer their IDs, origins, routing and field types to
`RemoteMessageBinding`; versions one and two remain message-only and cannot be paired
with this opt-in binding. This option does not generate entity operations, replication
or session-state messages and does not provide authorization, dispatch, events, a
complete manifest or remote compatibility. The default remains message-only.

This is a binding from the **same local frozen declarations**, not a manifest-based
client binder or a negotiated connection. Matching local IDs alone do not prove schema,
authentication, permission or remote compatibility. Client manifest verification,
integrating reconstructed types with manifest semantic names, and binding handlers remain
planned.

### Implemented wire-type descriptor decoder

`statesync.schema.TypeDecoder` incrementally rebuilds the existing version-one
`WireType:getSignature()` descriptors, including primitive, enum, flags, fixed, optional,
array, struct and named types. Native integer descriptors require LuaJIT FFI; unavailable
native support fails explicitly. It accepts a complete descriptor, not a manifest, and
verifies that every reconstructed node's canonical signature exactly matches its
declared slice. Unknown versions/kinds, invalid metadata, truncation, excessive depth
and node limits fail without exposing a partial type.

Construct it with `TypeDecoder:new({ budget = budget, maximumBytes = 65535,
maximumNodes = 256 })`. The budget needs `items` and `bytes`; callers may lower the
byte ceiling or select up to `schemaDescriptorNodes=4096` nodes. `begin(bytes)`
retains the immutable input and reserves
`64 + 16 * min(maximumNodes, floor(#bytes / 2)) + 4 * #bytes`
items and `19 * #bytes` bytes before parsing. These are conservative logical charges,
not measured heap bounds. Concurrent decoders must share an appropriate parent budget.
`beginSlice(bytes, offset, length)` instead decodes exactly the one-based bounded slice
without copying the enclosing string. It charges the same formulas using `length`, and
the caller must independently account for the entire enclosing input until `take()`,
`abort()` or `dispose()` releases the decoder's reference. Bytes outside the slice
cannot complete a truncated descriptor. This is a descriptor primitive, not a manifest parser.

`step(maximumWork)` advances 1–`schemaDescriptorWork=32` parser transitions and returns
`"pending", count`, `"ready", count` or `nil, reason`. A transition may construct an
enum of up to 4,096 names or compare a descriptor of up to 65,535 bytes; the work count
is not a per-byte CPU guarantee. Array-bound planning is independent of its element
maximum. After success, `take()` transfers both the immutable type and its reservation;
the consumer must retain that reservation until the type and all schemas/codecs using it
are retired. `abort()` explicitly discards pending/failed output, and `dispose()` retires
the decoder; failed cleanup remains fenced and retryable. Neither operation releases a
reservation already transferred by `take()`.

The decoder does not authenticate input, parse or hash a manifest, validate peer
compatibility, bind names, or install a schema. Those remain separate required gates.

### Implemented standalone entity catalog

`statesync.schema.EntityCatalogWriter` and `EntityCatalogReader` transfer frozen
client-visible entity attributes and resolved operation contracts in declaration order.
The writer emits `"SEC"` and version byte 2, a two-byte class count, a four-byte entity
stream-pool size and a two-byte named-stream count, followed by canonical one-byte-length
stream names. Each class has a length-prefixed name and one-byte attribute and operation
counts. Each projected attribute has a length-prefixed name, an audience code
(`0` all, `1` owner, `2` others), a send code (`0` onChange, `1` initial), and a
two-byte-length-prefixed type descriptor. Names use one-byte lengths. Server-only fields
are omitted, including from the projected slot numbers.

Each operation records its name, direction (`1` server, `2` clients), access (`0` absent,
`1` controller, `2` owner, `3` scope), destination (`1` scope, `2` owner, `3` others),
delivery (`1` unreliable, `2` sequenced, `3` reliable, `4` ordered), and a
one-byte-length stream selector (`0` absent). A one-byte presence flag precedes an optional
binary64 rate; a result-presence flag and count distinguish no result schema from an empty
one. A presence flag and length-prefixed bytes preserve optional coalescing keys, including
the empty key. An overflow code (`0` absent, `1` drop, `2` resync, `3` disconnect) and
parameter count complete the header. Each parameter has a length-prefixed name and
two-byte-length type descriptor; result descriptors follow without names. Named stream
and pool mappings preserve their schema-local IDs, including named streams used by other
declarations.

Create a writer with `EntityCatalogWriter:new({ schema = frozenSchema, writer = byteWriter,
budget = budget })`; advance `step(work)` until `"ready"` and finalize the borrowed writer.
Create a reader with `EntityCatalogReader:new({ bytes = catalog, budget = budget })`;
advance `step(work)` until `"ready"` before borrowing `getSchema()`. Both limit each step
to `schemaDescriptorWork` transitions, retain their dependencies until disposal, and fence
failed cleanup for retry. The reader accepts explicit class, field, operation, stream, byte,
and type-node ceilings. Reader slot admission is bounded by both configured capacities
and the number of descriptors that can fit in the input; type and reconstructed-schema
reservations are additional. Dispose bindings using its reconstructed schema before
disposing the reader.

This standalone catalog is **not the manifest or its wire protocol**. It flattens resolved
attributes and operations and omits defaults, components, inheritance, spatial capabilities,
message bindings and schema identity. It does not authenticate input, establish agreement,
negotiate a profile, or connect to a session. The caller must authenticate and delimit bytes
and must not infer authorization or full compatibility from successful parsing.

### Implemented standalone message catalog

`statesync.schema.MessageCatalogWriter` and `MessageCatalogReader` transfer the current
message-declaration subset without requiring matching local declarations. This standalone
catalog is **not the complete manifest or its wire protocol**: it does not carry
custom-type registries, components, classes, complete service or event declarations,
or hashes. It is not connected to the handshake. Integrating a complete manifest may
require a new format.

The writer emits version two: `"SMC"` and version byte 2, a three-byte little-endian
entity-pool size, a two-byte message count and a two-byte named-stream count, followed
by the complete canonical stream names as one-byte-length-prefixed UTF-8 strings.
The list includes streams from events, services and explicit declarations even though
those definitions themselves are not in the catalog. This preserves message and pool
stream IDs when reconstructing a message-only schema. Each message contains a one-byte-length
UTF-8 name, one-byte delivery code (`0` unreliable, `1` sequenced, `2` reliable, `3`
ordered), one-byte-length stream name (zero for absent), and a one-byte field count.
Each field contains a one-byte-length UTF-8 name, a two-byte descriptor length, and the
canonical version-one type descriptor. Messages and fields remain in declaration order;
IDs are still assigned by `MessageBinding`, starting at 16.
The reader also accepts version one, which lacks the stream list and can reconstruct only
streams referenced by its messages; a version-one catalog cannot preserve IDs affected
by other omitted declarations. Version-one-only readers cannot read version two.

Set `includeServiceEvents = true` on the writer to emit version three instead. It uses
the version-two header and stream list, then prefixes every payload declaration with
an origin byte (`0` message, `1` service operation, `2` event) and a one-byte-length
service name, which is nonempty only for service operations. The remaining name, mode,
stream and field encoding is unchanged. Entries are ordered as in the corresponding
local `MessageBinding`: explicit messages, service operations grouped by service in
declaration order, and events. Names are unique within each origin and, for service
operations, owner; names may coincide across origins or services. The combined count
cannot exceed 256. Version three preserves payload codecs and routing, **not** operation
direction, authorization, audience, rate limits, event publisher or default values. It
must not be treated as a full service/event manifest or authorization source.

Create a writer with `MessageCatalogWriter:new({ schema = frozenSchema, writer = byteWriter,
budget = budget })`. It retains the schema and exclusively borrows the byte-aligned writer.
Call `step(work)` until `"ready"`; the writer can then be finalized or extended by its
owner. A write failure is sticky, and the caller must discard or reset the incomplete
output. Dispose the catalog writer before disposing its schema.

Create a reader with `MessageCatalogReader:new({ bytes = catalogBytes, budget = budget })`.
It charges the entire immutable input and fixed field slots before retaining them, then
incrementally validates declarations and reconstructs types. `step(work)` accepts 1–32
transitions; `getSchema()` borrows the fully frozen result only when ready. The reader
retains the type reservations and schema until disposal, which requires dependent
`MessageBinding` instances to be disposed first. Failed parsing never exposes a partial
schema; call `dispose()` even after failure. Cleanup failures are fenced and retryable.
The defaults allow 32 messages, 16 fields per message, 65,536 catalog/declaration bytes,
256 nodes per type and 4,096 total streams; the constructor permits bounded overrides.
Schema, type-decoder and stream-map reservations are additional to the catalog input and
slot reservation. Version three additionally reserves `3 * maximumMessages` metadata
items and another full input length in bytes for semantic identity copies. Version-two
and version-three reconstruction also makes one schema reservation per
named stream, so callers must budget enough reservation handles. A stream transition
can compare against up to 4,095 previously declared names; a transition can also copy or compare a descriptor up to 65,535 bytes,
and final schema freeze is a bounded but synchronous operation over all declarations;
work units are not a per-byte CPU guarantee.

The reader checks names, duplicates, canonical stream ordering and completeness,
delivery/stream combinations, canonical type
descriptors, limits, truncation and trailing bytes. It does **not** authenticate its input,
verify a schema hash or negotiate compatibility. A higher layer must perform those gates
before trusting the resulting schema or accepting application traffic.
For version three, `getOrigin(id)` exposes a published origin, optional service owner,
and semantic name. `getSchema()` returns an internal positional carrier with synthetic
message names, not reconstructed service/event declarations; use `RemoteMessageBinding`
for semantic lookups. Versions one and two retain their original message names.

`statesync.schema.CatalogHashVerifier` checks a standalone catalog against a separately
obtained raw 32-byte SHA-256 digest. Supply `bytes`, `expectedDigest`, `budget`, and a
concrete `DigestProvider` subclass backed by an established SHA-256 implementation. No
production digest provider is bundled, and there is no fallback algorithm. The provider
implements class-owned `begin()`, `update(bytes, offset, length)`, `finish()` and
`reset()` operations. Each operation must be bounded and nonblocking; `update` consumes
exactly the indicated borrowed slice and `reset` must clean up even after a partially
failed `begin`. The host owns and accounts for any provider/native state.

The verifier exclusively borrows its provider, charges the retained input and digest,
and advances with `step(work)` (1–32 provider transitions; updates consume at most
`chunkBytes`, default 1,024 and maximum 4,096 bytes). Only after a matching digest does
`getBytes()` return the immutable catalog. A mismatch or provider failure publishes
nothing. Dispose the verifier to reset the provider and release ownership; a failed reset
keeps the provider fenced until cleanup is retried. The digest checks the bytes against
the expected value, not the identity or authorization of whoever supplied that value.
The host must authenticate the expected digest through the appropriate separate channel.
This checks a message catalog, not the complete schema manifest.

`statesync.schema.RemoteMessageBinding:new({ bytes = verifiedCatalog, budget = budget,
maximumTypeId = maxTypeId, maximumUnreliableBytes = maxUnreliable,
maximumReliableBytes = maxReliable })` composes that reader with `MessageBinding`.
Its `step(work)` reconstructs the catalog and compiles the codecs incrementally. The
`getId(name)`, `getServiceOperationId(service, name)`, `getEventId(name)`, `getOrigin(id)`,
`get(id)` and `getStreamId(id, entitySlot?)` methods expose no results
until the complete binding succeeds. Profile and body-size failures fence the whole
binding. The owner disposes compiled codecs before their reconstructed types; failed
cleanup remains retryable. Reader capacity overrides are also accepted. This class
accepts two mutually exclusive trust paths:

- By default, `verifiedCatalog` means the caller has already checked the digest and
  authenticated the expected value through an appropriate separate channel.
- Supply `expectedDigest` and `digestProvider` together to verify those same immutable
  bytes before the reader parses them. `chunkBytes` optionally bounds each digest
  update. Digest mismatch or provider failure fences the binding without publication.
  The provider is reset and released before parsing; if reset fails, `step` returns
  `nil, "remote_catalog_hash_cleanup_failed"` without fencing, and the caller must retry.
  Verification and reader retention each make their documented budget admissions.

Neither path authenticates the expected digest or establishes peer identity. This remains
a message-payload catalog, not a complete manifest.

An optional `requiredSchema` supplies frozen local payload expectations. Every explicit
message, service-operation payload and event payload in it is required. Before publishing
any codec, the binder incrementally matches each semantic identity (including its service
owner), delivery mode, stream selector, ordered field names and wire-type signatures.
The remote catalog may contain additional payloads and may order them differently. A missing
identity fails with `required_payload_missing`; a mismatched wire contract fails with
`required_payload_incompatible`. Both failures fence all lookups. The binding retains the
expectation schema until disposal, including after failure.

This opt-in check compares payload wire contracts only. It does not check operation
direction, event publisher, access policies, handlers, component or entity definitions,
or the other compatibility requirements of the planned full manifest binder. Omitted
`requiredSchema` performs no compatibility check.

| Kind | Lifetime | Contents |
| --- | --- | --- |
| **Definition** (`Schema`, `Component`, `EntityClass`, `SessionStateClass`, `Attribute`, `Operation`, `Service`, `EventType`) | Authored by the game. Frozen when a server starts or a client connects. Shared and immutable afterwards. | Names, types, options, handler methods; event classes define payloads, not class handlers |
| **Binding** (`BoundSchema`) | Created per server and per client connection. | Numeric ids, compiled codecs, change-mask layout, sender stubs, resolved handlers, the manifest and its hash |

Keeping these apart means one Lua state can hold a server and a client that use the same
class tables (a listen server), and tests can build as many independent schemas as they need.

The current facade exposes `sync.Server`, `sync.Client`, `sync.Schema`, `sync.Class`,
`sync.Budget`, `sync.Limits` and `sync.types`. Construct a schema with an explicit budget
and declare entities, components, services and events through its methods. Class
constructors and instance methods use `:`, not `.new(...)`; `sync.Class.define(name,
base)` defines subclasses. Both composition roots accept a `schema` option.

The target facade also exposes named definition constructors and a default schema. Those
conveniences and the complete entity and service bindings are not yet implemented.
An entity class declares an archetype; live entities are created through their world's
`spawn` API. See [Object model](ObjectModel.md).

`Server:new({ entityClasses = definitions, worlds = configurations })` captures the complete
entity allowlist and configured root classes at construction. Without an explicit list,
capture the provided/default schema's currently declared entities; the omitted-worlds preset
also installs its standard `BasicStiWorldEntity` definition. New class registration after
server construction is rejected for that server even if the source schema is still editable
for another server. Existing captured declarations finish validation/freeze at start.
Interned definitions cannot be silently edited underneath a running binding.

`EntityClass:extend(name, options?)` inherits one entity definition, its fields/operations/
components and overridable methods. Inheritance is resolved before deterministic id
assignment; duplicate/incompatible inherited declarations fail precisely. The built-in STI
root bases and selected derived definitions participate in the same schema hash/binding
rules, never a private dynamic class registry. Mapping keys select only constructor-registered
definitions; a class named by downloaded STI data does not become registered by being named.
See [World configuration](Worlds.md#construction-time-world-configuration).

Entity classes may also declare named [behaviour attachments](Behaviours.md). These are
trusted local execution metadata, not wire types or a new message/id space. Capture server
attachments with the constructor registry and client-local presentation attachments before
binding. The schema stores inert descriptors and does not import `world/`; world binding
validates the runtime role base, required components, observed fields and enablement.
Inherited attachment replacement is explicit and preserves its declared position/role.

Do not serialize behaviour implementations, configuration or server-only requirements into
the client manifest. Clients may attach local presentation logic to a known class, or keep
a generic data view. Required client-local attachments validate against the received
contract before `Ready`, not against hidden authority fields. Non-executing authority
attachments from shared game declarations do not require authority implementations/state
in a client view.

Frozen attachment descriptors and semantic versions participate in the server's separate
application/recovery compatibility digest, not a fabricated wire-schema change. Pure local
attachment changes leave wire layout unchanged; changes to actual fields/operations still
follow schema versioning. Cluster/recovery peers must match the application contract too;
a schema hash alone cannot establish gameplay-method equivalence. There is no live
composition hot swap or mixed-behaviour rolling-upgrade protocol.

Cluster removal/probe/grant/recovery envelopes and snapshot manifests are versioned
cluster protocol, not new entity ids or client-visible behaviour metadata. Bind exact
admission/boot and ownership/recovery generations, source cuts and world barriers; reject
unsupported fields/versions under the negotiated contract. Recovery peers additionally
match the fixed simulation tick duration and application/content contract. Codec/version
and stale-envelope tests precede implementation; see [Cluster recovery](ClusterRecovery.md).

Named definition constructors intern by kind and name **within their schema**: a repeat
returns the same definition without resetting its fields or configuration. This preserves
shared class tables for server/client files; the same name in another schema is independent.
Calling a constructor for an already-known definition after freeze is a lookup only; creating
a new definition or modifying an existing one after freeze is an error. Repeating an
attribute or operation declaration is still an error, not an implicit reconfiguration.
Schema-owned declaration methods such as `schema:event(name)` are convenient builders over
the same registry, with the same identity and freeze rules.

```lua
local schema = sync.Schema:new()
local entityClass = sync.EntityClass:new("Example", { schema = schema })
assert(sync.EntityClass:new("Example", { schema = schema }) == entityClass)
```

Constructors accept options for concise setup. Declaration builders such as `:attribute`,
`:with`, and operation `:param` return their declaration for chaining. For configurable
objects, named `setX`/`getX` pairs may be provided where useful; setters validate and apply
the same rules as constructor options. A setter returns `self` only when its API says it is
fluent. Getters do not advance time or mutate state. Actions that can fail or return a
handle/result retain those return contracts; fluent chaining must not conceal errors.

Schema identifiers (definition, field, operation, service, event, and stream names) are
valid UTF-8 strings without NUL or control characters. They are case-sensitive and compare
by their exact UTF-8 bytes; the library performs no locale-sensitive case folding or
Unicode normalization. Canonical ordering is bytewise UTF-8 ordering. Human-facing display
text belongs in typed data fields, not identifiers. This makes duplicate checks and hashes
independent of host locale and avoids silently merging distinct spellings.

## Message types

A message type is what the request calls a "packet class": an id, a name, a delivery mode, a
stream, and a format. Message types come from four places.

| Origin | Examples | Format source |
| --- | --- | --- |
| Built-in control | manifest transfer, ready, baseline markers, time sync, redirect | Fixed bootstrap formats, known to both sides before any schema exists |
| Operations | one per entity or service operation | The operation's parameter list |
| Replication | spawn, update, despawn, baseline block | Generated per entity class from its attribute list |
| Session state | observer-filtered create, update, remove and snapshot | Generated from the configured session-state class; see [Session state](SessionState.md) |
| Typed events | one occurrence payload type per event class; subscription/replay controls are fixed envelopes | Ordered event attributes, independent of entity classes and net ids |

Entity-associated cluster event definitions additionally declare a historical-identity
subject field and retention/delivery contract in the manifest. Bind and negotiate that
contract and its bounded codec before use; the ordinary live `entity` reference type is
not interchangeable. See [Typed events](Events.md#entity-associated-events-after-despawn).

## Identifier spaces

Ids are assigned deterministically at schema freeze. Except for the stream mapping below,
the compiler assigns them densely from zero in declaration order, with name order as the
tie-breaker, so the same declarations produce the same ids and hash.

| Id | Identifies | On the wire |
| --- | --- | --- |
| Message id | A message type | Profiled bit width; ids 0–15 are reserved for built-in control messages |
| Class id | An entity class | Profiled bit width in spawn and baseline records |
| Attribute slot | An attribute within a class | A bit position in the class's change mask |
| Net id | A live entity in a zone | Profiled bit width, recycled with generation; see [Entities](Entities.md) |
| Session-state reference | One subject's visible view for one observer | Profiled connection-local reference, never reused within that connection; see [Session state](SessionState.md) |
| Symbol id | An interned string | `varuint` |
| Stream id | A named ordering stream or reserved pool slot | 5–24 bits selected during connection bootstrap |
| Zone id | A zone in a cluster; assigned when the zone joins and never reused | Stable cluster identity, separate from optional compact connection references |
| World instance id | A distinct registered simulation world, not a map name | Stable incarnation-qualified identity; optional profiled connection reference |
| World-switch epoch | A session's authorized active-world generation | Monotonic value on client entity state, inputs, operations, and baseline envelopes |

Every compact reference space has three distinct values: the number of allocated entries,
the largest assigned id, and the configured maximum lifetime value. Freeze validates
schema-derived spaces against the negotiated profile; runtime allocators validate
connection/world limits before reserving an id. No peer-provided id or count is an
allocation size. Identifiers that are specified as non-reusable remain retired until their
connection or cluster incarnation ends. A counter reaching its configured maximum returns
`capacity_exhausted`; it never wraps, aliases an existing object, or silently widens the
wire format. Net-id reuse is permitted only with a new generation, and a slot is retired
before its generation could wrap.

Operations do not have their own id space: each operation **is** a message type, so one
profiled message type id selects both the entity class and the operation.

### Named ordering streams

`statesync.schema.StreamMap` implements the canonical name/pool assignment independently
of schema freezing, manifest parsing or negotiation. Construct it with a caller-owned
`Budget` containing `items` and `bytes` dimensions and a dense array of names:

```lua
local StreamMap = require("statesync.schema.StreamMap")
local streams = StreamMap:new({
    budget = budget, names = { "updates", "actions" }, poolSize = 2,
})
assert(streams:getId("actions") == 1)
assert(streams:getId("updates") == 2)
assert(streams:getPoolId(0) == 3)
streams:dispose()
```

`maxStreams` defaults to 4,096 including control and may be configured up to 2^24.
This initial implementation admits at most 4,095 distinct names of at most 64 UTF-8 bytes
each; these independent bootstrap limits can prevent use of all configured stream IDs.
Names must be nonempty, valid UTF-8, free of C0/C1 control characters and distinct by
exact bytes; `"entity"` is reserved. The map does not normalize Unicode or use
locale-sensitive string sorting. `poolSize` defaults to zero, consumes stream IDs but no
per-slot objects, and must fit the configured total. Construction copies names, sorts them,
rejects duplicates, and reserves one item per name plus one owner item and the retained
name bytes. The parent budget and logger are borrowed.

`getId(name)`, `getName(id)` and `getPoolId(zeroBasedSlot)` return a value or `nil, reason`.
`getCounts()` returns named count, pool size, total including control, configured maximum,
and retained name bytes. `dispose()` fences lookups and releases owned resources; failed
cleanup raises and is retryable. If constructor rollback also fails, it throws the fenced
partial map so its owner can retry disposal. A map does not validate manifest bytes,
message bindings, a required nonzero entity pool, or negotiated capacities; those remain
the responsibility of the unimplemented schema compiler and binder.

The schema declares distinct application stream names. At freeze, reserve id 0 for control,
sort the distinct names by their canonical UTF-8 bytes, assign ids from 1, then assign
the fixed entity-hash pool slots after the named streams. Names are unique within the
schema; `"entity"` is reserved for the entity-pool selector. A schema using that selector
must reserve a nonzero pool size at freeze. Pool size and slot ids are in the manifest and
count toward capacity. Names and pool slots retain these ids for the lifetime of that
frozen schema, not necessarily across a schema revision.

Different message types binding the same named definition use the same id and, for the same
connection, direction and delivery mode, the same sequence. Binding different definitions
uses distinct ids; no hash maps distinct named definitions onto a common stream. The
`"entity"` pool is explicitly shared on hash collision and can cause head-of-line blocking.
See [Packet layer](PacketLayer.md#ordering-streams).

```lua
-- Sketch: game schema declarations, not library game classes.
local updates = schema:stream("actor-updates")
firstOperation:stream(updates)
secondOperation:stream(updates) -- shares ordering with firstOperation
thirdOperation:stream(schema:stream("inventory"))
```

The manifest records each stream's name/id, the entity-pool mapping and every message's
binding; all are included in `schemaHash`. Reject duplicate or reserved names, dangling
bindings, duplicate ids, gaps inconsistent with the canonical mapping, or an out-of-range
id. Clients validate the mapping and its required count before accepting application
messages. Never trust a received id as an allocation size.

Class definitions also identify their spatial-transform component and required semantic
version. A name-only generic client class must bind a real entity transform for a spatial
class; it must not substitute a no-op. The client may use only an already installed,
registered compatible spatial implementation, never download executable code from the
manifest. If that capability is unavailable or incompatible, fail binding explicitly.
Classes without the component use the baseline no-op transform; they do not need to load
`spatial/`. Validate parent references against the bound spatial capability.

## Bootstrap format

The manifest cannot be described by the schema it carries, so it uses a hand-written,
versioned **bootstrap format** that never changes meaning within a bootstrap version. This is
the "standard first packet format" from the requirements.

```text
  Manifest
  +-- header        bootstrapVersion, schemaHash, game name, game version
  +-- types[]       composed custom types (enum names, quantization ranges, structs)
  +-- symbols[]     initial interned strings
  +-- streams[]     named stream ids, plus reserved entity-pool slots
  +-- components[]  name, attributes[], operations[]
  +-- classes[]     id, name, components[], attributes[], operations[], options
  +-- sessionState  optional class name and client-visible attribute definitions
  +-- services[]    id, name, operations[]
  +-- events[]      name, message id, attributes[], publisher, delivery, stream, replay policy
  +-- messages[]    id, name, origin, delivery, stream, fields[]

  attribute  = slot, name, type ref, audience, send policy, hints
  operation  = name, direction, default audience, message id, limits
  field      = name, type ref
```

- The manifest is a single block on the ordered control stream. It is fragmented by the
  connection layer and compressed through the `Compressor` interface when one is available.
- Its size is bounded by `Limits.maxManifestBytes`; a server whose schema exceeds the bound
  fails at start, not at the first client.
- The initial `maxManifestBytes` default is 256 KiB, matching the maximum manifest block.
  Configuration must satisfy `maxManifestBytes <= maxBlockSize`; if compression or the
  selected profile cannot carry the manifest within that bound, startup or negotiation
  fails explicitly rather than splitting it into unbounded work.
- `schemaHash` is a digest of the canonical uncompressed bytes. It identifies the schema for
  caching and for the fast path below.
- A client never trusts an announced hash. It hashes the manifest bytes it actually received
  and rejects a manifest that does not match; the cache is keyed by that computed hash, and a
  cached manifest is verified again when it is loaded. A server can therefore not plant a
  manifest under another schema's identity.
- Binding is staged and installed atomically in both modes. A failed parse, capacity check,
  or codec compilation leaves no active partial binding. `strict` mode rejects missing
  required handlers before installation; `lenient` mode may install explicitly reported
  generic data views or unavailable handler stubs, but never a half-built codec/id map.
- Only attributes that clients may receive are listed. Server-only attributes appear in the
  cluster manifest exchanged between zones, never in the client manifest.

## Negotiation

The following is the default **single-session** path. A multi-session connection
negotiates the capability and uses the separately bounded group-authentication exchange;
its shared schema binding never combines per-session authority or visibility. See
[Multiple sessions](MultiSession.md#protocol-and-lifecycle).

```text
   Client                                                      Server
     |                                                            |
     |-- hello: bootstrapVersion, cachedSchemaHash, ------------->|
     |          resumeToken?, credentials                         |
     |                                                            |
     |<-- accept: sessionId, resumeToken, schemaHash, ------------|
     |            manifestBytes (0 = cache is current),           |
     |            tickRate, sendRate, serverTick, limits          |
     |                                                            |
     |   if the hashes differ:                                    |
     |<== Manifest block (ordered, stream 0, fragmented) =========|
     |                                                            |
     |   Binder: build codecs, map classes, resolve handlers      |
     |                                                            |
     |   initial world selected by server                         |
     |   optional: authorized assets, checks and approval         |
     |<== Catalog, Chunks (see File transfer) ====================|
     |                                                            |
     |-- Ready(bindStatus, unboundCount) ------------------------>|
     |                                                            |
     |<== Baseline (see Replication) =============================|
     |<-- Joined(tick) -------------------------------------------|
```

- **Cache.** The client keeps manifests by hash in memory and, through the `SchemaCache`
  interface, on disk. A reconnect or a move to another zone with the same schema skips the
  transfer.
- **Wire profile.** A fixed-format packet handshake selects the complete per-connection
  header, delivery and reference profile before manifest/control traffic. Schema-derived
  highest ids and configured runtime maxima must fit. The same canonical schema hash and
  ids can use different profiles on different connections; the profile is connection state,
  not part of the schema hash. Key framed/compiled profile-dependent artifacts by schema
  hash **and the complete canonical negotiated protocol/profile**, not just one width.
  Validate a cached or received manifest against all selected capacities before binding.
  Client and optional cluster endpoints negotiate independently.
- **Version gate.** A client whose bootstrap version the server does not support is rejected
  in the handshake with `version`, before any manifest is sent.

## Binding on the client

For every item in the manifest the `Binder` looks for a local counterpart by name.

| Manifest item | Local counterpart | When it is missing |
| --- | --- | --- |
| Entity class | A class declared with the same name | A generic class is created so entities still replicate as data (`lenient`), or the connection fails (`strict`) |
| Session state class | A local class with the same name | Bind a generic data view (`lenient`), or fail (`strict`); lack of protocol support fails either mode. |
| Attribute | Nothing is required | Always bound; the client may add presentation hints and change hooks |
| Operation that runs on clients | A method with the operation's name on the class or one of its components | Reported; calls are dropped and counted (`lenient`) or the connection fails (`strict`) |
| Operation that runs on the server | Nothing | A callable stub is created; a local method with the same name is a conflict and is reported |
| Event class | An optional local name/expected payload contract | Decode from the manifest without a class handler; zero listeners is valid. Strict mode checks only event contracts declared required by the client. |
| Custom type without a composition | A registered type with the same name | The connection fails: the client cannot decode it |

The result is a **bind report**: bound, defaulted, missing, and conflicting items. It is
available on the client, summarized in `Ready`, logged, and exposed to telemetry. Binding
mode defaults to `strict` in every build (R027). There is no implicit release-build
detection. A game explicitly selects `lenient` only for development, retains the complete
degraded bind report, and cannot bypass required protocol/custom-codec/spatial capabilities
or privacy checks. Optional event contracts with zero listeners remain valid.

A client may also load the server's declarations (for editor completion, offline play, or a
listen server). They are then treated as expectations: if they differ from the manifest, the
manifest wins and the difference is listed in the bind report.

## Evolution and versioning

Wire layout and application semantics are different compatibility dimensions (R026).
Games declare an application compatibility revision covering handlers, behaviour
configuration, mappings, tick rules and recovery interpretation. Cluster admission and
restore require compatible application revisions in addition to the existing exact schema
hash. Client-required semantic capabilities are explicit binding expectations, not an
inference from matching field widths. Deployments pin compatible artifacts; no downloaded
code or mixed-schema migration is introduced.

Before draining old capacity, a rollout preflight compares both compatibility dimensions.
Matching deployments may roll normally; incompatible deployments need an explicit fenced
replacement and supported migration procedure. A Kubernetes rolling update does not supply
that protocol (R066). See [risk resolutions](RiskResolutionPlan.md#protocol-and-schema).

Phase 9b plans generic composite interpolation-frame keys and coherent sample groups for
independently changing dependencies. Their declarations, validation, manifest and wire
compatibility must be specified and versioned before use; they must not require the optional
physics module. See [Physics](Physics.md#replication-prediction-and-interest).

Atomic/durable operation options, result schemas, request envelopes, event attributes, and
event delivery/retention capabilities are explicit schema/negotiation contracts. A client
must not silently downgrade an unsupported durable request or subscribe to an incompatible
required event. See [Events](Events.md) and [Durable operations](DurableOperations.md).

Control declarations and permission revisions require explicit versioned manifest and
wire contracts. The server declares entity-operation access modes and predictable
attributes; clients cannot add permissions locally. Reject unsupported peers rather than
downgrading grant checks. See [Entity control](Control.md).

| Number | Changes when | Effect of a mismatch |
| --- | --- | --- |
| `protocolId` | Never, per game | Traffic is ignored |
| Library protocol version | The packet layer's wire changes | Handshake `Reject(version)` |
| Bootstrap version | The manifest layout changes | Handshake `Reject(version)` |
| Schema hash | Any declaration changes | The client downloads the new manifest |

Compatibility is decided by the protocol/bootstrap version first and by the schema bind
report second. There is no implicit backward compatibility just because a change appears
additive.

| Change | Default compatibility rule |
| --- | --- |
| Add a server-only declaration or an optional field | Compatible only if the negotiated protocol understands the declaration and the client bind mode allows the resulting generic/unbound entry. |
| Add a required client handler, required event, or required operation result | Incompatible with a client that does not declare the required contract; reject before `Ready`. |
| Rename/remove a declaration or alter its wire type/order | Schema-breaking for clients depending on it; require a new schema hash and an explicit compatibility/migration policy. |
| Change delivery, permissions, durability, audience, identity, or reference semantics | Protocol-contract change; version it and reject unsupported peers rather than treating it as a data-only addition. |
| Change the manifest/bootstrap encoding or profile interpretation | Bump the relevant bootstrap and library protocol versions; no mixed interpretation is allowed. |

Because formats travel with the connection, a server can add attributes, add operations,
reorder fields, or change widths without shipping a client patch, as long as the client's
handlers still make sense. Removing or renaming something a client depends on shows up in the
bind report instead of as corrupted state.

The complete negotiated profile and routing envelope change the earlier fixed-field layout;
the profile and stream mapping also change bootstrap/manifest contracts. Assign new library
protocol **and** bootstrap versions before implementation/interoperability testing. A peer
that only understands an older layout must be explicitly version-rejected unless a
separately specified legacy implementation exists.

### Cluster schema upgrade investigation

The initial cluster requires the same schema hash on every zone and rejects a mismatch.
Client manifest negotiation does not establish compatibility between server schemas or
allow a zone to join a mixed-version cluster. There is no rolling schema-upgrade protocol
yet; deploy a replacement cluster under an explicit migration plan instead.

After the standalone and fixed-schema cluster paths are working, investigate whether a
bounded compatibility window can support mixed versions. A proposal must define:

- Which schema, operation, event, protocol and application-behavior changes are compatible;
  how each zone advertises and binds versions; and when incompatible joins are rejected.
- Versioned identity, field and reference mappings for all-world replicas, baselines and
  handoffs, including server-only state and authorization. No game server may silently
  omit a world or expose fields outside their audience.
- Ownership grants, fencing, durable log/receipt/outbox formats and prepared transactions
  across versions, including recovery if an old or new manager fails mid-upgrade.
- Capacity for simultaneous versions and catch-up, plus observable progress, abort and
  rollback rules. A rollback must not discard committed state or reuse an old encoding
  that cannot represent it.
- Deterministic compatibility, partition, failover and restart tests, followed by backend
  and deployment tests using the supported storage and control providers.

Keep exact-hash rejection and existing safety contracts until such a protocol is specified,
reviewed and tested. A compatible rolling upgrade is a research goal, not a feature or a
promise that arbitrary schema changes can be rolled out without downtime.

## Validation at freeze

Freezing a schema fails with a precise error for:

- duplicate class, component, service, attribute, or operation names;
- attribute and operation names that collide with each other or with reserved entity members;
- unknown types, arrays without a maximum, formats whose maximum size exceeds what their
  delivery mode allows;
- server-run operations without a handler on the server;
- server-run entity operations without an explicit valid access mode, or incompatible
  control/prediction declarations;
- duplicate/reserved stream names, invalid pool size, or stream counts above configured or
  supported limits;
- more attributes in a class than the change mask supports.

The accompanying world-binding validation additionally rejects wrong behaviour bases,
duplicate attachment names, invalid inherited replacements, role-inaccessible requirements,
invalid `enabledBy`/`observes` fields, mutable/executable configuration and over-cap
descriptor/activation resources. Client-local dependency errors fail binding explicitly.
Keep this runtime-role validation outside the schema module's dependency graph.

Declaration mistakes are programmer errors and raise. Nothing received from the network can
trigger these paths.
