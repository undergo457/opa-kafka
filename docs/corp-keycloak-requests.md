# Requests for the corporate IAM team: Kafka / OPA access via OIDC

We are integrating a Kafka cluster (topic-level authorization by OPA) with corporate Keycloak for user and service identity. This lists what we need provisioned in the corporate realm. Dev values in brackets are what our local stand-in uses; replace with the real hostnames/secrets from your vault.

## 1. Realm

| Item | Requirement |
|---|---|
| Realm | One realm for Kafka tooling (dev stand-in uses `corp`). Issuer must be stable and reachable from both browsers and containers. |
| Access token lifetime | 300 seconds (5 min) for all clients below. |
| Login | Password grant is **not** required. Direct access grants stay disabled. |

## 2. Clients

| clientId | Access type | Flows | Redirect URIs | Purpose |
|---|---|---|---|---|
| `svc-<tenant>-<sec>` (one per service identity, e.g. `svc-abc-a1000`) | Confidential | `client_credentials` only (service account enabled, standard flow off) | n/a | Application/ETL identities that connect to Kafka with OAUTHBEARER |
| `kafka-ui-backend` | Confidential | `client_credentials` only | n/a | Kafka UI backends (Kafbat, AKHQ) acting as platform admin for cluster listing |
| `kafbat-ui` | Confidential | Authorization code | `<kafbat-url>/*` [dev: `http://localhost:8281/*`] | Browser login to Kafbat UI |
| `akhq` | Confidential | Authorization code | `<akhq-url>/*` [dev: `http://localhost:8282/*`] | Browser login to AKHQ |
| `klaw` | Confidential | Authorization code | `<klaw-url>/*` [dev: `http://localhost:8283/*`] | Browser login to Klaw (governance portal). Needs `preferred_username`, `email`, `name`; Klaw does not read groups, users/teams are kept in Klaw |
| `kafka-opa-reader` | Confidential | `client_credentials` only | n/a | **Only if OPA uses `IDENTITY_MODE=keycloak-api`** (see section 5) |

Client secrets: please generate and deliver via the vault; do not email them. Use `client-secret` authenticator.

## 3. Client scopes and mappers

Every client must receive the claims below. Create two reusable client scopes and attach them as **default** scopes to the clients above.

| Scope / mapper | Type | Configuration | Token |
|---|---|---|---|
| `profile` → `preferred_username` | User property `username` | claim name `preferred_username` | access token (required) |
| `groups` (scope `kafka-groups`) | Group membership mapper | claim `groups`, **full path = on**, multivalued = on, string | access, ID and userinfo |
| `kafka-audience` (scope `kafka-audience`) | Audience mapper | included custom audience `kafka` | access token only |

Requirements for the `kafka-audience` scope:
- Attach to the `svc-*`, `kafka-ui-backend` and `kafka-opa-reader` clients.
- The audience value `kafka` must appear in `aud` of the access token.

Kafka validates `preferred_username` as the principal name (`sasl.oauthbearer.sub.claim.name=preferred_username`). Service accounts therefore appear as `service-account-<clientId>`, so the default service-account username must not be renamed.

## 4. Groups and users

Groups are the source of tenant and security-level authorization. Use this convention exactly, because OPA policy parses the full path:

| Top-level group | Child groups | Meaning |
|---|---|---|
| `/TENANT/<TENANT>` | e.g. `/TENANT/ABC`, `/TENANT/XYZ` | Tenant the identity belongs to. Exactly one per regular identity. |
| `/SEC/<A####>` | e.g. `/SEC/A1000`, `/SEC/A2000` | Security levels (4-digit code, prefix `A`). Zero or more. |
| `/ROLE/<ROLE>` | e.g. `/ROLE/TENANT_ADMIN`, `/ROLE/PLATFORM_ADMIN` | Optional roles. |

- Users and service accounts are members of the groups above by **full path**. Please do not use realm roles or client roles for tenant/sec mapping.
- Service-account users (`service-account-<clientId>`) must be assignable to groups like regular users.
- Group names are case-sensitive and must match the pattern above.

## 5. Read-only reader client (only for `IDENTITY_MODE=keycloak-api`)

This is needed only if OPA looks up group memberships through the Keycloak Admin API. If we use the token-claims mode, this client is **not** needed.

| Item | Requirement |
|---|---|
| Client | `kafka-opa-reader`, confidential, `client_credentials` only |
| Service-account roles | `realm-management`: `view-users` and `query-groups` only |
| Explicitly not wanted | `manage-users`, `manage-realm`, any write role, password grant |

Please confirm the client cannot create or modify users (a POST to `/admin/realms/<realm>/users` with its token must return 403).

## 6. Questions for IAM

1. Is a dedicated realm acceptable, or should we use an existing one with the groups above under a sub-tree?
2. Can `groups` be emitted with full path, and can the audience mapper be configured per client?
3. Are service accounts allowed to be members of groups, as described in section 4?
4. Which hostnames will the UIs use for redirect URIs and web origins?
