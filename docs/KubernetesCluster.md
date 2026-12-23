# Kubernetes cluster provider

> **Status: plan.** Nothing in this document is implemented or available today.

The optional Kubernetes provider discovers candidate servers from their workload owner and
authenticates them with Pod-bound ServiceAccount tokens verified against the Kubernetes
issuer's public keys. It supplies capabilities to the same cluster protocol used outside
Kubernetes; it is not a replacement for durable membership, fencing, replication, or
failover. A standalone server does not load it.

Pods may be managed by a ReplicaSet, StatefulSet, DaemonSet, Job, another controller, or a
Deployment through its ReplicaSets. The provider does not require one specific controller
type. Discovery does not imply authorization, membership, or ownership of entities.

## Components

```text
  Pod A                                               Pod B
  +--------------------------+        +--------------------------+
  | Kubernetes provider      |        | Kubernetes provider      |
  |   owner-based discovery  |        |   owner-based discovery  |
  |   projected peer token   |        |   projected peer token   |
  |   issuer/JWKS verifier   |        |   issuer/JWKS verifier   |
  +------------+-------------+        +------------+-------------+
               |                                   |
               +-- authenticated encrypted link ---+
                         |
              common cluster protocol
              join -> committed view -> all-world catch-up
                   -> active -> fenced handoff/failover

  Kubernetes API: Pod/owner discovery, issuer/JWKS, optional TokenReview
  External capabilities: verified crypto/secure link and durable consensus
```

Kubernetes identity is evidence for admission; the common control log decides membership.
Pods do not become managers merely because they share an owner or ServiceAccount.

## Provider contract

See [Cluster](Cluster.md#cluster-provider-interface) for the generic interface. The
Kubernetes provider supplies:

| Capability | Responsibility |
| --- | --- |
| Identity | Read its rotating Pod-bound peer token and map verified claims to a workload principal. |
| Discovery | List/watch candidate Pods in the configured owner scope and resolve private cluster endpoints. |
| Authentication | Verify the peer's token and authorization policy in both directions. |
| Secure link | Use a host-supplied vetted datagram-security implementation with mutually authenticated workload certificates and replay protection. |
| Lifecycle | Expose health, refresh/close resources, and report errors without replacing committed cluster membership. |

The provider never grants slots, elects a coordinator, forms a quorum, or overrides
schema/partitioner compatibility. Future providers can supply other discovery and identity
mechanisms against the same interface. The existing static-seed/shared-secret provider
remains usable without Kubernetes.

## Discovering servers through their parent

### Direct owner

1. Read the local Pod name, namespace and UID from the Downward API. Use a separate
   API-audience token and TLS-verified API client to get that exact Pod; reject if its UID
   differs. These inputs are discovery hints, not proof of identity.
2. Select its `metadata.ownerReferences` entry with `controller = true`. Record the owner's
   API group/version, kind, name and **UID**, and the namespace. Resolve its allowlisted
   resource mapping, get the owner, and require the same UID and a live owner. If no
   unambiguous controller or readable owner exists, return `owner_unavailable`; never
   silently discover by labels instead.
3. List and watch Pods in that namespace. Keep candidates only when their controller
   owner-reference UID equals the local owner's UID. An optional configured label selector
   narrows the API query but never substitutes for the owner-reference check.
4. For each matching Pod with a usable Pod IP, produce its IP and configured private cluster
   UDP port, plus its Pod UID as an expected identity. Exclude self and Pods already
   terminating; do not require application readiness merely to discover a joining peer.
   Check every address family and bind/advertise policy explicitly. Resolve clients'
   advertised addresses separately; never expose Pod cluster endpoints as client redirects.

Direct-owner discovery works for any same-namespace controller with a normal controller
owner-reference, including custom controllers; it does not depend on a `.spec.selector`
or a controller-specific naming pattern. Built-in mappings and explicitly configured,
allowlisted custom resource mappings determine which API paths may be read. Pin the owner UID
for the provider lifetime; watch it or periodically get it with a bounded freshness limit.
Deletion and recreation under the same name is a different owner: report it and require an
explicit reconfiguration/rejoin, not an automatic merge. Owner references and labels are
not authorization credentials and can be influenced by principals with sufficient
Kubernetes permissions.

### Deployment-wide scope

A Deployment owns ReplicaSets, while each Pod is directly owned by a ReplicaSet.
`scope = "deployment"` is an explicit option for discovering across the Deployment's old
and new ReplicaSets during a rollout:

- Confirm that the local Pod's ReplicaSet has a controller owner-reference to the configured
  Deployment; get the Deployment, verify its UID and pin it. Resolve other ReplicaSets by their controller
  owner-reference to the same Deployment UID, then Pods by their ReplicaSet owner UID.
- List/watch Pods and ReplicaSets with separate resource versions. A newly seen Pod whose
  owner is not yet resolved waits for reconciliation; listing is not an atomic snapshot
  across resource types. Neither matching labels nor a reused name overrides UID checks.
- Deployment-wide discovery does not bypass the existing schema/version compatibility gate.
  A rolling update with incompatible schemas still needs a planned migration or replacement.

Other multi-level controllers require an explicit, allowlisted resolver implementation;
do not guess ownership chains or issue arbitrary peer-supplied API requests. A naked Pod,
unavailable owner, missing RBAC, or unsupported scope produces a clear error. A separately
configured static or headless-Service DNS discovery provider may be used instead, but is
not an automatic fallback. Headless DNS may need
`publishNotReadyAddresses` to avoid a bootstrap/readiness deadlock; such addresses are only
candidates. A normal Service cluster IP is not an individual zone identity.

### Updates and failure

[Cluster recovery](ClusterRecovery.md) owns exact-admission removal and authoritative
rejoin. Pod UID/name/IP changes and readiness/watch failures are discovery/evidence inputs,
not removal votes, slot grants or permission to wipe a returning backend's durable identity.
No provider outage creates a new cluster history or bypasses quarantine/catch-up.

Use bounded paginated lists, per-resource `resourceVersion` watches, cancellation,
reconnect with jittered backoff and relist on expired watch history (`410 Gone`). Bound
pages, cached Pods/owners, event rate, queue bytes and concurrent API calls. Handle Pod IP
changes, dual-stack addresses, deletion, same-name/new-UID recreation, scaling and controller
rollouts. On API denial, stale watch or overflow, mark discovery degraded and relist; do not
silently treat an incomplete list as complete. Bound freshness using healthy watches and
periodic relists or validated bookmarks; do not assume bookmarks will arrive on schedule.

The discovered set is an eventually consistent source of **candidates**. Authenticate and
authorize each link, then join through committed cluster membership. Pod deletion or a
discovery timeout is not proof that a process stopped: existing grant/lease expiry,
receiver fencing and consensus rules still govern failover. If the API is unavailable,
keep only links whose independent authentication is still valid; never invent a new cluster
because the candidate list is empty.

## Peer authentication

### Credentials and secure transport

Each Pod projects a short-lived, Pod-bound ServiceAccount token with an explicitly configured
**cluster-peer audience**. The Kubernetes API token is a separate projection with the API
audience; never use the peer token as an API credential or vice versa. Read the token file
again on rotation; do not use a `subPath` mount, which does not receive projected updates.
Do not log, trace, persist, or send tokens in the fixed bootstrap `hello`.

A ServiceAccount JWT is a **bearer** credential, not a private key or proof of possession.
Replaying it or exposing it on a plaintext UDP path would permit impersonation until expiry.
Before exchanging tokens, the provider requires a host-supplied, reviewed mutually
authenticated encrypted datagram link, for example a DTLS implementation that preserves
datagram boundaries and provides per-packet authentication and replay protection. Its
independently provisioned workload certificates must identify the Pod UID and be verified
against an operator-configured trust root. Before sending its own token, each side must
authorize the verified certificate's trust domain/cluster, namespace, ServiceAccount and
Pod UID against local policy and a fresh candidate set, including for inbound links. The
certificate identity must be independently attested; a wildcard certificate or a
self-asserted UID is insufficient. After token verification, compare the token's identity
and Pod UID to that certificate and candidate. Kubernetes does not automatically provide
these certificates or a LuaSocket TLS implementation.

Exchange tokens only inside that confidential link, after address validation and certificate
verification. The token exchange is bounded authentication control, not application data;
the existing fixed bootstrap remains at most 1200 bytes. A reviewed secure-link adapter
must support bounded post-cookie credential framing for JWTs larger than one datagram and
bounded handling of secure-link handshake certificate chains larger than one datagram. It
must not weaken the existing pre-validation anti-amplification limits. Bind the verified
principal, both endpoint identities, cluster identifier, negotiated protocol/profile and
fresh connection epoch to the authenticated session. Reject either direction if verification
or binding fails; there is no checksum-only or plaintext fallback.

This provider replaces the **peer-admission** shared-secret proof, not all other cluster
secrets. Cluster-signed client resume tickets, when enabled, still require their separately
provisioned signing/verifying capability; never derive it from a ServiceAccount token.

### JWK validation and authorization

- Configure the expected issuer, HTTPS trust roots, allowed issuer-discovery and JWKS
  origins, cluster identifier, peer audience, acceptable signing algorithms and authorized
  namespace/ServiceAccount identities. Never derive trust from a token's `iss`, `jku`,
  `x5u` or other untrusted URL. A Kubernetes issuer can differ from its API server address.
- Obtain Kubernetes' issuer discovery document and its advertised `jwks_uri` through
  configured, TLS-verified trusted endpoints; allow a configured trusted JWKS endpoint when
  issuer discovery is unavailable. The advertised URI can be external to the API server,
  so allowlist it explicitly and never forward the Kubernetes API bearer token to another
  origin or across redirects. Do not assume every cluster exposes discovery.
- A vetted JWT implementation verifies the signature using a matching `kid` and permitted
  algorithm/key type, exact issuer, intended audience, expiry and not-before, with bounded
  clock skew. Reject malformed, oversized, unsigned, ambiguous or unsupported tokens.
  Require a Pod-bound identity and validate its ServiceAccount namespace/name/UID and
  Pod UID according to the tested Kubernetes version's claims contract; reject missing
  claims instead of treating a shared ServiceAccount as a unique Pod. Kubernetes documents
  the private-claim schema as not formally specified, so compatibility must be tested rather
  than assumed across all versions.
- Apply configured authorization after cryptographic validation. A valid token from a
  different namespace, ServiceAccount, audience or cluster is not automatically a zone.
  A ServiceAccount can be shared by many Pods; Pod UID distinguishes candidates but is not
  a committed zone id, a stable process incarnation, or authority to manage entities.
- Bound JWKS response size, key count, fetch concurrency, retries and cache lifetime.
  Refresh on an unknown `kid` with single-flight/rate limiting and on normal key rotation.
  At startup or after the configured hard cache age, unavailable keys fail closed; a stale
  key set is never accepted indefinitely. Record bounded reason codes, never token contents.

Offline JWK validation does **not** check whether a bound Pod or ServiceAccount still exists.
A deleted Pod's otherwise valid token may remain acceptable offline until expiry. When live
bound-object validation is required, enable the optional Kubernetes `TokenReview` check:
send the peer token using a separate API credential, set `spec.audiences` to the intended
peer audience, require `authenticated = true`, no error, and the expected audience in
`status.audiences`, then compare verified principal/Pod UID to the link and policy. An
empty returned audience is not accepted as the requested peer audience. Bound review
concurrency/cache lifetime and periodically revalidate if the deployment requires live
checks; API unavailability fails closed for this mode, not over to offline mode.

### Rotation and outage behavior

The kubelet rotates projected tokens; reopen the file rather than retaining an old file
descriptor. Validate a replacement before using it. Reauthenticate each direction before
its token or certificate expires, with a bounded overlap, deadline and retry/backoff.
Identity remains tied to the same authenticated Pod UID and current connection epoch; a
new Pod requires a new admission. A link whose required proof expires or is revoked must
stop accepting cluster traffic and close; existing member/slot ownership then follows the
normal quorum, grant and fencing rules. Do not silently extend authentication or bootstrap
a replacement cluster. Offline JWT validation cannot detect deletion early; TokenReview
provides a current check only at each successful review, subject to API/cache behavior.

JWT time checks use a trusted wall clock with bounded skew; operational deadlines use the
injected monotonic clock. If clock confidence, TLS trust, certificates, required crypto,
issuer, API permissions or durable control capability are missing, fail startup/join with
an explicit reason. A running server that loses a required capability reports degraded or
fenced according to the existing ownership contracts.

## Configuration and deployment sketch

The following is a **planned API**, not executable library code. Injected values are
operator-supplied, vetted implementations; the names are illustrative.

```lua
local kube = sync.cluster.kubernetes.KubernetesProvider:new({
    clusterId = "game-prod",
    discovery = { mode = "owner", scope = "deployment", clusterPort = 23122 },
    peerTokenPath = "/var/run/statesync/peer-token",
    apiTokenPath = "/var/run/statesync/api-token",
    apiCaPath = "/var/run/statesync/ca.crt",
    issuer = configuredIssuer,
    audience = "statesync:game-prod",
    allowedServiceAccounts = { { namespace = "game", name = "zone" } },
    https = hostVerifiedHttps,
    jwtVerifier = hostVerifiedJwtVerifier,
    secureLink = hostVerifiedMutualDtls,
})

local server = sync.Server:new({
    port = 22122,
    admission = publicAdmission,
    cluster = {
        provider = kube,
        linkBind = { host = podIp, port = 23122 },
        linkAdvertise = { host = podIp, port = 23122 },
        controlBackend = durableConsensusBackend,
        ticketSigner = separatelyProvisionedTicketSigner,
    },
})
```

This example deliberately selects `scope = "deployment"` for a Deployment rollout (R068).
Generic direct-owner mode remains available for other controllers, but cannot claim
cross-ReplicaSet discovery; use explicit compatible seeds if that scope is required.
`podIp` comes from trusted local deployment configuration
or the Downward API and is checked for reachability; it is not a client-facing address.
Initial cluster formation remains an explicit operator action, never an empty-list fallback.
Every networked cluster still has separate public-client and private-cluster UDP ports.

Example Pod-spec fragment for a workload template:

```yaml
spec:
  serviceAccountName: zone
  automountServiceAccountToken: false
  containers:
    - name: game-server
      image: example/game-server:tag
      env:
        - name: POD_NAME
          valueFrom: { fieldRef: { fieldPath: metadata.name } }
        - name: POD_NAMESPACE
          valueFrom: { fieldRef: { fieldPath: metadata.namespace } }
        - name: POD_UID
          valueFrom: { fieldRef: { fieldPath: metadata.uid } }
        - name: POD_IP
          valueFrom: { fieldRef: { fieldPath: status.podIP } }
      volumeMounts:
        - name: identity
          mountPath: /var/run/statesync
          readOnly: true
  volumes:
    - name: identity
      projected:
        sources:
          - serviceAccountToken:
              path: peer-token
              audience: "statesync:game-prod"
              expirationSeconds: 3600
          - serviceAccountToken:
              path: api-token
              expirationSeconds: 3600
          - configMap:
              name: kube-root-ca.crt
              items:
                - { key: ca.crt, path: ca.crt }
```

This fragment is not a complete manifest: supply images, network policies, secure workload
certificates, trust roots, readiness/shutdown integration, and storage. Confirm the
`kube-root-ca.crt` ConfigMap and API endpoint exist in the target distribution; use an
operator-supplied CA bundle if not. Mount credential files only into containers that need
them. The requested expiration is not a guarantee of the actual issued lifetime.

## RBAC, operations and reliability

Deployment qualification preflights exact schema and application compatibility before
draining old capacity (R066-R068). Only compatible builds roll through one cluster history.
An incompatible release requires explicit fenced replacement and supported migration;
new pods must not solve failed discovery by bootstrapping another cluster.

Stagger credential refresh and link reauthentication with bounded overlap/retry and reserved
authentication capacity. Record token/certificate expiry headroom, actual API quota and
owner/watch freshness in the operational profile. API outage, stale token files or expired
proof fails closed through normal link/quorum/fencing rules; never extend expiry, switch
validation modes or auto-bootstrap to preserve apparent availability.

The real integration suite must roll compatible pods across ReplicaSets while watches
reorder and the API stalls, then test incompatible builds and credential expiry separately.

- For parent discovery, grant only the needed namespace-scoped Pod `get`, `list`, and
  `watch`, and `get` (plus `watch`, if used) for the allowlisted direct-owner resource.
  Deployment-wide scope additionally needs ReplicaSet `get/list/watch` and Deployment
  `get` (plus `watch`, if used). Label selectors reduce data returned but are **not** an RBAC boundary:
  `list/watch pods` can expose the namespace's Pod metadata. Scope the namespace and
  ServiceAccount accordingly; do not grant Secrets, write, or cluster-admin permissions.
- Grant issuer-discovery non-resource URL access only if the chosen endpoint requires it.
  `TokenReview` additionally needs permission to create the cluster-scoped
  `authentication.k8s.io` `tokenreviews` resource. Default offline-JWK validation does not
  need that permission; parent discovery still needs its separate Pod read permissions.
- Token/certificate reads, DNS, API/JWKS requests and watches use injected genuinely
  asynchronous capabilities everywhere, including workers. Unsupported capabilities
  fail explicitly. Bound work, response bytes, retries, queue lengths and
  concurrency. Health reports discovery freshness, authentication/rotation status and
  cluster readiness using low-cardinality reasons; never expose credentials in telemetry.
- Readiness requires a valid provider, an authenticated committed membership and complete
  all-world catch-up; a discovery record or Kubernetes readiness alone does not grant
  ownership. During termination, stop accepting client work, mark unready, drain/handoff and
  leave through the common cluster protocol within the termination grace period. A hard
  kill follows normal failure detection and fencing; no zero-loss promise is made.
- Deployment/ReplicaSet Pods may use ephemeral disks. Durable control voters and strict
  slot-data voters still need the independently verified persistent backend/quorum; a
  StatefulSet or persistent volume by itself does not prove a durable barrier. Use
  non-voting ephemeral members unless the selected backend's recovery contract is met.
  Plan topology, disruption budgets and rolling updates so a quorum and eligible backups
  remain; Kubernetes replicas do not themselves guarantee these properties.
- NetworkPolicy needs an enforcing network plugin and does not prove isolation. Restrict
  cluster UDP, secure-link/API/JWKS egress and any consensus/storage endpoints separately;
  validate actual IPv4/IPv6 paths, container port publishing and firewall policy.

## Verification

In addition to [cluster tests](Testing.md#kubernetes-provider-acceptance), use a disposable
Kubernetes test cluster with approved local images and explicit permission. The planned
`Kubernetes` Busted suite can use kind in Docker with a unique cluster, generated kubeconfig,
isolated namespace and scoped cleanup; see [integration environments](Testing.md#external-integration-environments).
Verify ReplicaSet
and StatefulSet direct owners, Deployment rollouts spanning ReplicaSets, supported custom
owners, and missing/orphaned owners. Test owner/Pod UID recreation, list pagination, expired
watches, API denial/outage, token and key rotation, wrong issuer/audience/ServiceAccount,
expired/deleted Pod tokens in both offline and TokenReview modes, secure-link identity
mismatch, replay, and unauthorized peer attempts. Exercise graceful drain, abrupt kill,
quorum loss, all-world catch-up and stale-owner fencing. Kubernetes tests supplement
deterministic provider-contract tests; they do not prove consensus safety or upstream DDoS
protection.

## References

- [ServiceAccount issuer discovery and projected tokens](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/#service-account-issuer-discovery)
- [Managing ServiceAccounts and validating bound claims](https://kubernetes.io/docs/reference/access-authn-authz/service-accounts-admin/)
- [TokenReview API and audience handling](https://kubernetes.io/docs/reference/kubernetes-api/authentication-resources/token-review-v1/)
- [Owners and dependents](https://kubernetes.io/docs/concepts/overview/working-with-objects/owners-dependents/)
- [Kubernetes API concepts: lists and watches](https://kubernetes.io/docs/reference/using-api/api-concepts/)
- [Projected volumes](https://kubernetes.io/docs/concepts/storage/projected-volumes/#serviceaccounttoken)
- [Kubernetes NetworkPolicies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
