# Interface contracts

Shared names, ports and data shapes. Every component must match these. Values come from `.env` where noted.

## Network (compose service names)
| Service | Address | Notes |
|---|---|---|
| keycloak | `http://keycloak.localhost:8180` (host :8180) | realm `corp`, issuer `http://keycloak.localhost:8180/realms/corp`; mgmt/health on :9000 |
| opa | `http://opa:8181` (host :8181) | |
| kafka | `kafka:9091` INTERNAL, `kafka:9092` OIDC, `kafka:9093` CONTROLLER, `kafka:9094` LOCAL | single combined KRaft node, node.id=1 |
| kafbat-ui | host :8281 → 8080 | |
| akhq | host :8282 → 8080 | |
| klaw-core | host :8283 → 9097 | Klaw UI, Keycloak SSO (client `klaw`) |
| klaw-cluster-api | `http://klaw-cluster-api:9343` (internal) | Klaw backend; connects to `kafka:9094` |

Browser and containers both use `http://keycloak.localhost:8180` (browsers resolve `*.localhost` to 127.0.0.1; containers via the compose network alias).

## Kafka listeners
| Listener name | Port | Protocol | Mechanism | Who |
|---|---|---|---|---|
| CONTROLLER | 9093 | PLAINTEXT | – | KRaft controller |
| INTERNAL | 9091 | SASL_PLAINTEXT | SCRAM-SHA-512 | `admin` (super user), init job, healthcheck; inter-broker |
| OIDC | 9092 | SASL_PLAINTEXT | OAUTHBEARER (Keycloak JWKS) | OIDC service accounts, UI backends |
| LOCAL | 9094 | SASL_PLAINTEXT | SCRAM-SHA-512 | local programmatic accounts |

- OIDC principal name = `preferred_username` claim (`sasl.oauthbearer.sub.claim.name`). Keycloak service accounts → `service-account-<clientId>`.
- Expected audience: `kafka`. JWKS: `http://keycloak.localhost:8180/realms/corp/protocol/openid-connect/certs`. Token endpoint: `http://keycloak.localhost:8180/realms/corp/protocol/openid-connect/token`.
- `super.users=User:admin`.
- `IDENTITY_MODE=token-claims` → `principal.builder.class=org.openpolicyagent.kafka.ClaimsPrincipalBuilder` (from patched plugin). `keycloak-api` → default builder.
- Client property files in image at `/opt/kafka/config/clients/`: `admin.properties` (INTERNAL), `svc-abc-a1000.properties`, `svc-xyz-a1000.properties` (OIDC), `local-abc-batch.properties`, `local-xyz-etl.properties` (LOCAL). Each includes its bootstrap via `--bootstrap-server` on the CLI, not in the file.

## SCRAM credentials (bootstrapped at storage format)
| User | Password |
|---|---|
| admin | admin-secret |
| local-abc-batch | local-abc-batch-secret |
| local-xyz-etl | local-xyz-etl-secret |
| klaw | klaw-secret |

## Keycloak realm `corp`
Groups: `/TENANT/ABC`, `/TENANT/XYZ`, `/SEC/A1000`, `/SEC/A2000`, `/SEC/A3000`, `/ROLE/TENANT_ADMIN`, `/ROLE/PLATFORM_ADMIN`.

Users (password = username, e.g. `alice`/`alice`):
| User | Groups |
|---|---|
| alice | /TENANT/ABC, /SEC/A1000 |
| bob | /TENANT/ABC, /SEC/A1000, /SEC/A2000, /ROLE/TENANT_ADMIN |
| carol | /TENANT/XYZ, /SEC/A1000 |
| admin | /ROLE/PLATFORM_ADMIN |

Clients:
| clientId | Type | Secret | Service account groups / roles |
|---|---|---|---|
| kafbat-ui | confidential, auth code, redirect `http://localhost:8281/*` | kafbat-secret | – |
| akhq | confidential, auth code, redirect `http://localhost:8282/*` | akhq-secret | – |
| klaw | confidential, auth code, redirect `http://localhost:8283/*` (callback `/login/oauth2/code/keycloak`) | klaw-secret | – |
| svc-abc-a1000 | confidential, client_credentials only | svc-abc-a1000-secret | /TENANT/ABC, /SEC/A1000 |
| svc-xyz-a1000 | confidential, client_credentials only | svc-xyz-a1000-secret | /TENANT/XYZ, /SEC/A1000 |
| kafka-ui-backend | confidential, client_credentials only | kafka-ui-backend-secret | /ROLE/PLATFORM_ADMIN |
| kafka-opa-reader | confidential, client_credentials only | kafka-opa-reader-secret | realm-management `view-users` + `query-groups` only |

Token claims (all clients): `preferred_username`, `groups` (full path, e.g. `/TENANT/ABC`, multivalued). Service-account clients and UI backend: audience `kafka`.

## OPA
- Kafka authorizer URL: `http://opa:8181/v1/data/kafka/authz/allow` (boolean).
- AKHQ claim provider: `POST http://opa:8181/v0/data/akhq/claims` (raw AKHQ request body as input; returns AKHQ response directly).
- Local accounts data: `opa/data/local_accounts/data.json` → `data.local_accounts`:
  ```json
  { "local-abc-batch": {"tenant": "ABC", "sec_levels": ["A1000", "A2000"], "roles": []},
    "local-xyz-etl":   {"tenant": "XYZ", "sec_levels": ["A1000"], "roles": []},
    "klaw":            {"tenant": null, "sec_levels": [], "roles": ["PLATFORM_ADMIN"]} }
  ```
- OPA env: `IDENTITY_MODE`, `KEYCLOAK_URL`, `KEYCLOAK_REALM`, `OPA_READER_CLIENT_ID`, `OPA_READER_CLIENT_SECRET` (via `opa.runtime().env`).

### Authorizer input (opa-kafka-plugin)
```json
{"input": {
  "action": {"operation": "WRITE", "resourcePattern": {"resourceType": "TOPIC", "name": "ABC.A1000.orders", "patternType": "LITERAL"}, "logIfAllowed": true, "logIfDenied": true, "resourceReferenceCount": 1},
  "requestContext": {
    "listenerName": "OIDC", "securityProtocol": "SASL_PLAINTEXT", "clientAddress": "/172.18.0.5",
    "principal": {"principalType": "User", "name": "service-account-svc-abc-a1000",
                  "claims": {"groups": ["/TENANT/ABC", "/SEC/A1000"]}}
  }}}
```
- `operation`: Kafka `AclOperation` enum names: `READ, WRITE, CREATE, DELETE, ALTER, DESCRIBE, CLUSTER_ACTION, DESCRIBE_CONFIGS, ALTER_CONFIGS, IDEMPOTENT_WRITE, CREATE_TOKENS, DESCRIBE_TOKENS`.
- `resourceType`: `TOPIC, GROUP, CLUSTER, TRANSACTIONAL_ID, DELEGATION_TOKEN, USER`.
- `principal.claims` exists **only** with the patched plugin + `ClaimsPrincipalBuilder` on the OIDC listener.

### Normalised identity
`identity.rego` produces `{"tenant": "ABC", "sec_levels": ["A1000"], "roles": ["TENANT_ADMIN"]}` from groups `/TENANT/<T>`, `/SEC/<A####>`, `/ROLE/<R>`; exactly one tenant unless `PLATFORM_ADMIN`.

## Demo topics (created by `kafka-init` as admin)
`ABC.A1000.orders`, `ABC.A2000.payments`, `ABC.A3000.audit`, `XYZ.A1000.orders`.
