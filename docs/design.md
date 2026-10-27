# Design

## Goals

- Topic-level security for a multi-tenant Kafka 4.2 cluster. OPA makes the decision, driven by corporate Keycloak groups (`/TENANT/<T>`, `/SEC/A<nnnn>`).
- Topics are named `<tenant>.<sec_level>.<name>`. An account belongs to exactly one tenant and may hold several levels.
- No custom services. The only code is policy, config, and one small patch to the upstream OPA plugin.
- The corporate Keycloak is not ours. We may only request clients, mappers and group memberships.
- Programmatic local accounts that don't exist in the IdP.

## Architecture

```mermaid
flowchart LR
  user(["Browser user"])
  svc(["OIDC client<br>service account"])
  localc(["Local client<br>SCRAM account"])

  subgraph corp["Corporate IdP"]
    kc["Keycloak<br>realm corp"]
  end

  subgraph uis["Web UIs"]
    kafbat["Kafbat UI"]
    akhq["AKHQ"]
    klaw["Klaw"]
  end

  subgraph kafka["Kafka 4.2"]
    oidc["OIDC listener :9092<br>OAUTHBEARER"]
    local["LOCAL listener :9094<br>SCRAM-SHA-512"]
    authz["OpaAuthorizer<br>(patched plugin)"]
  end

  subgraph policy["OPA"]
    opa["kafka.authz / akhq.claims"]
    data[("data.local_accounts<br>(git)")]
  end

  user -->|"OIDC login"| kc
  user --> kafbat & akhq & klaw
  svc -->|"client_credentials"| kc
  svc -->|"token"| oidc
  localc --> local
  kafbat & akhq -->|"backend account<br>kafka-ui-backend"| oidc
  klaw -->|"SCRAM klaw"| local
  oidc -.->|"JWKS"| kc
  oidc & local --> authz
  authz -->|"allow?"| opa
  akhq -->|"REST claim provider"| opa
  opa --> data
  opa -.->|"mode A: http.send<br>read-only client"| kc
```

Solid arrows are request paths. Dashed arrows are lookups. In mode B the groups arrive inside the OPA input instead of through the dashed `http.send` lookup.

| Listener | Port | Auth | Principal → identity source |
|---|---|---|---|
| CONTROLLER | 9093 | SASL/PLAIN `controller` (super user) | KRaft only. Forwarded client requests: local data first, then OIDC source |
| INTERNAL | 9091 | SCRAM `admin` (super user, bypasses OPA) | Inter-broker, init job, healthcheck |
| OIDC | 9092 | OAUTHBEARER, Kafka's built-in JWKS validation, `aud=kafka`, principal = `preferred_username` | Keycloak groups, mode A or B |
| LOCAL | 9094 | SCRAM-SHA-512 | `data.local_accounts` only |

## Policy

[opa/policy/identity.rego](../opa/policy/identity.rego) turns a request into `{tenant, sec_levels, roles}`. Accounts with zero or several tenants are invalid unless they are `PLATFORM_ADMIN`. [opa/policy/kafka/authz.rego](../opa/policy/kafka/authz.rego) decides:

| Resource | Allowed |
|---|---|
| TOPIC `<T>.<A####>.<name>` | READ, WRITE, DESCRIBE, DESCRIBE_CONFIGS if the tenant matches and the level is held. CREATE, DELETE, ALTER, ALTER_CONFIGS also need `TENANT_ADMIN` |
| GROUP `<T>.*` | READ, DESCRIBE, DELETE |
| TRANSACTIONAL_ID `<T>.*` | WRITE, DESCRIBE |
| CLUSTER | DESCRIBE, IDEMPOTENT_WRITE for any valid identity. Cluster-level CREATE is never granted to tenants, because it would allow any topic name |
| anything | `PLATFORM_ADMIN` |

Malformed topic names and non-LITERAL patterns are denied for tenants. The default is deny, with `opa.authorizer.allow.on.error=false`. [opa/policy/system/authz.rego](../opa/policy/system/authz.rego) restricts OPA's REST API to the decision endpoints. Without it, `GET /v1/data/identity/env` would leak the Keycloak client secret.

Decisions are cached by the plugin for 60s, and Keycloak lookups by `http.send` for 30s. So group changes take effect in at most about 90s, and `scripts/e2e.sh` checks this.

## Identity modes: how OPA learns OIDC groups

The upstream `opa-kafka-plugin` serializes the principal as `{principalType, name}` only, so token claims never reach OPA. Both options are built:

| | A: `keycloak-api` | B: `token-claims` (patched plugin) |
|---|---|---|
| Mechanism | OPA `http.send`: client-credentials token → `users?username=` → `users/{id}/groups` | `ClaimsPrincipalBuilder` reads the validated OAUTHBEARER token and puts `groups` on the principal. The plugin serializes it as `principal.claims` |
| Corp IdP asks | Confidential client `kafka-opa-reader` with `view-users`, i.e. read access to **all** users | Only a `groups` claim mapper on our clients |
| Runtime dependency | Keycloak must be up for uncached decisions. If it's down, access is denied | None beyond JWKS at broker start |
| Freshness | Group change visible after ≤90s, even on open connections | Visible on a new token, i.e. reconnect or re-authentication. Set `connections.max.reauth.ms` so long-lived connections pick up changes |
| Latency | 3 HTTP calls per user per 30s, cached | None |
| Token size | Unaffected | Grows with group count, and corp IdPs often cap or filter `groups` |
| Maintenance | Pure Rego | A 250-line patch to rebase on plugin and Kafka upgrades. It already needed a Jackson bump for Kafka 4.2 |
| Local accounts | Same (OPA data) | Same (OPA data) |

**Recommendation:** use B if the corp IdP will put a `groups` claim in tokens for our clients. It has no runtime dependency and no broad read grant on the IdP. Use A when the IdP team refuses group claims or tokens get too large. A also suits short-lived interactive users, where fresh groups matter more.

The patch is described file by file, with the reasons and maintenance steps, in [kafka/opa-plugin/README.md](../kafka/opa-plugin/README.md). In short:
- Claims are added to the principal and included in the decision-cache key.
- They survive forwarding to the KRaft controller.
- The plugin is built against Kafka 4.2.1 and Jackson 2.21.2. Upstream's 4.0.0 and Jackson 2.16 build fails at runtime on 4.2.

## Local accounts

SCRAM credentials are created at storage format time or with `kafka-configs`. Their entitlements live in `opa/data/local_accounts/data.json`, reviewed in git. They are only valid on the LOCAL listener, so a local name can't borrow an OIDC identity. Requests forwarded to the controller lose the listener name, so local names take precedence there and must never match a corporate username.

### Why separate listeners for OIDC and local accounts

Kafka can accept OAUTHBEARER and SCRAM on one listener: `sasl.enabled.mechanisms=OAUTHBEARER,SCRAM-SHA-512` with a JAAS config per mechanism. We still use two ports (`9092` OIDC, `9094` LOCAL), because **the OPA input doesn't say which SASL mechanism authenticated the principal**. The plugin sends `listenerName` and the principal's name and type, but not the mechanism. On a shared listener, `alice` over SCRAM and `alice` over OAUTHBEARER would look the same to OPA:

1. **A local account could inherit corporate groups.** In `keycloak-api` mode OPA looks every name up in Keycloak. A SCRAM account created with the name of a corp user or service account, e.g. `service-account-svc-abc-a1000`, would get that identity's `/TENANT` and `/SEC` groups. SCRAM names are chosen by Kafka admins, Keycloak names by the corp IdP. Nothing coordinates the two.
2. **There's no unambiguous source of truth.** A name present in both `local_accounts` and Keycloak would be resolved by whichever rule the policy checks first, without anyone noticing.

With separate listeners the rule is structural: LOCAL reads only `data.local_accounts`, and OIDC reads only Keycloak or token claims. A name can never be granted by both, and each kind of access can be exposed, firewalled or turned off independently. The remaining gap is requests forwarded to the KRaft controller, which arrive with `listenerName=CONTROLLER`. That's why local names must not match corporate usernames.

Options if a single listener is ever required:

| Option | How | Trade-off |
|---|---|---|
| Naming convention | Local accounts must start with `local-`. OPA never looks `local-*` up in Keycloak and never looks other names up in `local_accounts` | No code, but relies on the corp IdP never issuing a `local-*` username, which we don't control |
| Mechanism in the principal (extra patch) | Extend the patched plugin to send the SASL mechanism to OPA, and select the identity source by mechanism. Described in [kafka/opa-plugin/README.md](../kafka/opa-plugin/README.md#optional-patch-not-implemented-sasl-mechanism-in-the-principal) | Watertight, and also fixes the controller-forwarding gap. But it's more fork code, and the patched principal builder becomes mandatory |
| `token-claims` mode only | Only OAUTHBEARER principals carry `claims`. Treat "claims present" as OIDC and "absent" as local | Works only with the patched plugin in `token-claims` mode. In `keycloak-api` mode there's still nothing to tell them apart |

**Decision:** keep separate listeners. It's the only option that is both watertight and needs no extra code.

## UIs

All UIs connect to Kafka with a single privileged backend identity (`kafka-ui-backend`, or SCRAM `klaw`). **For UI users, the UI's own RBAC is the enforcement point. OPA only sees the backend account.** No reviewed OSS UI can pass the end user's token through to Kafka. Details are in [ui-comparison.md](ui-comparison.md).

- **AKHQ:** OPA computes the roles. AKHQ's REST claim provider posts `{username, groups}` to `POST /v0/data/akhq/claims`, and [opa/policy/akhq/claims.rego](../opa/policy/akhq/claims.rego) returns regexes such as `^ABC\.(A1000|A2000)\..*`. One policy covers both Kafka and the UI.
- **Kafbat:** static RBAC. A role matches if *any* subject matches, so tenant AND level can't be expressed from two separate groups. The deployed config isolates tenants but not levels.
- **Klaw:** request and approval workflows. Users, teams and tenants live in Klaw's database, and Keycloak groups are not mapped.

## Known limitations

- Every listener is plaintext and the secrets are for development only.
- Single broker and single controller.
- AKHQ caches claims for 600s and embeds them in the session, so group changes need a re-login.
- Klaw can't use OAUTHBEARER for its cluster connection, so it uses a local SCRAM account. Klaw has no SSO auto-provisioning or group mapping, needs usernames of 6+ characters (we use email), and has a broken redirect after login when started at `/login`. See [ui/klaw/README.md](../ui/klaw/README.md#known-limitations).
