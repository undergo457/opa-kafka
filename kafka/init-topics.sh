#!/bin/bash
set -uo pipefail
BS=${BOOTSTRAP:-kafka:9091}
CFG=/opt/kafka/config/clients/admin.properties
T=/opt/kafka/bin/kafka-topics.sh

for i in $(seq 1 60); do
  $T --bootstrap-server "$BS" --command-config $CFG --list >/dev/null 2>&1 && break
  echo "init-topics: waiting for broker ($i)"; sleep 2
done

for t in ABC.A1000.orders ABC.A2000.payments ABC.A3000.audit XYZ.A1000.orders; do
  $T --bootstrap-server "$BS" --command-config $CFG --create --if-not-exists \
     --topic "$t" --partitions 3 --replication-factor 1 || exit 1
done
$T --bootstrap-server "$BS" --command-config $CFG --list
