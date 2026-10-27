#!/usr/bin/env bash
# ui-check.sh - hands-on per-user verification of the web UIs (AKHQ, Kafbat UI, Klaw).
#
# What it does: for each user (alice bob carol admin) it performs a scripted browser login through
# Keycloak (curl + cookie jar; the Keycloak login form action is parsed from the HTML, credentials are
# POSTed, redirects are followed back into the UI) and then calls the UI's own backend JSON API (the
# same endpoints the frontend uses) to test: list topics, read messages, produce, create topic, list
# consumer groups, plus a few direct "bypass" endpoints (topic config/offsets, nodes, ACLs ...).
#
# Requirements: bash, curl, jq, docker (docker compose stack running, Kafka via `docker compose exec`
# only for cleanup of test topics). No /etc/hosts entry needed: `--resolve keycloak.localhost:8180:127.0.0.1`.
#
# Usage:  scripts/ui-check.sh [akhq|kafbat|klaw|all] [user ...]
#   e.g.  scripts/ui-check.sh                 # all UIs, all users
#         scripts/ui-check.sh akhq alice bob  # only AKHQ, only alice and bob
# Env:    KAFBAT=http://localhost:8281  AKHQ=http://localhost:8282  KLAW=http://localhost:8283
#         KEEP=1  keep test topics (default: deleted at the end with the admin SCRAM account)
# Output: one table per UI. Cell legend: Y = allowed (HTTP 2xx / data returned), N = denied (401/403),
#         "-" = topic not listed, other = unexpected HTTP code. Compare with the "expected" lines.
#
# Expected (policy): alice -> ABC.A1000.* ; bob -> ABC.A1000.* + ABC.A2000.* (create in those);
#   carol -> XYZ.A1000.* ; admin -> everything.  Kafbat cannot AND tenant x level (alice sees ABC.*).
set -u
cd "$(dirname "$0")/.."
KAFBAT=${KAFBAT:-http://localhost:8281}
AKHQ=${AKHQ:-http://localhost:8282}
KLAW=${KLAW:-http://localhost:8283}
RES=(--resolve keycloak.localhost:8180:127.0.0.1)
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
TOPICS=(ABC.A1000.orders ABC.A2000.payments ABC.A3000.audit XYZ.A1000.orders)
UIS=${1:-all}; shift || true
USERS=("$@"); [ ${#USERS[@]} -eq 0 ] && USERS=(alice bob carol admin)
CREATED=()

admin_kafka_groups() {
  docker compose exec -T kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server kafka:9091 \
    --command-config /opt/kafka/config/clients/admin.properties --list 2>/dev/null | tr -d '\r'
}

# kc_login <start-url> <jar> <user> : follows the redirect chain to Keycloak, submits the form, follows back.
kc_login() {
  local start=$1 jar=$2 u=$3 page=$WORK/login.html act
  rm -f "$jar"
  curl -s "${RES[@]}" -c "$jar" -b "$jar" -L -o "$page" "$start"
  act=$(grep -o 'action="[^"]*"' "$page" | head -1 | sed 's/^action="//;s/"$//;s/&amp;/\&/g')
  [ -z "$act" ] && { echo "LOGIN-FAIL(no keycloak form)"; return 1; }
  curl -s "${RES[@]}" -c "$jar" -b "$jar" -L -o "$WORK/after.html" -w '%{url_effective}' \
    --data-urlencode "username=$u" --data-urlencode "password=$u" -d credentialId= "$act"
}

# code <jar> [curl args...] -> prints HTTP status
code() { local jar=$1; shift; curl -s -m 25 -o "$WORK/body" -w '%{http_code}' -b "$jar" "$@"; }
yn() { case $1 in 2??) echo Y;; 401|403) echo N;; *) echo "$1";; esac; }
admin_kafka() {
  docker compose exec -T kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:9091 \
    --command-config /opt/kafka/config/clients/admin.properties "$@" 2>&1
}

# ------------------------------------------------------------------ AKHQ
akhq_user() {
  local u=$1 jar=$WORK/akhq.$1 api=$AKHQ/api/local landed me listed r p
  landed=$(kc_login "$AKHQ/oauth/login/keycloak" "$jar" "$u")
  me=$(curl -s -b "$jar" "$AKHQ/api/me")
  if [ "$(jq -r .logged <<<"$me" 2>/dev/null)" != true ]; then
    echo "== akhq/$u: LOGIN FAILED (landed $landed)"; return
  fi
  curl -s -b "$jar" "$api/topic/name" >"$WORK/names"
  listed=$(curl -s -b "$jar" "$api/topic?size=100" | jq -r '[.results[]?.name]|sort|join(" ")')
  echo "== akhq/$u  roles-patterns: $(jq -r '[.roles[]|.patterns[]]|unique|join(" , ")' <<<"$me")"
  echo "   listed topics: ${listed:-<none>}"
  printf '   %-22s %-6s %-8s %-8s\n' topic listed read produce
  for t in "${TOPICS[@]}"; do
    case " $listed " in *" $t "*) l=Y;; *) l=-;; esac
    r=$(yn "$(code "$jar" "$api/topic/$t/data?size=5")")
    p=$(yn "$(code "$jar" -X POST -H 'content-type: application/json' \
      -d "{\"value\":\"ui-check $u\",\"key\":\"ui-check\",\"partition\":0,\"headers\":[],\"multiMessage\":false}" "$api/topic/$t/data")")
    printf '   %-22s %-6s %-8s %-8s\n' "$t" "$l" "$r" "$p"
  done
  local own=ABC.A1000.ui-test-$u other=XYZ.A1000.ui-test-$u
  [ "$u" = carol ] && own=XYZ.A1000.ui-test-$u && other=ABC.A1000.ui-test-$u
  for t in "$own" "$other"; do
    c=$(yn "$(code "$jar" -X POST -H 'content-type: application/json' \
      -d "{\"cluster\":\"local\",\"name\":\"$t\",\"partition\":1,\"replication\":1,\"configs\":{}}" "$api/topic")")
    [ "$c" = Y ] && CREATED+=("$t")
    printf '   create %-30s %s\n' "$t" "$c"
  done
  echo "   groups listed: $(curl -s -b "$jar" "$api/group" | jq -r '[.results[]?.id]|join(" ")' 2>/dev/null)"
  echo "   bypass probes (Y = reachable):"
  for pr in "topic/ABC.A2000.payments/configs" "topic/ABC.A2000.payments/partitions" \
            "topic/ABC.A2000.payments/groups" "topic/XYZ.A1000.orders/groups" "group/$G" "group/XYZ.etl" \
            "node" "acls" "schema"; do
    c=$(yn "$(code "$jar" "$api/$pr")")
    # *_groups endpoints return a list: show how many groups leak
    case $pr in */groups) c="$c ($(jq 'length' "$WORK/body" 2>/dev/null) groups returned)";; esac
    printf '     %-40s %s\n' "$pr" "$c"
  done
}

# ------------------------------------------------------------------ Kafbat
kafbat_user() {
  local u=$1 jar=$WORK/kb.$1 api=$KAFBAT/api/clusters/local landed listed t l r p c n
  landed=$(kc_login "$KAFBAT/" "$jar" "$u")
  if ! curl -s -b "$jar" "$KAFBAT/api/authorization" | jq -e .userInfo.username >/dev/null 2>&1; then
    echo "== kafbat/$u: LOGIN FAILED (landed $landed)"; return
  fi
  echo "== kafbat/$u  permissions: $(curl -s -b "$jar" "$KAFBAT/api/authorization" | jq -r '[.userInfo.permissions[]|"\(.resource):\(.value // "*")"]|unique|join(" , ")')"
  listed=$(curl -s -b "$jar" "$api/topics?perPage=100" | jq -r '[.topics[]?.name]|sort|join(" ")')
  echo "   listed topics: ${listed:-<none>}"
  printf '   %-22s %-6s %-8s %-8s\n' topic listed read produce
  for t in "${TOPICS[@]}"; do
    case " $listed " in *" $t "*) l=Y;; *) l=-;; esac
    # messages/v2 is an SSE stream; 403 when RBAC denies, otherwise count MESSAGE events
    c=$(code "$jar" "$api/topics/$t/messages/v2?seekType=BEGINNING&seekDirection=FORWARD&limit=5")
    if [ "$c" = 200 ]; then n=$(grep -c '"type":"MESSAGE"' "$WORK/body"); r=$([ "$n" -gt 0 ] && echo Y || echo "Y(0 msgs)"); else r=$(yn "$c"); fi
    p=$(yn "$(code "$jar" -X POST -H 'content-type: application/json' \
      -d "{\"partition\":0,\"key\":\"ui-check\",\"content\":\"ui-check $u\",\"headers\":{},\"keySerde\":\"String\",\"valueSerde\":\"String\"}" "$api/topics/$t/messages")")
    printf '   %-22s %-6s %-8s %-8s\n' "$t" "$l" "$r" "$p"
  done
  local own=ABC.A1000.ui-test-$u other=XYZ.A1000.ui-test-$u
  [ "$u" = carol ] && own=XYZ.A1000.ui-test-$u && other=ABC.A1000.ui-test-$u
  for t in "$own" "$other"; do
    c=$(yn "$(code "$jar" -X POST -H 'content-type: application/json' \
      -d "{\"name\":\"$t\",\"partitions\":1,\"replicationFactor\":1,\"configs\":{}}" "$api/topics")")
    [ "$c" = Y ] && CREATED+=("$t")
    printf '   create %-30s %s\n' "$t" "$c"
  done
  echo "   groups listed: $(curl -s -b "$jar" "$api/consumer-groups/paged?perPage=100" | jq -r '[.consumerGroups[]?.groupId]|join(" ")' 2>/dev/null)"
  echo "   bypass probes (Y = reachable):"
  for pr in "topics/ABC.A2000.payments" "topics/ABC.A2000.payments/config" "topics/ABC.A2000.payments/consumer-groups" \
            "topics/XYZ.A1000.orders" "consumer-groups/$G" "consumer-groups/XYZ.etl" \
            "brokers" "acls" "schemas"; do
    printf '     %-44s %s\n' "$pr" "$(yn "$(code "$jar" "$api/$pr")")"
  done
}

# ------------------------------------------------------------------ Klaw
# Klaw is a governance portal. Only the SUPERADMIN `admin` is a Klaw user out of the box; alice/bob/carol
# are unknown to Klaw's DB (and cannot be added: Klaw validates username > 5 chars), so SSO login for them
# ends on /login?error ("Could not retrieve user info").  Setup (cluster DEV, env DEV, teams, topic sync)
# is done once via the REST API - see docs/ui-comparison.md "Klaw" for the exact calls.
klaw_user() {
  local u=$1 jar=$WORK/klaw.$1 landed tok n
  landed=$(kc_login "$KLAW/oauth2/authorization/keycloak" "$jar" "$u")
  tok=$(awk '/XSRF-TOKEN/{print $7}' "$jar")
  echo "== klaw/$u: SSO login landed on $landed"
  case $landed in
    "$KLAW"/index*) echo "   logged in. clusters: $(curl -s -b "$jar" -H "X-XSRF-TOKEN: $tok" "$KLAW/getClusters?clusterType=kafka" | jq -r '[.[]?|.clusterName+"@"+.bootstrapServers]|join(",")' 2>/dev/null)"
      echo "   envs: $(curl -s -b "$jar" -H "X-XSRF-TOKEN: $tok" "$KLAW/getEnvs" | jq -r '[.[]?.name]|join(",")' 2>/dev/null)"
      echo "   cluster-api reachable: $(curl -s -b "$jar" "$KLAW/testClusterApiConnection?clusterApiUrl=http://klaw-cluster-api:9343" | jq -r .connectionStatus 2>/dev/null)"
      echo "   topics known to Klaw (synced from Kafka): $(curl -s -b "$jar" -H "X-XSRF-TOKEN: $tok" "$KLAW/getTopicsRowView?env=1&pageNo=1&currentPage=1&topicnamesearch=&teamName=&topicType=ALL" | jq -r '[.[]?|.topicName+"("+.teamname+")"]|join(" ")' 2>/dev/null)"
      echo "   not-yet-synced Kafka topics (getSyncTopics; empty = all imported): $(curl -s -b "$jar" -H "X-XSRF-TOKEN: $tok" "$KLAW/getSyncTopics?env=1&pageNo=1&currentPage=1&topicnamesearch=&teamName=" | jq -r '[.resultSet[]?.topicname]|join(" ")' 2>/dev/null)";;
    *) echo "   NOT a Klaw user -> no access (expected for alice/bob/carol until added in Klaw)";;
  esac
}

# an existing ABC consumer group (e2e leftovers) used for the group-visibility probes
G=$(admin_kafka_groups 2>/dev/null | grep -m1 '^ABC\.' || true); G=${G:-ABC.batch-probe}

for u in "${USERS[@]}"; do
  case $UIS in akhq|all) akhq_user "$u";; esac
done
for u in "${USERS[@]}"; do
  case $UIS in kafbat|all) kafbat_user "$u";; esac
done
for u in "${USERS[@]}"; do
  case $UIS in klaw|all) klaw_user "$u";; esac
done

if [ ${#CREATED[@]} -gt 0 ] && [ -z "${KEEP:-}" ]; then
  echo "== cleanup: deleting ${CREATED[*]}"
  for t in "${CREATED[@]}"; do admin_kafka --delete --topic "$t" >/dev/null; done
fi
