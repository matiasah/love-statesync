# File transfer

> **Status: plan.** File names in examples are demo content.

File transfer moves bounded named byte streams between a server and its clients over the
existing connection: maps, generated assets, or user content. It is an optional module
(`transfer/`) on top of the session layer. A server that offers no files loads nothing and
pays nothing.

The model is the "download what you are missing before you join" flow of Quake 3 and Source,
with verified content-addressed caching. Server-wide and per-world required assets,
client classification and approval are specified in [Required assets](Assets.md).

## Components

```text
   SERVER                                              CLIENT

+------------------+                               +------------------+
|   FileCatalog    |  name, size, hash, flags      |   FileCatalog    |
|   offered files  +------------------------------>|   (received)     |
+--------+---------+   Catalog (control stream)    +--------+---------+
         |                                                  |
         |                                         compare with FileStore
         |                                         by hash; decide what
         |                                         is missing or partial
         |                                                  |
+--------v---------+   Request(fileId, offset)     +--------v---------+
| TransferManager  |<------------------------------+ TransferManager  |
|  outgoing        |                               |  incoming        |
|  per-peer window |   Chunk(transferId, offset,   |  writes chunks   |
|  bandwidth share +------------------------------>|  as they arrive  |
|                  |         bytes)   reliable     |  running hash    |
|                  |                               |                  |
|                  |   Credit(transferId, bytes)   |                  |
|                  |<------------------------------+                  |
|                  |                               |                  |
|                  |   Complete(transferId, hash)  |                  |
|                  +------------------------------>| verify, commit   |
+--------+---------+                               +--------+---------+
         |                                                  |
+--------v---------+                               +--------v---------+
|    FileStore     |  memory | async storage       |    FileStore     |
+------------------+                               +------------------+
```

## Offering and receiving

```lua
-- server (demo code)
local offered = server.files:offer("maps/arena.lua", { required = true })
assert(offered.ok, offered.error) -- inspect offered.value for the final outcome
local dataOffered = server.files:offerData("rules.json", rulesJson)
assert(dataOffered.ok, dataOffered.error)

-- client: TransferProgressListener inherits EventListener in the game.
client.files.events:on("progress", transferProgressListener)
client.files.events:on("completed", transferCompletedListener)
```

| Step | Behavior |
| --- | --- |
| Catalog | After authentication and world selection, send only authorized server-wide and selected-world entries with bounded metadata and a pinned bundle revision. |
| Cache check | The client asynchronously verifies content in its `FileStore`. Cached bytes avoid a download but do not bypass approval or current policy. |
| Required files | Before client `Ready`, apply the client's safety policy and any bundle approval, then make verified applicable assets available; the initial baseline and `joined` follow. The client's state is `"downloading"` meanwhile. |
| Optional files | Request explicitly or in the background with `auto = true`; the same safety classification, consent and limits apply. |
| Changes | Publish immutable revisions; changes during join/switch invalidate or restart that bundle. Existing joined sessions retain their pinned revision until transition unless security revokes access. |

## Transfer protocol

| Aspect | Design |
| --- | --- |
| Chunks | A file is sent as chunks sized to fit one packet, each tagged with its byte offset, on the `reliable` (unordered) delivery mode. Chunks are written at their offset as they arrive, so one lost chunk does not stall the rest. |
| Flow control | The receiver grants **credit** in bytes. The sender never has more unacknowledged data in flight than the receiver granted, so a slow disk or a paused client is respected. |
| Bandwidth share | Transfers use a configurable share of the connection's send budget and yield to gameplay traffic; see [Buffering](Buffering.md#send-scheduling). Before a client has joined, the share is the whole budget. |
| Integrity | The catalog carries a SHA-256 digest of the complete content and, for large files, supported piece digests. Verify content from an established provider before publication; a server-supplied digest is not proof of authenticity or safe content. |
| Resume | Retain only a bounded verified contiguous prefix (or verified piece map); recheck cached bytes and authorization on reconnect. Request missing ranges, then verify the complete content before publication. |
| Compression | Optional per file through a supported `Compressor`, subject to client compressed/expanded byte, ratio and incremental-work limits. |
| Concurrency | A bounded number of transfers per peer run at once; the rest queue in catalog order, required files first. |
| Cancel | Either side can cancel. A cancelled partial file stays resumable. |
| Session loss | Transfers pause when the peer detaches and resume with the session. |
| Stalled transfer | A transfer that makes no progress for a deadline is retried with backoff, from another zone if the cluster offers one, and fails with a reason after a bounded number of attempts. |
| The offered file changes on disk | A file is identified by the hash taken when it was offered. If the bytes read later do not match, the offer is withdrawn and reported, and transfers of it fail cleanly. Offering it again creates a new catalog entry. |
| The catalog changes during a download | Invalidate the affected bundle and pending approval; cancel or restart within bounded limits, never silently accept an obsolete requirement. |
| The cache is full | Least recently used files are evicted first. Files required by the current session are never evicted. A required file that cannot fit fails the join with a clear reason. |

Schema manifests and baselines do not use this module. They are small, bounded blocks sent
through the connection layer's fragmentation; see [Packet layer](PacketLayer.md#fragmentation).
File transfer is for content that may be large, is stored, and is worth caching.

## Storage

`FileStore` is an interface, so the transfer logic never touches the file system directly.

| Implementation | Use |
| --- | --- |
| `MemoryFileStore` | Tests, small generated data |
| `LoveFileStore` (LÖVE adapter) | Uses an injected genuinely asynchronous storage backend to stream reads and writes in bounded chunks. `love.filesystem` alone is not assumed non-blocking; without a compatible backend, configuring this store fails explicitly. |

Downloads are quarantined and stored by content hash, with a scope-aware logical-name
index. A file is visible to the game only after integrity, applicable validation and
approval requirements are satisfied.

Stored files use a temporary name and a backend that supports atomic publication when
complete, so a crash never leaves a half-written file under a valid name. Reject a backend
that cannot provide that contract. A cached file whose hash no longer matches
when it is read is discarded and downloaded again. In a cluster, a client or a joining zone
can fetch a file from any zone that offers it, because files are identified by hash.

## Uploads

Client-to-server transfer uses the same protocol in the other direction and is **off by
default**. A server opts in per purpose:

```lua
server.files:acceptUploads("avatar", {
    maxBytes = 64 * 1024,
    perPeer = 1,
    policy = uploadPolicy, -- UploadPolicy subclass instance
})
```

The server chooses where the data goes; a client supplies only a purpose name, a size, and a
hash. Size, count, and rate limits apply before any byte is stored.
The initial upload profile caps each purpose's `maxBytes` at 64 KiB; purposes may choose
less. Refuse larger configuration/offers before retaining bytes. Download resumability
does not imply support for arbitrary resumable large uploads.
Downloads and uploads also consume endpoint, per-principal (when available), concurrency,
storage and global byte budgets; flood pressure can pause or refuse admissions without
silently discarding committed state. See [DDoS protection](DDoSProtection.md).

## Safety

File transfer widens the attack surface in both directions, so its rules are strict:

- **Names are keys, not paths.** A client can request only catalog ids. Nothing a peer sends
  is ever used to build a file system path. Stored names are derived from hashes.
- **Downloaded files are data.** The library never executes or `require`s a transferred
  file. The initial entity-content importer accepts inert descriptions, not remote
  Lua-format exports; later qualified parsers remain data-only. A game executing downloaded
  Lua leaves this safety contract. See [Maps](Maps.md).
- **Bounded.** Per-file size, total cache size, concurrent transfers, and chunk rate have
  limits. A client may refuse a catalog whose required files exceed its limits and
  disconnect with a clear reason.
- **Verified before use.** Unverified or partial files are never returned by
  `client.files:read`.
- **Client-controlled safety and approval.** Locally recognized content may be handled
  automatically within limits; suspicious items require bundle approval. A hash, extension
  or server claim does not prove safety. See [Required assets](Assets.md#classification-and-approval).

See [Security](Security.md) for the wider threat model.

Environment content is ordinary catalog data. An entity's content reference does not
authorize a download, instantiate gameplay objects or make that environment ready. Existing
server/world scopes and per-session checks apply before every queued chunk; a root changing
world does not carry its old catalog authorization with it. Shared bytes may be cached, but
mutable state is replicated as entities. See [entity-referenced assets](Assets.md#content-referenced-by-entities).

## API summary

Format qualification additionally bounds dimensions, structural complexity, expanded/native
memory and indivisible decoder work (R089). Integrity/approval is not proof of decoder
safety. Unknown/unqualified formats do not enter game-readable storage. Initial uploads
remain purpose-scoped blobs up to 64 KiB with explicit opt-in; arbitrary resumable
large uploads are outside the first supported profile.

| Member | Side | Description |
| --- | --- | --- |
| `files:offer(name, options?)` | server | Initiates an asynchronous offer and returns an admission result with a completion handle. Options include `required`, `compress` and `world`; omitting `world` means server-wide. |
| `files:offerData(name, bytes, options?)` | server | Initiates an in-memory data offer with the same scope options and returns an admission result with a completion handle. |
| `files:withdraw(name)` | server | Publishes a new catalog revision without the file; security revocation separately stops future access immediately. |
| `files:acceptUploads(purpose, options)` | server | Enables uploads for one purpose. |
| `files:catalog()` | both | Lists known files and their state. |
| `files:request(name)` | client | Requests an authorized download subject to the same safety and approval policy. |
| `files:upload(purpose, bytes)` | client | Sends data to the server. |
| `files:read(name)` | client | Initiates a verified read and returns an admission result with a completion handle; its terminal result contains bytes or an explicit error. |
| `files:cancel(transfer)` | both | Cancels a transfer. |
| `files.events` | both | `catalog`, `started`, `progress`, `completed`, `failed`; clients also receive `approvalRequired`. |
