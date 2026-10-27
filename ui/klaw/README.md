# Klaw 2.10.6 (governance portal)

> Open **http://localhost:8283/** (the root, not `/login`) and read [Known limitations](#known-limitations) first.
>
> **A fresh Klaw has no clusters, environments or tenant teams**, so users can log in but can't request anything.
> A Klaw admin must do the [one-time setup](#one-time-setup)
> after every new `klaw-data` volume. **Status in this environment: the setup has not been done yet**, and the
> SCRAM-over-`SASL_PLAIN` cluster connection is still untested.

UI: http://localhost:8283 (host) -> klaw-core :9097. Backend: `klaw-cluster-api` :9343 (internal only). Login: Keycloak SSO.
Files: `core.properties` and `cluster-api.properties` are mounted as `/config/application.properties` (Spring Boot merges them over the image defaults). Shared cluster-api secret: `KLAW_CLUSTERAPI_SECRET` in `.env`, passed to both containers.
State (users, teams, tenants, clusters, requests) lives in an H2 file on volume `klaw-data`; `docker compose down -v` wipes it and you redo the steps below.

## How it fits (read this first)
- Klaw is a request/approval workflow (topics, ACLs, schemas, connectors per team), not a message browser. Klaw executes approved requests with its **own** Kafka account `klaw` (SCRAM, LOCAL listener, `PLATFORM_ADMIN` in OPA), so Kafka/OPA never see the requesting user.
- **Keycloak groups do NOT map to Klaw teams/tenants/roles.** Verified in the 2.10.6 source (`UiControllerLoginService`): Klaw takes the username from the `email` claim (`klaw.ad.username.attribute=email`, because Klaw rejects usernames under 6 characters such as `alice`); if that user is not in Klaw's DB it creates a *staging* registration (team `STAGINGTEAM`, role `USER`) and redirects to a registration form that a Klaw SUPERADMIN/admin must approve (assigning team and role). With `klaw.enable.authorization.ad=true` only a Klaw *role* can be read from the token authorities (`ROLE_<klawrole>`, not from `groups`); we leave it off. Tenants, teams and roles are maintained in Klaw itself.
- So the tenant x level model is **not** derived from Keycloak in Klaw. It must be mirrored by hand (or via Klaw's REST API / metadata import): Klaw tenant per Kafka tenant, Klaw team(s) per tenant, and topic-name rules per environment.
- Klaw also manages Kafka ACLs; this cluster authorizes through OPA, not ACLs. Do not use Klaw's ACL requests here (they would create ACLs that nothing evaluates).

## Known limitations

Checked against the Klaw 2.10.6 source and Klaw's GitHub issues (2026-10). None of them can be fixed by configuration alone.

| # | Limitation | Impact here | Workaround used / available | Evidence |
|---|---|---|---|---|
| 1 | **No auto-provisioning of SSO users.** An SSO user who isn't in Klaw's DB always gets "your profile does not exist in Klaw. Please register…", and a Klaw admin must approve them. | Every corp user sees the form on first login. Nobody gets access until an admin approves them. | None in config. Either accept the register-and-approve flow (what every deployment found does), or pre-create users via Klaw's UI/API before their first login. New users still hit the form. | `UiControllerLoginService.checkAnonymousLogin` → `registerStagingUser`; no issue or docs offer an alternative |
| 2 | **Keycloak groups aren't used.** Teams, tenants and roles live only in Klaw's DB. `klaw.enable.authorization.ad=true` only pre-fills a *role* from token authorities (`ROLE_<klawrole>`). It never sets a team, and it still requires registration. | `/TENANT/*` and `/SEC/*` don't drive Klaw. The tenant × level model must be mirrored by hand. | Maintain Klaw tenants, teams and environments manually. We leave `enable.authorization.ad` off; it's fragile, e.g. Azure `APPROLE_` prefixes | Source; [#455](https://github.com/Aiven-Open/klaw/issues/455), [#2926](https://github.com/Aiven-Open/klaw/issues/2926) |
| 3 | **Usernames must be ≥ 6 characters** (`@Size(min = 6)` on `RegisterUserInfoModel`/`UserInfoModel`). | `alice`, `bob`, `carol` and `admin` can't register. | Klaw username = **email claim** (`klaw.ad.username.attribute=email`, Spring `user-name-attribute=email`), and the superadmin is `admin@corp.example.com`. Klaw's own SSO docs also use emails | Source; [SSO docs](https://www.klaw-project.io/docs/authentication-authorization/authentication/third-party-account/) |
| 4 | **The superadmin must be an IdP identity set before first start** (`klaw.superadmin.default.username`). Only it can approve SSO users, and approving SSO users from DB-login mode fails. | Changing it means wiping the `klaw-data` volume. | Set to `admin@corp.example.com` | [#455](https://github.com/Aiven-Open/klaw/issues/455), [#2484](https://github.com/Aiven-Open/klaw/issues/2484) |
| 5 | **Broken post-login redirect without a saved request.** `KwAuthenticationSuccessHandler` returns the *relative* `index`, which resolves to `/login/oauth2/code/index` and then `/login?error`. This happens when you start on `/login`, bookmark it, or after logout. | Users who open `/login` can't get in. | Always start at **http://localhost:8283/**. Don't set `server.servlet.context-path=/`: Klaw prepends it, producing `//index`, which browsers read as host `index`. A real fix needs a code change or a reverse proxy | Source; same family as [#2926](https://github.com/Aiven-Open/klaw/issues/2926) (partly fixed in 2.10.1) |
| 6 | **No OAUTHBEARER to Kafka.** For SASL_PLAINTEXT/OAUTHBEARER Klaw never sets `sasl.login.callback.handler.class`, so the client can't get a token. | Klaw can't use the corp OIDC identity. | A local SCRAM account `klaw` on the LOCAL listener (`PLATFORM_ADMIN` in `opa/data/local_accounts`) | Reproduced; [#2550](https://github.com/Aiven-Open/klaw/issues/2550) |
| 7 | **SCRAM is only offered over SASL_SSL.** | The plaintext dev cluster doesn't fit the protocol list. | Register the cluster as `SASL_PLAIN` and override the mechanism to SCRAM-SHA-512 in `cluster-api.properties`. Not yet verified against the live broker | Source |
| 8 | **One shared Kafka identity.** Approved requests run as `klaw`, a platform admin. | OPA never sees the requesting user. Klaw's approvals are the only control. | None; this is inherent to the design | — |
| 9 | **ACL management doesn't apply.** Klaw writes Kafka ACLs, and this cluster authorizes with OPA. | Klaw ACL requests would create ACLs that nothing evaluates. | Don't use ACL requests | — |
| 10 | **Naming rules are per environment, not per team.** Prefix, suffix and regex are checked when a request is submitted. Klaw can't derive `<TENANT>.` from the requester's team or limit which `A####` levels a team may use. | Level control falls to human approvers. | A Klaw tenant or environment per Kafka tenant with a regex such as `^ABC\.A[0-9]{4}\..+$` | `TopicRequestValidatorImpl` |
| 11 | **No seeding by config.** Clusters, environments, teams and users can only be created through the UI or REST API. A fresh install has no clusters or environments, only the `default` tenant, the `INFRATEAM`/`STAGINGTEAM` teams, roles and the superadmin. | Klaw is unusable for requests (empty environment lists) until an admin completes setup, and it must be redone after every `down -v`. | Steps below | Source |
| 12 | **Not a data browser.** No message viewing or producing. | Must be paired with AKHQ or Kafbat. | — | — |
| 13 | **Re-registering after decline or delete** was blocked before 2.10.1. | Fixed in 2.10.6, which is the version used here. | — | [#2364](https://github.com/Aiven-Open/klaw/issues/2364), [#2978](https://github.com/Aiven-Open/klaw/issues/2978) |

The demo also uses weak defaults: embedded H2 with the H2 console enabled, and demo jasypt and app2app secrets. Replace them for any real deployment.

## Kafka connection (what and why)
Klaw cluster-api connects to `kafka:9094` (LOCAL listener) with SASL_PLAINTEXT + **SCRAM-SHA-512** as user `klaw` / `klaw-secret`.
- OAUTHBEARER via `kafka-ui-backend` was tried first and does **not** work in Klaw 2.10.6: for "SASL_PLAINTEXT/OAUTHBEARER" it only forwards `sasl.client.callback.handler.class`, never `sasl.login.callback.handler.class`, so the Kafka client uses the unsecured login handler ("An internal error occurred while retrieving token from callback handler"; reproduced with the jar's kafka-clients 3.9.2; the same client with `sasl.login.callback.handler.class` does obtain a token).
- Klaw's protocol list only offers SCRAM over `SASL_SSL`. Workaround in `cluster-api.properties`: register the cluster as protocol **SASL_PLAIN** (SASL_PLAINTEXT) and set the global `kafkasasl.saslmechanism.plain=SCRAM-SHA-512` plus a `ScramLoginModule` JAAS string for the cluster. Untested against a live broker (Kafka was not available when this was built).
- Required on the broker side: SCRAM credential `klaw` / `klaw-secret` (bootstrap alongside `local-*`), and OPA `local_accounts.klaw` (already added, `PLATFORM_ADMIN`, tenant `null`).

## One-time setup
Klaw 2.10.6 can't seed clusters or environments from config, so do this in the UI (or via the REST API the UI uses). Menu names are from memory of the Klaw UI and may differ slightly; entity fields were checked in the source.
Klaw seeds only: tenant `default` (id 101), teams `INFRATEAM` and `STAGINGTEAM`, the roles/permissions, and user `admin@corp.example.com` as SUPERADMIN.
1. Open http://localhost:8283/, click the Keycloak login, sign in as `admin` / `admin` (Keycloak `/ROLE/PLATFORM_ADMIN`). In Klaw this is `admin@corp.example.com`, the SUPERADMIN via `klaw.superadmin.default.username`.
2. Clusters: Configuration -> Clusters -> Add cluster. Name **`DEV`** (must stay `DEV`, the name+id forms the property prefix `dev1`), type Kafka, protocol **`SASL_PLAIN`**, bootstrap servers `kafka:9094`, project/service blank. Save, then note the **cluster id** in the list. If it is not `1`, rename the property keys in `cluster-api.properties` to `dev<id>.kafkasasl.jaasconfig.plain` and `docker compose restart klaw-cluster-api`.
3. Environments: Configuration -> Environments -> Add environment: name `DEV`, cluster `DEV`, (Kafka). Set default partitions/replication to 1 (single broker).
   Tenant rules (optional, see below): set Topic prefix/suffix/regex on the environment.
4. Teams: Configuration -> Teams -> add e.g. `ABC_TEAM`, `XYZ_TEAM` (set which environments they may request on).
5. Users: each person logs in once via Keycloak and lands on the one-time registration form (username = their email). Klaw 2.10.6 has no auto-provisioning: an SSO user missing from Klaw's DB always gets this form. As `admin`: Configuration -> Users -> pending registrations -> approve, choosing team and role (`USER`/`ADMIN`). Alternatively add users up front (Configuration -> Users -> Add user) so they never see the form; the username must equal their Keycloak **email** (`alice@corp.example.com`, ...); the password is irrelevant with SSO.
6. Check connectivity: Configuration -> Environments shows the cluster status (online/offline). Then "Synchronize" -> topics to import the demo topics.

## Topic naming (`<TENANT>.<A####>.<name>`)
Klaw enforces naming per environment (Topic prefix, suffix, and a regex with "apply regex") when a request is *submitted*. One environment has one prefix/regex, so per Kafka tenant you need either a Klaw **tenant** (separate namespace with its own clusters/environments/teams) or a separate environment per tenant, e.g. regex `^ABC\.A[0-9]{4}\..+$`. It cannot derive the prefix from the requester's team automatically, and it knows nothing about who may use which `A####` level; approvers enforce that.
