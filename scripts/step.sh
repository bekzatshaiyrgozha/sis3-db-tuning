#!/usr/bin/env bash
# Configure one benchmark step, restart the service with its flags, warm up, run the measured k6 load.
# Usage: scripts/step.sh <step> [k6 env overrides, e.g. RATE_GET=800 RATE_LIST=20]
#   s0-baseline     plain table, PK only, OFFSET pagination, everything on the primary
#   s1-indexes      + composite/partial/unique indexes
#   s2-keyset       + keyset pagination
#   s3-partitioned  + monthly RANGE partitions (images_p) + image_uploads
#   s4-replica      + reads on the streaming replica
#   s4-pgbouncer    s4 + primary connections through PgBouncer (transaction pooling)
set -euo pipefail
cd "$(dirname "$0")/.."
STEP=$1; shift || true
RUN_NAME=${RUN_NAME:-$STEP}
psql() { docker compose exec -T db-primary psql -U app -d images -v ON_ERROR_STOP=1 -q "$@"; }

export APP_SCHEMA=plain APP_PAGINATION=offset APP_READ_REPLICA=false
export PRIMARY_URL=jdbc:postgresql://db-primary:5432/images
case "$STEP" in
  s0-baseline)    psql -f /sql/11_drop_indexes.sql ;;
  s1-indexes)     psql -f /sql/10_indexes.sql >/dev/null ;;
  s2-keyset)      psql -f /sql/10_indexes.sql >/dev/null; APP_PAGINATION=keyset ;;
  s3-partitioned) APP_SCHEMA=partitioned APP_PAGINATION=keyset ;;
  s4-replica)     APP_SCHEMA=partitioned APP_PAGINATION=keyset APP_READ_REPLICA=true ;;
  s4-pgbouncer)   APP_SCHEMA=partitioned APP_PAGINATION=keyset APP_READ_REPLICA=true
                  PRIMARY_URL="jdbc:postgresql://pgbouncer:5432/images"
                  docker compose up -d pgbouncer ;;
  *) echo "unknown step $STEP"; exit 1 ;;
esac

docker compose up -d --force-recreate app
until curl -sf localhost:8080/actuator/health >/dev/null; do sleep 1; done

k6() {
  docker run --rm --network sis3_default \
    -v "$PWD/bench:/bench:ro" -v "$PWD/results:/results" \
    -e STEP="$1" -e DURATION="$2" "${@:3}" \
    grafana/k6:latest run --quiet /bench/k6/workload.js
}
extra=(); for kv in "$@"; do extra+=(-e "$kv"); done

echo ">>> warm-up (caches, JIT, connection pools)"
k6 "warmup" 10s "${extra[@]}" >/dev/null

psql -c "SELECT pg_stat_statements_reset()" >/dev/null
docker compose exec -T db-replica psql -U app -d images -qc "SELECT pg_stat_statements_reset()" >/dev/null 2>&1 || true

echo ">>> measured run: $RUN_NAME"
( sleep 15; docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' \
    > "results/stats-$RUN_NAME.txt" ) &
k6 "$RUN_NAME" 30s "${extra[@]}"
wait

# Server-side view of the same run: top statements by total time on primary and replica.
q="SELECT calls, round(mean_exec_time::numeric,3) AS mean_ms, round(total_exec_time::numeric) AS total_ms,
          rows, left(regexp_replace(query, '\s+', ' ', 'g'), 110) AS query
   FROM pg_stat_statements WHERE query ILIKE '%images%' OR query ILIKE '%image_uploads%'
   ORDER BY total_exec_time DESC LIMIT 8"
{ echo "## primary"; psql -c "$q"
  echo "## replica"; docker compose exec -T db-replica psql -U app -d images -qc "$q" 2>/dev/null || true
} > "results/pgss/$RUN_NAME.txt"
