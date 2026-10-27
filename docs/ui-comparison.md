# Kafka web UI comparison for the tenant x sec-level model

Research date: 2026-10-27. Sources are fetched documentation/GitHub pages; vendor comparison pages (Conduktor's "vs" pages) are marketing and flagged as such. Anything not confirmed is marked **unverified**. Version numbers are the "latest release" shown by the GitHub API on the research date.

Our model: topics `<tenant>.<sec_level>.<name>`; a user sees a topic only if their tenant (`/TENANT/ABC`) AND one of their sec levels (`/SEC/A1000`) match. Keycloak is not under our control, so groups arrive as flat claims.

## 1. Summary and recommendation

- **Caveat that matters most:** almost every UI talks to Kafka with ONE backend account (usually a superuser or broad reader). OPA on the broker therefore protects direct Kafka clients only. For UI users, the **UI's own RBAC is the enforcement point**. A UI RBAC bug or misconfiguration bypasses OPA. Only Redpanda Console (enterprise, `impersonateUser`) and possibly Lenses/Conduktor (unverified) can forward the end user's identity to the broker.
- **No UI evaluates "tenant AND level" natively.** All of them match one role/group to one regex. The usable pattern is to turn each (tenant, level) combination into a regex like `^abc\.a1000\..*` and grant it to users who hold BOTH groups. That is a cross-product of the two group sets, and it must be computed outside the UI's static config.
- **Best fit, free: AKHQ.** OIDC is free, and it has a REST "claim provider" (`akhq.security.rest`) that POSTs the username and groups at each login and expects back `{group: [{role, patterns, clusters}]}`. A small shim service (can call OPA, or compute `^(abc)\.(a1000|a2000)\..*` from the groups itself) gives true dynamic tenant x level patterns with no config regeneration. Caveat: dynamic response is cached (default 600 s).
- **Best fit, free, static: Kafbat UI.** OIDC and RBAC are free (Apache-2.0), with topic/consumer/schema/connect regexes and fine-grained actions. Roles are static YAML, and the docs show no AND of subjects. Generate one role per (tenant, level) with subjects = either group and a regex, accepting that "any matching subject" may mean OR rather than AND (**unverified**). Safer: subjects bind to a single role-claim value that the IdP/gateway composes (e.g. `ABC_A1000`), or generate users explicitly with `provider: oauth, type: user`.
- **Free tier worth testing: Conduktor Console Community** (50 users, 3 clusters). The pricing page lists SSO/LDAP in Community, but vendor pages conflict on RBAC and OIDC tiers (group-level RBAC listed under paid). Prefix/wildcard topic patterns exist. Closed source.
- **Paid-only for what we need:** Redpanda Console (OIDC and RBAC both need an enterprise licence; but it has impersonation), Kpow (RBAC, masking, audit are Enterprise; SSO "coming soon" in Community), Lenses (RBAC/SSO tier **unverified**, Community is 2 users / 2 clusters).
- **Drop/flag:** Kafdrop (no built-in auth at all), Kouncil (GitHub repo is archived and read-only), Klaw (governance workflow portal, not a data browser; v2.10.6, 2026-09-16; deployed here but no SSO auto-provisioning or group mapping, see [its limitations](../ui/klaw/README.md#known-limitations)).

For the two deployed UIs side by side (measured results, enforcement mechanics, features), see [kafbat-vs-akhq.md](kafbat-vs-akhq.md).

Ranking for this project: 1) AKHQ (dynamic), 2) Kafbat UI (static, generated config), 3) Conduktor Community (evaluate), 4) paid options only if identity passthrough is required (Redpanda Console).

## 2. Security comparison matrix

Legend: ✅ yes, ⚠️ partial, ❌ no, 💲 paid only, ❓ unverified.

| Feature | Kafbat UI | AKHQ | Redpanda Console | Conduktor Console | Kpow | Kafdrop | Lenses | Klaw | Kouncil |
|---|---|---|---|---|---|---|---|---|---|
| OIDC / Keycloak SSO | ✅ generic `oauth` (+Google/GitHub/Cognito) | ✅ (Micronaut OIDC, free) | 💲 enterprise licence | ⚠️ Community lists SSO/LDAP (vendor pages conflict) | 💲 (Community: "coming soon"); OIDC listed Enterprise | ❌ none (reverse proxy only) | ❓ | ⚠️ OAuth2 / AD | ❓ (archived) |
| RBAC available free | ✅ | ✅ | ❌ 💲 | ⚠️ resource-scoped RBAC in Community per vendor; group-level RBAC 💲 | 💲 | ❌ | ❓ | ✅ (own model) | ❓ |
| Topic scoping: regex / prefix | ✅ regex (`value`, `regex:true`) | ✅ regex `patterns` + `clusters` | ❌ 3 fixed roles (Viewer/Editor/Admin), no topic scoping documented | ✅ literal, `*`, prefix `x-*` | ⚠️ ❓ (domain-scoped actions CLUSTER/SCHEMA/CONNECT/KSQLDB; topic granularity unverified) | ❌ | ✅ wildcard prefix `red*`, allow/deny | ⚠️ team/prefix based requests | ❓ |
| Consumer group / schema / connect scoping | ✅ all | ✅ CONSUMER_GROUP, SCHEMA, CONNECTOR | ❌ | ✅ groups, subjects, connectors | ❓ | ❌ | ✅ (resources) | ⚠️ | ❓ |
| Per-action (view msgs, produce, create/delete/config) | ✅ `messages_read/produce/delete`, `edit`, `delete`, `reset_offsets` ... | ✅ TOPIC_DATA READ/CREATE/DELETE, ALTER_CONFIG ... | ⚠️ coarse by role | ✅ Consume, Produce, Create, Delete, Empty, ... | ✅ per-action grants (default deny) | ❌ | ✅ | ⚠️ 35+ permissions | ❓ |
| Role mapping from IdP groups/claims | ✅ `roles-field` claim -> subject `type: role`/`group` | ✅ `groups-field` JSON-array claim; `use-oidc-claim` option | ✅ `groupBindings` on `groupClaimPath` (exact match) 💲 | ✅ "map external groups" (mechanism **unverified**) | ❓ | ❌ | ❓ | AD roles | ❓ |
| AND of conditions (tenant AND level) | ❌ not documented; use generated cross-product roles | ❌ natively; ✅ via REST/Groovy claim provider computing patterns | ❌ | ❌ (groups union permissions) | ❌ | ❌ | ❌ (groups union; deny policies could subtract) | ❌ | ❓ |
| External / dynamic authz hook (REST, OPA) | ❌ static YAML (no external role API found) | ✅ REST claim provider, Groovy `ClaimProvider`, header-auth; no native OPA (shim) | ❌ | ⚠️ API/CLI/Terraform manage RBAC (config-as-code, not a per-request hook) | ❌ ❓ | ❌ | ❌ ❓ (API/IaC) | ❌ | ❓ |
| Identity passthrough to Kafka (impersonation) | ❌ single account per cluster | ❌ single account (UI-side enforcement) | ✅ 💲 `impersonateUser` for Kafka/SR/Admin APIs | ❓ (not found in docs read) | ❓ | ❌ | ❓ | ❌ | ❓ |
| Audit logging | ✅ per cluster, to topic and/or console, level ALL/ALTER_ONLY | ✅ audit events (0.28.0 added new ones); details unverified | 💲 ❓ | 💲 (unlimited on Team) | 💲 | ❌ | ❓ | ✅ request history | ❓ |
| Data masking | ✅ MASK / REMOVE / REPLACE rules per cluster | ❌ ❓ | ❓ | 💲 (listed under paid tiers) | 💲 | ❌ | ❓ | ❌ | ❌ ❓ |
| Licence limits | none (Apache-2.0) | none (Apache-2.0) | OSS core + enterprise licence key for auth | Community: 50 users, 3 clusters | Community: 3 clusters, 10 users | none | Community: 2 clusters, 2 users | none | none |

## 3. Viewing / operations matrix

| Feature | Kafbat UI | AKHQ | Redpanda Console | Conduktor Console | Kpow | Kafdrop | Lenses | Klaw | Kouncil |
|---|---|---|---|---|---|---|---|---|---|
| Message browse (offset/time seek, live tail) | ✅ live view | ✅ (offset/time/live tail; details from docs knowledge, **unverified** this run) | ✅ ad-hoc queries | ✅ | ✅ | ⚠️ browse by partition/offset | ✅ | ❌ | ✅ |
| Search / filter | ✅ CEL | ✅ (text + JSON-path style filters, **unverified**) | ✅ JS filters | ✅ | ✅ (Kpow supports JQ/JS-style, **unverified**) | ⚠️ basic | ✅ SQL | ❌ | ⚠️ |
| Serdes: Avro / Protobuf / JSON Schema | ✅ + custom SerDe plugins (AWS Glue, Smile) | ✅ | ✅ (Protobuf not auto-detected; also JSON, XML, MessagePack, CBOR) | ✅ | ✅ | ✅ JSON, Avro, Protobuf | ✅ | ⚠️ Avro schemas | ⚠️ |
| Schema Registry | ✅ Confluent-compatible; Glue via SerDe | ✅ Confluent, Apicurio-compat, Glue (**unverified**) | ✅ | ✅ | ✅ | ⚠️ | ✅ | ⚠️ | ⚠️ |
| Produce / replay | ✅ produce | ✅ produce | ✅ | ✅ | ✅ (Community too) | ❌ | ✅ | ❌ | ✅ |
| Consumer group lag / offset reset | ✅ | ✅ | ✅ | ✅ | ✅ | ⚠️ view only | ✅ | ❌ | ✅ |
| Topic create / config / partitions | ✅ | ✅ | ✅ | ✅ | ✅ | ⚠️ create only | ✅ | ✅ (via approval workflow) | ✅ |
| ACL management / view | ✅ view/edit | ✅ ACL resource | ✅ ACLs + SCRAM users | ✅ | ✅ | ⚠️ view | ✅ | ✅ (request workflow) | ❌ ❓ |
| Kafka Connect | ✅ | ✅ | ✅ | ✅ | ✅ | ❌ | ✅ | ✅ | ❌ ❓ |
| ksqlDB | ✅ | ✅ | ❌ | ❌ ❓ | ✅ | ❌ | ❌ (own SQL) | ❌ | ❌ |
| Multi-cluster | ✅ | ✅ | ⚠️ one cluster per instance (**unverified**) | ✅ (Community 3) | ✅ (Community 3) | ❌ one per instance | ✅ (Community 2) | ✅ | ✅ |
| Metrics / dashboards | ✅ JMX/Prometheus-style metrics | ⚠️ basic (JMX **unverified**) | ✅ | ✅ monitoring | ✅ strong | ❌ | ✅ | ❌ | ⚠️ |
| KRaft / Kafka 4.x | ❓ not stated in docs read (project active; test it) | ❓ 0.27.0 added KIP-848 group state support; Kafka 4 not stated | "any Kafka v1.0.0+" | "Kafka 2.5+" (Kafka 4 not stated) | ❓ | ❓ (needs Kafka >= 0.11; 4.x untested in notes) | ❓ | ❓ | ❓ |
| Config as code | ✅ YAML/env, dynamic config file | ✅ YAML (Micronaut) | ✅ YAML | ✅ API/CLI/Terraform | ✅ env vars | ✅ env | ✅ | DB driven | ❓ |
| Footprint | JVM; >=512 MB RAM recommended; no DB | JVM (Micronaut); no DB | Go binary, light; no DB | Needs Postgres (**unverified**), multi container | single JVM container; licence key | light JVM | Needs HQ + Agent + Postgres; 5 GB for CE compose | App + DB (**unverified**) | JVM |
| Licence | Apache-2.0 | Apache-2.0 | BSL community + enterprise key (**unverified exact licence**) | Proprietary; free Community tier | Proprietary; free Community licence key | Apache-2.0 | Proprietary; free CE | Apache-2.0 | OSS, repo archived |
| Latest release (GitHub) | v1.5.0 (2026-04-20) | 0.28.0 (2026-08-06) | v3.13.1 (2026-10-22) | n/a public repo; support article shows Console 1.27 (date unverified) | not checked | 4.3.0 (2026-08-31) | not checked | v2.10.6 (2026-09-16) | 1.10 (date unverified); archived |

## 4. Per-UI notes

### Kafbat UI
Maintained fork of Provectus' kafka-ui; Apache-2.0; latest v1.5.0 (2026-04-20). Features: multi-cluster, topic insights, message browser with live view and CEL filters, consumer groups, schema registry (Avro/JSON/Protobuf), Connect, KSQL, ACLs, data masking, audit, MCP server, Swagger UI. Auth: OAuth2 (generic, GitHub, Google, Cognito), LDAP, basic; cloud IAM to brokers. No external DB; dynamic config is stored in a file.
- **How it would enforce tenant x level:** `roles-field` points at the Keycloak claim carrying groups; each role lists `clusters`, `subjects` (`provider: oauth`, `type: role|group`, `value`, `regex: true`) and `permissions` (`resource: topic`, `value: "^abc\\.a1000\\..*"`, `actions`). Generate one role per (tenant, level), plus matching `consumer`/`schema` permissions. Subject matching is documented as "can combine as many subjects as you want"; AND semantics are not documented, so do not rely on two subjects ANDing (**unverified**). Whether permissions from several matching roles union is also **unverified**. A GitHub issue (#829) reports `type: role` OAuth subjects not authorizing on some versions (1.1.0/1.4.11); test on 1.5.0. Group claim paths from Keycloak (`/TENANT/ABC` with leading slash) must match exactly or use regex. Single backend account, no impersonation.
- **Licence/cost:** free, Apache-2.0.
- Sources: https://github.com/kafbat/kafka-ui ; https://ui.docs.kafbat.io/configuration/rbac-role-based-access-control ; https://ui.docs.kafbat.io/llms-full.txt ; https://github.com/kafbat/kafka-ui/issues/829 ; https://api.github.com/repos/kafbat/kafka-ui/releases/latest

### AKHQ
Apache-2.0, Micronaut-based; v0.28.0 (2026-08-06; Micronaut 5, new audit events, custom Connect client); 0.27.0 added KIP-848 group state support. Covers topics, topic data, consumer groups, schema registry, Connect, ksqlDB, ACL, nodes. No DB.
- **How it would enforce tenant x level:** OIDC `groups-field` (must be a JSON array claim) maps token values to AKHQ groups, each group = list of `{role, patterns, clusters}` regex entries. Static mapping only gives OR. For AND, use the **REST claim provider** (`akhq.security.rest.enabled=true`, `rest.url`): per login AKHQ POSTs provider type, provider name, username, groups and expects a JSON object `{groupName: [{role, patterns: [...], clusters: [...]}]}` (cached 600 s, static auth headers possible; `groups` config ignored in this mode). A shim computes `^abc\.(a1000|a2000)\..*` from the user's TENANT and SEC groups (optionally by querying OPA); the shim must return AKHQ's shape, OPA's `{"result":...}` envelope needs unwrapping. A Groovy `ClaimProvider` is an alternative. It fails closed (default-group only). Important: set `micronaut.security.token.jwt.signatures.secret.generator.secret`, otherwise restrictions apply only in the UI and the API does not enforce them. Large group lists can break login (4 KB cookie limit; `useOidcGroupsInToken: true` mitigates). Single backend account; resources TOPIC, TOPIC_DATA, CONSUMER_GROUP, CONNECT_CLUSTER, CONNECTOR, SCHEMA, NODE, ACL, KSQLDB; actions READ, CREATE, UPDATE, DELETE, UPDATE_OFFSET, DELETE_OFFSET, READ_CONFIG, ALTER_CONFIG, DELETE_VERSION, UPDATE_STATE, EXECUTE. Note 0.25.0 changed group management (breaking).
- **Licence/cost:** free, Apache-2.0.
- Sources: https://github.com/tchiotludo/akhq ; https://akhq.io/docs/configuration/authentifications/oidc.html ; https://akhq.io/docs/configuration/authentifications/groups.html ; https://akhq.io/docs/configuration/authentifications/external.html ; https://github.com/tchiotludo/akhq/releases

### Redpanda Console (Community vs Enterprise)
Works with Redpanda or any Kafka (v1.0.0+). Single Go binary/Docker image, no DB. v3.13.1 (2026-10-22). Features: message viewer (JSON, Avro, XML, MessagePack, text, hex; Protobuf/CBOR not auto-detected), consumer group offset edit, topics, ACLs + SCRAM users, Schema Registry, Connect, Transforms.
- **How it would enforce tenant x level:** it cannot scope by topic. Roles are only Viewer/Editor/Admin and are bound to users or OIDC groups (`groupBindings`, v3.7.0+, exact case-sensitive match on `authentication.oidc.groupClaimPath`). Both OIDC login and Console authorization "require an enterprise licence". The route that does fit: with `impersonateUser: true` Console forwards the user's identity, and the broker enforces ACLs/RBAC. For our Kafka that would need a SASL/OAUTHBEARER-capable path where the broker authorizes with OPA. Whether Console can forward a Keycloak OIDC token as OAUTHBEARER to Kafka (vs Redpanda-native auth) is **unverified**; its documented impersonation targets Redpanda users/ACLs.
- **Licence/cost:** Community has no auth gating features; enterprise licence (trial key available, sales-priced) required for OIDC and RBAC. Exact OSS licence text (BSL) **unverified**.
- Sources: https://docs.redpanda.com/current/console/config/security/authorization/ ; https://docs.redpanda.com/current/console/config/security/authentication/ ; https://github.com/redpanda-data/console

### Conduktor Console (Community vs paid)
Commercial closed source, free Community Edition (self-hosted, up to 50 users and 3 clusters, per Conduktor's pricing page, with SSO/LDAP, API, CLI, Terraform). Team Edition $125/seat/month or $1,200/seat/year (vendor page; another page claims $4,000/yr for up to 15 users; conflicting); Enterprise custom. Group-level RBAC, unlimited audit logs, data masking listed on paid tiers. Console release series is 1.x (a support article shows 1.27).
- **How it would enforce tenant x level:** RBAC grants permissions to users or groups on topics (View config, Consume, Produce, Create, Delete, Empty, Add partitions, Manage metadata), consumer groups, subjects, connectors, clusters, with resource patterns as literal, `*` or prefix `abc.a1000.*`. A user inherits the union of all their groups' grants, so model each (tenant, level) as a group with a prefix pattern, and have the IdP-mapped external group list drive membership. External group mapping mechanism and ANDing are **unverified**; grants are managed via UI/API/CLI/Terraform, so a sync job from Keycloak groups is feasible. Whether Community includes RBAC (vs only paid group-level RBAC) conflicts between sources. Impersonation: not found.
- **Licence/cost:** free Community (limits above); paid per seat. Treat all comparison numbers as vendor-authored.
- Sources: https://www.conduktor.io/pricing.md ; https://docs.conduktor.io/guide/conduktor-in-production/admin/set-up-rbac ; https://www.conduktor.io/compare/conduktor-vs-redpanda-console.md ; https://www.conduktor.io/compare/conduktor-vs-kafbat-ui.md ; https://support.conduktor.io/hc/en-gb/articles/28312287806737-Console-1-27-Released

### Kpow (Community vs Enterprise)
Factor House, single JVM Docker container. Community: free licence key (form), 3 clusters, 10 users, no time limit; includes message search/filter/produce, Schema Registry UI (Avro, Protobuf, JSON Schema), topic/connector/ACL management, consumer offset management, REST API; SSO shown as "coming soon". Enterprise (per cluster; 100 users included): RBAC and multi-tenancy, data masking, audit logging, staged approval workflows.
- **How it would enforce tenant x level:** Enterprise-only. Authorization is default-deny, per-action grants scoped by domain (CLUSTER, SCHEMA, CONNECT, KSQLDB), integrated with OpenID/Okta/GitHub login. How roles map from IdP groups and whether topic-name regex scoping exists was not found in docs read (**unverified**). No OPA/REST hook found. Pricing not published in sources read.
- **Licence/cost:** Community free but without auth; Enterprise paid (quote).
- Sources: https://factorhouse.io/kpow/community/ ; https://docs.factorhouse.io/kpow-ee/authorization/overview ; https://docs.factorhouse.io/kpow-ee/authentication/openid/

### Lenses (Community Edition / Lenses 6)
Lenses 6 = HQ plus Agent per cluster; Community Edition replaced "Lenses Box": free, up to 2 Kafka clusters and 2 users (2025 blog; confirm), docker-compose bundle includes Kafka, Connect, Schema Registry, Postgres; needs about 5 GB Docker memory; HQ at :9991. IAM: groups contain users and roles; roles contain allow/deny policies with resource patterns such as `red*`; deny overrides allow; default deny.
- **How it would enforce tenant x level:** roles per tenant-level prefix attached to groups; a user inherits the union, so ANDing again needs combined groups, though `deny` policies can subtract. Whether SSO/OIDC and IAM groups are active in CE (2 users makes this moot for a demo of >2 users) is **unverified**. Identity passthrough not verified.
- **Licence/cost:** proprietary; free CE with tight limits; enterprise by quote (not found).
- Sources: https://docs.lenses.io/latest/getting-started ; https://docs.lenses.io/latest/user-guide/iam ; https://lenses.io/blog/2025/03/free-kafka-tooling-6-annoying-tasks

### Kafdrop
Apache-2.0, viewer only. v4.3.0 (2026-08-31, Spring Boot 4.1, Java 25). No native authentication ("doesn't (yet) natively implement" it; use nginx basic auth), so no per-user or per-topic control.
- **How it would enforce tenant x level:** cannot. Everyone behind the proxy sees everything the backend account sees. Not suitable.
- **Licence/cost:** free.
- Sources: https://github.com/obsidiandynamics/kafdrop ; https://github.com/obsidiandynamics/kafdrop/releases

### Klaw (Aiven)
Apache-2.0 self-service governance portal (request/approve topics, ACLs, schemas, connectors per team), OAuth2/AD SSO or DB login, 35+ permissions. Latest tag v2.10.6 (2026-09-16), so alive. Not a message browser, so not a replacement for AKHQ/Kafbat; could complement (tenant onboarding workflow). Whether it can hide other tenants' topics is not documented in what I read (**unverified**).
- **Licence/cost:** free, Apache-2.0.
- **Deployed here (v2.10.6, `ui/klaw/`, http://localhost:8283/):** core, cluster-api and embedded H2, with SSO through the Keycloak client `klaw`. Verdict: **it doesn't fit an IdP-driven, zero-touch model.** It can complement AKHQ or Kafbat as an approval workflow, but every identity mapping is manual. Key limitations, with the full table in [ui/klaw/README.md](../ui/klaw/README.md#known-limitations):
  - **No auto-provisioning:** an unknown SSO user always gets a registration form that a Klaw admin must approve. No config option or community workaround avoids it ([#455](https://github.com/Aiven-Open/klaw/issues/455), [#2926](https://github.com/Aiven-Open/klaw/issues/2926)).
  - **No group mapping:** `/TENANT` and `/SEC` don't drive Klaw. Teams, tenants and roles live in Klaw's DB, and `enable.authorization.ad` only pre-fills a role.
  - **Usernames must be ≥ 6 characters:** we use the email claim as the Klaw username.
  - **Broken redirect after login when starting at `/login`:** a relative `index` redirect. Start at `/`.
  - **No OAUTHBEARER to Kafka** ([#2550](https://github.com/Aiven-Open/klaw/issues/2550)): it uses one SCRAM account, `klaw` (platform admin), so OPA never sees the requester.
  - **Naming rules are per environment:** a regex such as `^ABC\.A[0-9]{4}\..+$` enforces the format, but not which levels a team may use. ACL requests don't apply, because authorization is OPA.
- Sources: https://github.com/Aiven-Open/klaw ; https://api.github.com/repos/Aiven-Open/klaw/releases/latest

### Kouncil (Consdata)
Open-source Kafka UI; the GitHub repo shows as **archived/read-only** (latest tag kouncil-1.10, year not shown). Flag as dead; exclude. Its SSO/RBAC capabilities were not verified.
- Source: https://github.com/consdata/kouncil/releases

### Others
- **Provectus kafka-ui**: Kafbat's upstream; it is the origin of Kafbat's fork. Treat as superseded by Kafbat (current status **unverified**).
- **Kadeck**: desktop app plus a web version for small teams (reported "up to 5 members" in a third-party install guide); SSO/RBAC tier and 2026 pricing **unverified**.
- **Offset Explorer** (desktop) and Conduktor Desktop: single-user clients using their own Kafka credentials (the user's own token would pass through naturally), but not centrally managed web UIs; mention only.
- **Infobip Kafkistry** appeared in search (Maven group `com.infobip.kafkistry`): topic/ACL management with GitOps flavour; not evaluated.

## Hands-on notes (from this environment)

Results from `scripts/ui-check.sh`: scripted Keycloak logins, then the same backend JSON APIs the frontends call, including direct calls for topics that aren't listed. Kafka 4.2.1, AKHQ 0.28.0, Kafbat 1.5.0.

| UI | User | Topics listed | Read / produce disallowed topic via API | Create topic | Matches policy? |
|---|---|---|---|---|---|
| AKHQ | alice (ABC, A1000) | ABC.A1000.orders | ❌ / ❌ | ❌ | ✅ |
| AKHQ | bob (ABC, A1000+A2000, tenant admin) | ABC.A1000.orders, ABC.A2000.payments | ❌ / ❌ | ✅ in ABC.A1000, ❌ in XYZ | ✅ |
| AKHQ | carol (XYZ, A1000) | XYZ.A1000.orders | ❌ / ❌ | ❌ | ✅ |
| AKHQ | admin (platform) | all | n/a | ✅ | ✅ |
| Kafbat | alice | ABC.A1000.orders, **ABC.A2000.payments, ABC.A3000.audit** | ABC.A2000/A3000: **✅ / ✅**; XYZ: ❌ / ❌ | ❌ | ⚠️ tenant only |
| Kafbat | carol | XYZ.A1000.orders | ❌ / ❌ | ❌ | ✅ (single level) |
| Kafbat | admin | all | n/a | ✅ | ✅ |

Findings:
- **AKHQ enforces the full tenant × level model.** Roles come from OPA via the REST claim provider, and the patterns are enforced on the API as well as in the UI (`/api/local/topic/ABC.A2000.payments/data` returns 403 for alice).
  - Minor leak: `GET /api/{cluster}/topic/{topic}/groups` returns the consumer-group names for a topic the user can't see, e.g. alice gets 3 group names for `ABC.A2000.payments`. The groups are inside her own tenant prefix, so no cross-tenant data leaks, but it is cross-level metadata.
  - Group changes need a re-login. Claims are cached for 600s and stored in the session JWT.
  - The image's default group is `admin`, which gives everyone full access. It must be overridden (`default-group: no-roles`). It is overridden here.
- **Kafbat isolates tenants, not levels.** As predicted from its OR-only subjects, alice can browse and produce to `ABC.A2000.*` and `ABC.A3000.*`, both through the UI and through direct API calls. Cross-tenant calls are denied on every endpoint probed. Closing the gap needs corp-side combined groups (`/SCOPE/ABC.A1000`) or per-user subjects. Tenant admins get no create rights, because "TENANT_ADMIN AND tenant ABC" can't be expressed either.
- **Klaw:** the OIDC login works for `admin` when started at `/`. A new user like alice gets the one-time registration form, and after approval her username is her email. Cluster registration was not verified end to end. See [Klaw known limitations](../ui/klaw/README.md#known-limitations).
- Both UIs work with Kafka 4.2.1 over OAUTHBEARER (client_credentials) as `service-account-kafka-ui-backend`. All Kafka-side access is the backend's, so the OPA decision logs show the backend account, not the UI user.
