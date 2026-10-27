# UI notes (AKHQ 0.28.0, Kafbat UI v1.5.0)

Both UIs talk to Kafka (`kafka:9092`, OAUTHBEARER) as the Keycloak service account `kafka-ui-backend`
(`/ROLE/PLATFORM_ADMIN`). Kafka therefore allows everything for them, so **all per-user filtering is done by the UI itself**.
Users log in via Keycloak OIDC (`alice`/`alice`, ...).

Kafka client needs `-Dorg.apache.kafka.sasl.oauthbearer.allowed.urls=<token endpoint>` (set via `JAVA_OPTS` in compose).

## AKHQ (`ui/akhq/application.yml`, `opa/policy/akhq/claims.rego`)
Enforced (exact, per user):
- Topics: only `^<TENANT>\.(<levels>)\..*` (view, config view, view/produce messages).
- Consumer groups: only `^<TENANT>\..*` (read).
- `/ROLE/TENANT_ADMIN`: additionally create/update/delete topics, alter config, delete records, but only inside the same topic pattern.
- `/ROLE/PLATFORM_ADMIN`: everything. Invalid users (0 or 2+ tenants, no `/SEC/`) get `{"groups":{}}` = no access.

Mechanism:
- `micronaut.security.oauth2.clients.keycloak` (issuer, client `akhq`) does the login; `akhq.security.oidc.providers.keycloak` sets `username-field: preferred_username`, `groups-field: groups`.
- `akhq.security.rest.enabled/url` = REST claim provider (`@Primary`): AKHQ POSTs the ClaimRequest to `http://opa:8181/v0/data/akhq/claims`:
  `{"providerType":"OIDC","providerName":"keycloak","username":"alice","groups":["/TENANT/ABC","/SEC/A1000"]}`
  and expects `{"groups": {"<name>": [{"role":"<akhq.security.roles key>","patterns":["regex"],"clusters":["regex"]}]}}`.
  OPA's v0 API takes the body as `input` and returns the value unwrapped. `groups` must be non-null.
- Roles (resources+actions) live in `akhq.security.roles`; the per-user regexes come from OPA.
- `akhq.security.default-group: no-roles` is essential: image default is `admin` for everyone.
- Result is cached 600 s per request body (`rest-api-claim-provider`), and stored in the session JWT cookie, so group changes need re-login / cache expiry.
- JWT signing secret is a demo value in the file (change it).

Gaps: no node/ACL/schema access for tenants; TENANT_ADMIN cannot manage consumer groups (read-only); patterns are not checked against Kafka ACLs (Kafka sees the service account).

## Kafbat UI (`ui/kafbat/config.yml`, `ui/kafbat/roles.yml`)
Enforced: tenant isolation only. `/TENANT/ABC` -> topics `ABC\..*` (view, messages_read, messages_produce), consumer groups `ABC\..*` (view); same for XYZ; `/ROLE/PLATFORM_ADMIN` -> all resources.

**Cannot AND (v1.5.0 source verified)**: a role matches if ANY subject matches; permissions of all matched roles are unioned; `Permission.value` is a static regex (no claim templating); no deny. Hence:
- `/SEC/*` levels are NOT enforced: alice (A1000) also sees `ABC.A2000.*`/`ABC.A3000.*`.
- TENANT_ADMIN gets nothing extra in Kafbat (no topic create/delete/config edit); only PLATFORM_ADMIN can.
- Workaround: Keycloak combined groups (e.g. `/SCOPE/ABC.A1000`) + one role per combination, or per-user `type: user` subjects. Documented in `roles.yml`.

Mechanism: `auth.type: OAUTH2`, `auth.oauth2.client.keycloak` with `issuer-uri`, `user-name-attribute: preferred_username`, `custom-params.roles-field: groups`.
Deviation from the brief: `custom-params.type` must be **`oauth`**, not `keycloak`; the RBAC extractor is only chosen for provider/type `oauth`. RBAC subjects use `provider: oauth, type: role`.
Spring discovers endpoints from `issuer-uri` at startup, so Keycloak must be reachable when Kafbat starts (otherwise it fails to boot).

## Sources
- AKHQ ClaimRequest/Response/RestApiClaimProvider/Group/Role/AKHQSecurityRule, OidcUserDetailsMapper (tag 0.28.0):
  https://github.com/tchiotludo/akhq/tree/0.28.0/src/main/java/org/akhq (models/security, security/claim, security/rule, configs/security)
- AKHQ `application.example.yml` / default `application.yml`: https://github.com/tchiotludo/akhq/blob/0.28.0/application.example.yml
- AKHQ docs: https://akhq.io/docs/configuration/authentifications/rest-api.html (and /oidc.html)
- Kafbat (tag v1.5.0): https://github.com/kafbat/kafka-ui/tree/v1.5.0/api/src/main/java/io/kafbat/ui (model/rbac/{Role,Subject,Permission,Resource}.java, service/rbac/AccessControlService.java, service/rbac/extractor/OauthAuthorityExtractor.java, config/auth/OAuthProperties.java)
- Kafbat docs: https://ui.docs.kafbat.io/configuration/authentication/oauth2 and https://ui.docs.kafbat.io/configuration/rbac-role-based-access-control
