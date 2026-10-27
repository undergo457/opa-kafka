#!/usr/bin/env bash
# End-to-end authorization checks. Run inside the compose network:
#   docker compose run --rm toolbox
set -uo pipefail

BIN=/opt/kafka/bin
CFG=/opt/kafka/config/clients
OIDC=kafka:9092
LOCAL=kafka:9094
# Admin API calls only (issuer irrelevant); curl maps *.localhost to 127.0.0.1, so use the plain name
KC="${KEYCLOAK_ADMIN_URL:-http://keycloak:8180}"
REALM="${KEYCLOAK_REALM:-corp}"
# OPA's Keycloak lookup cache + the authorizer's decision cache
CACHE_WAIT="${CACHE_WAIT:-95}"

pass=0
fail=0
RUN_ID="$(date +%s)"

ok()  { echo "  PASS  $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }

# produce <bootstrap> <client> <topic> -> 0 if the message was acked
produce() {
  local out
  out=$(echo "e2e-$RUN_ID" | timeout 40 "$BIN/kafka-console-producer.sh" \
    --bootstrap-server "$1" --producer.config "$CFG/$2.properties" --topic "$3" \
    --producer-property max.block.ms=15000 --producer-property delivery.timeout.ms=20000 \
    --producer-property request.timeout.ms=10000 2>&1)
  ! grep -qE 'Exception|ERROR' <<<"$out"
}

# consume <bootstrap> <client> <topic> <group> -> 0 if this run's message was read
consume() {
  timeout 40 "$BIN/kafka-console-consumer.sh" \
    --bootstrap-server "$1" --consumer.config "$CFG/$2.properties" --topic "$3" \
    --group "$4" --from-beginning --max-messages 50 --timeout-ms 15000 2>/dev/null \
    | grep -q "e2e-$RUN_ID"
}

list_topics() {
  timeout 40 "$BIN/kafka-topics.sh" --bootstrap-server "$1" \
    --command-config "$CFG/$2.properties" --list 2>/dev/null | sort | tr '\n' ' '
}

create_topic() {
  timeout 40 "$BIN/kafka-topics.sh" --bootstrap-server "$1" \
    --command-config "$CFG/$2.properties" --create --if-not-exists \
    --topic "$3" --partitions 1 --replication-factor 1 >/dev/null 2>&1
}

expect()      { local d=$1; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
expect_deny() { local d="denied: $1"; shift; if "$@"; then bad "$d"; else ok "$d"; fi; }

echo "== OIDC service account svc-abc-a1000 (ABC, A1000)"
expect      "produce ABC.A1000.orders"        produce "$OIDC" svc-abc-a1000 ABC.A1000.orders
expect      "consume ABC.A1000.orders"        consume "$OIDC" svc-abc-a1000 ABC.A1000.orders "ABC.e2e-$RUN_ID"
expect_deny "produce ABC.A2000.payments"      produce "$OIDC" svc-abc-a1000 ABC.A2000.payments
expect_deny "produce XYZ.A1000.orders"        produce "$OIDC" svc-abc-a1000 XYZ.A1000.orders
expect_deny "consume with group XYZ.*"        consume "$OIDC" svc-abc-a1000 ABC.A1000.orders "XYZ.e2e-$RUN_ID"
expect_deny "create ABC.A1000.new (no admin)" create_topic "$OIDC" svc-abc-a1000 "ABC.A1000.e2e-$RUN_ID"
topics=$(list_topics "$OIDC" svc-abc-a1000)
expect "list shows only ABC.A1000.* [$topics]" test "$topics" = "ABC.A1000.orders "

echo "== OIDC service account svc-xyz-a1000 (XYZ, A1000)"
expect      "produce XYZ.A1000.orders"        produce "$OIDC" svc-xyz-a1000 XYZ.A1000.orders
expect_deny "produce ABC.A1000.orders"        produce "$OIDC" svc-xyz-a1000 ABC.A1000.orders

echo "== Local SCRAM account local-abc-batch (ABC, A1000+A2000)"
expect      "produce ABC.A2000.payments"      produce "$LOCAL" local-abc-batch ABC.A2000.payments
expect      "consume ABC.A2000.payments"      consume "$LOCAL" local-abc-batch ABC.A2000.payments "ABC.batch-$RUN_ID"
expect_deny "produce ABC.A3000.audit"         produce "$LOCAL" local-abc-batch ABC.A3000.audit
expect_deny "produce XYZ.A1000.orders"        produce "$LOCAL" local-abc-batch XYZ.A1000.orders
expect_deny "SCRAM creds on OIDC listener"    produce "$OIDC"  local-abc-batch ABC.A2000.payments
topics=$(list_topics "$LOCAL" local-abc-batch)
expect "list shows ABC.A1000+A2000 [$topics]" test "$topics" = "ABC.A1000.orders ABC.A2000.payments "

echo "== Local SCRAM account local-xyz-etl (XYZ, A1000)"
expect      "produce XYZ.A1000.orders"        produce "$LOCAL" local-xyz-etl XYZ.A1000.orders
expect_deny "produce ABC.A1000.orders"        produce "$LOCAL" local-xyz-etl ABC.A1000.orders

if [[ "${SKIP_GROUP_CHANGE:-}" != "1" ]]; then
  echo "== Group change in Keycloak: add /SEC/A2000 to svc-abc-a1000, wait ${CACHE_WAIT}s"
  tok=$(curl -sf -d grant_type=password -d client_id=admin-cli \
    -d "username=$KCADMIN_USER" -d "password=$KCADMIN_PASSWORD" \
    "$KC/realms/master/protocol/openid-connect/token" | jq -r .access_token)
  api="$KC/admin/realms/$REALM"
  uid=$(curl -sf -H "Authorization: Bearer $tok" "$api/users?username=service-account-svc-abc-a1000&exact=true" | jq -r '.[0].id')
  gid=$(curl -sf -H "Authorization: Bearer $tok" "$api/group-by-path/SEC/A2000" | jq -r .id)
  curl -sf -X PUT -H "Authorization: Bearer $tok" "$api/users/$uid/groups/$gid" \
    && ok "added /SEC/A2000 in Keycloak" || bad "added /SEC/A2000 in Keycloak"
  sleep "$CACHE_WAIT"
  expect "produce ABC.A2000.payments after grant" produce "$OIDC" svc-abc-a1000 ABC.A2000.payments
  tok=$(curl -sf -d grant_type=password -d client_id=admin-cli \
    -d "username=$KCADMIN_USER" -d "password=$KCADMIN_PASSWORD" \
    "$KC/realms/master/protocol/openid-connect/token" | jq -r .access_token)
  curl -sf -X DELETE -H "Authorization: Bearer $tok" "$api/users/$uid/groups/$gid" \
    && ok "removed /SEC/A2000 again" || bad "removed /SEC/A2000 again"
fi

echo
echo "passed: $pass  failed: $fail"
[[ $fail -eq 0 ]]
