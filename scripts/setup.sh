#!/usr/bin/env bash
# One-time: create schema, seed data, build the partitioned copy, start the replica, export k6 sample.
# Usage: scripts/setup.sh [rows=2000000] [owners=10000]
set -euo pipefail
cd "$(dirname "$0")/.."
ROWS=${1:-2000000}
OWNERS=${2:-10000}
psql() { docker compose exec -T db-primary psql -U app -d images -v ON_ERROR_STOP=1 "$@"; }

docker compose up -d db-primary --wait
psql -f /sql/01_schema.sql
psql -v rows="$ROWS" -v owners="$OWNERS" -f /sql/02_seed.sql
psql -f /sql/20_partitioning.sql

# The replica is cloned after seeding (pg_basebackup), then follows the primary via streaming replication.
docker compose up -d db-replica
until docker compose exec -T db-replica pg_isready -U app -d images >/dev/null 2>&1; do sleep 2; done

mkdir -p bench/data results/k6 results/explain results/pgss
psql -At -F, -c "SELECT id, owner_id FROM images WHERE status = 'READY' ORDER BY random() LIMIT 20000" \
  > bench/data/sample.csv
echo "sample: $(wc -l < bench/data/sample.csv) rows"
