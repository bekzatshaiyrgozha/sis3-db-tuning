#!/usr/bin/env bash
# EXPLAIN ANALYZE of all service queries for: no indexes / indexes / partitioned, plus the retention test.
set -euo pipefail
cd "$(dirname "$0")/.."
psql() { docker compose exec -T db-primary psql -U app -d images -v ON_ERROR_STOP=1 -q "$@"; }
mkdir -p results/explain

psql -f /sql/11_drop_indexes.sql
psql -v tbl=images -v uktbl=images -v ukcol=id -f /sql/30_explain.sql > results/explain/before-no-indexes.txt

psql -f /sql/10_indexes.sql > results/explain/index-sizes.txt
psql -v tbl=images -v uktbl=images -v ukcol=id -f /sql/30_explain.sql > results/explain/after-indexes.txt

psql -v tbl=images_p -v uktbl=image_uploads -v ukcol=image_id -f /sql/30_explain.sql > results/explain/after-partitioned.txt

psql -f /sql/40_retention.sql > results/explain/retention.txt 2>&1
echo "written to results/explain/"
