# Governance / self-service alternatives to Klaw

Research date: 2026-10-27. Release dates come from the GitHub API (`releases/latest`, `pushed_at`, `archived`) unless noted. Anything marked **(unverified)** was not confirmed from a primary source. Vendor pricing was not available from primary sources; competitor-sourced figures are flagged.

Context: Kafka 4.2, OPA authorizer, topics `<TENANT>.<A####>.<name>`, tenant from `/TENANT/<T>`, levels from `/SEC/A####`, Keycloak groups as source of truth, no custom-written services. See [design.md](design.md) and [ui/klaw/README.md](../ui/klaw/README.md#known-limitations).

## 1. Summary and recommendation

The role we need is: a person asks for a topic, a tenant admin or platform approver says yes, the topic exists, and its name and ownership follow our scheme. OPA already decides who may use and create topics at runtime. What is missing is the *request, review and provisioning* step. That step does not need a portal.

**Recommendation 1: Git as the request/approval workflow, Jikkou as the applier, OPA (Rego, run by `opa test`/`opa eval` or conftest in CI) as the policy.**
- Topic definitions are YAML in a Git repo, one directory per tenant (`tenants/<T>/topics/*.yaml`). A topic request is a pull request. CODEOWNERS and branch protection are the approval workflow.
- CI validates every PR with the same Rego rules the broker uses (name regex, tenant equals directory, level allowed for that tenant, partition/replication/retention bounds). Jikkou's built-in validations cover only prefix/suffix and numeric bounds, so OPA does the name rules.
- On merge, CI runs `jikkou apply` with a platform account (`PLATFORM_ADMIN` in OPA). Jikkou does not need to manage ACLs, so there is no conflict with the OPA authorizer.
- No service of our own. Components: Git forge, CI runner, Jikkou CLI, the OPA we already run, existing Keycloak.
- Why: Apache-2.0, actively released (v1.1.0 on 2026-08-03, early-access 1.2.0 on 2026-10-10), stateless (no database), ACLs are an optional resource, and the Kafka client config is passed through to the Admin Client.
- Caveats: it is not a UI (users need Git skills, or you add a forge web-edit flow). Keycloak groups drive *runtime* access but not *who may approve a PR*. Approval authority lives in the Git forge (CODEOWNERS or forge groups). If the forge uses Keycloak SSO and syncs groups, this is close to single-source. Otherwise the tenant-to-approver mapping is a second place to maintain (unverified for any specific forge).

**Recommendation 2 (if a real self-service API/CLI with namespaces is wanted): Michelin ns4kafka + kafkactl.**
- It models exactly our ownership idea: a Namespace owns topic prefixes (`ABC.`), has a `topicValidator` (regex/ValidString constraints), and can run with `manage-acls: false` (the default), so it can create topics without writing ACLs.
- Blocking caveats, verified in its README: user authentication is **GitLab or local users only** (JWT from `/login`). **No OIDC/Keycloak.** Namespace access comes from GitLab groups (via role bindings), not Keycloak groups. There is no UI, only the kafkactl CLI/REST. It runs a service plus a Kafka-backed store (compacted topics) and needs Java 25. Its approval model is "the namespace owner applies its own resources"; it has no second-person approval step (the PR flow in front of kafkactl would provide it).
- Fit only if the organisation already uses GitLab and its groups are (or will be) fed from Keycloak. Otherwise it needs a custom auth bridge, which we want to avoid.

**When Klaw still makes sense:** if a point-and-click request/approve UI for non-Git users is a hard requirement, the team accepts a manual register/approve step per SSO user, and approvals are the only control. Klaw 2.10.6 (2026-09-16) is actively released and Apache-2.0. Keep Klaw topic/schema requests only, and disable ACL requests. Treat its Keycloak integration as authentication only.

**Commercial options** (Conduktor, Axual, Lenses, Kpow) offer self-service and approvals with UIs and SSO group mapping, but cost money, are mostly closed-source, and their ACL-based models need checking against OPA. Confluent Data Portal is Confluent Cloud only. Only Conduktor was checked in any depth here.

## 2. Comparison matrix

| Option | Licence / cost | Activity (latest release) | IdP group mapping | Auto-onboarding | Tenant/prefix model | Approvals | ACL dependence / OPA fit | Kafka auth | Footprint |
|---|---|---|---|---|---|---|---|---|---|
| **Jikkou + Git + OPA/conftest** | Apache-2.0, free | v1.1.0 2026-08-03; 1.2.0-early-access 2026-10-10 | None in Jikkou. Via Git forge groups (CODEOWNERS) | Via forge SSO | Directory per tenant plus Rego name rules. Jikkou has `TopicNamePrefix`/`TopicNameSuffix` only | PR review (forge) | ACLs are optional resource; not needed. Good fit | Admin client properties under `provider.kafka.config.client`; SASL/SCRAM/OAUTHBEARER passthrough **(unverified; docs show only SSL example)** | CLI in CI. No server |
| **ns4kafka + kafkactl** | Apache-2.0, free | v1.22.8 2026-10-19; kafkactl v1.22.0 2026-09-16 | GitLab groups only (role bindings). No OIDC | GitLab login. Namespaces are created by admins | Namespace owns prefixes; `topicValidator` constraints (ValidString, RegexPattern, ...) | Self-apply by namespace members. No built-in second approver | `manage-acls` default false. Can be used without ACLs. Good fit if disabled | Passthrough `config` map (example uses SCRAM). OAUTHBEARER **(unverified)** | 1 JVM service (Java 25) + compacted topics for its state |
| **SpecMesh** | Apache-2.0, free | v0.20.4 2026-10-19 | None | None | AsyncAPI spec root = domain; `_public/_protected/_private` prefixes | PR review | Creates ACLs from the spec (PREFIXED READ/WRITE). Conflicts with OPA unless ACL provisioning is avoidable **(unverified)** | Not documented in README | CLI/Gradle/Maven |
| **Strimzi Topic Operator (standalone)** + Argo CD | Apache-2.0, free | Strimzi 1.3.0 2026-10-12 (supports Kafka 4.2.2 per CHANGELOG) | None; Kubernetes RBAC per namespace | Via Kubernetes SSO | KafkaTopic per namespace; names via admission policy | PR + Argo CD | Topic Operator needs no ACLs. User Operator would write ACLs, so skip it | Standalone mode for non-Strimzi clusters is documented; SASL/OAUTHBEARER settings **(unverified)** | Needs Kubernetes + Argo CD. Heavy for this compose setup |
| **Terraform (Mongey/kafka)** + PR | MIT, free | v0.13.1 2025-09-22; repo pushed 2026-08-27 | None | None | Module per tenant; validation blocks or OPA on plan JSON | PR review | `kafka_acl` is optional | Provider documents SASL; README examples shown are `aws-iam` only. SCRAM/OAUTHBEARER **(unverified)** | CLI + state backend |
| **kafka-gitops** (devshawn) | Apache-2.0 | 0.2.15 2021-02-25, last push 2023-04-30. **Dead** | n/a | n/a | n/a | n/a | n/a | n/a | Do not use |
| **JulieOps** (kafka-ops/julie) | MIT | v4.4.1 2022-10-10, last push 2024-06-14. README says "hibernation". **Effectively unmaintained** (not archived) | n/a | n/a | n/a | PR (by design) | Generates ACLs | n/a | Do not start new use |
| **Conduktor Self-service** | Free tier up to 50 users / 3 clusters per vendor pricing page; paid Console/Gateway plans (details **unverified**) | `conduktor/ctl` v0.9.3 2026-10-07 | `externalGroups` on ApplicationGroups; OIDC mapping **(unverified)** | Not checked | Application + ApplicationInstance with PREFIXED resource ownership; topic policies | Approval for access requests (per vendor docs) | Service account gets Kafka ACLs on owned resources: ACL-centric | Not checked | Platform containers + DB |
| **Axual Governance** | Commercial, price not published in results | Not checked | Not checked | Not checked | Environments, stream ownership | Topic and access approval workflows (per Red Hat catalog listing) | Not checked | Not checked | Platform |
| **Lenses** | Commercial. Community edition limits and prices are competitor-sourced **(unverified)** | Not checked (`lenses-docker` pushed 2026-10-22) | SSO incl. Keycloak; group permissions | Not checked | Topic-level, namespace-based RBAC | "Create Topic Request" approvals | Not checked | Not checked | Platform |
| **Kpow** (Factor House) | Commercial | `kpow-local` pushed 2026-09-18 | Not checked | Not checked | Not checked | Staged-change approval claimed by a competitor **(unverified)** | Not checked | Not checked | Single container |
| **Confluent Data Portal / Stream Governance** | Commercial | n/a | n/a | n/a | n/a | n/a | Confluent Cloud feature; not available for our self-managed cluster per Confluent's announcement | n/a | Not applicable |
| **Backstage** + scaffolder | Apache-2.0 | v1.56.2 2026-10-22 | Backstage catalog from IdP via its own plugins **(unverified)** | Yes (login) | Template writes definitions | Template opens a PR | Depends on applier | n/a | Big (portal + DB). No ready Kafka-topic template found; would need a custom scaffolder action |
| **Klaw** (reference) | Apache-2.0 | v2.10.6 2026-09-16 | None (see README) | No | Per-environment prefix/regex | Yes (UI) | Writes ACLs | SCRAM (no OAUTHBEARER) | 2 JVMs + H2/DB |

## 3. Per-option notes and sources

### Jikkou (streamthoughts)
- Resources-as-code for Kafka: topics, ACLs, quotas, consumer groups, schemas, connectors, plus Aiven and Confluent Cloud extras. Stateless: `jikkou diff` compares YAML to the live cluster, `apply` reconciles. README states "diff in the pull request, apply in CI".
- Validations (Kafka reference): `TopicNamePrefix`, `TopicNameSuffix`, `TopicMin/MaxNumPartitions`, `TopicMin/MaxReplicationFactor`, `TopicConfigKeysValidation`, `NoDuplicateTopicsAllowedValidation`. The docs list **no regex name validation**, so the tenant x level rule `^<T>\.A[0-9]{4}\..+$` must come from OPA/conftest in CI, or from a `TopicNamePrefix` of `ABC.` per tenant directory (prefix only, not level).
- Kafka client config is under `provider.kafka.config.client` (Admin Client). Only an SSL example is documented; other mechanisms should pass through but the page does not say so. Verify with the LOCAL SCRAM listener (`kafka:9094`), which is how `klaw` connects today.
- Not verified: how topic deletion is handled when a file is removed from Git, and the Kafka 4.x compatibility page (HTTP 503 when fetched). Test both.
- Sources: https://github.com/streamthoughts/jikkou , https://www.jikkou.io/docs/reference/providers/kafka/validations/ , https://www.jikkou.io/docs/reference/providers/kafka/configuration/ , https://api.github.com/repos/streamthoughts/jikkou/releases

### Michelin ns4kafka and kafkactl
- "Namespaces for Apache Kafka". Kubernetes-style YAML resources applied with kafkactl. A Namespace owns resource names/prefixes (ACL-like "AccessControlEntry" resources inside Ns4Kafka, not Kafka ACLs), has `topicValidator` constraints (README documents ValidString, RegexPattern and CompositeValidator) and role bindings that name the groups allowed to use it.
- Auth (README): Basic and JWT bearer from `/login`. Identity providers: **local users** (testing) and **GitLab** (recommended for production; matches the user's GitLab groups against role bindings). OIDC is not mentioned. LDAP is used only on the AKHQ side (AKHQ-to-namespace link via labels).
- ACLs: per-cluster `manage-acls` defaults to false; `drop-unsync-acls` defaults to true, which matters only if `manage-acls` is on. With `manage-acls: false` it should not touch ACLs; confirm in a test. A recent release (v1.22.7) says topics, ACLs and role bindings are reconciled on each run.
- Kafka connection: a `config` map passed to the client (example: SCRAM over SASL_PLAINTEXT). OAUTHBEARER **(unverified)**. Ns4Kafka also needs its own Kafka credentials to hold its state in compacted topics. Kafka 4/KRaft support is not stated beyond a KRaft demo broker **(unverified)**.
- Activity: v1.22.8 on 2026-10-19, last push 2026-10-26, Apache-2.0, not archived, about 103 stars. Requires Java 25.
- Sources: https://github.com/michelin/ns4kafka , https://github.com/michelin/kafkactl , https://github.com/michelin/ns4kafka/releases

### SpecMesh
- AsyncAPI-spec-driven provisioning of topics, schemas and ACLs; ownership by domain root and `_public/_protected/_private` prefixes. Apache-2.0, v0.20.4 on 2026-10-19. Its ownership model is *spec root equals topic prefix*, which resembles `<TENANT>.`, but the `A####` level segment does not map to its visibility keywords. It generates ACLs, and whether that can be turned off is unverified. Heavier conceptual fit than needed.
- Sources: https://github.com/specmesh/specmesh-build

### Strimzi (Topic Operator, standalone) with Argo CD
- Strimzi docs say the Topic Operator can be deployed standalone for a Kafka cluster not managed by Strimzi. Unidirectional operation (only topics with a KafkaTopic resource are managed) is described by a downstream (Cloudera) doc; the Strimzi section on standalone setup was not readable in this research. Strimzi 1.3.0 (2026-10-12) lists Kafka 4.2.2 support; 1.4.0 changelog (unreleased as of the API's `latest`) adds 4.3.2 and 4.4.0 and drops 4.2.x. **Pin carefully: our Kafka 4.2 would fall off support at Strimzi 1.4.0.**
- Needs Kubernetes and Argo CD. This repo is Docker Compose, so only worth it if production is on Kubernetes. Approvals are PR review.
- Sources: https://strimzi.io/docs/operators/latest/deploying.html , https://raw.githubusercontent.com/strimzi/strimzi-kafka-operator/main/CHANGELOG.md

### Terraform (Mongey/kafka)
- Provider with `kafka_topic` and `kafka_acl`. MIT. Latest release v0.13.1 on 2025-09-22 (over a year old, though the repo was pushed 2026-08-27). Works as the applier in the same GitOps pattern: PR, `terraform plan` JSON validated by OPA/conftest, apply on merge. Costs: state file management and a provider whose release cadence is slow. Jikkou is lighter because it is stateless. Auth mechanisms beyond the `aws-iam` examples **(unverified)**.
- Sources: https://github.com/Mongey/terraform-provider-kafka , https://api.github.com/repos/Mongey/terraform-provider-kafka/releases

### kafka-gitops and JulieOps (dead or hibernating)
- kafka-gitops (devshawn): last release 0.2.15 on 2021-02-25, last push 2023-04-30. Not archived on GitHub, but dead for practical purposes.
- JulieOps (kafka-ops/julie, formerly Kafka Topology Builder): last release v4.4.1 on 2022-10-10, last push 2024-06-14. The README announces a "hibernation" state and a sole maintainer. Not archived. Do not adopt.
- Sources: https://github.com/devshawn/kafka-gitops , https://github.com/kafka-ops/julie

### Conduktor (commercial, partially OSS tooling)
- Self-service model: Application, ApplicationInstance (cluster + service account + owned resources + policies), ownership `PREFIXED` on topics and consumer groups, owner = a Console group, `externalGroups` on ApplicationGroup. Topic creation is a direct API call if it complies with policy, with approval flows for access requests. Service accounts receive Kafka permissions (ACLs), so it is ACL-centric. Free tier per the vendor's pricing page (50 users, 3 clusters); advanced features and Gateway are paid. Whether its OIDC group sync can map `/TENANT/*` is **unverified**. `conduktor/ctl` (CLI, Apache-2.0) v0.9.3 on 2026-10-07.
- Sources: https://docs.conduktor.io/platform/guides/self-service/ , https://docs.conduktor.io/platform/reference/resource-reference/self-service , https://www.conduktor.io/de/pricing.md

### Axual, Lenses, Kpow, Confluent (commercial reference points)
- Axual Governance: topic approval workflows and auditing, access requests approved before use (Red Hat catalog listing). No price found. https://catalog.redhat.com/en/software/container-stacks/detail/63a46025ad24f2abb9bb55e5
- Lenses: topic-creation approval workflow (group permission "Create Topic Request"), SSO incl. Keycloak. Prices in the search results came from a competitor's comparison and are not reliable. https://docs.lenses.io/latest/user-guide/topics/environment-topic-catalogue/approval-requests
- Kpow: nothing verified beyond a competitor's claim of staged-change approval. Repo `factorhouse/kpow-local` was last pushed 2026-09-18.
- Confluent Data Portal / Stream Governance: Confluent Cloud features; not usable with this cluster. https://www.confluent.io/en-gb/blog/data-portal-stream-governance

### Backstage
- Apache-2.0, v1.56.2 on 2026-10-22. No maintained Kafka topic-request template was found. The usual pattern is a scaffolder template that writes YAML and opens a PR, then a GitOps tool applies it. That is the same flow as Recommendation 1 with a form in front, plus a Backstage deployment and, most likely, a custom scaffolder action. Not worth it unless Backstage already exists here.
- Source: https://roadie.io/docs/getting-started/scaffolding-components (general scaffolder docs; no Kafka plugin found)

## 4. Design sketch for this repo (no implementation)

### Components
- **Git repo `kafka-topics`** (any forge; GitLab if ns4kafka is ever considered).
- **CI** (GitHub Actions or GitLab CI) running containers: `openpolicyagent/opa` (or conftest), `streamthoughts/jikkou`.
- **Existing OPA policy** in `opa/policy/` reused for validation (`identity.from_groups`, `kafka.authz.parse_topic`).
- **Platform account** for apply: either local SCRAM account in `opa/data/local_accounts` with `PLATFORM_ADMIN` on the LOCAL listener (as `klaw` does today), or an OIDC service client. Kept as a CI secret.
- **Keycloak** unchanged: groups define runtime access. Optional: forge SSO against Keycloak.

### Repo layout
```
tenants/
  ABC/
    tenant.yaml          # allowed levels: [A1000, A2000]; reviewers; limits
    topics/
      ABC.A1000.orders.yaml   # Jikkou KafkaTopic resource
policy/                  # Rego for CI (imports or copies of opa/policy)
CODEOWNERS               # /tenants/ABC/ @abc-admins ; /tenants/*/tenant.yaml @platform
```

### Flow
1. A tenant member opens a PR adding `tenants/ABC/topics/ABC.A1000.orders.yaml`.
2. CI validation (`opa test` / `opa eval`/conftest):
   - name matches `^<dir-tenant>\.A[0-9]{4}\..+$` and parses with `parse_topic`;
   - tenant segment equals the directory name; level is in the tenant's `allowed levels` from `tenant.yaml`;
   - partitions, replication factor, retention within platform limits (or Jikkou validations);
   - changes to `tenant.yaml` (allowed levels, limits) require platform CODEOWNERS.
3. CI runs `jikkou diff` and posts the diff on the PR (dry run, read-only).
4. Approval: CODEOWNERS (tenant admins; platform for level 'A' sensitivity as decided). Branch protection: no direct pushes, required status checks.
5. Merge to main triggers `jikkou apply` as the platform account. No ACL resources are declared, so Kafka ACLs are never written.
6. At runtime, OPA enforces who can read, write and (as `TENANT_ADMIN`) create or alter topics, exactly as today.

### Who enforces what
| Concern | Enforced by |
|---|---|
| Who may use a topic at runtime (tenant, level) | OPA authorizer (Keycloak groups), unchanged |
| Topic name format and tenant segment | OPA/Rego in CI (and again at runtime: malformed names are denied for tenants) |
| Which levels a tenant may use | `tenant.yaml` checked in CI, edits owned by platform CODEOWNERS |
| Who may request or approve | Git forge (CODEOWNERS, branch protection) |
| Partition/replication/retention bounds | Jikkou validations or Rego |
| Creating the topic | Jikkou with platform account |
| Direct `CreateTopics` by `TENANT_ADMIN` | Still allowed by OPA. To make Git the only path, drop `CREATE` from tenant admin in `authz.rego`, or accept both (drift is visible with `jikkou diff`). Policy decision needed. |

### Open points and risks
- The tenant-to-levels registry (`tenant.yaml`) is a new source of truth. Keycloak records which *users* hold levels, not which levels a *tenant* may have.
- Approval authority is in the forge, not in Keycloak (see Recommendation 1 caveats). If the forge supports OIDC group sync from Keycloak, point CODEOWNERS teams at that.
- Verify Jikkou against the Kafka 4.2 broker, SCRAM on the LOCAL listener, topic deletion behaviour, and whether CI can reach the broker network.
- Mapping `with data.identity.for_request as ...` lets CI reuse `kafka.authz.allow` with a synthetic TENANT_ADMIN of the directory's tenant, so the CREATE rule is literally the runtime rule. Untested.
- A UI for non-Git users is not included. If required, put a Backstage form or the forge's web editor in front, or reconsider Klaw or ns4kafka.
