# Kafbat UI vs AKHQ

A head-to-head of the two open-source Kafka UIs deployed in this environment. It covers how each enforces the tenant × security-level model, what we measured, and their general feature sets. The broader market survey is in [ui-comparison.md](ui-comparison.md), and the configuration details are in [ui/NOTES.md](../ui/NOTES.md).

Versions: **Kafbat UI v1.5.0** (2026-04-20) and **AKHQ 0.28.0** (2026-08-06), both Apache-2.0, against Kafka 4.2.1.

## Verdict

| | Kafbat UI | AKHQ |
|---|---|---|
| Enforces tenant **and** level | ❌ Tenant only | ✅ Exact |
| Policy source | Static `roles.yml` in the UI | OPA, the same policy repo as the broker |
| Tenant admins can create topics | ❌ Not expressible | ✅ Within their tenant and levels |
| Viewing and ops features | Broader: CEL filters, masking, audit, metrics, MCP | Solid core, fewer extras |
| Recommended for this model | Only with corp-side combined groups | **Yes** |

**Choose AKHQ** when the UI must follow the tenant × level rules. Its roles are computed per login by OPA, so Kafka and the UI share one policy.

**Choose Kafbat** when tenant-level isolation is enough, or the corp IdP can issue combined groups such as `/SCOPE/ABC.A1000`. Also when you need its extra features: data masking, CEL search, audit to a topic, and metrics.

## How each one decides access

Both UIs connect to Kafka as one privileged backend account (`kafka-ui-backend`, `PLATFORM_ADMIN`). OPA on the broker sees only that account, so **the UI's own RBAC is the only control for UI users**.

```mermaid
flowchart LR
  subgraph A["AKHQ"]
    a1["Login via Keycloak<br>groups claim"] --> a2["REST claim provider<br>POST /v0/data/akhq/claims"]
    a2 --> a3["OPA akhq.claims<br>tenant AND levels"]
    a3 --> a4["Roles + regex patterns<br>^ABC\.(A1000|A2000)\..*"]
  end
  subgraph K["Kafbat UI"]
    k1["Login via Keycloak<br>groups claim"] --> k2["roles.yml<br>subject: /TENANT/ABC"]
    k2 --> k3["ANY subject matches<br>roles are unioned"]
    k3 --> k4["Static regex<br>ABC\..*"]
  end
  a4 --> kb[("Kafka<br>as kafka-ui-backend")]
  k4 --> kb
```

| | Kafbat UI | AKHQ |
|---|---|---|
| Group → permission mapping | `roles-field: groups` → role `subjects` (`provider: oauth`, `type: role`) | OIDC `groups-field: groups`, then roles and patterns returned by an external REST endpoint |
| Combining conditions | A role matches if **any** subject matches. Roles are unioned, with no deny. `Permission.value` is a static regex with no claim templating (checked in the v1.5.0 source) | Arbitrary. OPA computes the regex from all of the user's groups |
| External / dynamic authz | ❌ None | ✅ REST claim provider. A Groovy `ClaimProvider` is the alternative |
| Our config | One role per tenant (`ABC\..*`, `XYZ\..*`) plus `platform-admin` | [opa/policy/akhq/claims.rego](../opa/policy/akhq/claims.rego), with 4 roles defined in `application.yml` |
| Group-change latency | On next login (session) | Claims cached 600s and stored in the session JWT, so a re-login is needed |
| Must-set settings | `custom-params.type: oauth`. With `keycloak`, no roles are applied | `default-group: no-roles` (the image default `admin` gives everyone full access). A JWT signing secret ≥32 chars, otherwise the API isn't restricted |
| Startup dependency | Needs Keycloak reachable at boot (OIDC discovery) | Same |

## Measured results (this environment)

From `scripts/ui-check.sh`: scripted Keycloak logins, then the same backend APIs the frontends call, including direct calls for topics that aren't listed.

| User (groups) | Expected | Kafbat UI | AKHQ |
|---|---|---|---|
| alice (ABC, A1000) | `ABC.A1000.*` only | ⚠️ Lists, reads and **produces to `ABC.A2000.*` and `ABC.A3000.*`**. XYZ is denied | ✅ `ABC.A1000.orders` only. Others return 403 on direct API calls |
| bob (ABC, A1000+A2000, tenant admin) | A1000+A2000, create in those | ⚠️ All of ABC, **no create** | ✅ Both levels. Creates `ABC.A1000.*`, denied in XYZ |
| carol (XYZ, A1000) | `XYZ.A1000.*` | ✅ (XYZ has one level) | ✅ |
| admin (platform) | Everything | ✅ | ✅ |

Gaps found:
- **Kafbat:** levels aren't enforced, in the UI or the API. Tenant admins get no create rights.
- **AKHQ:** `GET /api/{cluster}/topic/{topic}/groups` returns consumer-group names for a topic the user can't see. The names stay inside the user's own tenant prefix, so this is a cross-level metadata leak, not a cross-tenant one.
- **Both:** Kafka-side audit and OPA decision logs show `service-account-kafka-ui-backend`, not the UI user. Kafbat can write its own audit log to a topic; AKHQ has audit events, but their detail is unverified.

## Feature comparison

Legend: ✅ yes · ⚠️ partial · ❌ no · ❓ unverified.

| Area | Kafbat UI | AKHQ |
|---|---|---|
| Message browsing (offset/time seek, live tail) | ✅ Live view | ✅ (seek and tail ❓ details) |
| Search / filter | ✅ CEL expressions | ✅ Text and key/value filters (❓ JSON-path) |
| Serdes | ✅ Avro, Protobuf, JSON Schema, plus SerDe plugins (AWS Glue, Smile) | ✅ Avro, Protobuf, JSON Schema |
| Schema Registry | ✅ Confluent-compatible. Glue via plugin | ✅ Confluent-compatible (❓ Apicurio, Glue) |
| Produce messages | ✅ | ✅ |
| Consumer groups: lag, offset reset | ✅ | ✅ |
| Topic create / config / partitions | ✅ | ✅ |
| ACL view/edit | ✅ | ✅ (not used here, since authz is OPA) |
| Kafka Connect / ksqlDB | ✅ / ✅ | ✅ / ✅ |
| Multi-cluster | ✅ | ✅ |
| Metrics / dashboards | ✅ JMX/Prometheus metrics | ⚠️ Basic |
| Data masking | ✅ MASK / REMOVE / REPLACE per field | ❌ |
| Audit log | ✅ Per cluster, to a topic and/or console | ⚠️ Audit events (0.28.0 added more) ❓ sink |
| Extras | MCP server, Swagger UI, dynamic config editing in the UI | Micronaut-based, small config surface |
| Kafka 4.2 / KRaft | ✅ Works here | ✅ Works here |
| Footprint | One JVM container, no DB, ~512 MB+ RAM | One JVM container, no DB |
| Config | Spring YAML / env | Micronaut YAML / env |
| Project | Maintained fork of Provectus kafka-ui | Long-running independent project |

## Closing Kafbat's gap

Kafbat's RBAC can only express tenant × level if a single token value already encodes both:

- **Corp-side combined groups:** e.g. `/SCOPE/ABC.A1000`, with one Kafbat role per combination (`^ABC\.A1000\..*`). It needs the corp IdP to maintain the cross-product of groups.
- **Per-user subjects:** `type: user` subjects listed per person. It doesn't scale, and it duplicates Keycloak.
- **Generated `roles.yml`:** combinations rendered from Keycloak. That's a sync job, which this project avoids.

None of these is needed with AKHQ.

## Sources

- Kafbat v1.5.0 source: [`Role`, `Subject`, `Permission`](https://github.com/kafbat/kafka-ui/tree/v1.5.0/api/src/main/java/io/kafbat/ui/model/rbac) and [`AccessControlService`](https://github.com/kafbat/kafka-ui/tree/v1.5.0/api/src/main/java/io/kafbat/ui/service/rbac). Docs: [RBAC](https://ui.docs.kafbat.io/configuration/rbac-role-based-access-control), [OAuth2](https://ui.docs.kafbat.io/configuration/authentication/oauth2). Issue [#829](https://github.com/kafbat/kafka-ui/issues/829)
- AKHQ 0.28.0 source: [`models/security`, `security/claim`](https://github.com/tchiotludo/akhq/tree/0.28.0/src/main/java/org/akhq). Docs: [OIDC](https://akhq.io/docs/configuration/authentifications/oidc.html), [groups](https://akhq.io/docs/configuration/authentifications/groups.html), [external / REST claims](https://akhq.io/docs/configuration/authentifications/external.html). [Releases](https://github.com/tchiotludo/akhq/releases)
- Measurements: [scripts/ui-check.sh](../scripts/ui-check.sh), run 2026-10-27
