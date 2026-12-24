# love-statesync project instructions

- Implementation has started with the class bootstrap and local harness. Most feature
  documents remain plans; verify what exists and never claim unimplemented behavior or
  unrun tests.
- Read [Contributor guide](../docs/Contributing.md), [Overview](../docs/Overview.md),
  [Architecture](../docs/Architecture.md), and the task-relevant documents listed in the
  contributor guide before changing code or the design. Follow roadmap dependencies.
- Treat prose marked **Status: plan**, the Roadmap, and feature contracts as design intent,
  not implemented behavior. Distinguish normative contracts from examples, targets, and
  investigations; do not make an unresolved example normative by inference.
- For the 200-item review, use [the audit](../IMPROVEMENT_AUDIT.md) and
  [its closure map](../IMPROVEMENT_AUDIT.md#review-item-closure-map). Preserve an already-satisfied contract,
  update its owner document only when it needs clarification, and record a canonical
  section plus verification evidence for each disposition.
- Keep code, feature documentation, roadmap decisions and the README index aligned.
  Update feature status when planned behavior is implemented.
- Treat the root `README.md` as the library's front page, not an implementation ledger:
  - Introduce the library, who it is for, and the boundary between the library and a game.
  - Include the simplest entity/server/client example and an easy way to run it. Prefer
    implemented APIs; clearly label excerpts, omitted setup and any planned API sketches.
  - Showcase the different demos with a short description, source links and launch
    commands. Prefer short looping GIFs for moving entities or other animated behavior;
    use screenshots for static demonstrations. Capture the real demos, store compact
    media in the repository and link it with relative paths. Keep media accurate when the
    demonstrated demo changes; do not commit intermediate frames or recording logs.
  - Provide a grouped index into `docs/` so readers can find feature and setup guides.
  - Keep implementation status and development instructions brief. Put detailed API
    contracts, subsystem inventories, test evidence and progress reports in the relevant
    feature, testing or roadmap documents instead of expanding the README with them.
- World is a map-free namespace. Read [entity-backed environments](../docs/Maps.md),
  [world configuration](../docs/Worlds.md#construction-time-world-configuration) and
  [systems](../docs/Systems.md) for provisioning changes. All mapped entity classes and
  worlds/root classes are captured at Server construction. Omitted worlds provision an
  empty basic STI root through a class-only preset, not an implicit STI/native loader.
  Preserve subclass mapping/system-contribution methods, per-root ownership, and distinct
  server-wide versus world-system invocation counts.
- Read [Entity behaviours](../docs/Behaviours.md) for composition or entity-logic changes.
  Components hold state, named fixed `Behaviour` attachments own decisions/local resources,
  and systems batch continuous work. No implicit per-entity tick/RPC or downloaded code.
  Preserve authority/presentation separation, neutral owner-handle listener cleanup,
  explicit delegation and recovery without replaying gameplay creation. Persist gameplay
  progress in declared attributes, not runtime fields or unqualified local deadlines.
- Contributor copyright notices may be added to [LICENSE](../LICENSE) when appropriate;
  preserve the MIT license terms and do not invent contributor identities.
- For diagnostic changes, read [Logging](../docs/Logging.md). Capture declared safe scalar
  records once, separate destination adapters from formatters, and preserve per-route/global
  limits and genuinely async sinks. No direct stdout/file fallback, arbitrary error/payload
  serialization, recursive logger failure or confusion with authoritative durable logs.
  Every runtime component owns a scoped logger handle. The game configures one library-wide
  format, default text when omitted; no Logger/component/route format overrides. Core logger
  role bases/no-op handles and out-of-band logging diagnostics preserve dependency safety.
- For cluster loss, removal, takeover or reconnection, read
  [Cluster recovery](../docs/ClusterRecovery.md). Local suspicion is not consensus;
  removal is not a safe successor grant. Preserve exact-incarnation records, voter/data
  distinctions, default parked state and retained obligations. Rejoin pulls authoritative
  all-world state, never merges stale worlds or automatically restores former assignments.
- Keep `src/statesync/` game-agnostic: `Player` and similar names belong only in labeled
  demo, test and documentation examples. A standalone server must work without clustering
  or other optional modules.
- Respect the documented dependency graph, world isolation, cluster endpoint and fencing
  rules, and the distinct atomic, durable and event-delivery guarantees. Do not silently
  weaken safety or hide errors.
- Follow [Non-blocking execution](../docs/NonBlocking.md) for all runtime paths, including
  constructors, startup, shutdown, adapters and workers. Never use blocking I/O, thread
  joins, sleeps, waits, busy polling or a worker as a blocking workaround. Use bounded
  state machines, async capability-checked adapters and explicit results/completion handles;
  preserve durability and report unsupported backends instead of silently falling back.
- Follow [Object model](../docs/ObjectModel.md): all library behavior, including private
  helpers, uses class methods; extensions inherit the relevant role base. Do not introduce
  standalone functions or function-valued callbacks except for required host entry points.
- Immediately above each new `Class.define` class declaration, add
  `--- @diagnostic disable-next-line: assign-type-mismatch`.
- Follow the contributor guide for Lua 5.1/LuaJIT, full-file LuaDoc, formatting, security,
  bounded resources, performance, documentation, demo maintenance and verification.
  Do not run network stress tests outside loopback without explicit authorization.
