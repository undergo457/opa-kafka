# OPA Kafka plugin: patches and why

The broker image builds [open-policy-agent/opa-kafka-plugin](https://github.com/open-policy-agent/opa-kafka-plugin) from source and applies the patches in [patches/](patches/).

## Do I need a custom build?

On Kafka 4.2, **yes, you always have to build from source. The code patch is only needed for `IDENTITY_MODE=token-claims`.**

| Use case | What you need |
|---|---|
| Kafka 4.2, `IDENTITY_MODE=keycloak-api` | A source build of upstream `main` with `-PjacksonVersion` set to Kafka's jackson-databind version. Only the `build.gradle` part of patch 0001 matters; the claims code is unused |
| Kafka 4.2, `IDENTITY_MODE=token-claims` | A source build **plus** the claims code in patch 0001 |
| A published release jar | Not an option on Kafka 4.2. See below |

Why the published jar doesn't work on 4.2:
- **v1.5.1 (2023-03) is the only release.** It's a thin jar compiled against Kafka 2.8 that expects Guava and `jackson-module-scala` on the broker classpath. Kafka 4.2's `libs/` ships neither, so it fails with missing classes. Adding those jars by hand is untested and unsupported.
- **Upstream `main` is unreleased.** It has the Kafka 4 work: it builds against Kafka 4.0.0 and swapped Guava for Caffeine, which Kafka 4.2 does ship. But it bundles `jackson-module-scala` 2.16.2, and on Kafka 4.2 that fails at startup with `Scala module 2.16.2 requires Jackson Databind version >= 2.16.0 and < 2.17.0`, because Kafka 4.2 ships jackson-databind 2.21.2. Building with the matching Jackson version fixes it. That's a build setting, not a code change.

Separately, **the plugin only sends OPA the principal's name.** The upstream `KafkaPrincipalSerializer` writes only `{principalType, name}`, so token claims such as `groups` never reach OPA. The claims code in patch 0001 closes that gap for `IDENTITY_MODE=token-claims`. See [docs/design.md](../../docs/design.md#identity-modes-how-opa-learns-oidc-groups).

If upstream publishes a Kafka 4.x release built with a Jackson version matching your broker, `keycloak-api` mode could use it directly with no build.

## Minimal changes for upstream `main` on Kafka 4.2

Only a dependency version in `build.gradle` has to change. No Scala or Java code changes.

**Required: match Jackson's Scala module to Kafka's jackson-databind.** The fat jar bundles `jackson-module-scala`, but jackson-databind comes from Kafka's `libs/`. The Scala module refuses to start unless both have the same minor version:

| | Bundled `jackson-module-scala` | Kafka `jackson-databind` | Result |
|---|---|---|---|
| Upstream on Kafka 4.0 | 2.16.2 | 2.16.x | Works. This is upstream's target |
| Upstream on Kafka 4.2 | 2.16.2 | **2.21.2** | Fails at startup: `Scala module 2.16.2 requires Jackson Databind version >= 2.16.0 and < 2.17.0` |

```diff
-    implementation group: 'com.fasterxml.jackson.module', name: 'jackson-module-scala_2.13', version: '2.16.2'
+    implementation group: 'com.fasterxml.jackson.module', name: 'jackson-module-scala_2.13', version: '2.21.2'
```

**Optional (a safety net): compile against the broker's Kafka version.** The Kafka dependency is `compileOnly`, so at runtime the broker's own classes are used. The plugin only uses Kafka's public `Authorizer` interface, which is stable across 4.x, so a jar compiled against 4.0.0 most likely runs on 4.2.1. Compiling against 4.2.1 makes an interface change fail the build instead of the broker. *Unverified: a 4.0.0-compiled jar has not been tested on 4.2 here.*

```diff
-    compileOnly group: 'org.apache.kafka', name: 'kafka_2.13', version: '4.0.0'
+    compileOnly group: 'org.apache.kafka', name: 'kafka_2.13', version: '4.2.1'
```

Patch 0001 makes both versions Gradle properties (`-PjacksonVersion`, `-PkafkaVersion`) instead of hardcoding them.

**Checked and fine unchanged on Kafka 4.2:**

| Dependency | Plugin | Kafka 4.2 `libs/` | Status |
|---|---|---|---|
| Caffeine (decision cache) | Bundles 3.2.0 | Ships 3.2.0 | Same version. The bundled copy isn't relocated, so a future mismatch would put two versions on the classpath |
| scala-logging | compileOnly 3.9.5 | Ships 3.9.6 | Provided by Kafka. Patch-level difference |
| Scala library | 2.13 | 2.13.17 | Same binary series |
| Java | Builds with JDK 17 | Image runs Java 17+ | Fine |

**Ongoing cost:** the Jackson pin is per Kafka version. Every Kafka upgrade can bring a new jackson-databind minor, so check it with `ls /opt/kafka/libs | grep jackson-databind` and rebuild to match. See *Maintaining the patches* below.

*Verification status:* the shipped image builds the full patch 0001 with both bumps and passes `scripts/e2e.sh`. A Jackson-only build of unpatched upstream has not been run separately.

## How it's built

[kafka/Dockerfile](../Dockerfile) stage 1:

```
git fetch <PLUGIN_REPO> <PLUGIN_COMMIT>        # pinned: 977e4addd58a3597de4ca55aaa6a1e9e9e3075f6 (main, version 1.5.1)
git apply patches/*.patch
./gradlew -PkafkaVersion=$KAFKA_VERSION -PjacksonVersion=$JACKSON_VERSION shadowJar compileTestScala compileTestJava
```

Stage 2 copies `opa-authorizer-1.5.1-all.jar` into `/opt/kafka/libs`. Tests are compiled but not run, because upstream's test suite needs a local OPA.

## Patch 0001: forward JWT claims ([0001-forward-jwt-claims.patch](patches/0001-forward-jwt-claims.patch))

| File | Change | Why |
|---|---|---|
| `build.gradle` | Kafka and Jackson versions become Gradle properties (`kafkaVersion`, `jacksonVersion`). The defaults are upstream's (4.0.0 / 2.16.2) | Build against the broker's real versions. `jackson-module-scala` refuses to start against a different jackson-databind minor version |
| `ClaimsKafkaPrincipal.java` (new) | A `KafkaPrincipal` subclass holding an immutable `claims` map, currently just `groups`. The claims are part of `equals`/`hashCode` | The authorizer caches decisions keyed by principal. Without the claims in the key, a decision for alice with old groups could be reused after her groups changed |
| `ClaimsPrincipalBuilder.java` (new) | `KafkaPrincipalBuilder` + `KafkaPrincipalSerde`. For OAUTHBEARER it reads the token the SASL server already validated (`OAUTHBEARER.token`), base64-decodes the JWT payload and copies `groups` into a `ClaimsKafkaPrincipal`. All other mechanisms go to Kafka's `DefaultKafkaPrincipalBuilder` | Kafka's default builder discards the token after authentication, so this is the only point where the claims are available |
| ↳ serde | Claims principals are serialized as JSON (first byte `{`). Default principals keep Kafka's own format (first byte `0x00`) and are told apart by that byte | In KRaft the broker forwards some requests, e.g. CreateTopics and AlterConfigs, to the controller with a serialized principal. Without this, claims would be lost exactly when a tenant admin creates a topic |
| `OpaAuthorizer.scala` | `doAuthorize` no longer turns a `ClaimsKafkaPrincipal` into a plain `KafkaPrincipal`. `KafkaPrincipalSerializer` writes `"claims": {...}` when present | Upstream down-converts every principal subclass, which would drop the claims before the OPA request is built |
| `ClaimsPrincipalBuilderTest.java` (new) | Unit tests for the JWT decode and the serde round trip | Compiled in the image build. Run them with `./gradlew test` in a checkout |

Resulting OPA input, on the OIDC listener with `principal.builder.class=org.openpolicyagent.kafka.ClaimsPrincipalBuilder`:

```json
"principal": {"principalType": "User", "name": "service-account-svc-abc-a1000",
              "claims": {"groups": ["/SEC/A1000", "/TENANT/ABC"]}}
```

**Security notes**
- The builder doesn't check the JWT signature itself. It only runs after Kafka's `OAuthBearerValidatorCallbackHandler` has validated the token (signature via JWKS, `exp`, `iss`, `aud`).
- Claims are fixed for the life of a connection. `listener.name.oidc.oauthbearer.connections.max.reauth.ms=300000` forces re-authentication with a fresh token every 5 minutes, so group changes reach long-lived clients.
- Only `groups` is copied. Adding more claims would grow the cache key and the OPA input.

**Verified:** `IDENTITY_MODE=token-claims` passes `scripts/e2e.sh` 20/20. OPA decision logs show `claims.groups` in the input, and OPA made no Keycloak calls during the run.

## Optional patch, not implemented: SASL mechanism in the principal

The OPA input has `listenerName` but not the SASL mechanism. That's why OIDC and local SCRAM accounts use separate listeners; see [docs/design.md](../../docs/design.md#why-separate-listeners-for-oidc-and-local-accounts). If a single listener ever has to carry both, a second patch could close the gap:

- In `ClaimsPrincipalBuilder.build`, record `server.getMechanismName()` on every SASL principal, e.g. as a `mechanism` field in a principal subclass or as a principal-type prefix such as `User:scram:local-abc-batch`.
- Serialize it in `KafkaPrincipalSerializer` and in the serde, so it survives forwarding to the controller.
- In `identity.rego`, pick the identity source by mechanism instead of by listener: SCRAM → `data.local_accounts`, OAUTHBEARER → Keycloak or claims.

Trade-offs: about 30 more lines of patch to maintain, and it only works with the patched plugin. Treat `principal.builder.class` as mandatory then, because the default builder would silently drop the mechanism. It would also fix the one place where the listener is unknown today (requests forwarded to the controller), so the "local names must not match corporate names" rule would no longer be needed.

## Maintaining the patches

- **Kafka upgrade:** bump `KAFKA_VERSION` in `.env` and set `JACKSON_VERSION` in the Dockerfile to the jackson-databind version in `/opt/kafka/libs` of the new image (`ls /opt/kafka/libs | grep jackson-databind`). Rebuild and run `scripts/e2e.sh` in both identity modes.
- **Plugin upgrade:** move `PLUGIN_COMMIT` forward and run `git apply --check patches/*.patch`. Rebase the patch if `doAuthorize` or `KafkaPrincipalSerializer` changed upstream.
- **Upstreaming:** the build-property change and claims forwarding are generic and could go upstream as a PR. That would remove the need for this fork. Not submitted.
