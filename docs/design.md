# Design

## Goals

- Topic-level security for a multi-tenant Kafka 4.2 cluster. OPA makes the decision, driven by corporate Keycloak groups (`/TENANT/<T>`, `/SEC/A<nnnn>`).
- Topics are named `<tenant>.<sec_level>.<name>`. An account belongs to exactly one tenant and may hold several levels.
- No custom services. The only code is policy, config, and one small patch to the upstream OPA plugin.
- The corporate Keycloak is not ours. We may only request clients, mappers and group memberships.
- Programmatic local accounts that don't exist in the IdP.

## Architecture

```
 browser ──OIDC──► Keycloak (corp)  ◄─────────── mode A: http.send, read-only client
    │                    │ JWKS
 Kafbat / AKHQ / Klaw    ▼
    │ backend account   Kafka 4.2 ── OpaAuthorizer ──► OPA ── data.local_accounts (git)
    ▼                    ▲    ▲                         ▲
 kafka:9092 (OIDC) ──────┘    └── kafka:9094 (LOCAL, SCRAM)    AKHQ REST claim provider
```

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

Details of the patch, in [kafka/opa-plugin/patches/0001-forward-jwt-claims.patch](../kafka/opa-plugin/patches/0001-forward-jwt-claims.patch):
- `ClaimsKafkaPrincipal` includes the claims in `equals`/`hashCode`, so the decision cache separates sessions that have different groups.
- `ClaimsPrincipalBuilder` also implements `KafkaPrincipalSerde`, so claims survive requests forwarded to the KRaft controller, such as CreateTopics.
- `OpaAuthorizer` no longer copies the principal into a plain `KafkaPrincipal`, and it emits `claims`.
- The plugin is pinned to upstream commit `977e4ad` and built against Kafka 4.2.1 and Jackson 2.21.2. Upstream builds against 4.0.0 and Jackson 2.16, which fails at runtime on 4.2.

## Local accounts

SCRAM credentials are created at storage format time or with `kafka-configs`. Their entitlements live in `opa/data/local_accounts/data.json`, reviewed in git. They are only valid on the LOCAL listener, so a local name can't borrow an OIDC identity. Requests forwarded to the controller lose the listener name, so local names take precedence there and must never match a corporate username.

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
