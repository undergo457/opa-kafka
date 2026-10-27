# Kafka + OPA multi-tenant topic security

Local environment for Kafka 4.2 where topic access is decided by OPA from corporate Keycloak groups, plus a set of Kafka web UIs behind the same Keycloak.

- Topics: `<TENANT>.<SEC_LEVEL>.<name>`, e.g. `ABC.A1000.orders` (`SEC_LEVEL` = `A` + 4 digits).
- Keycloak groups: `/TENANT/<T>` (exactly one per account), `/SEC/A<nnnn>` (any number), `/ROLE/TENANT_ADMIN`, `/ROLE/PLATFORM_ADMIN`.
- Access rule: tenant matches **and** the level is one of the account's `/SEC` groups → produce, consume, describe. Creating, deleting or altering a topic also needs `TENANT_ADMIN`. Consumer groups and transactional IDs must start with `<TENANT>.`.
- Keycloak stands in for a corporate IdP we don't control. [docs/corp-keycloak-requests.md](docs/corp-keycloak-requests.md) lists what we'd ask that team for.

See [docs/design.md](docs/design.md) for the architecture and [docs/ui-comparison.md](docs/ui-comparison.md) for the UI review ([Kafbat vs AKHQ](docs/kafbat-vs-akhq.md) head-to-head).

## Components

| Service | URL | Purpose |
|---|---|---|
| Keycloak 26.4 | http://keycloak.localhost:8180 (admin `kcadmin`/`kcadmin`) | Corp IdP stand-in, realm `corp` |
| OPA 1.21 | http://localhost:8181 (decision endpoints only) | Kafka authorizer + AKHQ claim provider |
| Kafka 4.2.1 (KRaft) | `kafka:9092` OIDC, `kafka:9094` local SCRAM | OPA authorizer (built from source + [patch](kafka/opa-plugin/README.md)) |
| Kafbat UI 1.5.0 | http://localhost:8281 | OIDC + static RBAC |
| AKHQ 0.28.0 | http://localhost:8282 | OIDC + roles computed by OPA |
| Klaw 2.10.6 | http://localhost:8283 | Governance portal, OIDC login |

## Quick start

```bash
docker compose up -d --build        # Keycloak: http://keycloak.localhost:8180 (*.localhost needs no /etc/hosts)
docker compose run --rm toolbox                       # end-to-end authorization checks (~2 min)
```

UI logins (password = username): `alice` (ABC, A1000), `bob` (ABC, A1000+A2000, tenant admin), `carol` (XYZ, A1000), `admin` (platform admin). Klaw needs a one-time setup: [ui/klaw/README.md](ui/klaw/README.md).

## Identity modes

The OPA Kafka plugin sends OPA only the principal *name*, so OPA has to get an OIDC user's groups another way. Both options are implemented. Pick one with `IDENTITY_MODE` in `.env`:

| `IDENTITY_MODE` | How OPA gets groups | Needs from corp IdP |
|---|---|---|
| `keycloak-api` (default) | OPA calls the Keycloak Admin API (`http.send`, cached 30s) | A read-only client `kafka-opa-reader` (`view-users`) |
| `token-claims` | Patched plugin forwards the JWT `groups` claim in the OPA input | Nothing extra: a `groups` claim in the tokens |

```bash
IDENTITY_MODE=token-claims docker compose up -d opa kafka
```

## Accounts

**OIDC (corporate)**: Keycloak clients that use `client_credentials` connect to `kafka:9092` with SASL/OAUTHBEARER. Their principal is `preferred_username` (`service-account-<clientId>`). Example: [kafka/clients/svc-abc-a1000.properties](kafka/clients/svc-abc-a1000.properties).

**Local (programmatic, not in the IdP)**: SCRAM-SHA-512 on `kafka:9094`. Entitlements live in [opa/data/local_accounts/data.json](opa/data/local_accounts/data.json) and are reviewed in git. To add one:

```bash
# 1. credential
docker compose exec kafka /opt/kafka/bin/kafka-configs.sh --bootstrap-server kafka:9091 \
  --command-config /opt/kafka/config/clients/admin.properties \
  --alter --entity-type users --entity-name local-abc-new \
  --add-config 'SCRAM-SHA-512=[password=change-me]'
# 2. entitlement: add "local-abc-new": {"tenant": "ABC", "sec_levels": ["A1000"], "roles": []}
#    to opa/data/local_accounts/data.json, then:
docker compose restart opa
```

Local accounts work only on the LOCAL listener, and OIDC identities only on the OIDC listener. Local account names must not match corporate usernames, because requests forwarded to the KRaft controller lose the listener name and the local name wins. The two can't share one port, because OPA isn't told which login method was used. See [why separate listeners](docs/design.md#why-separate-listeners-for-oidc-and-local-accounts).

## Tests

```bash
docker run --rm -v $PWD/opa:/w openpolicyagent/opa:1.21.0 test /w/policy /w/data -v   # policy unit tests
docker compose run --rm toolbox                                                      # Kafka e2e (both modes)
scripts/ui-check.sh                                                                  # UI per-user checks
```

## Layout

```
docker-compose.yml  .env
kafka/      Dockerfile (builds opa-kafka-plugin + patch), server.properties, start.sh, client configs
            opa-plugin/README.md: what the plugin patch changes and why
keycloak/   realm-corp.json
opa/        policy/{identity,kafka/authz,akhq/claims,system/authz}.rego + tests, data/local_accounts
ui/         akhq/, kafbat/, klaw/, NOTES.md
scripts/    e2e.sh, ui-check.sh
docs/       design.md, contracts.md, ui-comparison.md, kafbat-vs-akhq.md, corp-keycloak-requests.md
```

Dev-only secrets are in `.env` and the realm file. Every listener is plaintext; add TLS before using this anywhere else.
