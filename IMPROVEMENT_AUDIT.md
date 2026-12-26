# love-statesync improvement audit

This historical review covered the design and documentation before the library runtime
was developed. Its original findings are not confirmed defects in the current
implementation. P1 means higher-impact contract/design work; P2 means useful follow-up.
For current implementation status, see the [roadmap status matrix](docs/Roadmap.md#implementation-status).

## Scope, goals, and interfaces

1. **[P1]** `docs\Overview.md` — **Goals:** Rank the goals and identify which are release-critical; the current breadth makes prioritization difficult.
2. **[P1]** `docs\Overview.md` — **Non-goals:** State explicitly whether non-goals may be revisited, and what decision process would change them.
3. **[P1]** `docs\Overview.md` — **Design principles:** Define how to resolve conflicts among latency, consistency, availability, and bounded resource use.
4. **[P2]** `docs\Overview.md` — **Requested capabilities and where they are designed:** Add a status column distinguishing specified, investigated, deferred, and unresolved capabilities.
5. **[P2]** `docs\Overview.md` — **Borrowed concepts:** Clarify which concepts are inspiration versus commitments to particular algorithms or semantics.
6. **[P2]** `docs\Overview.md` — **Glossary:** Add canonical definitions for session, peer, connection, world, zone, slot, and controller to reduce cross-document ambiguity.
7. **[P1]** `docs\Layers.md` — **Layer responsibilities:** Define a concise ownership rule for state and errors crossing layer boundaries.
8. **[P1]** `docs\Layers.md` — **Connection versus session:** Include a lifecycle example showing how reconnecting or multi-session affects each object.
9. **[P1]** `docs\Layers.md` — **World versus replication:** Specify which layer owns visibility decisions and which enforces isolation.
10. **[P2]** `docs\Layers.md` — **Optional and cross-cutting parts:** Add a dependency table showing which optional modules require or may not require others.
11. **[P1]** `docs\Architecture.md` — **Dependency graph:** Make the graph machine-checkable or provide a compact normative table; prose alone is hard to validate against future designs.
12. **[P1]** `docs\Architecture.md` — **Planned source layout:** Reconcile listed `bench/` and `tools/` directories with the README’s planned project structure and Roadmap phases.
13. **[P2]** `docs\Architecture.md` — **Runtime object graph:** Identify ownership and disposal responsibility for objects held by server and client.
14. **[P1]** `docs\Architecture.md` — **One server frame:** State the ordering guarantees among simulation, change capture, replication, and I/O dispatch.
15. **[P1]** `docs\Architecture.md` — **Data path:** Add the client-to-server operation path; the described path emphasizes server-to-client operations.
16. **[P2]** `docs\Architecture.md` — **Extension points:** Specify compatibility and lifecycle expectations for adapters and extension implementations.
17. **[P1]** `docs\ObjectModel.md` — **Patterns and contracts:** Explain how class-method-only behavior coexists with required host entry points and adapters.
18. **[P2]** `docs\ObjectModel.md` — **Defining an extension:** Include a minimal extension example with construction, registration, and disposal.
19. **[P2]** `docs\ObjectModel.md` — **Internal and generated behavior:** Define whether generated methods are stable public API or implementation details.
20. **[P2]** `.github\copilot-instructions.md` — **Project instructions:** Add a rule to distinguish normative design from illustrative examples and to flag unresolved decisions rather than silently choosing.

## Codec, schema, and protocol

21. **[P1]** `docs\Codec.md` — **Wire types:** Define byte order, signed representation, float encoding, and cross-platform expectations in one normative table.
22. **[P1]** `docs\Codec.md` — **Custom types:** Specify how custom codecs declare maximum encoded size and reject malformed input.
23. **[P1]** `docs\Codec.md` — **Formats:** Clarify whether optional, nullable, and versioned fields are supported and how their presence is represented.
24. **[P1]** `docs\Codec.md` — **Writers and readers:** State whether decoding consumes exactly one value or the entire input, and how trailing bytes are handled.
25. **[P1]** `docs\Codec.md` — **Decoding untrusted values:** Define maximum nesting, string, collection, and total-format sizes.
26. **[P1]** `docs\Codec.md` — **Canonical encoding:** Clarify whether canonicalization is required for signatures, hashing, or deduplication, and define its scope.
27. **[P2]** `docs\Codec.md` — **When compilation fails:** Enumerate validation error categories and whether compilation reports multiple errors.
28. **[P2]** `docs\Codec.md` — **API sketch:** Show how callers handle encode/decode failure and buffer-capacity limits.
29. **[P1]** `docs\Schema.md` — **From declarations to bytes:** Define when a schema freezes and what changes are prohibited afterward.
30. **[P1]** `docs\Schema.md` — **Definitions and bindings:** Specify duplicate-name behavior, name normalization, and collision handling.
31. **[P1]** `docs\Schema.md` — **Identifier spaces:** Set explicit capacity, reuse, and exhaustion rules for each identifier space.
32. **[P1]** `docs\Schema.md` — **Bootstrap format:** Document the maximum bootstrap size and how oversized schemas fail safely.
33. **[P1]** `docs\Schema.md` — **Negotiation:** Define behavior for incompatible versions, unsupported features, and capacity mismatch.
34. **[P1]** `docs\Schema.md` — **Binding on the client:** Explain whether binding is atomic and what happens if one declaration cannot bind.
35. **[P1]** `docs\Schema.md` — **Evolution and versioning:** Specify compatibility rules for additions, removals, renames, and changed wire types.
36. **[P2]** `docs\Schema.md` — **Cluster schema upgrade investigation:** Give the investigation exit criteria and identify the supported mixed-version window.
37. **[P1]** `docs\PacketLayer.md` — **Packet format:** Define datagram and header size limits, including whether limits account for transport overhead.
38. **[P1]** `docs\PacketLayer.md` — **Handshake:** Specify handshake states, retransmission limits, and cleanup when a peer abandons negotiation.
39. **[P1]** `docs\PacketLayer.md` — **Negotiated wire profile:** Describe how profile negotiation is authenticated or protected from downgrade.
40. **[P1]** `docs\PacketLayer.md` — **Reliability algorithm:** State the algorithm’s loss, duplication, reordering, and sequence-wrap assumptions.

## Delivery, operations, and events

41. **[P1]** `docs\PacketLayer.md` — **Delivery modes:** Define ordering and reliability guarantees for every mode, including their interaction.
42. **[P1]** `docs\PacketLayer.md` — **Ordering streams:** Explain stream creation, identity, lifetime, and the behavior of a stalled stream.
43. **[P1]** `docs\PacketLayer.md` — **Scalable stream identifiers:** State the upper bound and how identifier exhaustion is reported.
44. **[P1]** `docs\PacketLayer.md` — **Fragmentation:** Specify fragment count, reassembly memory, expiry, and malformed/incomplete-message handling.
45. **[P1]** `docs\PacketLayer.md` — **Congestion and bandwidth:** Define congestion response and fairness between connections, not only bandwidth targets.
46. **[P2]** `docs\PacketLayer.md` — **Ping, round-trip time, and timeout:** Define sample smoothing and whether application or transport activity resets timeout.
47. **[P2]** `docs\PacketLayer.md` — **Failure handling:** Provide a table mapping packet-layer failures to observable results and recovery actions.
48. **[P2]** `docs\PacketLayer.md` — **Defaults (initial values):** Label values as provisional or normative and identify which are configurable.
49. **[P1]** `docs\Operations.md` — **Declaring:** Specify duplicate operation declarations and the allowed parameter-type set.
50. **[P1]** `docs\Operations.md` — **Calling:** Define return-value semantics; clarify whether remote calls return results or only completion status.
51. **[P1]** `docs\Operations.md` — **How one name is both stub and handler:** Explain dispatch precedence and behavior when a handler is absent.
52. **[P1]** `docs\Operations.md` — **Guarantees:** Distinguish transport delivery, handler invocation, state commit, and caller acknowledgement.
53. **[P1]** `docs\Operations.md` — **What “reliable” covers:** Define retry and duplicate-handler semantics for ordinary operations.
54. **[P1]** `docs\Operations.md` — **When a peer cannot take more:** Set the caller-visible outcome and retry guidance for backpressure.
55. **[P1]** `docs\Operations.md` — **Validation and permissions:** Explain when authorization is checked relative to queueing and execution.
56. **[P1]** `docs\Operations.md` — **Services:** Define service identity, lifetime, and access control independently of entities.
57. **[P2]** `docs\Operations.md` — **Errors:** Provide a stable error taxonomy and explain which errors reach the remote caller.
58. **[P1]** `docs\Events.md` — **Occurrences and field behavior:** Define event immutability and whether publishing snapshots payload values.
59. **[P1]** `docs\Events.md` — **Publishing, direction, and authorization:** Clarify how publisher identity and subscription authorization are validated.
60. **[P1]** `docs\Events.md` — **Delivery, replay, and slow subscribers:** Distinguish replay guarantees from live delivery and specify gap detection.

## State, entities, and authority

61. **[P1]** `docs\Entities.md` — **Model:** Clarify whether entities may change class or component composition after creation.
62. **[P1]** `docs\Entities.md` — **Declaring components and classes:** Define duplicate and conflicting declarations, including inheritance rules.
63. **[P1]** `docs\Entities.md` — **Attributes:** Specify default values, absence, and reset semantics.
64. **[P1]** `docs\Entities.md` — **Storage:** Define iteration-order guarantees and whether storage operations may invalidate handles.
65. **[P1]** `docs\Entities.md` — **Change tracking:** State how direct field writes, nested values, and repeated changes are detected or constrained.
66. **[P1]** `docs\Entities.md` — **World API:** Define mutation authorization and error behavior for invalid or stale entities.
67. **[P1]** `docs\Entities.md` — **Transactional mutations:** Clarify nesting rules and whether mutations can span multiple worlds.
68. **[P1]** `docs\Entities.md` — **Entity lifetime and safe handles:** Define stale-handle behavior and whether identifiers can be reused.
69. **[P2]** `docs\Entities.md` — **Systems:** Specify deterministic execution order or explicitly state that systems must not depend on order.
70. **[P1]** `docs\Entities.md` — **Lifecycle hooks:** Define hook ordering during spawn, transfer, despawn, and recovery.
71. **[P1]** `docs\Entities.md` — **Identity:** Explain identity scope across worlds, servers, restarts, and cluster handoffs.
72. **[P2]** `docs\Entities.md` — **Capturing state:** Define snapshot consistency and how capture handles concurrent or staged mutation.
73. **[P1]** `docs\Control.md` — **Terminology and boundaries:** Distinguish permission to invoke an operation from ownership of entity state.
74. **[P1]** `docs\Control.md` — **Declarations and API sketch:** Specify grant-handle behavior after revocation, transfer, or peer disconnect.
75. **[P1]** `docs\Control.md` — **Grant lifecycle, ordering and security:** Define the ordering barrier between revocation and already queued requests.
76. **[P1]** `docs\Control.md` — **Worlds, scope and cameras:** Clarify how control grants interact with active-world changes and visibility.
77. **[P1]** `docs\Control.md` — **Prediction and client attributes:** Specify reconciliation and rejection behavior for predicted writes.
78. **[P1]** `docs\Control.md` — **Cluster, durability and failure boundaries:** State which grant state must be replicated or reconstructed after takeover.
79. **[P2]** `docs\Control.md` — **Resource limits and verification:** Set per-session and per-entity grant limits and test revocation races.
80. **[P1]** `docs\SessionState.md` — **Visibility and replication:** Define privacy defaults and how audience changes affect already replicated values.

## Sessions, worlds, and replication

81. **[P1]** `docs\Session.md` — **Peers and sessions:** Specify what a peer represents when one connection carries multiple sessions.
82. **[P1]** `docs\Session.md` — **Ownership policy:** Document disconnect and reconnect ownership outcomes for server-side session state.
83. **[P1]** `docs\Session.md` — **Reconnecting:** Define resume-token lifetime, invalidation, and replay protection.
84. **[P1]** `docs\Session.md` — **Redirect:** Specify authentication continuity and how redirect loops or stale targets are handled.
85. **[P1]** `docs\Session.md` — **Ticks and time:** Define clock units, wrap behavior, and whether time synchronization is advisory or authoritative.
86. **[P1]** `docs\Session.md` — **Dispatch:** Set fairness and work limits for handlers executed in a frame.
87. **[P1]** `docs\Session.md` — **Deadlines and failure handling:** Clarify deadline scope and outcomes for operations that expire mid-dispatch.
88. **[P2]** `docs\Session.md` — **Listen servers and bots:** Define whether local sessions follow the same authorization and replication paths as remote clients.
89. **[P1]** `docs\MultiSession.md` — **Authentication and admission:** Explain how group authentication prevents one session from impersonating another.
90. **[P1]** `docs\MultiSession.md` — **Routing, isolation and compatibility:** Specify per-session quotas and failure isolation over shared transport.
91. **[P1]** `docs\Worlds.md` — **Initial join world:** Define behavior when the configured initial world is missing or unavailable.
92. **[P1]** `docs\Worlds.md` — **Identity, storage, and lifetimes:** State identity uniqueness and retention rules across transfers.
93. **[P1]** `docs\Worlds.md` — **Transfer protocol and guarantees:** Define whether transfer is atomic, retryable, or compensating, and identify its commit point.
94. **[P1]** `docs\Worlds.md` — **Client world switching and isolation:** Specify how late packets from the old world are rejected.
95. **[P1]** `docs\Worlds.md` — **Headless transition policies and progress:** Define cancellation, timeout, and listener-failure behavior.
96. **[P1]** `docs\Worlds.md` — **Replica exposure barrier:** State which observers and APIs are prevented from seeing a replica before readiness.
97. **[P1]** `docs\Worlds.md` — **Full server-to-server replication:** Specify snapshot consistency and behavior when updates arrive during initial synchronization.
98. **[P1]** `docs\Replication.md` — **Two kinds of traffic:** Define priority and ordering interactions between lifecycle and state traffic.
99. **[P1]** `docs\Replication.md` — **Loss-tolerant deltas:** Describe how a client detects a missing prerequisite and requests or receives repair.
100. **[P1]** `docs\Replication.md` — **Baseline:** Define baseline identity, expiry, and reset behavior on reconnect or world transition.

## Visibility, transforms, and optional modules

101. **[P1]** `docs\Replication.md` — **Scope: interest management:** Clarify whether visibility is security-sensitive or only a bandwidth optimization.
102. **[P1]** `docs\Replication.md` — **Priority and budget:** Define starvation prevention and minimum service under sustained overload.
103. **[P2]** `docs\Replication.md` — **Viewport-aware attribute rates:** Specify bounds freshness requirements and behavior when bounds are unavailable or stale.
104. **[P1]** `docs\Replication.md` — **Applying state safely:** Define client handling of stale, duplicate, or out-of-order state updates.
105. **[P2]** `docs\Replication.md` — **Interpolation:** Specify behavior for missing samples, long stalls, and transitions between interpolation modes.
106. **[P2]** `docs\Replication.md` — **Prediction and lag compensation:** Distinguish predicted local state from server truth and define authoritative correction boundaries.
107. **[P1]** `docs\Transforms.md` — **Universal transform contract:** Define the no-op transform’s methods and invariants as explicitly as the spatial contract.
108. **[P1]** `docs\Transforms.md` — **Parent-relative presentation:** Specify behavior when a parent despawns, changes world, or becomes unknown to a client.
109. **[P1]** `docs\Transforms.md` — **Parenting rules:** Define cycle detection, maximum hierarchy depth, and reparenting semantics.
110. **[P1]** `docs\Transforms.md` — **Replication:** Clarify how parent changes and transform updates are ordered to prevent transient invalid poses.
111. **[P2]** `docs\Transforms.md` — **External objects and native transforms:** Define ownership and synchronization when game code also mutates the native object.
112. **[P1]** `docs\Physics.md` — **Coordinate and time contract:** Define units, scale, timestep, and authority for simulation time.
113. **[P1]** `docs\Physics.md` — **Preserving motion across spaces:** Specify what happens when source and destination spaces use incompatible units or timestep.
114. **[P1]** `docs\Physics.md` — **Step, contact and lifecycle safety:** Clarify safe points for creating, destroying, or transferring bodies during contact callbacks.
115. **[P1]** `docs\Physics.md` — **Space transfer and synchronized world transfer:** Define failure recovery if physics transfer succeeds but entity transfer does not.
116. **[P1]** `docs\Physics.md` — **Clustering, recovery and transactions:** Identify which physics state must be replicated for takeover and which is recomputable.
117. **[P2]** `docs\Maps.md` — **Planned integration points:** Define the adapter’s lifecycle when maps reload or entities are removed externally.
118. **[P1]** `docs\FileTransfer.md` — **Transfer protocol:** Set chunk, concurrent-transfer, and resume-state limits.
119. **[P1]** `docs\FileTransfer.md` — **Uploads:** Specify authorization, quotas, and cleanup for abandoned or rejected uploads.
120. **[P1]** `docs\Assets.md` — **Classification and approval:** Define a safe default when local classification is unavailable or inconclusive.

## Security, durability, and cluster consistency

121. **[P1]** `docs\Security.md` — **Trust boundaries:** Add a data-flow diagram showing where client-controlled values cross into authoritative state.
122. **[P1]** `docs\Security.md` — **Threats and defenses:** Map each threat to its mitigation, residual risk, and required host capability.
123. **[P1]** `docs\Security.md` — **Violations:** Define whether violations close a session, throttle it, or permit recovery, and how decisions are audited.
124. **[P1]** `docs\Security.md` — **What the library does not provide:** Explain expected deployment protections for confidentiality and integrity when packet sealing is absent.
125. **[P1]** `docs\DDoSProtection.md` — **Endpoint admission and anti-amplification:** Quantify or specify the response-to-request byte budget.
126. **[P1]** `docs\DDoSProtection.md` — **Cryptography capability and compatibility:** Define startup failure behavior when required MAC or randomness capabilities are unavailable.
127. **[P1]** `docs\DDoSProtection.md` — **Fairness and bounded work:** Specify fairness across source addresses without allowing address rotation to evade limits.
128. **[P1]** `docs\DDoSProtection.md` — **Overload behavior:** Define which work is shed first and how clients distinguish overload from network loss.
129. **[P2]** `docs\DDoSProtection.md` — **Deployment and operations:** Add a checklist separating library controls from firewall, host, and upstream controls.
130. **[P1]** `docs\Transactions.md` — **What is rolled back:** Enumerate non-state effects that cannot be rolled back, including callbacks and external I/O.
131. **[P1]** `docs\Transactions.md` — **Commit and isolation:** Define isolation level and visibility of staged mutations to nested handlers.
132. **[P1]** `docs\Transactions.md` — **Limits and failure handling:** Set transaction size and duration limits and specify cancellation behavior.
133. **[P1]** `docs\DurableOperations.md` — **Guarantee levels:** State exactly which crash and storage-failure models each guarantee survives.
134. **[P1]** `docs\DurableOperations.md` — **Request and receipt API:** Define receipt identity scope and what callers do when the outcome is unknown.
135. **[P1]** `docs\DurableOperations.md` — **Storage contract:** Specify atomicity, fsync/durability expectations, and required backend capabilities.
136. **[P1]** `docs\DurableOperations.md` — **Bounded deduplication and retention:** Explain the consequence of retrying after the deduplication record expires.
137. **[P1]** `docs\DurableOperations.md` — **External effects and the outbox:** Define delivery retries and the recipient’s idempotency contract.
138. **[P1]** `docs\ClusterTransactions.md` — **Protocol:** Specify transaction identity, decision persistence, and duplicate-message handling.
139. **[P1]** `docs\ClusterTransactions.md` — **Recovery and failure matrix:** Cover coordinator failure at each protocol transition with a defined recovery owner.
140. **[P1]** `docs\ClusterTransactions.md` — **Isolation and visible state:** Define which reads are blocked or stale while a cross-slot decision is unresolved.

## Cluster operations and resource bounds

141. **[P1]** `docs\Cluster.md` — **Cluster provider interface:** State mandatory provider capabilities and how an incapable provider is rejected.
142. **[P1]** `docs\Cluster.md` — **Public and private endpoints:** Define endpoint authentication, encryption expectations, and trust separation.
143. **[P1]** `docs\Cluster.md` — **Partitioning:** Explain how partition-map changes are serialized and made visible to all members.
144. **[P1]** `docs\Cluster.md` — **Replicas between zones:** Define replica freshness and how stale replicas are excluded from takeover.
145. **[P1]** `docs\Cluster.md` — **Handoff:** Specify rollback and fencing behavior when the destination does not acknowledge ownership.
146. **[P1]** `docs\Cluster.md` — **Identity across zones:** Define uniqueness and collision recovery for handles across server restart.
147. **[P1]** `docs\Cluster.md` — **Moving clients:** Explain how active sessions and in-flight operations behave during a move.
148. **[P1]** `docs\ClusterMembership.md` — **Views:** Define view versioning and how a member rejects stale membership messages.
149. **[P1]** `docs\ClusterMembership.md` — **Durable agreement:** Identify the consensus properties required and distinguish them from provider-specific features.
150. **[P1]** `docs\ClusterMembership.md` — **Joining:** Set snapshot consistency and catch-up rules before a new member receives work.
151. **[P1]** `docs\ClusterMembership.md` — **Leaving:** Define graceful-leave behavior when ownership handoff cannot complete.
152. **[P1]** `docs\ClusterMembership.md` — **Leases and fencing:** Specify clock assumptions and ensure expired owners cannot continue mutations.
153. **[P1]** `docs\ClusterMembership.md` — **Failure of a member:** Define how suspected failure differs from confirmed failure for ownership decisions.
154. **[P2]** `docs\ClusterMembership.md` — **Operating a cluster:** Add operator guidance for quorum loss, degraded capacity, and safe recovery.
155. **[P1]** `docs\ClusterFailover.md` — **Backup replication:** Define the maximum acceptable lag and how it is measured.
156. **[P1]** `docs\ClusterFailover.md` — **From failure to takeover:** Set takeover prerequisites and prevent two zones from simultaneously serving as owner.
157. **[P1]** `docs\ClusterFailover.md` — **Distributing the entities:** Specify placement behavior when no eligible zone has enough capacity.
158. **[P1]** `docs\ClusterFailover.md` — **Clients of the failed zone:** Define client-visible reconnect and session-resumption guarantees.
159. **[P1]** `docs\LoadBalancing.md` — **Measuring load:** Define metric sampling, smoothing, and stale-measurement rejection.
160. **[P1]** `docs\LoadBalancing.md` — **Planning and execution:** Specify the objective function and bounds on migrations per balancing interval.

## Non-blocking behavior, resilience, and observability

161. **[P1]** `docs\NonBlocking.md` — **Patterns and operation contract:** Define what counts as bounded work and how callers observe pending operations.
162. **[P1]** `docs\NonBlocking.md` — **Required backends:** Provide a capability matrix with explicit startup-time rejection behavior.
163. **[P1]** `docs\NonBlocking.md` — **Consistency, saturation and lifecycle:** Define cancellation and cleanup for operations still pending during shutdown.
164. **[P1]** `docs\Threading.md` — **Ownership and data flow:** State whether workers may access shared state or only immutable messages.
165. **[P1]** `docs\Threading.md` — **Job and lifecycle contracts:** Define worker crash, restart, and in-flight-job disposition.
166. **[P2]** `docs\Threading.md` — **Phased implementation:** Add exit criteria for deciding whether each proposed worker is worth its added complexity.
167. **[P1]** `docs\Buffering.md` — **Where data waits:** Give each queue a stable owner and document whether it is per-session, per-peer, or global.
168. **[P1]** `docs\Buffering.md` — **Bounds and overflow policy:** Make every bound’s units and configuration scope explicit.
169. **[P1]** `docs\Buffering.md` — **Send scheduling:** Define starvation prevention and scheduling fairness across delivery classes.
170. **[P1]** `docs\Buffering.md` — **Backpressure:** Specify propagation from a full downstream queue to the originating API.
171. **[P2]** `docs\Resilience.md` — **Failure catalog:** Link each failure to a detection signal, bounded response, and recovery path.
172. **[P1]** `docs\Resilience.md` — **Liveness means progress:** Define progress indicators and thresholds that distinguish slow work from a stall.
173. **[P1]** `docs\Resilience.md` — **State audit and resync:** Specify audit cost limits and how repair avoids overwriting newer authoritative changes.
174. **[P1]** `docs\Resilience.md` — **Checkpoints and warm restart:** Define checkpoint atomicity, compatibility, and recovery when the checkpoint is incomplete.
175. **[P1]** `docs\Resilience.md` — **Graceful shutdown:** Define a bounded shutdown deadline and outcomes for work that cannot finish by it.
176. **[P2]** `docs\Resilience.md` — **Health:** Distinguish process health, readiness, and degraded service in operator-facing terms.
177. **[P1]** `docs\Telemetry.md` — **Metrics:** Specify cardinality rules and prohibit unbounded labels derived from user or entity identity.
178. **[P1]** `docs\Telemetry.md` — **Trace context on the wire:** Define trust, validation, size limits, and privacy handling for remote trace context.
179. **[P1]** `docs\Prometheus.md` — **Collection, HTTP and lifecycle:** Specify bind-address defaults and authentication or network-isolation expectations.
180. **[P2]** `docs\Prometheus.md` — **Optional per-connection metrics:** Define eviction and aggregation so opt-in detail remains bounded.

## Verification, roadmap, and documentation consistency

181. **[P1]** `docs\Testing.md` — **Harness:** State which test failures are deterministic gates versus environment-dependent results.
182. **[P1]** `docs\Testing.md` — **Test tools:** Define deterministic scheduling and random-seed controls for reproducible network scenarios.
183. **[P1]** `docs\Testing.md` — **External integration environments:** Specify service versions, isolation, credentials, and cleanup requirements.
184. **[P1]** `docs\Testing.md` — **Non-blocking acceptance:** Include tests proving constructors and shutdown do not block when adapters are pending or failing.
185. **[P1]** `docs\Testing.md` — **Convergence property:** Define the property’s state model, allowed divergence, and timeout criteria.
186. **[P2]** `docs\Testing.md` — **Definition of done for a change:** Require linked design decisions and documentation updates for affected contracts.
187. **[P1]** `docs\Performance.md` — **Budgets (targets):** Label targets as initial hypotheses and give representative hardware and workload assumptions.
188. **[P1]** `docs\Performance.md` — **Early baselines and cluster capacity:** Define how capacity estimates account for replication and failover headroom.
189. **[P1]** `docs\Roadmap.md` — **Phase overview:** Identify critical-path dependencies and distinguish core release gates from optional-module milestones.
190. **[P1]** `docs\Roadmap.md` — **Phases:** Add measurable acceptance criteria where a phase currently depends on broad or subjective outcomes.
191. **[P1]** `docs\Roadmap.md` — **Decisions:** Record rationale, affected documents, and reconsideration conditions for each settled choice.
192. **[P1]** `docs\Roadmap.md` — **Open questions:** Assign each question an owner or decision milestone and state what work it blocks.
193. **[P2]** `docs\Contributing.md` — **Find the relevant contracts:** Add a compact decision-to-document index for cross-cutting changes.
194. **[P2]** `docs\Contributing.md` — **LuaDoc and documentation:** Define which future public APIs require examples and guarantee statements.
195. **[P1]** `.github\copilot-instructions.md` — **Project instructions:** Reconcile the instruction to consult task-relevant documents with an explicit method for locating all affected contracts.
196. **[P1]** `README.md` — **Documentation:** Add a clear “start here” path for game users, implementers, and operators rather than presenting one long reading-order list.
197. **[P1]** `README.md` — **What it will provide / Requirements:** Cross-check capability claims against roadmap status and mark features not yet designed to operational detail.
198. **[P1]** `README.md` — **A taste of the intended API:** Label the snippet’s unresolved completion-observer and control-grant contracts as illustrative, and link their authoritative definitions.
199. **[P2]** `README.md` — **Known limits of the design:** Link each limit to the operational consequences and mitigations documented elsewhere.
200. **[P1]** `docs\Overview.md` — **Requested capabilities and where they are designed:** Add a maintained cross-document consistency checklist so README claims, roadmap status, and detailed contracts do not drift.

## Resolution status

All 200 items have a design disposition in the
[closure map](#review-item-closure-map): each ID is assigned
to its canonical contract, marked `retain`, `tighten`, `add`, or `defer`, and tied to an
acceptance-evidence path. Item 36 is deliberately deferred: rolling cluster schema upgrades
remain unsupported until a mixed-version compatibility window and its tests are specified.
Other optional work is phase-gated, not implied to be available in the standalone release.

This closes the documentation/design review only, not implementation of all 200 items.
The current bounded runtime is narrower than the complete planned state-sync system; see
the [roadmap status matrix](docs/Roadmap.md#implementation-status). The cited tests,
benchmarks, and operational checks are acceptance requirements to run as roadmap phases are
built; missing or unavailable runs must be reported as not run, not passing.

The subsequent environment/provisioning revision tightens item 117 rather than adding new
audit numbers: [Maps](docs/Maps.md) now defines entity-backed environments and extensible STI
world roots, [Worlds](docs/Worlds.md#construction-time-world-configuration) captures class/world
configuration at construction, and [Systems](docs/Systems.md) separates server-wide,
world and root-contributed execution. The closure map and focused acceptance requirements
were updated accordingly; the original 200 review prompts remain unchanged.

## Review-item closure map

This appendix preserves the dispositions from the retired redesign plan. Each inclusive
range applies to every original ID in it. `Retain` preserves an existing contract,
`tighten` clarifies it, `add` supplies a missing contract, and `defer` names an unsupported
capability. Evidence below is planned, not a claim that runtime checks passed.

| Audit IDs | Disposition | Design/workstream | Canonical home and planned evidence |
| --- | --- | --- | --- |
| **1–3** | Tighten | Ordered goals, non-goals and decision precedence. | [Overview](docs/Overview.md): trade-off rules and support boundaries. |
| **4** | Add | Capability status vocabulary. | [Overview](docs/Overview.md): specified, investigating, deferred and unresolved statuses. |
| **5** | Retain | Borrowed concepts versus commitments. | [Overview](docs/Overview.md): concepts and compatibility disclaimer. |
| **6** | Add | Canonical glossary. | [Overview](docs/Overview.md): shared session, world, zone, slot and controller terminology. |
| **7** | Tighten | Layer error ownership. | [Layers](docs/Layers.md): observable failure-owner matrix. |
| **8–12** | Retain | Layer lifecycles, dependencies and source layout. | [Layers](docs/Layers.md), [Architecture](docs/Architecture.md): lifecycle and dependency checks. |
| **13–15** | Tighten | Runtime disposal, frame ordering and ingress. | [Architecture](docs/Architecture.md): ownership, frame trace and both data paths. |
| **16** | Retain | Extension lifecycle and compatibility. | [Object model](docs/ObjectModel.md): role-base conformance and disposal. |
| **17–18** | Retain | Host entry points and extension examples. | [Object model](docs/ObjectModel.md): construction, registration and cleanup examples. |
| **19–20** | Tighten | API stability and normative/example boundaries. | [Object model](docs/ObjectModel.md), [Contributing](docs/Contributing.md), [instructions](.github/copilot-instructions.md): version and documentation checks. |
| **21–28** | Tighten | Canonical wire values and bounded codecs. | [Codec](docs/Codec.md): golden vectors, malformed inputs and backend parity. |
| **29–35** | Tighten | Schema freeze, bootstrap and binding. | [Schema](docs/Schema.md): compatibility and atomic installation. |
| **36** | Defer | Rolling cluster schema upgrades. | [Schema](docs/Schema.md), [Overview](docs/Overview.md): unsupported until separately specified and tested. |
| **37–48** | Tighten | Packet delivery, limits, counters, fragments and fairness. | [Packet layer](docs/PacketLayer.md): state-machine, overload, expiry and exact-boundary acceptance. |
| **49–57** | Tighten | Operation validation, results, deduplication and permissions. | [Operations](docs/Operations.md): caller-visible outcomes and retry/authorization tests. |
| **58–60** | Retain | Event immutability, authorization, replay and gaps. | [Events](docs/Events.md): occurrence, subscription and replay acceptance. |
| **61–72** | Tighten | Entity composition, mutation and lifetime. | [Entities](docs/Entities.md), [Behaviours](docs/Behaviours.md), [acceptance](docs/Testing.md#entity-behaviour-acceptance): identity and lifecycle tests. |
| **73–80** | Retain | Control revisions and session privacy. | [Control](docs/Control.md), [Session state](docs/SessionState.md): grant, prediction and audience boundaries. |
| **81–90** | Retain | Sessions, resume, redirects, clocks and groups. | [Session](docs/Session.md), [Multiple sessions](docs/MultiSession.md): bounded lifecycle and group isolation. |
| **91–100** | Retain | World selection, transfers, exposure and baselines. | [Worlds](docs/Worlds.md), [Replication](docs/Replication.md): loss, reorder and late-epoch acceptance. |
| **101–106** | Retain | Privacy, fair service, viewports and presentation. | [Replication](docs/Replication.md): scope, scheduler, sample and correction acceptance. |
| **107–116** | Retain | Transform invariants and native physics lifecycle. | [Transforms](docs/Transforms.md), [Physics](docs/Physics.md): fake and real backend lifecycle/transfer cases. |
| **117** | Tighten | Map-free worlds, extensible STI roots, registered mapping and root systems. | [Environments](docs/Maps.md), [Worlds](docs/Worlds.md#construction-time-world-configuration), [Systems](docs/Systems.md), [acceptance](docs/Testing.md#constructor-provisioning-and-sti-root-acceptance): isolation, restoration and exact scheduling. |
| **118–120** | Retain | File limits, uploads and asset safety. | [File transfer](docs/FileTransfer.md), [Assets](docs/Assets.md): quota, interruption, quarantine and privacy. |
| **121–124** | Tighten | Security boundaries and violation response. | [Security](docs/Security.md): trust, residual-risk/capability and bounded-response checks. |
| **125–129** | Retain | DDoS admission, fairness and deployment limits. | [DDoS protection](docs/DDoSProtection.md): byte/work budgets, provider failure and overload. |
| **130–140** | Retain | Atomicity, durable outcomes and cross-slot recovery. | [Transactions](docs/Transactions.md), [Durable operations](docs/DurableOperations.md), [Cluster transactions](docs/ClusterTransactions.md): crash-boundary tests. |
| **141–160** | Retain | Cluster membership, fencing, failover and balancing. | [Cluster](docs/Cluster.md), [Membership](docs/ClusterMembership.md), [Failover](docs/ClusterFailover.md), [Balancing](docs/LoadBalancing.md): fault, capacity and migration checks. |
| **161–170** | Retain | Nonblocking providers, workers and queue bounds. | [Nonblocking execution](docs/NonBlocking.md), [Threading](docs/Threading.md), [Buffering](docs/Buffering.md): stalled-provider, isolation and budget tests. |
| **171–180** | Retain | Resilience, health and bounded/private telemetry. | [Resilience](docs/Resilience.md), [Telemetry](docs/Telemetry.md), [Prometheus](docs/Prometheus.md): fault, exposure and cardinality tests. |
| **181–186** | Tighten | Determinism, lifecycle and convergence verification. | [Testing](docs/Testing.md): fixtures, explicit not-run status and audit traceability. |
| **187** | Tighten | Performance target assumptions. | [Performance](docs/Performance.md): disclosed reference fixture and measured hypotheses. |
| **188** | Retain | Baseline and cluster capacity model. | [Performance](docs/Performance.md): measured/modelled capacity and recovery headroom. |
| **189–192** | Tighten | Roadmap dependencies and decision ownership. | [Roadmap](docs/Roadmap.md): critical path, phase gates and blocking decisions. |
| **193–195** | Tighten | Contributor contract index and assistant guidance. | [Contributing](docs/Contributing.md), [instructions](.github/copilot-instructions.md): cross-document change workflow. |
| **196–200** | Tighten | README navigation, truthful capabilities and drift checks. | [README](README.md), [Overview](docs/Overview.md): audience paths, status and operational limits. |

## Definition of done for the 200 items

Design disposition is not implementation closure. For every original ID, attach its actual
focused spec, benchmark or explicit non-executable rationale. Update the canonical contract
and affected call sites/examples together. Exercise numeric boundaries and interruption/
failure paths, publish measured performance context, and report unavailable checks as
not run. [Testing](docs/Testing.md#definition-of-done-for-a-change) owns execution/evidence
requirements; [Roadmap](docs/Roadmap.md) owns ordering. The separate
[R001-R100 register](docs/RiskResolutionPlan.md) retains the subsequent risk decisions.