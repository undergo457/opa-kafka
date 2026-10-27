#!/bin/bash
set -euo pipefail

KAFKA_HOME=/opt/kafka
DATA_DIR=/var/lib/kafka/data
CONF=/tmp/server.properties
CLUSTER_ID=${CLUSTER_ID:-opa-kafka-demo-cluster1}   # fixed 22-char base64url id
KEYCLOAK_URL=${KEYCLOAK_URL:-http://keycloak.localhost:8180}
KEYCLOAK_REALM=${KEYCLOAK_REALM:-corp}
ADMIN_USER=${KAFKA_ADMIN_USER:-admin}
ADMIN_PASSWORD=${KAFKA_ADMIN_PASSWORD:-admin-secret}
CONTROLLER_PASSWORD=${KAFKA_CONTROLLER_PASSWORD:-controller-secret}

sed -e "s|@KEYCLOAK_URL@|${KEYCLOAK_URL}|g" \
    -e "s|@KEYCLOAK_REALM@|${KEYCLOAK_REALM}|g" \
    -e "s|@ADMIN_USER@|${ADMIN_USER}|g" \
    -e "s|@ADMIN_PASSWORD@|${ADMIN_PASSWORD}|g" \
    -e "s|@CONTROLLER_PASSWORD@|${CONTROLLER_PASSWORD}|g" \
    $KAFKA_HOME/config/opa-server.properties.tpl > "$CONF"

if [ "${IDENTITY_MODE:-keycloak-api}" = "token-claims" ]; then
  echo "principal.builder.class=org.openpolicyagent.kafka.ClaimsPrincipalBuilder" >> "$CONF"
  echo "start.sh: IDENTITY_MODE=token-claims -> ClaimsPrincipalBuilder enabled"
fi

# Kafka 4 only fetches JWKS/token URLs listed here
export KAFKA_OPTS="${KAFKA_OPTS:-} -Dorg.apache.kafka.sasl.oauthbearer.allowed.urls=${KEYCLOAK_URL}/realms/${KEYCLOAK_REALM}/protocol/openid-connect/certs,${KEYCLOAK_URL}/realms/${KEYCLOAK_REALM}/protocol/openid-connect/token"

if [ ! -f "$DATA_DIR/meta.properties" ]; then
  echo "start.sh: formatting storage in $DATA_DIR"
  $KAFKA_HOME/bin/kafka-storage.sh format --ignore-formatted --standalone -t "$CLUSTER_ID" -c "$CONF" \
    --add-scram "SCRAM-SHA-512=[name=${ADMIN_USER},password=${ADMIN_PASSWORD}]" \
    --add-scram "SCRAM-SHA-512=[name=local-abc-batch,password=local-abc-batch-secret]" \
    --add-scram "SCRAM-SHA-512=[name=local-xyz-etl,password=local-xyz-etl-secret]"  \
    --add-scram "SCRAM-SHA-512=[name=klaw,password=klaw-secret]"
fi

exec $KAFKA_HOME/bin/kafka-server-start.sh "$CONF"
