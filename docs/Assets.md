# Required assets and client safety

> **Status: plan.** Asset manifests, safety policies, approval and tests do not exist yet.

An application may use optional [file transfer](FileTransfer.md) to require assets for all
clients of a server or only for clients of a particular world. The client must have the
applicable assets verified and available before joining or presenting a destination world.
The transfer layer handles received files only as inert data; it never executes, imports,
mounts or automatically loads them into the game. A game may explicitly invoke the optional
data-only content importer, which parses supported content without executing Lua. A world
asset scope is an access/admission boundary, not a physical map or environment owner.

```text
 authenticator -> join-world policy -> authorized required bundle
                                             |
                      local checks / bounded preflight
                                             |
                  +--------------------------+--------------------------+
                  |                                                     |
          locally recognized                                  suspicious / unknown
                  |                                                     |
              no prompt                                    one bundle approval request
                  |                                                     |
                  +--------------------------+--------------------------+
                                             |
                                  bounded quarantine download
                                             |
                            verify + validate + publish
                                             |
                              world baseline -> joined
```

“Safe” below means **eligible under the client's configured automatic-download policy**,
not proof that bytes, a decoder, or the game are harmless. No file type, extension, hash,
user approval or scanner alone can guarantee safety.

## Scopes and API

| API / option | Planned contract |
| --- | --- |
| `server.files:offer(name, { required = true })` | Publish an asynchronously prepared server-wide required asset. Omitting `world` preserves the existing server-wide behavior. |
| `server.files:offer(name, { required = true, world = world })` | Publish an asynchronously prepared requirement for the specified registered world only. `offerData` accepts the same scope options. |
| `mediaType` offer option | Supply a bounded declared type hint; it never grants automatic approval or determines validation by itself. |
| `Client:new({ files = { store = store, safetyPolicy = policy } })` | Explicitly enable transfer with a compatible asynchronous store and optionally override the local safety strategy. An omitted strategy uses the conservative built-in policy. |
| `AssetSafetyPolicy:classify(info, context)` | Client-owned, bounded strategy method classifies a manifest item as a candidate for automatic handling, suspicious, or rejected; automatic format candidates identify an enabled compatible validator. |
| `client.files.events:on("approvalRequired", listener)` | Register an `EventListener` object before connecting. Its `onEvent(request)` covers suspicious items in the current required bundle or optional request batch. The game supplies any UI. |
| `request:approve()`, `request:reject()`, `request:defer()` | Decide once, or defer a decision without blocking; return explicit `Result`s. Approval authorizes only the listed suspicious items in that exact request, not execution or future changes. |
| `client.files:read(name)` | Asynchronously return currently authorized and verified bytes through a completion handle; expose scope, asset identity and safety/approval disposition separately. The game remains responsible for consuming data safely. |

```lua
-- Game code; world and the configured client store already exist.
local common = server.files:offer("ui/hud.png", { required = true, mediaType = "image/png" })
assert(common.ok, common.error)
local scene = server.files:offer("maps/scene.data", { required = true, world = world })
assert(scene.ok, scene.error)
-- Check each completion handle before relying on its published requirement.

local client = sync.Client:new({ files = { store = clientStore } })
client.files.events:on("approvalRequired", assetApprovalListener)
```

The listener is a game-provided `EventListener` instance; it receives a bounded request
and can show a prompt, then approve/reject later. No listener or refused approval produces
an explicit join/transition failure, never an implicit approval. The optional module is
not loaded unless configured; if a server requires assets and the client did not enable a
compatible transfer/store capability, join fails explicitly.
The listener must decide or explicitly defer before returning. Deferred decisions have a
bounded approval deadline and complete on the client owner update; duplicate, late or
cancelled decisions fail. The server independently bounds the asset stage and continues
normal protocol progress while the client decides. Expose pending approval as a substatus
of `downloading`; neither side blocks or spins.
If the listener raises or returns without deciding or deferring, fail and report the error;
an immediate decision is applied only after the handler returns normally.

### Content referenced by entities

An [environment entity](Maps.md) may reference immutable geometry/visual content just as any
other entity references an asset. Sharing content does not share mutable door/item state,
entity identity, approval or presentation readiness. No `World.map` or entity-scoped catalog
API is introduced: server/world scopes, authorization and immutable bundle pinning remain
the source of truth.

Required world bundles expose their authorized names/content to all applicable admitted
sessions. Do not include secret per-environment content merely because its root is in that
world; choose an authorized catalog/request policy instead. A root reference never grants
file access. Moving the root to another world does not transfer its catalog authorization;
prepare destination access explicitly.

Already joined sessions keep their pinned bundle. For a newly introduced root/revision,
the game coordinates authorized optional/request-batch preparation and, when needed, gates
the affected input through server policy. Merely publishing a required asset update does
not reload a live environment or make it ready for those sessions. A failed optional
presenter need not disconnect an unrelated scene; the game explicitly selects a failure
policy. Required join/world-switch assets retain the failure semantics below.

`joined`, verified bytes, decoded resources and game readiness are different states.
The library never infers physics readiness from a file hash or client readiness report.
Late load/approval results are fenced by session/world epoch, root generation, immutable
content revision and policy version; scope exit/despawn/replacement cancels per-instance
work. Cache sharing deduplicates bytes only. Game recovery must retain exact referenced
revisions for its checkpoint horizon rather than silently loading the latest content.

## Join, resume and world changes

1. Authenticate/admit the session and select its initial world through
   [JoinWorldPolicy](Worlds.md#initial-join-world). Then advertise only requirements
   authorized for this peer: the server-wide set plus that world's set. Never reveal
   another world's catalog, names, hashes or contents merely because the peer connected.
   Separately authorized, opt-in pre-commit preparation is the narrow exception described
   in [World transition policies](Worlds.md#optional-pre-commit-asset-preparation).
2. Freeze a bounded bundle snapshot with server/world scope, world identity/epoch, stable
   asset identifiers, logical names, lengths, content digests and manifest revision. A
   requirement becomes published only after its `offer` handle succeeds. Failed or pending
   offers are not claimed as ready. Deduplicate identical content while preserving each
   scope's authorization.
3. Check limits and local policy, handle any approval, download missing data into
   quarantine, verify it, and perform required client-side validation. Only then make
   the bytes available and continue to the initial world baseline and `joined`. “Available”
   does not mean the game has parsed, displayed or executed the asset.
4. A world switch uses the server-wide requirements and the committed destination world's
   requirements. Verify/approve missing assets before the destination is presented. A
   committed transfer does not roll back if download, approval or validation fails: report
   the failure and retry/reconnect under the existing world-switch contract.
5. Resume, identity adoption and redirect revalidate the retained world's applicable
   bundle. Reuse verified cached bytes where allowed, but do not assume a new connection
   has the same authenticated server identity or approval. No world is selected anew merely
   to obtain assets.

   On a shared multi-session connection, bundle scope, approval, requests, reads and
   revocation remain per session. A shared cache may deduplicate verified bytes but does not
   give another session access or approval; see [Multiple sessions](MultiSession.md).

For an explicitly authorized pre-commit preparation, provisional destination assets use
the same approval, validation and quarantine rules but are not game-readable before
commit. Bind each request and queued chunk to its expiring provisional authorization;
revocation or cancellation stops further access and invalidates pending decisions.
The [headless transition progress API](Worlds.md#headless-transition-policies-and-progress)
reports asset actions and measured progress without providing a loading screen.

`Ready` asserts that a conforming client completed its local checks; a modified client can
lie. The server cannot prove that a remote client approved, stored or consumed the files,
and must not use that assertion to grant authority. It continues enforcing scope and
authorization independently. Capability negotiation must fail explicitly if required
assets are present but the client cannot support them.

An asset's logical name is a key, not an operating-system path. Recheck peer/world
authorization when serving a request and before each queued chunk is sent; cancel unsent
work on a scope change or revocation. Bytes already sent cannot be recalled.
Reject ambiguous duplicate logical names in a peer's applicable scope rather than silently
shadowing a server-wide asset with a world asset. Other worlds may reuse names independently.

Bundle revisions are immutable. If requirements change during a join/transition, cancel
or restart against the new snapshot within bounded retries; a stale approval or completed
download cannot satisfy a different bundle. A normal published update applies to future
joins and transitions; already joined sessions keep their pinned bundle until the next
transition. Retain the old revisions they need or reject the update with `busy` rather
than silently changing their requirements. Security revocation stops future access
immediately and reports affected sessions, rather than honoring an old pin indefinitely.
Conforming clients also stop future library reads of revoked or out-of-scope assets; bytes
already returned to a game cannot be recalled.

## Classification and approval

The client's `AssetSafetyPolicy` is a class-based strategy, never a server-provided
function. The built-in policy allows automatic handling only for content in a locally
trusted game-provided digest/size/type list, or for a client-enabled format with a
compatible bounded local validator. It does not trust a server's type, file name,
extension or MIME string as proof. Ordinary data formats may be enabled as locally
approved categories only when the corresponding validator is installed; an unavailable,
inconclusive or unsupported validator makes the item suspicious. No platform-specific
validator or malware scanner is assumed to exist.
Policy methods consume bounded untrusted metadata and optional bounded preflight bytes;
they never block. A candidate is not a publication decision: complete verification and
required validation still run. Strategy errors fail explicitly and hard resource,
containment and no-execution rules apply even to custom policies.

The portable initial policy includes one intentionally narrow automatic category:
inert UTF-8 plain text, advertised as `text/plain; charset=utf-8` with a `.txt` logical
name and at most 64 KiB by default. Its bundled incremental validator requires valid UTF-8
and rejects NUL and control characters other than tab and line breaks. The client can
disable or tighten this category. Other formats, including images and audio, require an
explicitly enabled compatible validator or a locally trusted exact-content entry.
Executable-looking names/types remain suspicious even if a trusted list or type hint
would otherwise match. These checks do not prove that text is benign or distinguish
program code disguised as text; the library never executes either.

The advertised type is only a hint for choosing a validator. Any automatic download is
tentative and limited to quarantine: verify the **complete actual content** against the
manifest and, for format-based candidates, run the enabled local validator before exposing
it as that type. A locally trusted exact-content entry may authorize inert bytes without a
format validator only when the game explicitly configured that choice. A mismatch,
malformed claimed format or failed mandatory validation is an explicit failure, not a
prompt that bypasses validation. Small, bounded header preflight may be used for
classification; neither a header nor a signature alone establishes that a file is safe.
If an untrusted server labels malicious data as a permitted type, it may still cause a
bounded quarantine download; validation and resource limits are essential.

Anything not locally recognized is **suspicious**, including unrecognized, ambiguous or
executable-looking content. Before its full download, request approval for all suspicious
items in the bundle together; do not prompt separately for every ordinary safe item.
If the bundle has no suspicious items, no approval prompt is needed. The prompt shows a
bounded list of suspicious names, declared types, sizes, scopes, and verified or unverified
server identity, as well as total download size. Sanitize display text; do not display
server-provided markup as trusted UI. Hard client limits cannot be overridden by approval.

The approval request is bound to the exact immutable bundle, session/world epoch and
current local policy version. A timeout, disconnect, policy change, new bundle or world
switch invalidates the request and prevents late approval from taking effect. If a
classification becomes suspicious later, issue a new bounded request before any
remaining unapproved work or release. Approval permits data handling only; it is not
proof that the content is safe.

By default approval applies only to the current connection and bundle. A game may
explicitly persist a decision for an exact bundle and policy version only when a configured
authenticated transport proves the server identity. An IP address, display name, checksum,
or server-provided identifier is not authenticated identity. Without that proof, label the
server unverified and do not reuse approval across connections; reconnect may prompt again.
This also applies to suspicious bytes already in the local cache. Optional downloads and
explicit/background requests use the same local classification, limits and suspicious
approval rules; an `auto` flag or a request by name is not consent to unknown content.
An optional request batch receives its own bounded approval request, bound to its exact
items, scope and policy; a later request cannot expand a previous approval.

## Integrity, isolation and budgets

Track immutable content pins across live roots, client bundles, staged imports, eligible
backup cuts and supported snapshot/log horizons (R087). A world/entity checkpoint is not
a copy of asset bytes. Garbage collection waits for all relevant pins; if publication
cannot fit both required old and new revisions, return a capacity failure before publication.
Never substitute the newest content during recovery.

Qualification covers media dimensions, geometry/container complexity, expanded native
memory and maximum indivisible validation/resource work, not only file bytes/ratio (R089).
Unknown formats stay quarantined or fail required admission. Local approval and a matching
digest do not qualify an unsafe or unbounded decoder.

Readiness has separate authorized-byte, logical-mirror, local-resource and game-input
stages (R088). Test each delayed/failing stage and a false client Ready. Server policy
remains authoritative and committed world switches never reopen old-world access.

- Verify each complete asset's length and content digest, including cached and resumed
  content, using SHA-256 through a compatible established provider. The algorithm and
  digest are part of the asset identity; unsupported providers fail explicitly.
  A digest supplied by a server checks consistency with its manifest, not authenticity or
  harmlessness. Checksum-only sessions do not protect the manifest from an active attacker.
  Authenticated delivery needs the game's configured protected connection/identity.
- Quarantine partial bytes under locally generated names in a bounded store. Peers cannot
  choose filesystem paths, traverse directories, replace trusted game files, use symlinks
  to escape the cache, or publish a partial file. Require a backend that can enforce
  safe temporary creation, atomic publication and containment; otherwise reject it.
  Validate the same immutable bytes that are published and returned to the game.
- Bound manifest entries/bytes, names, preview bytes, total and per-file download size,
  temporary and cached bytes, concurrent work, retries, disk operations and validation
  work/time. Check and reserve capacity before accepting work; limits apply globally,
  per session and per world. On exhaustion return explicit failure or bounded backpressure.
- Treat compression as untrusted. Enforce compressed and expanded byte ceilings, expansion
  ratio and incremental CPU/work budgets before publication; reject unsupported formats,
  malformed streams and excessive expansion. Do not automatically extract archives or
  follow file links. Incremental hashing, validation, storage and approval must follow
  [Non-blocking execution](NonBlocking.md), including in workers.
- Server-side upload handling is separately opt-in and applies the same containment,
  validation and quota rules. An asset approved for one client or scope does not authorize
  an upload or make it available in another scope.

These controls reduce risk, not eliminate it. The game decides how to parse and consume
approved bytes and must secure its own decoders, sandboxing and any explicit execution.
Neither hash verification nor approval makes a downloaded executable trustworthy.

## Verification

Use focused deterministic and loopback tests for default/server/world scope, selection
ordering, baseline gating and join/switch/resume behavior; cover unauthorized catalog and
chunk requests across worlds. Test recognized assets without prompts, unknown or
executable-looking data with one bundle prompt, rejection/no handler, deferred approval,
timeouts and stale decisions. Assert safe-looking labels on malformed or mismatched bytes
never cause publication or bypass validation.

Exercise changed manifests, identities and policies; incomplete cache entries, hash/length
mismatch, tampering, spoofed names/types, duplicate or overlapping chunks, corrupted
resume, path traversal/symlink attempts, quota exhaustion, expansion bombs and validators
that never finish. Check bounded memory and per-update work while unrelated clients
progress. Test verified cache reuse across sessions without carrying approval across an
unverified server connection. See [Testing](Testing.md).
